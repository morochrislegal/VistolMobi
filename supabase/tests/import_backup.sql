-- VistoImobi import_backup RPC Tests
-- Migration: 20261214234000_vistoimobi_import_rpc.sql
-- Run as a single transaction, then ROLLBACK
-- Synthetic UUIDs and fake emails (*@example.invalid) throughout
-- Plain SQL only: no psql meta-commands, no \set / \echo
-- Assertions are self-checking: every check lives in a DO block that
-- RAISEs EXCEPTION on a wrong result and RAISEs NOTICE on success.
--
-- The caller must be able to SET ROLE to authenticated/anon (postgres or
-- supabase_admin): the tests never rely on the session role to prove the
-- RPC's behaviour, only on request.jwt.claims + the role switch.

BEGIN;

-- ============================================================================
-- SETUP: organizations, users, memberships
-- ============================================================================

INSERT INTO public.organizations (id, name)
VALUES ('11111111-1111-1111-1111-111111111111', 'Test Org A')
ON CONFLICT DO NOTHING;

INSERT INTO public.organizations (id, name)
VALUES ('22222222-2222-2222-2222-222222222222', 'Test Org B')
ON CONFLICT DO NOTHING;

INSERT INTO auth.users (id, email, encrypted_password, email_confirmed_at, created_at, updated_at, raw_app_meta_data, raw_user_meta_data, role, aud)
VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'import-test-admin-a@example.invalid', '$2a$10$dummy', now(), now(), now(), '{"provider":"email"}', '{}', 'authenticated', 'authenticated'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'import-test-vistoriador-a@example.invalid', '$2a$10$dummy', now(), now(), now(), '{"provider":"email"}', '{}', 'authenticated', 'authenticated'),
  ('dddddddd-dddd-dddd-dddd-dddddddddddd', 'import-test-admin-b@example.invalid', '$2a$10$dummy', now(), now(), now(), '{"provider":"email"}', '{}', 'authenticated', 'authenticated')
ON CONFLICT (id) DO NOTHING;

-- Exactly ONE active membership per user (UNIQUE(user_id) in core schema).
-- Org A: admin A + vistoriador A (non-admin). Org B: admin B.
INSERT INTO public.memberships (id, user_id, organization_id, role, status)
VALUES
  ('e1000000-0000-4000-8000-000000000001', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'admin', 'active'),
  ('e1000000-0000-4000-8000-000000000002', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '11111111-1111-1111-1111-111111111111', 'vistoriador', 'active'),
  ('e1000000-0000-4000-8000-000000000003', 'dddddddd-dddd-dddd-dddd-dddddddddddd', '22222222-2222-2222-2222-222222222222', 'admin', 'active')
ON CONFLICT (user_id, organization_id) DO NOTHING;

-- ============================================================================
-- HELPERS
-- ============================================================================

-- Runs a SQL statement as `authenticated` with the given JWT subject.
-- Returns {error, sqlstate} instead of aborting when the statement raises,
-- so expected failures do not abort the surrounding transaction.
CREATE OR REPLACE FUNCTION test_run_as(p_user_id uuid, p_sql text)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
  v_result jsonb;
BEGIN
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user_id::text, 'role', 'authenticated')::text, true);
  -- == SET LOCAL ROLE authenticated (plpgsql cannot parse "SET LOCAL ROLE ...")
  PERFORM set_config('role', 'authenticated', true);
  BEGIN
    EXECUTE p_sql INTO v_result;
  EXCEPTION WHEN OTHERS THEN
    v_result := jsonb_build_object('error', SQLERRM, 'sqlstate', SQLSTATE);
  END;
  -- back to the session role: assertions must see every row, not the persona's
  RESET ROLE;
  RETURN v_result;
END;
$$;

-- Same, but with no JWT subject at all (unauthenticated caller).
CREATE OR REPLACE FUNCTION test_run_anon(p_sql text)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
  v_result jsonb;
BEGIN
  -- no JWT subject at all, and the `anon` role (no EXECUTE on the RPC)
  PERFORM set_config('request.jwt.claims', '{}', true);
  PERFORM set_config('role', 'anon', true);
  BEGIN
    EXECUTE p_sql INTO v_result;
  EXCEPTION WHEN OTHERS THEN
    v_result := jsonb_build_object('error', SQLERRM, 'sqlstate', SQLSTATE);
  END;
  RESET ROLE;
  RETURN v_result;
END;
$$;

-- Builds the canonical test payload with a fresh set of deterministic UUIDs.
-- Property/stage/tag/inspection references are UUIDs, exactly like the
-- real producer (mapStateToRows) emits them.
CREATE OR REPLACE FUNCTION test_payload()
RETURNS jsonb
LANGUAGE sql
AS $$
  SELECT jsonb_build_object(
    'properties', jsonb_build_array(jsonb_build_object(
      'id', 'a0000000-0000-4000-8000-000000000001',
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'code', 'IMV-TEST-001',
      'address', 'Rua Teste, 123',
      'city', 'Sao Paulo',
      'state', 'SP',
      'zip_code', '01234-567',
      'name', 'Imovel Teste',
      'type', 'Residencial',
      'details', jsonb_build_object('contractCode', 'CTR-001', 'building', 'Ed. Teste', 'apartment', '101'),
      'legal', '{}'::jsonb,
      'version', 1)),
    'stages', jsonb_build_array(jsonb_build_object(
      'id', 'b0000000-0000-4000-8000-000000000001',
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'name', 'Rascunho',
      'description', 'Etapa inicial',
      'display_order', 0,
      'is_default', true,
      'axis', 'normal',
      'days', 0,
      'color', '#7890a6',
      'version', 1)),
    'tags', jsonb_build_array(jsonb_build_object(
      'id', 'c0000000-0000-4000-8000-000000000001',
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'name', 'Urgente',
      'color', 'red',
      'category', 'Prioridade',
      'version', 1)),
    'inspections', jsonb_build_array(jsonb_build_object(
      'id', 'd0000000-0000-4000-8000-000000000001',
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'property_id', 'a0000000-0000-4000-8000-000000000001',
      'inspector_id', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
      'assigned_to', NULL,
      'stage_id', 'b0000000-0000-4000-8000-000000000001',
      'title', 'Vistoria Teste',
      'description', 'Descricao teste',
      'inspection_date', '2026-01-15',
      'axis', 'normal',
      'status', 'rascunho',
      'review_status', 'pendente',
      'legal', '{}'::jsonb,
      'maintenance', '{}'::jsonb,
      'notification_last_sent_at', NULL,
      'details', jsonb_build_object('type', 'Saida', 'owner', '', 'due', ''),
      'version', 1)),
    'inspection_tags', jsonb_build_array(jsonb_build_object(
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'inspection_id', 'd0000000-0000-4000-8000-000000000001',
      'tag_id', 'c0000000-0000-4000-8000-000000000001')),
    'inspection_rooms', jsonb_build_array(jsonb_build_object(
      'id', 'e0000000-0000-4000-8000-000000000001',
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'inspection_id', 'd0000000-0000-4000-8000-000000000001',
      'name', 'Sala',
      'description', 'Sala de estar',
      'display_order', 0)),
    'inspection_items', jsonb_build_array(jsonb_build_object(
      'id', 'f0000000-0000-4000-8000-000000000001',
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'room_id', 'e0000000-0000-4000-8000-000000000001',
      'name', 'Piso',
      'description', 'Piso de madeira',
      'condition', 'Bom',
      'photos', '[]'::jsonb,
      'note', 'Sem avarias')),
    'inspection_stage_history', jsonb_build_array(jsonb_build_object(
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'inspection_id', 'd0000000-0000-4000-8000-000000000001',
      'from_stage_id', NULL,
      'to_stage_id', 'b0000000-0000-4000-8000-000000000001',
      'changed_by', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
      'changed_at', '2026-01-10T10:00:00Z',
      'note', 'Criacao')),
    'inspection_route_history', jsonb_build_array(jsonb_build_object(
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'inspection_id', 'd0000000-0000-4000-8000-000000000001',
      'from_user_id', NULL,
      'to_user_id', NULL,
      'routed_by', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
      'routed_at', '2026-01-10T10:00:00Z',
      'from_axis', 'normal',
      'from_stage', '',
      'to_axis', 'normal',
      'to_stage', 'Rascunho',
      'note', 'Atribuicao inicial')),
    'notification_configs', jsonb_build_array(jsonb_build_object(
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'in_app_enabled', true,
      'email_enabled', false,
      'email_recipients', '[]'::jsonb,
      'push_enabled', false,
      'config', jsonb_build_object('defaultDaysByType', jsonb_build_object('Saida', 30)),
      'version', 1)),
    'archived_entries', jsonb_build_array(jsonb_build_object(
      'id', 'a9000000-0000-4000-8000-000000000001',
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'payload', jsonb_build_object('test', 'data'),
      'created_at', '2026-01-01T00:00:00Z',
      'updated_at', '2026-01-01T00:00:00Z'))
  );
$$;

-- Valid 64-char lowercase hex SHA-256
CREATE OR REPLACE FUNCTION test_hash_a() RETURNS text LANGUAGE sql AS $$
  SELECT 'a665a45920422f9d417e4867efdc4fb8a04a1f3fff1fa07e998e86f7f7a27ae3';
$$;

CREATE OR REPLACE FUNCTION test_hash_b() RETURNS text LANGUAGE sql AS $$
  SELECT 'b776a56031533f0e528f5978f0d5fc9b15b2c4a002fb1f0a1f9f7a8f8b3c4d5e';
$$;

CREATE OR REPLACE FUNCTION test_hash_c() RETURNS text LANGUAGE sql AS $$
  SELECT 'c887b67142644f1f63906a89f1e6bd0c26c3a5b113bc2a1b2a0a8a9b9a0b1c2d3';
$$;

-- Payload with an unresolvable property reference (missing parent).
CREATE OR REPLACE FUNCTION test_payload_bad_parent()
RETURNS jsonb
LANGUAGE sql
AS $$
  SELECT jsonb_build_object(
    'properties', '[]'::jsonb,
    'stages', '[]'::jsonb,
    'tags', '[]'::jsonb,
    'inspections', jsonb_build_array(jsonb_build_object(
      'id', 'd0000000-0000-4000-8000-0000000000ff',
      'organization_id', '11111111-1111-1111-1111-111111111111',
      'property_id', 'NONEXISTENT-CODE',
      'inspector_id', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
      'stage_id', NULL,
      'title', 'Bad',
      'description', '',
      'inspection_date', '2026-01-15',
      'axis', 'normal',
      'status', 'rascunho',
      'review_status', 'pendente',
      'legal', '{}'::jsonb,
      'maintenance', '{}'::jsonb,
      'details', '{}'::jsonb,
      'version', 1)),
    'inspection_tags', '[]'::jsonb,
    'inspection_rooms', '[]'::jsonb,
    'inspection_items', '[]'::jsonb,
    'inspection_stage_history', '[]'::jsonb,
    'inspection_route_history', '[]'::jsonb,
    'notification_configs', '[]'::jsonb,
    'archived_entries', '[]'::jsonb
  );
$$;

-- Payload that tries to inject a foreign organization_id.
CREATE OR REPLACE FUNCTION test_payload_wrong_org()
RETURNS jsonb
LANGUAGE sql
AS $$
  SELECT jsonb_build_object(
    'properties', jsonb_build_array(jsonb_build_object(
      'id', 'a0000000-0000-4000-8000-000000000002',
      'organization_id', '22222222-2222-2222-2222-222222222222',
      'code', 'IMV-HIJACK-001',
      'address', 'Hijack St',
      'city', 'SP', 'state', 'SP', 'zip_code', '00000-000',
      'name', 'Hijack', 'type', '', 'details', '{}'::jsonb,
      'legal', '{}'::jsonb, 'version', 1)),
    'stages', '[]'::jsonb,
    'tags', '[]'::jsonb,
    'inspections', '[]'::jsonb,
    'inspection_tags', '[]'::jsonb,
    'inspection_rooms', '[]'::jsonb,
    'inspection_items', '[]'::jsonb,
    'inspection_stage_history', '[]'::jsonb,
    'inspection_route_history', '[]'::jsonb,
    'notification_configs', '[]'::jsonb,
    'archived_entries', '[]'::jsonb
  );
$$;

-- The canonical payload with the organization_id stripped from every row,
-- so it can be imported into org B without inheriting org A's ids.
CREATE OR REPLACE FUNCTION test_payload_reorg()
RETURNS jsonb
LANGUAGE sql
AS $$
  SELECT jsonb_build_object(
    'properties', jsonb_build_array(jsonb_build_object(
      'id', 'a0000000-0000-4000-8000-000000000001',
      'code', 'IMV-TEST-001',
      'address', 'Rua Teste, 123', 'city', 'Sao Paulo', 'state', 'SP', 'zip_code', '01234-567',
      'name', 'Imovel Teste', 'type', 'Residencial',
      'details', '{}'::jsonb, 'legal', '{}'::jsonb, 'version', 1)),
    'stages', jsonb_build_array(jsonb_build_object(
      'id', 'b0000000-0000-4000-8000-000000000001',
      'name', 'Rascunho', 'description', 'Etapa inicial', 'display_order', 0,
      'is_default', true, 'axis', 'normal', 'days', 0, 'color', '#7890a6', 'version', 1)),
    'tags', jsonb_build_array(jsonb_build_object(
      'id', 'c0000000-0000-4000-8000-000000000001',
      'name', 'Urgente', 'color', 'red', 'category', 'Prioridade', 'version', 1)),
    'inspections', jsonb_build_array(jsonb_build_object(
      'id', 'd0000000-0000-4000-8000-000000000001',
      'property_id', 'a0000000-0000-4000-8000-000000000001',
      'inspector_id', 'dddddddd-dddd-dddd-dddd-dddddddddddd',
      'stage_id', 'b0000000-0000-4000-8000-000000000001',
      'title', 'Vistoria Teste', 'description', 'Descricao teste',
      'inspection_date', '2026-01-15', 'axis', 'normal', 'status', 'rascunho',
      'review_status', 'pendente', 'legal', '{}'::jsonb, 'maintenance', '{}'::jsonb,
      'details', '{}'::jsonb, 'version', 1)),
    'inspection_tags', '[]'::jsonb,
    'inspection_rooms', '[]'::jsonb,
    'inspection_items', '[]'::jsonb,
    'inspection_stage_history', '[]'::jsonb,
    'inspection_route_history', '[]'::jsonb,
    'notification_configs', '[]'::jsonb,
    'archived_entries', '[]'::jsonb
  );
$$;

-- ============================================================================
-- TEST (a): unauthenticated caller is rejected
-- ============================================================================

DO $$
DECLARE
  v_result jsonb;
BEGIN
  v_result := test_run_anon(
    'SELECT public.import_backup(test_payload(), test_hash_a())');

  -- `anon` has no EXECUTE grant, and even if it had, auth.uid() would be NULL:
  -- both paths raise SQLSTATE 42501 (insufficient_privilege).
  IF NOT (v_result ? 'error') THEN
    RAISE EXCEPTION 'TEST (a) expected an error for an unauthenticated caller, got: %', v_result;
  END IF;

  IF v_result->>'sqlstate' <> '42501' THEN
    RAISE EXCEPTION 'TEST (a) expected SQLSTATE 42501, got: %', v_result;
  END IF;

  IF EXISTS (SELECT 1 FROM public.import_batches) THEN
    RAISE EXCEPTION 'TEST (a) an import_batches row was created for an unauthenticated caller';
  END IF;

  IF EXISTS (SELECT 1 FROM public.properties) THEN
    RAISE EXCEPTION 'TEST (a) an anonymous caller inserted properties';
  END IF;

  RAISE NOTICE 'TEST (a) OK: anonymous caller rejected with 42501, nothing written';
END $$;

-- ============================================================================
-- TEST (b): non-admin caller is rejected
-- ============================================================================

DO $$
DECLARE
  v_result jsonb;
BEGIN
  v_result := test_run_as(
    'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'::uuid,
    'SELECT public.import_backup(test_payload(), test_hash_a())');

  IF NOT (v_result ? 'error') THEN
    RAISE EXCEPTION 'TEST (b) expected an error for a non-admin caller, got: %', v_result;
  END IF;

  IF v_result->>'error' NOT ILIKE '%not an admin%' THEN
    RAISE EXCEPTION 'TEST (b) expected a not-an-admin error, got: %', v_result;
  END IF;

  IF v_result->>'sqlstate' <> '42501' THEN
    RAISE EXCEPTION 'TEST (b) expected SQLSTATE 42501, got: %', v_result;
  END IF;

  IF EXISTS (SELECT 1 FROM public.import_batches) THEN
    RAISE EXCEPTION 'TEST (b) an import_batches row was created for a non-admin caller';
  END IF;

  IF EXISTS (SELECT 1 FROM public.properties WHERE organization_id = '11111111-1111-1111-1111-111111111111') THEN
    RAISE EXCEPTION 'TEST (b) properties were inserted by a non-admin caller';
  END IF;

  RAISE NOTICE 'TEST (b) OK: non-admin rejected with 42501, nothing written';
END $$;

-- ============================================================================
-- TEST (c): admin import of a valid payload inserts expected rows
-- ============================================================================

DO $$
DECLARE
  v_result jsonb;
  v_count int;
BEGIN
  v_result := test_run_as(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,
    'SELECT public.import_backup(test_payload(), test_hash_a())');

  IF v_result ? 'error' THEN
    RAISE EXCEPTION 'TEST (c) admin import failed: %', v_result;
  END IF;

  IF v_result->>'success' <> 'true' THEN
    RAISE EXCEPTION 'TEST (c) expected success=true, got: %', v_result;
  END IF;

  IF v_result->>'duplicate' <> 'false' THEN
    RAISE EXCEPTION 'TEST (c) expected duplicate=false, got: %', v_result;
  END IF;

  IF v_result->>'inserted' <> '11' THEN
    RAISE EXCEPTION 'TEST (c) expected inserted=11, got: %', v_result;
  END IF;

  IF v_result->>'skipped' <> '0' THEN
    RAISE EXCEPTION 'TEST (c) expected skipped=0, got: %', v_result;
  END IF;

  IF jsonb_typeof(v_result->'conflicts') <> 'array'
     OR jsonb_array_length(v_result->'conflicts') <> 0 THEN
    RAISE EXCEPTION 'TEST (c) expected an empty conflicts array, got: %', v_result;
  END IF;

  SELECT count(*) INTO v_count FROM public.properties WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (c) expected 1 property, got %', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.stages WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (c) expected 1 stage, got %', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.tags WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (c) expected 1 tag, got %', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.inspections WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (c) expected 1 inspection, got %', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.inspection_tags WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (c) expected 1 inspection_tag, got %', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.inspection_rooms WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (c) expected 1 inspection_room, got %', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.inspection_items WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (c) expected 1 inspection_item, got %', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.inspection_stage_history WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (c) expected 1 inspection_stage_history, got %', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.inspection_route_history WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (c) expected 1 inspection_route_history, got %', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.archived_entries WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (c) expected 1 archived_entry, got %', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.notification_configs WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (c) expected 1 notification_config, got %', v_count; END IF;

  -- batch row recorded
  SELECT count(*) INTO v_count
  FROM public.import_batches
  WHERE organization_id = '11111111-1111-1111-1111-111111111111'
    AND source_hash = test_hash_a()
    AND status = 'completed'
    AND imported_by = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
    AND success_count = 11
    AND error_count = 0
    AND completed_at IS NOT NULL;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST (c) expected exactly 1 completed import_batches row, got %', v_count;
  END IF;

  -- the archived entry must carry a real id (it was inserted, not defaulted away)
  SELECT count(*) INTO v_count
  FROM public.archived_entries
  WHERE organization_id = '11111111-1111-1111-1111-111111111111'
    AND id = 'a9000000-0000-4000-8000-000000000001'::uuid;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST (c) archived entry id was not preserved, got % rows', v_count;
  END IF;

  RAISE NOTICE 'TEST (c) OK: 11 rows inserted in org A, batch completed';
END $$;

-- ============================================================================
-- TEST (d): same source_hash again -> duplicate=true, nothing new inserted
-- ============================================================================

DO $$
DECLARE
  v_result jsonb;
  v_count int;
BEGIN
  v_result := test_run_as(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,
    'SELECT public.import_backup(test_payload(), test_hash_a())');

  IF v_result ? 'error' THEN
    RAISE EXCEPTION 'TEST (d) duplicate import failed: %', v_result;
  END IF;

  IF v_result->>'duplicate' <> 'true' THEN
    RAISE EXCEPTION 'TEST (d) expected duplicate=true, got: %', v_result;
  END IF;

  IF v_result->>'inserted' <> '11' THEN
    RAISE EXCEPTION 'TEST (d) expected the previous inserted=11, got: %', v_result;
  END IF;

  -- no new rows anywhere
  SELECT count(*) INTO v_count FROM public.properties WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (d) property count changed to %', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.inspections WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (d) inspection count changed to %', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.inspection_rooms WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (d) room count changed to %', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.inspection_items WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (d) item count changed to %', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.inspection_stage_history WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (d) stage history count changed to %', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.inspection_route_history WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (d) route history count changed to %', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.archived_entries WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN RAISE EXCEPTION 'TEST (d) archived entry count changed to %', v_count; END IF;

  -- still exactly one batch row for that hash
  SELECT count(*) INTO v_count
  FROM public.import_batches
  WHERE organization_id = '11111111-1111-1111-1111-111111111111'
    AND source_hash = test_hash_a();
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST (d) expected exactly 1 batch row for the hash, got %', v_count;
  END IF;

  RAISE NOTICE 'TEST (d) OK: same source_hash is a dedupe no-op, no child duplicated';
END $$;

-- ============================================================================
-- TEST (e): a payload referencing a missing parent raises and rolls back
-- ============================================================================

DO $$
DECLARE
  v_result jsonb;
  v_count int;
BEGIN
  v_result := test_run_as(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,
    'SELECT public.import_backup(test_payload_bad_parent(), test_hash_b())');

  IF NOT (v_result ? 'error') THEN
    RAISE EXCEPTION 'TEST (e) expected an error for a missing parent, got: %', v_result;
  END IF;

  IF v_result->>'error' NOT ILIKE '%property not found%' THEN
    RAISE EXCEPTION 'TEST (e) expected a property-not-found error, got: %', v_result;
  END IF;

  -- nothing persisted: no inspection, no batch row
  SELECT count(*) INTO v_count FROM public.inspections WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST (e) expected the original 1 inspection only, got %', v_count;
  END IF;

  SELECT count(*) INTO v_count
  FROM public.import_batches
  WHERE organization_id = '11111111-1111-1111-1111-111111111111'
    AND source_hash = test_hash_b();
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST (e) a batch row survived the failed import (% rows)', v_count;
  END IF;

  -- the failed hash must remain importable
  v_result := test_run_as(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,
    'SELECT public.import_backup(test_payload(), test_hash_a())');
  IF v_result->>'duplicate' <> 'true' THEN
    RAISE EXCEPTION 'TEST (e) the original hash should still be a duplicate, got: %', v_result;
  END IF;

  RAISE NOTICE 'TEST (e) OK: unresolved reference aborted the whole import (no partial rows)';
END $$;

-- ============================================================================
-- TEST (f): payload organization_id is ignored; rows land in the caller's org
-- ============================================================================

DO $$
DECLARE
  v_result jsonb;
  v_count int;
BEGIN
  v_result := test_run_as(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,
    'SELECT public.import_backup(test_payload_wrong_org(), test_hash_c())');

  IF v_result ? 'error' THEN
    RAISE EXCEPTION 'TEST (f) import failed: %', v_result;
  END IF;

  SELECT count(*) INTO v_count
  FROM public.properties
  WHERE organization_id = '11111111-1111-1111-1111-111111111111'
    AND code = 'IMV-HIJACK-001';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST (f) expected the property in the caller org, got % rows', v_count;
  END IF;

  SELECT count(*) INTO v_count
  FROM public.properties
  WHERE organization_id = '22222222-2222-2222-2222-222222222222'
    AND code = 'IMV-HIJACK-001';
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST (f) % rows leaked into the other organization', v_count;
  END IF;

  RAISE NOTICE 'TEST (f) OK: payload organization_id ignored, row landed in the caller org';
END $$;

-- ============================================================================
-- TEST (g): importing the same backup into a second organization remaps ids
--            (the producer derives deterministic UUIDs, which collide globally)
-- ============================================================================

DO $$
DECLARE
  v_result jsonb;
  v_count int;
  v_org_a_prop uuid;
  v_org_b_prop uuid;
BEGIN
  SELECT id INTO v_org_a_prop
  FROM public.properties
  WHERE organization_id = '11111111-1111-1111-1111-111111111111'
    AND code = 'IMV-TEST-001';

  v_result := test_run_as(
    'dddddddd-dddd-dddd-dddd-dddddddddddd'::uuid,
    'SELECT public.import_backup(test_payload_reorg(), test_hash_c())');

  IF v_result ? 'error' THEN
    RAISE EXCEPTION 'TEST (g) import into the second org failed: %', v_result;
  END IF;

  SELECT id INTO v_org_b_prop
  FROM public.properties
  WHERE organization_id = '22222222-2222-2222-2222-222222222222'
    AND code = 'IMV-TEST-001';

  IF v_org_b_prop IS NULL THEN
    RAISE EXCEPTION 'TEST (g) the property was not imported into org B';
  END IF;

  IF v_org_b_prop = v_org_a_prop THEN
    RAISE EXCEPTION 'TEST (g) the id was not remapped for org B';
  END IF;

  -- the inspection must reference the REMAPPED property, not the org A one
  SELECT count(*) INTO v_count
  FROM public.inspections i
  JOIN public.properties p ON p.id = i.property_id
  WHERE i.organization_id = '22222222-2222-2222-2222-222222222222'
    AND p.organization_id = '22222222-2222-2222-2222-222222222222'
    AND p.code = 'IMV-TEST-001';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST (g) the org B inspection does not point at the org B property (% rows)', v_count;
  END IF;

  -- the stage must also have been remapped
  SELECT count(*) INTO v_count
  FROM public.inspections i
  JOIN public.stages s ON s.id = i.stage_id
  WHERE i.organization_id = '22222222-2222-2222-2222-222222222222'
    AND s.organization_id = '22222222-2222-2222-2222-222222222222'
    AND s.name = 'Rascunho';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST (g) the org B inspection does not point at the org B stage (% rows)', v_count;
  END IF;

  -- org A's row must be untouched: an import never updates another org's rows
  SELECT count(*) INTO v_count
  FROM public.properties
  WHERE organization_id = '11111111-1111-1111-1111-111111111111'
    AND code = 'IMV-TEST-001'
    AND id = v_org_a_prop;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST (g) the org A property was modified by the org B import';
  END IF;

  RAISE NOTICE 'TEST (g) OK: colliding ids remapped, org B references point at org B rows';
END $$;

-- ============================================================================
-- TEST (h): invalid source_hash is rejected
-- ============================================================================

DO $$
DECLARE
  v_result jsonb;
BEGIN
  v_result := test_run_as(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,
    'SELECT public.import_backup(test_payload(), ''not-a-hash'')');

  IF NOT (v_result ? 'error') THEN
    RAISE EXCEPTION 'TEST (h) expected an error for an invalid source_hash, got: %', v_result;
  END IF;

  IF v_result->>'error' NOT ILIKE '%source_hash%' THEN
    RAISE EXCEPTION 'TEST (h) expected a source_hash error, got: %', v_result;
  END IF;

  RAISE NOTICE 'TEST (h) OK: invalid source_hash rejected';
END $$;

-- ============================================================================
-- TEST (i): a NULL / non-object payload is rejected
-- ============================================================================

DO $$
DECLARE
  v_result jsonb;
BEGIN
  v_result := test_run_as(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,
    'SELECT public.import_backup(NULL::jsonb, test_hash_a())');

  IF NOT (v_result ? 'error') THEN
    RAISE EXCEPTION 'TEST (i) expected an error for a NULL payload, got: %', v_result;
  END IF;

  IF v_result->>'error' NOT ILIKE '%payload%' THEN
    RAISE EXCEPTION 'TEST (i) expected a payload error, got: %', v_result;
  END IF;

  RAISE NOTICE 'TEST (i) OK: NULL payload rejected';
END $$;

-- ============================================================================
-- TEST (j): notification_config is not overwritten (import appends only)
-- ============================================================================

DO $$
DECLARE
  v_result jsonb;
  v_email boolean;
BEGIN
  UPDATE public.notification_configs
  SET email_enabled = true, email_recipients = '["kept@example.invalid"]'::jsonb
  WHERE organization_id = '11111111-1111-1111-1111-111111111111';

  -- import a payload carrying a different notification config, under a new hash
  v_result := test_run_as(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,
    'SELECT public.import_backup(
       jsonb_set(test_payload(), ''{notification_configs,0,email_enabled}'', ''false''::jsonb),
       ''d997a56031533f0e528f5978f0d5fc9b15b2c4a002fb1f0a1f9f7a8f8b3c4d5f'')');

  IF v_result ? 'error' THEN
    RAISE EXCEPTION 'TEST (j) import failed: %', v_result;
  END IF;

  SELECT email_enabled INTO v_email
  FROM public.notification_configs
  WHERE organization_id = '11111111-1111-1111-1111-111111111111';

  IF v_email IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'TEST (j) the existing notification config was overwritten (email_enabled=%)', v_email;
  END IF;

  RAISE NOTICE 'TEST (j) OK: existing notification_config preserved (import appends only)';
END $$;

-- ============================================================================
-- CLEANUP
-- ============================================================================

DROP FUNCTION test_payload();
DROP FUNCTION test_payload_bad_parent();
DROP FUNCTION test_payload_wrong_org();
DROP FUNCTION test_payload_reorg();
DROP FUNCTION test_hash_a();
DROP FUNCTION test_hash_b();
DROP FUNCTION test_hash_c();
DROP FUNCTION test_run_as(uuid, text);
DROP FUNCTION test_run_anon(text);

ROLLBACK;
