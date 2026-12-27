-- VistoImobi Import Backup RPC
-- Migration: 20261214234000_vistoimobi_import_rpc
-- Transactional, idempotent import_backup function with advisory locking and conflict handling.
-- Runs AFTER 20261214232500_vistoimobi_axis_values.sql and
-- 20261214233000_vistoimobi_ui_fields.sql (references UI columns added there).
-- Fully re-runnable: no DROP, CREATE OR REPLACE, guards for index/column.

-- ============================================================================
-- 1. COLUMNS this RPC needs that the core schema does not provide.
--    All additive and idempotent (IF NOT EXISTS).
-- ============================================================================

-- import_batches: bookkeeping columns for the batch/dedupe flow.
ALTER TABLE public.import_batches
  ADD COLUMN IF NOT EXISTS source_hash text,
  ADD COLUMN IF NOT EXISTS record_count integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS success_count integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS error_count integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS started_at timestamptz,
  ADD COLUMN IF NOT EXISTS completed_at timestamptz,
  ADD COLUMN IF NOT EXISTS errors jsonb,
  ADD COLUMN IF NOT EXISTS result jsonb;

-- stages: the producer (js/state-mapping.js) emits description and is_default.
ALTER TABLE public.stages
  ADD COLUMN IF NOT EXISTS description text,
  ADD COLUMN IF NOT EXISTS is_default boolean NOT NULL DEFAULT false;

-- inspection_items: the producer emits condition and photos.
ALTER TABLE public.inspection_items
  ADD COLUMN IF NOT EXISTS condition text,
  ADD COLUMN IF NOT EXISTS photos jsonb NOT NULL DEFAULT '[]'::jsonb;

-- ============================================================================
-- 2. IDEMPOTENCY: Unique index on (organization_id, source_hash) for import_batches
--    (must come after the source_hash column exists)
-- ============================================================================

CREATE UNIQUE INDEX IF NOT EXISTS import_batches_org_source_hash_unique
  ON public.import_batches (organization_id, source_hash);

-- ============================================================================
-- 3. HELPERS (private: only the definer-owned import_backup calls them)
-- ============================================================================

-- Resolve an inbound reference to a real UUID inside the caller's organization.
-- Lookup order:
--   1. this-import map (covers remapped ids and legacy code/name keys)
--   2. direct id lookup scoped to the organization (uuid-shaped values only)
--   3. natural-key lookup scoped to the organization (code / name)
-- Returns NULL when the reference cannot be resolved.
CREATE OR REPLACE FUNCTION public.import_backup_resolve_ref(
  p_raw text,
  p_map jsonb,
  p_table text,
  p_natcol text,
  p_org uuid
)
RETURNS uuid
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_found uuid;
BEGIN
  IF p_raw IS NULL OR p_raw = '' THEN
    RETURN NULL;
  END IF;

  -- 1. map produced earlier in this import (remapped ids + legacy keys)
  v_found := (p_map ->> p_raw)::uuid;
  IF v_found IS NOT NULL THEN
    RETURN v_found;
  END IF;

  -- 2. uuid reference -> id lookup inside the organization
  IF p_raw ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    EXECUTE format(
      'SELECT id FROM public.%I WHERE organization_id = $1 AND id = $2',
      p_table
    ) INTO v_found USING p_org, p_raw::uuid;
    RETURN v_found;
  END IF;

  -- 3. legacy natural key (property code / stage or tag name)
  IF p_natcol IS NOT NULL THEN
    EXECUTE format(
      'SELECT id FROM public.%I WHERE organization_id = $1 AND %I = $2',
      p_table, p_natcol
    ) INTO v_found USING p_org, p_raw;
  END IF;

  RETURN v_found;
END;
$$;

-- Compute the UUID to insert for an inbound row id.
-- - non-uuid / missing id  -> fresh uuid
-- - already remapped        -> mapped uuid (keeps references consistent)
-- - id taken by ANOTHER org -> fresh uuid (global primary key collision)
-- - otherwise               -> the inbound uuid
CREATE OR REPLACE FUNCTION public.import_backup_target_id(
  p_raw text,
  p_map jsonb,
  p_table text,
  p_org uuid
)
RETURNS uuid
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_found uuid;
  v_taken boolean := false;
BEGIN
  IF p_raw IS NULL OR p_raw = ''
     OR p_raw !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    RETURN gen_random_uuid();
  END IF;

  -- already remapped during this import
  v_found := (p_map ->> p_raw)::uuid;
  IF v_found IS NOT NULL THEN
    RETURN v_found;
  END IF;

  -- taken by a different organization -> remap to a fresh uuid
  EXECUTE format(
    'SELECT EXISTS (SELECT 1 FROM public.%I WHERE id = $1 AND organization_id <> $2)',
    p_table
  ) INTO v_taken USING p_raw::uuid, p_org;

  IF v_taken THEN
    RETURN gen_random_uuid();
  END IF;

  RETURN p_raw::uuid;
END;
$$;

REVOKE ALL ON FUNCTION public.import_backup_resolve_ref(text, jsonb, text, text, uuid) FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION public.import_backup_target_id(text, jsonb, text, uuid) FROM public, anon, authenticated;

-- ============================================================================
-- 4. import_backup FUNCTION
-- ============================================================================

CREATE OR REPLACE FUNCTION public.import_backup(
  p_payload jsonb,
  p_source_hash text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_user_id uuid;
  v_org_id uuid;
  v_membership_count int;
  v_batch_id uuid;
  v_started_at timestamptz := now();
  v_completed_at timestamptz;

  -- Payload arrays
  v_properties jsonb;
  v_stages jsonb;
  v_tags jsonb;
  v_inspections jsonb;
  v_inspection_tags jsonb;
  v_inspection_rooms jsonb;
  v_inspection_items jsonb;
  v_inspection_stage_history jsonb;
  v_inspection_route_history jsonb;
  v_notification_configs jsonb;
  v_archived_entries jsonb;

  -- Per-import maps: inbound key -> real UUID in the caller's organization
  v_prop_map jsonb := '{}'::jsonb;    -- property uuid AND code -> uuid
  v_stage_map jsonb := '{}'::jsonb;   -- stage uuid AND name -> uuid
  v_tag_map jsonb := '{}'::jsonb;     -- tag uuid AND name -> uuid
  v_insp_map jsonb := '{}'::jsonb;    -- inspection uuid -> uuid
  v_room_map jsonb := '{}'::jsonb;    -- room uuid -> uuid
  v_item_map jsonb := '{}'::jsonb;    -- item uuid -> uuid
  v_arch_map jsonb := '{}'::jsonb;    -- archived entry uuid -> uuid

  -- Counters
  v_inserted int := 0;
  v_skipped int := 0;
  v_conflicts jsonb := '[]'::jsonb;
  v_errors jsonb := '[]'::jsonb;

  -- Row scratch
  v_row jsonb;
  v_raw text;
  v_code text;
  v_name text;
  v_target uuid;
  v_new uuid;
  v_resolved uuid;
  v_ref uuid;
  v_from_ref uuid;
  v_to_ref uuid;
  v_insp_ref uuid;
  v_room_ref uuid;
  v_tag_ref uuid;
  v_prop_ref uuid;
  v_stage_ref uuid;
  v_changed_at timestamptz;
  v_routed_at timestamptz;
BEGIN
  -- ----------------------------------------------------------------------
  -- 0. Validate inputs
  -- ----------------------------------------------------------------------
  IF p_payload IS NULL OR jsonb_typeof(p_payload) <> 'object' THEN
    RAISE EXCEPTION 'p_payload must be a JSON object'
      USING ERRCODE = '22023';
  END IF;

  IF p_source_hash IS NULL OR p_source_hash !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid source_hash: must be 64-character lowercase hex SHA-256'
      USING ERRCODE = '22023';
  END IF;

  -- ----------------------------------------------------------------------
  -- 1. Authenticate caller and derive organization from ACTIVE membership
  -- ----------------------------------------------------------------------
  v_user_id := auth.uid();
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Unauthenticated: auth.uid() is null'
      USING ERRCODE = '42501';
  END IF;

  SELECT count(*), (array_agg(organization_id))[1]
  INTO v_membership_count, v_org_id
  FROM public.memberships
  WHERE user_id = v_user_id
    AND status = 'active';

  IF v_membership_count = 0 THEN
    RAISE EXCEPTION 'No active organization membership for user %', v_user_id
      USING ERRCODE = '42501';
  ELSIF v_membership_count > 1 THEN
    RAISE EXCEPTION 'User % has % active memberships; exactly one required', v_user_id, v_membership_count
      USING ERRCODE = '42501';
  END IF;

  -- ----------------------------------------------------------------------
  -- 2. Require admin role in that organization
  -- ----------------------------------------------------------------------
  IF NOT public.is_org_admin(v_user_id, v_org_id) THEN
    RAISE EXCEPTION 'User % is not an admin in organization %', v_user_id, v_org_id
      USING ERRCODE = '42501';
  END IF;

  -- ----------------------------------------------------------------------
  -- 3. Advisory lock per organization (serializes concurrent imports for same org)
  -- ----------------------------------------------------------------------
  PERFORM pg_advisory_xact_lock(hashtextextended(v_org_id::text, 0));

  -- ----------------------------------------------------------------------
  -- 4. Idempotency: a completed batch with the same (org, source_hash) wins
  -- ----------------------------------------------------------------------
  SELECT id, result
  INTO v_batch_id, v_row
  FROM public.import_batches
  WHERE organization_id = v_org_id
    AND source_hash = p_source_hash
    AND status = 'completed';

  IF v_batch_id IS NOT NULL THEN
    RETURN jsonb_build_object(
      'success', true,
      'batchId', v_batch_id,
      'inserted', COALESCE(v_row->>'inserted', '0')::int,
      'skipped', COALESCE(v_row->>'skipped', '0')::int,
      'conflicts', COALESCE(v_row->'conflicts', '[]'::jsonb),
      'message', 'Duplicate import (already completed)',
      'duplicate', true
    );
  END IF;

  -- ----------------------------------------------------------------------
  -- 5. Batch row (pending). On failure the whole transaction rolls back,
  --    so no batch row survives a failed import.
  -- ----------------------------------------------------------------------
  INSERT INTO public.import_batches (
    organization_id, imported_by, source_hash,
    record_count, success_count, error_count,
    status, started_at, result
  ) VALUES (
    v_org_id, v_user_id, p_source_hash,
    0, 0, 0,
    'pending', v_started_at, '{}'::jsonb
  ) RETURNING id INTO v_batch_id;

  -- ----------------------------------------------------------------------
  -- 6. Decompose payload (arrays optional, default to empty)
  -- ----------------------------------------------------------------------
  v_properties := COALESCE(p_payload->'properties', '[]'::jsonb);
  v_stages := COALESCE(p_payload->'stages', '[]'::jsonb);
  v_tags := COALESCE(p_payload->'tags', '[]'::jsonb);
  v_inspections := COALESCE(p_payload->'inspections', '[]'::jsonb);
  v_inspection_tags := COALESCE(p_payload->'inspection_tags', '[]'::jsonb);
  v_inspection_rooms := COALESCE(p_payload->'inspection_rooms', '[]'::jsonb);
  v_inspection_items := COALESCE(p_payload->'inspection_items', '[]'::jsonb);
  v_inspection_stage_history := COALESCE(p_payload->'inspection_stage_history', '[]'::jsonb);
  v_inspection_route_history := COALESCE(p_payload->'inspection_route_history', '[]'::jsonb);
  v_notification_configs := COALESCE(p_payload->'notification_configs', '[]'::jsonb);
  v_archived_entries := COALESCE(p_payload->'archived_entries', '[]'::jsonb);

  -- ----------------------------------------------------------------------
  -- 7. PROPERTIES — conflict key (organization_id, code)
  -- ----------------------------------------------------------------------
  FOR v_row IN SELECT value FROM jsonb_array_elements(v_properties) LOOP
    v_raw := NULLIF(v_row->>'id', '');
    v_code := NULLIF(v_row->>'code', '');

    IF v_code IS NULL THEN
      v_errors := v_errors || 