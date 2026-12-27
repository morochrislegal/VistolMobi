-- VistoImobi UI Fields — Additive, Idempotent Migration
-- Migration: 20261214233000_vistoimobi_ui_fields
-- Adds columns required by the frontend that are not in the core schema.
-- No DROP TABLE, TRUNCATE, DELETE, or RLS disabling.
-- Re-runnable: uses IF NOT EXISTS / DO blocks for safe column additions.
-- Depends on: 20261214232500_vistoimobi_axis_values (enum values must exist first)

-- ============================================
-- UPDATE DEFAULT: inspections.axis → 'normal'
-- Safe now because enum values 'normal','juridico','manutencao' were added
-- in 20261214232500_vistoimobi_axis_values which commits first.
-- ============================================

ALTER TABLE public.inspections ALTER COLUMN axis SET DEFAULT 'normal';

-- ============================================
-- TABLE: properties — ADD name, type, details
-- ============================================

ALTER TABLE public.properties
  ADD COLUMN IF NOT EXISTS name text,
  ADD COLUMN IF NOT EXISTS type text,
  ADD COLUMN IF NOT EXISTS details jsonb NOT NULL DEFAULT '{}'::jsonb;

-- details stores: contractCode, building, apartment, tenant, landlord, provider

-- ============================================
-- TABLE: stages — ADD axis, days, color, version
-- ============================================

ALTER TABLE public.stages
  ADD COLUMN IF NOT EXISTS axis public.inspection_axis NOT NULL DEFAULT 'normal',
  ADD COLUMN IF NOT EXISTS days integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS color text;

-- Add version column for optimistic concurrency (core schema didn't have it)
DO $$
BEGIN
  ALTER TABLE public.stages ADD COLUMN IF NOT EXISTS version integer NOT NULL DEFAULT 1;
EXCEPTION WHEN duplicate_column THEN NULL;
WHEN others THEN NULL;
END $$;

-- ============================================
-- TABLE: tags — ADD category, version
-- ============================================

ALTER TABLE public.tags
  ADD COLUMN IF NOT EXISTS category text NOT NULL DEFAULT 'Geral';

-- Add version column for optimistic concurrency (core schema didn't have it)
DO $$
BEGIN
  ALTER TABLE public.tags ADD COLUMN IF NOT EXISTS version integer NOT NULL DEFAULT 1;
EXCEPTION WHEN duplicate_column THEN NULL;
WHEN others THEN NULL;
END $$;

-- ============================================
-- TABLE: inspections — ADD legal, maintenance, notification_last_sent_at, details
-- ============================================

ALTER TABLE public.inspections
  ADD COLUMN IF NOT EXISTS legal jsonb NOT NULL DEFAULT '{}'::jsonb,
  ADD COLUMN IF NOT EXISTS maintenance jsonb NOT NULL DEFAULT '{}'::jsonb,
  ADD COLUMN IF NOT EXISTS notification_last_sent_at timestamptz,
  ADD COLUMN IF NOT EXISTS details jsonb NOT NULL DEFAULT '{}'::jsonb;

-- details stores: type, owner, due, notificationsEnabled, related

-- ============================================
-- TABLE: inspection_items — ADD note
-- ============================================

ALTER TABLE public.inspection_items
  ADD COLUMN IF NOT EXISTS note text;

-- ============================================
-- TABLE: inspection_route_history — ADD axis/stage routing columns
-- Core schema has from_user_id, to_user_id NOT NULL, routed_by, routed_at, note
-- App routes by axis/stage, not by user; add text columns for that and
-- make to_user_id nullable (user routing is optional, not required).
-- ============================================

ALTER TABLE public.inspection_route_history
  ADD COLUMN IF NOT EXISTS from_axis text,
  ADD COLUMN IF NOT EXISTS from_stage text,
  ADD COLUMN IF NOT EXISTS to_axis text,
  ADD COLUMN IF NOT EXISTS to_stage text;

-- Make to_user_id nullable (app doesn't require a target user for axis routing)
DO $$
BEGIN
  ALTER TABLE public.inspection_route_history ALTER COLUMN to_user_id DROP NOT NULL;
EXCEPTION WHEN others THEN NULL;
END $$;

-- ============================================
-- TABLE: notification_configs — ADD version
-- ============================================

-- Add version column for optimistic concurrency (core schema didn't have it)
DO $$
BEGIN
  ALTER TABLE public.notification_configs ADD COLUMN IF NOT EXISTS version integer NOT NULL DEFAULT 1;
EXCEPTION WHEN duplicate_column THEN NULL;
WHEN others THEN NULL;
END $$;

-- ============================================
-- TABLE: archived_entries — CREATE IF NOT EXISTS
-- ============================================

CREATE TABLE IF NOT EXISTS public.archived_entries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  payload jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization_id, id)
);

-- Enable RLS
ALTER TABLE public.archived_entries ENABLE ROW LEVEL SECURITY;

-- Trigger for updated_at
DROP TRIGGER IF EXISTS set_archived_entries_updated_at ON public.archived_entries;
CREATE TRIGGER set_archived_entries_updated_at
  BEFORE UPDATE ON public.archived_entries
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- Policies: SELECT for active members of the org; INSERT/UPDATE/DELETE admin only
DROP POLICY IF EXISTS archived_entries_select_org ON public.archived_entries;
CREATE POLICY archived_entries_select_org ON public.archived_entries
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

DROP POLICY IF EXISTS archived_entries_insert_admin ON public.archived_entries;
CREATE POLICY archived_entries_insert_admin ON public.archived_entries
  FOR INSERT TO authenticated
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid(), organization_id)
  );

DROP POLICY IF EXISTS archived_entries_update_admin ON public.archived_entries;
CREATE POLICY archived_entries_update_admin ON public.archived_entries
  FOR UPDATE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid(), organization_id)
  )
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid(), organization_id)
  );

DROP POLICY IF EXISTS archived_entries_delete_admin ON public.archived_entries;
CREATE POLICY archived_entries_delete_admin ON public.archived_entries
  FOR DELETE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid(), organization_id)
  );

-- ============================================
-- NOTE: Version columns added by this migration:
--   stages, tags, notification_configs (added above with DO blocks)
-- The following tables already had `version` in core schema:
--   organizations, properties, inspections, import_batches
-- ============================================
