-- VistoImobi RLS Security Test Script
-- Plain SQL only (no psql meta-commands). Runs in ONE transaction, ends with ROLLBACK.
--
-- Test technique: a helper function switches the acting user by setting
--   request.jwt.claims  (so auth.uid() resolves) and the session role.
-- Personas: admin A, vistoriador A, revisor A, membro da org B, membro inativo,
-- segundo admin A e anonimo (sem JWT). As operacoes sob teste sempre rodam com
-- o papel da persona (authenticated/anon), nunca como postgres.
--
-- Negative assertions assert OUTCOME (ROW_COUNT = 0, value unchanged) or a
-- SPECIFIC SQLSTATE - never "any exception is a pass".


-- ============================================================================
-- Helper: switch acting persona
-- ============================================================================

CREATE OR REPLACE FUNCTION pg_temp.acting_as(p_sub uuid)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', p_sub::text, 'role', 'authenticated')::text, true);
  PERFORM set_config('role', 'authenticated', true);
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp.acting_as_super()
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'role', 'service_role')::text, true);
  PERFORM set_config('role', 'none', true);
END;
$$;

-- Executa um comando como `anon` (sem JWT) e devolve o resultado sem abortar
-- a transacao de teste: {error, sqlstate} em caso de falha, {rows, value} em
-- caso de sucesso. As assercoes rodam depois, fora do papel `anon`.
CREATE OR REPLACE FUNCTION pg_temp.anon_try(p_sql text, p_kind text)
RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
  v_rows int := 0;
  v_value jsonb;
  v_error text;
  v_state text;
BEGIN
  PERFORM set_config('request.jwt.claims', '{}'::jsonb, true);
  PERFORM set_config('role', 'anon', true);
  BEGIN
    IF p_kind = 'read' THEN
      EXECUTE p_sql INTO v_value;
    ELSE
      EXECUTE p_sql;
    END IF;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
  EXCEPTION WHEN others THEN
    v_error := SQLERRM;
    v_state := SQLSTATE;
  END;
  RESET ROLE;
  IF v_error IS NOT NULL THEN
    RETURN jsonb_build_object('error', v_error, 'sqlstate', v_state);
  END IF;
  RETURN jsonb_build_object('rows', v_rows, 'value', v_value);
END;
$$;

-- ============================================================================
-- SETUP (run as owner/superuser so RLS does not interfere)
-- ============================================================================

SELECT pg_temp.acting_as_super();


BEGIN;
SELECT pg_temp.acting_as_super();
-- Two organizations
INSERT INTO public.organizations (id, name, legal_info, maintenance_config, created_at, updated_at)
VALUES
  ('11111111-1111-1111-1111-111111111111', 'Org A', '{}', '{}', now(), now()),
  ('22222222-2222-2222-2222-222222222222', 'Org B', '{}', '{}', now(), now());

-- Users (all created up front, including the second admin)
INSERT INTO auth.users (id, email, encrypted_password, email_confirmed_at, created_at, updated_at, raw_app_meta_data, raw_user_meta_data, role, aud)
VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'rls-test-admin-a@example.invalid', '$2a$10$dummy', now(), now(), now(), '{"provider":"email"}', '{}', 'authenticated', 'authenticated'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'rls-test-vistoriador-a@example.invalid', '$2a$10$dummy', now(), now(), now(), '{"provider":"email"}', '{}', 'authenticated', 'authenticated'),
  ('cccccccc-cccc-cccc-cccc-cccccccccccc', 'rls-test-revisor-a@example.invalid', '$2a$10$dummy', now(), now(), now(), '{"provider":"email"}', '{}', 'authenticated', 'authenticated'),
  ('dddddddd-dddd-dddd-dddd-dddddddddddd', 'rls-test-member-b@example.invalid', '$2a$10$dummy', now(), now(), now(), '{"provider":"email"}', '{}', 'authenticated', 'authenticated'),
  ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'rls-test-inactive-a@example.invalid', '$2a$10$dummy', now(), now(), now(), '{"provider":"email"}', '{}', 'authenticated', 'authenticated'),
  ('ffffffff-ffff-ffff-ffff-ffffffffffff', 'rls-test-admin-a2@example.invalid', '$2a$10$dummy', now(), now(), now(), '{"provider":"email"}', '{}', 'authenticated', 'authenticated');

-- Profiles
INSERT INTO public.profiles (id, full_name, avatar_url, phone, created_at, updated_at)
VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Admin A', null, null, now(), now()),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'Vistoriador A', null, null, now(), now()),
  ('cccccccc-cccc-cccc-cccc-cccccccccccc', 'Revisor A', null, null, now(), now()),
  ('dddddddd-dddd-dddd-dddd-dddddddddddd', 'Member B', null, null, now(), now()),
  ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'Inactive A', null, null, now(), now()),
  ('ffffffff-ffff-ffff-ffff-ffffffffffff', 'Admin A2', null, null, now(), now());

-- Memberships: ONE membership per user (enforced by UNIQUE(user_id))
-- Org A: admin A, vistoriador A, revisor A, inactive A, (admin A2 added later)
-- Org B: member B (vistoriador)
INSERT INTO public.memberships (id, user_id, organization_id, role, status, invited_by, invited_at, accepted_at, created_at, updated_at)
VALUES
  ('a0000000-0000-0000-0000-000000000001', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'admin', 'active', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', now(), now(), now(), now()),
  ('a0000000-0000-0000-0000-000000000002', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '11111111-1111-1111-1111-111111111111', 'vistoriador', 'active', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', now(), now(), now(), now()),
  ('a0000000-0000-0000-0000-000000000003', 'cccccccc-cccc-cccc-cccc-cccccccccccc', '11111111-1111-1111-1111-111111111111', 'revisor', 'active', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', now(), now(), now(), now()),
  ('a0000000-0000-0000-0000-000000000004', 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', '11111111-1111-1111-1111-111111111111', 'vistoriador', 'inactive', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', now(), now(), now(), now()),
  ('b0000000-0000-0000-0000-000000000001', 'dddddddd-dddd-dddd-dddd-dddddddddddd', '22222222-2222-2222-2222-222222222222', 'vistoriador', 'active', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', now(), now(), now(), now());

-- Properties: code is NOT NULL and unique per org
INSERT INTO public.properties (id, organization_id, code, address, created_at, updated_at)
VALUES
  ('33333333-3333-3333-3333-333333333333', '11111111-1111-1111-1111-111111111111', 'PROP-A1', 'Address A1', now(), now()),
  ('44444444-4444-4444-4444-444444444444', '22222222-2222-2222-2222-222222222222', 'PROP-B1', 'Address B1', now(), now());

-- Stages: one per organization (composite FK requires same org)
INSERT INTO public.stages (id, organization_id, name, display_order, created_at, updated_at)
VALUES
  ('55555555-5555-5555-5555-555555555555', '11111111-1111-1111-1111-111111111111', 'Stage A1', 1, now(), now()),
  ('55555555-5555-5555-5555-555555555556', '22222222-2222-2222-2222-222222222222', 'Stage B1', 1, now(), now());

-- Tags: one per organization
INSERT INTO public.tags (id, organization_id, name, color, created_at, updated_at)
VALUES
  ('99999999-9999-9999-9999-999999999999', '11111111-1111-1111-1111-111111111111', 'Tag A1', '#fff', now(), now()),
  ('99999999-9999-9999-9999-999999999998', '22222222-2222-2222-2222-222222222222', 'Tag B1', '#fff', now(), now());

-- Inspections
-- I1: Org A, assigned to Vistoriador A (owned by the vistoriador)
-- I2: Org A, assigned to Admin A      (owned by the admin, NOT the vistoriador)
-- I3: Org B, assigned to Member B
INSERT INTO public.inspections (id, organization_id, property_id, inspector_id, assigned_to, stage_id, status, review_status, title, description, inspection_date, axis, version, created_at, updated_at)
VALUES
  ('66666666-6666-6666-6666-666666666666', '11111111-1111-1111-1111-111111111111', '33333333-3333-3333-3333-333333333333', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '55555555-5555-5555-5555-555555555555', 'rascunho', 'pendente', 'Inspection A-owned', 'Desc', CURRENT_DATE, 'horizontal', 1, now(), now()),
  ('77777777-7777-7777-7777-777777777777', '11111111-1111-1111-1111-111111111111', '33333333-3333-3333-3333-333333333333', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '55555555-5555-5555-5555-555555555555', 'rascunho', 'pendente', 'Inspection A-admin', 'Desc', CURRENT_DATE, 'horizontal', 1, now(), now()),
  ('88888888-8888-8888-8888-888888888888', '22222222-2222-2222-2222-222222222222', '44444444-4444-4444-4444-444444444444', 'dddddddd-dddd-dddd-dddd-dddddddddddd', 'dddddddd-dddd-dddd-dddd-dddddddddddd', '55555555-5555-5555-5555-555555555556', 'rascunho', 'pendente', 'Inspection B1', 'Desc', CURRENT_DATE, 'horizontal', 1, now(), now());

-- Child rows in BOTH organizations (needed for cross-org isolation assertions)
INSERT INTO public.inspection_rooms (id, organization_id, inspection_id, name, description, display_order, created_at, updated_at)
VALUES
  ('c0000000-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111', '66666666-6666-6666-6666-666666666666', 'Room A1', null, 1, now(), now()),
  ('c0000000-0000-0000-0000-000000000002', '11111111-1111-1111-1111-111111111111', '77777777-7777-7777-7777-777777777777', 'Room A2', null, 1, now(), now()),
  ('c0000000-0000-0000-0000-000000000003', '22222222-2222-2222-2222-222222222222', '88888888-8888-8888-8888-888888888888', 'Room B1', null, 1, now(), now());

INSERT INTO public.inspection_items (id, organization_id, room_id, name, description, status, created_at, updated_at)
VALUES
  ('d0000000-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111', 'c0000000-0000-0000-0000-000000000001', 'Item A1', null, 'pendente', now(), now()),
  ('d0000000-0000-0000-0000-000000000002', '22222222-2222-2222-2222-222222222222', 'c0000000-0000-0000-0000-000000000003', 'Item B1', null, 'pendente', now(), now());

INSERT INTO public.inspection_tags (organization_id, inspection_id, tag_id, created_at)
VALUES
  ('11111111-1111-1111-1111-111111111111', '66666666-6666-6666-6666-666666666666', '99999999-9999-9999-9999-999999999999', now()),
  ('22222222-2222-2222-2222-222222222222', '88888888-8888-8888-8888-888888888888', '99999999-9999-9999-9999-999999999998', now());

INSERT INTO public.inspection_stage_history (id, organization_id, inspection_id, from_stage_id, to_stage_id, changed_by, changed_at, note)
VALUES
  ('e0000000-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111', '66666666-6666-6666-6666-666666666666', null, '55555555-5555-5555-5555-555555555555', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', now(), 'seed'),
  ('e0000000-0000-0000-0000-000000000002', '22222222-2222-2222-2222-222222222222', '88888888-8888-8888-8888-888888888888', null, '55555555-5555-5555-5555-555555555556', 'dddddddd-dddd-dddd-dddd-dddddddddddd', now(), 'seed');

INSERT INTO public.inspection_route_history (id, organization_id, inspection_id, from_user_id, to_user_id, routed_by, routed_at, note)
VALUES
  ('f0000000-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111', '66666666-6666-6666-6666-666666666666', null, 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', now(), 'seed'),
  ('f0000000-0000-0000-0000-000000000002', '22222222-2222-2222-2222-222222222222', '88888888-8888-8888-8888-888888888888', null, 'dddddddd-dddd-dddd-dddd-dddddddddddd', 'dddddddd-dddd-dddd-dddd-dddddddddddd', now(), 'seed');

-- One notification for Vistoriador A
INSERT INTO public.notifications (id, organization_id, user_id, type, title, message, data, read, dedupe_key, created_at)
VALUES ('90999999-9999-9999-9999-999999999999', '11111111-1111-1111-1111-111111111111', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'test', 'Title', 'Message', '{}', false, 'rls-test-key-1', now());

-- One audit log row so the admin-only policy has something to show
INSERT INTO public.audit_logs (organization_id, user_id, action, entity_type, entity_id, created_at)
VALUES ('11111111-1111-1111-1111-111111111111', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'seed', 'organization', '11111111-1111-1111-1111-111111111111', now());

COMMIT;