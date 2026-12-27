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

BEGIN;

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

INSERT INTO public.inspection_items (id, organization_id, room_id, name, description, condition, photos, created_at, updated_at)
VALUES
  ('d0000000-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111', 'c0000000-0000-0000-0000-000000000001', 'Item A1', null, 'pendente', '[]'::jsonb, now(), now()),
  ('d0000000-0000-0000-0000-0000-0000-000000000002', '22222222-2222-2222-2222-222222222222', 'c0000000-0000-0000-0000-000000000003', 'Item B1', null, 'pendente', '[]'::jsonb, now(), now());

INSERT INTO public.inspection_tags (organization_id, inspection_id, tag_id)
VALUES
  ('11111111-1111-1111-1111-111111111111', '66666666-6666-6666-6666-666666666666', '99999999-9999-9999-9999-999999999999'),
  ('22222222-2222-2222-2222-222222222222', '88888888-8888-8888-8888-888888888888', '99999999-9999-9999-9999-999999999998');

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

-- ============================================================================
-- (a) Org A member sees 0 rows of org B properties/inspections/rooms/items
-- ============================================================================

SELECT pg_temp.acting_as('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb');

DO $$
DECLARE
  v_props int; v_insp int; v_rooms int; v_items int; v_tags int;
BEGIN
  SELECT count(*) INTO v_props FROM public.properties;
  SELECT count(*) INTO v_insp FROM public.inspections;
  SELECT count(*) INTO v_rooms FROM public.inspection_rooms;
  SELECT count(*) INTO v_items FROM public.inspection_items;
  SELECT count(*) INTO v_tags FROM public.inspection_tags;

  IF v_props <> 1 OR v_insp <> 2 OR v_rooms <> 2 OR v_items <> 1 OR v_tags <> 1 THEN
    RAISE EXCEPTION 'FAIL(a): expected own-org counts props=1 insp=2 rooms=2 items=1 tags=1, got props=% insp=% rooms=% items=% tags=%',
      v_props, v_insp, v_rooms, v_items, v_tags;
  END IF;

  SELECT count(*) INTO v_props FROM public.properties WHERE organization_id = '22222222-2222-2222-2222-222222222222';
  SELECT count(*) INTO v_insp FROM public.inspections WHERE organization_id = '22222222-2222-2222-2222-222222222222';
  SELECT count(*) INTO v_rooms FROM public.inspection_rooms WHERE organization_id = '22222222-2222-2222-2222-222222222222';
  SELECT count(*) INTO v_items FROM public.inspection_items WHERE organization_id = '22222222-2222-2222-2222-222222222222';

  IF v_props <> 0 OR v_insp <> 0 OR v_rooms <> 0 OR v_items <> 0 THEN
    RAISE EXCEPTION 'FAIL(a): org B rows visible props=% insp=% rooms=% items=%', v_props, v_insp, v_rooms, v_items;
  END IF;

  RAISE NOTICE 'PASS(a): cross-org isolation - 0 org B rows visible';
END $$;

-- ============================================================================
-- (a2) Org B vistoriador: enxerga somente a org B, nao le/escreve org A,
--      nao injeta linhas na org A e nao adultera organization_id da propria
--      vistoria. Cobre leitura, UPDATE, DELETE, INSERT e IDs cruzados.
-- ============================================================================

SELECT pg_temp.acting_as('dddddddd-dddd-dddd-dddd-dddddddddddd');

DO $$
DECLARE
  v_a_props int; v_a_insp int; v_a_rooms int; v_a_items int;
  v_b_props int; v_b_insp int; v_b_rooms int; v_b_items int;
BEGIN
  SELECT count(*) INTO v_a_props FROM public.properties WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  SELECT count(*) INTO v_a_insp FROM public.inspections WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  SELECT count(*) INTO v_a_rooms FROM public.inspection_rooms WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  SELECT count(*) INTO v_a_items FROM public.inspection_items WHERE organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_a_props <> 0 OR v_a_insp <> 0 OR v_a_rooms <> 0 OR v_a_items <> 0 THEN
    RAISE EXCEPTION 'FAIL(a2-read): org B ve dados da org A props=% insp=% rooms=% items=%',
      v_a_props, v_a_insp, v_a_rooms, v_a_items;
  END IF;

  SELECT count(*) INTO v_b_props FROM public.properties;
  SELECT count(*) INTO v_b_insp FROM public.inspections;
  SELECT count(*) INTO v_b_rooms FROM public.inspection_rooms;
  SELECT count(*) INTO v_b_items FROM public.inspection_items;
  IF v_b_props <> 1 OR v_b_insp <> 1 OR v_b_rooms <> 1 OR v_b_items <> 1 THEN
    RAISE EXCEPTION 'FAIL(a2-read): org B deveria ver apenas seus dados (1/1/1/1), obteve %/%/%/%',
      v_b_props, v_b_insp, v_b_rooms, v_b_items;
  END IF;
  RAISE NOTICE 'PASS(a2-read): org B ve 0 linhas da org A e 1/1/1/1 da propria org';
END $$;

DO $$
DECLARE v_count int;
BEGIN
  UPDATE public.inspections SET title = 'Hacked by org B'
  WHERE id = '66666666-6666-6666-6666-666666666666';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'FAIL(a2-update): org B atualizou vistoria da org A (% rows)', v_count;
  END IF;
  RAISE NOTICE 'PASS(a2-update): UPDATE cross-org por ID afetou 0 linhas';
END $$;

DO $$
DECLARE v_count int;
BEGIN
  DELETE FROM public.inspections WHERE id = '66666666-6666-6666-6666-666666666666';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'FAIL(a2-delete): org B excluiu vistoria da org A (% rows)', v_count;
  END IF;
  RAISE NOTICE 'PASS(a2-delete): DELETE cross-org por ID afetou 0 linhas';
END $$;

DO $$
DECLARE v_sqlstate text;
BEGIN
  BEGIN
    INSERT INTO public.inspections (organization_id, property_id, inspector_id, assigned_to, stage_id, status, review_status, title, description, inspection_date, axis, version, created_at, updated_at)
    VALUES ('11111111-1111-1111-1111-111111111111', '33333333-3333-3333-3333-333333333333',
            'dddddddd-dddd-dddd-dddd-dddddddddddd', 'dddddddd-dddd-dddd-dddd-dddddddddddd',
            '55555555-5555-5555-5555-555555555555', 'rascunho', 'pendente', 'Injected by B', 'Desc',
            CURRENT_DATE, 'horizontal', 1, now(), now());
  EXCEPTION WHEN others THEN
    v_sqlstate := SQLSTATE;
  END;
  IF v_sqlstate IS NULL THEN
    RAISE EXCEPTION 'FAIL(a2-insert): org B inseriu vistoria na org A';
  END IF;
  IF v_sqlstate NOT IN ('42501', '23514') THEN
    RAISE EXCEPTION 'FAIL(a2-insert): esperado SQLSTATE 42501 ou 23514, obtido %', v_sqlstate;
  END IF;
  RAISE NOTICE 'PASS(a2-insert): INSERT cross-org rejeitado (SQLSTATE %)', v_sqlstate;
END $$;

DO $$
DECLARE v_sqlstate text;
BEGIN
  BEGIN
    INSERT INTO public.inspection_items (id, organization_id, room_id, name, description, condition, photos, created_at, updated_at)
    VALUES ('d0000000-0000-0000-0000-000000000009', '11111111-1111-1111-1111-111111111111',
            'c0000000-0000-0000-0000-000000000001', 'Injected item', null, 'pendente', '[]'::jsonb, now(), now());
  EXCEPTION WHEN others THEN
    v_sqlstate := SQLSTATE;
  END;
  IF v_sqlstate IS NULL THEN
    RAISE EXCEPTION 'FAIL(a2-item): org B inseriu item em ambiente da org A';
  END IF;
  IF v_sqlstate NOT IN ('42501', '23514') THEN
    RAISE EXCEPTION 'FAIL(a2-item): esperado SQLSTATE 42501 ou 23514, obtido %', v_sqlstate;
  END IF;
  RAISE NOTICE 'PASS(a2-item): INSERT com room_id de outra org rejeitado (SQLSTATE %)', v_sqlstate;
END $$;

DO $$
DECLARE v_sqlstate text;
BEGIN
  BEGIN
    UPDATE public.inspections SET organization_id = '11111111-1111-1111-1111-111111111111'
    WHERE id = '88888888-8888-8888-8888-888888888888';
  EXCEPTION WHEN others THEN
    v_sqlstate := SQLSTATE;
  END;
  IF v_sqlstate IS NULL THEN
    RAISE EXCEPTION 'FAIL(a2-tamper): org B moveu a propria vistoria para a org A';
  END IF;
  IF v_sqlstate NOT IN ('42501', '23514') THEN
    RAISE EXCEPTION 'FAIL(a2-tamper): esperado SQLSTATE 42501 ou 23514, obtido %', v_sqlstate;
  END IF;
  RAISE NOTICE 'PASS(a2-tamper): adulteracao de organization_id rejeitada (SQLSTATE %)', v_sqlstate;
END $$;

-- ============================================================================
-- (b) Non-admin cannot change own membership role/status
-- ============================================================================

DO $$
DECLARE
  v_count int;
BEGIN
  UPDATE public.memberships SET role = 'admin' WHERE user_id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'FAIL(b1): non-admin changed own role to admin (% rows)', v_count;
  END IF;
  RAISE NOTICE 'PASS(b1): non-admin cannot change own role (0 rows)';
END $$;

DO $$
DECLARE
  v_count int;
BEGIN
  UPDATE public.memberships SET status = 'inactive' WHERE user_id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'FAIL(b2): non-admin changed own status (% rows)', v_count;
  END IF;
  RAISE NOTICE 'PASS(b2): non-admin cannot change own status (0 rows)';
END $$;

-- Confirm the row is actually unchanged
DO $$
DECLARE
  v_role public.app_role; v_status public.member_status;
BEGIN
  SELECT role, status INTO v_role, v_status
  FROM public.memberships WHERE user_id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
  IF v_role <> 'vistoriador' OR v_status <> 'active' THEN
    RAISE EXCEPTION 'FAIL(b3): membership was modified (role=%, status=%)', v_role, v_status;
  END IF;
  RAISE NOTICE 'PASS(b3): membership unchanged (role=%, status=%)', v_role, v_status;
END $$;

-- ============================================================================
-- (c) Revisor: UPDATE inspections -> 0 rows; direct INSERT review rejected;
--     set_inspection_review succeeds and persists review_status
-- ============================================================================

SELECT pg_temp.acting_as('cccccccc-cccc-cccc-cccc-cccccccccccc');

DO $$
DECLARE
  v_count int;
BEGIN
  UPDATE public.inspections SET title = 'Hacked' WHERE id = '66666666-6666-6666-6666-666666666666';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'FAIL(c1): revisor updated inspection (% rows)', v_count;
  END IF;
  RAISE NOTICE 'PASS(c1): revisor UPDATE inspections blocked (0 rows)';
END $$;

DO $$
DECLARE
  v_sqlstate text;
BEGIN
  BEGIN
    INSERT INTO public.inspection_reviews (inspection_id, reviewer_id, reviewed_at, findings, approved, organization_id)
    VALUES ('66666666-6666-6666-6666-666666666666', 'cccccccc-cccc-cccc-cccc-cccccccccccc', now(), '[]'::jsonb, false, '11111111-1111-1111-1111-111111111111');
  EXCEPTION WHEN others THEN
    v_sqlstate := SQLSTATE;
  END;
  IF v_sqlstate IS NULL THEN
    RAISE EXCEPTION 'FAIL(c2): direct INSERT into inspection_reviews was ALLOWED';
  END IF;
  IF v_sqlstate <> '42501' THEN
    RAISE EXCEPTION 'FAIL(c2): expected SQLSTATE 42501 (insufficient_privilege), got %', v_sqlstate;
  END IF;
  RAISE NOTICE 'PASS(c2): direct INSERT inspection_reviews rejected (SQLSTATE %)', v_sqlstate;
END $$;

DO $$
BEGIN
  PERFORM public.set_inspection_review('66666666-6666-6666-6666-666666666666', 'aprovado', 'Test review');
  RAISE NOTICE 'PASS(c3): revisor called set_inspection_review';
EXCEPTION WHEN others THEN
  RAISE EXCEPTION 'FAIL(c3): set_inspection_review raised SQLSTATE % : %', SQLSTATE, SQLERRM;
END $$;

DO $$
DECLARE
  v_status text; v_reviews int;
BEGIN
  SELECT review_status INTO v_status FROM public.inspections WHERE id = '66666666-6666-6666-6666-666666666666';
  SELECT count(*) INTO v_reviews FROM public.inspection_reviews WHERE inspection_id = '66666666-6666-6666-6666-666666666666';
  IF v_status <> 'aprovado' OR v_reviews <> 1 THEN
    RAISE EXCEPTION 'FAIL(c4): review not persisted (status=%, reviews=%)', v_status, v_reviews;
  END IF;
  RAISE NOTICE 'PASS(c4): review persisted (status=%, reviews=%)', v_status, v_reviews;
END $$;

-- review_status must not be writable directly (even by admin)
SELECT pg_temp.acting_as('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');

DO $$
DECLARE
  v_sqlstate text;
BEGIN
  BEGIN
    UPDATE public.inspections SET review_status = 'reprovado' WHERE id = '66666666-6666-6666-6666-666666666666';
  EXCEPTION WHEN others THEN
    v_sqlstate := SQLSTATE;
  END;
  IF v_sqlstate IS NULL THEN
    RAISE EXCEPTION 'FAIL(c5): direct review_status UPDATE was ALLOWED';
  END IF;
  IF v_sqlstate <> '42501' THEN
    RAISE EXCEPTION 'FAIL(c5): expected SQLSTATE 42501, got %', v_sqlstate;
  END IF;
  RAISE NOTICE 'PASS(c5): direct review_status UPDATE rejected (SQLSTATE %)', v_sqlstate;
END $$;

-- ============================================================================
-- (d) Vistoriador: insert assigned to self OK; assigned to other blocked;
--     cannot update another user's inspection; CAN write stage/route history
--     and tags for its own inspection but NOT for someone else's
-- ============================================================================

SELECT pg_temp.acting_as('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb');

DO $$
DECLARE
  v_new_id uuid;
BEGIN
  INSERT INTO public.inspections (organization_id, property_id, inspector_id, assigned_to, stage_id, status, review_status, title, description, inspection_date, axis, version, created_at, updated_at)
  VALUES ('11111111-1111-1111-1111-111111111111', '33333333-3333-3333-3333-333333333333',
          'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',
          '55555555-5555-5555-5555-555555555555', 'rascunho', 'pendente', 'New Inspection', 'Desc',
          CURRENT_DATE, 'horizontal', 1, now(), now())
  RETURNING id INTO v_new_id;
  RAISE NOTICE 'PASS(d1): vistoriador inserted own inspection (%)', v_new_id;
EXCEPTION WHEN others THEN
  RAISE EXCEPTION 'FAIL(d1): vistoriador cannot insert own inspection (SQLSTATE % : %)', SQLSTATE, SQLERRM;
END $$;

DO $$
DECLARE
  v_sqlstate text;
BEGIN
  BEGIN
    INSERT INTO public.inspections (organization_id, property_id, inspector_id, assigned_to, stage_id, status, review_status, title, description, inspection_date, axis, version, created_at, updated_at)
    VALUES ('11111111-1111-1111-1111-111111111111', '33333333-3333-3333-3333-333333333333',
            'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'cccccccc-cccc-cccc-cccc-cccccccccccc',
            '55555555-5555-5555-5555-555555555555', 'rascunho', 'pendente', 'Bad Inspection', 'Desc',
            CURRENT_DATE, 'horizontal', 1, now(), now());
  EXCEPTION WHEN others THEN
    v_sqlstate := SQLSTATE;
  END;
  IF v_sqlstate IS NULL THEN
    RAISE EXCEPTION 'FAIL(d2): vistoriador inserted inspection assigned to another user';
  END IF;
  IF v_sqlstate <> '42501' THEN
    RAISE EXCEPTION 'FAIL(d2): expected SQLSTATE 42501, got %', v_sqlstate;
  END IF;
  RAISE NOTICE 'PASS(d2): vistoriador blocked from assigning to another (SQLSTATE %)', v_sqlstate;
END $$;

-- Cannot update I2 (owned by Admin A), and I2 is unchanged
DO $$
DECLARE
  v_count int; v_title text;
BEGIN
  UPDATE public.inspections SET title = 'Hacked' WHERE id = '77777777-7777-7777-7777-777777777777';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  SELECT title INTO v_title FROM public.inspections WHERE id = '77777777-7777-7777-7777-777777777777';
  IF v_count <> 0 OR v_title <> 'Inspection A-admin' THEN
    RAISE EXCEPTION 'FAIL(d3): vistoriador modified another inspection (rows=%, title=%)', v_count, v_title;
  END IF;
  RAISE NOTICE 'PASS(d3): vistoriador cannot update another inspection (0 rows, title unchanged)';
END $$;

-- CAN update its own inspection
DO $$
DECLARE
  v_count int;
BEGIN
  UPDATE public.inspections SET title = 'Renamed by owner' WHERE id = '66666666-6666-6666-6666-666666666666';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'FAIL(d4): vistoriador could not update own inspection (% rows)', v_count;
  END IF;
  RAISE NOTICE 'PASS(d4): vistoriador updated own inspection (1 row)';
END $$;

-- Stage history: own OK
DO $$
BEGIN
  INSERT INTO public.inspection_stage_history (organization_id, inspection_id, from_stage_id, to_stage_id, changed_by, changed_at, note)
  VALUES ('11111111-1111-1111-1111-111111111111', '66666666-6666-6666-6666-666666666666',
          null, '55555555-5555-5555-5555-555555555555', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', now(), 'own');
  RAISE NOTICE 'PASS(d5): vistoriador inserted own stage history';
EXCEPTION WHEN others THEN
  RAISE EXCEPTION 'FAIL(d5): vistoriador cannot insert own stage history (SQLSTATE % : %)', SQLSTATE, SQLERRM;
END $$;

-- Stage history: someone else's inspection rejected (cross-org)
DO $$
DECLARE
  v_sqlstate text;
BEGIN
  BEGIN
    INSERT INTO public.inspection_stage_history (organization_id, inspection_id, from_stage_id, to_stage_id, changed_by, changed_at, note)
    VALUES ('22222222-2222-2222-2222-222222222222', '88888888-8888-8888-8888-888888888888',
            null, '55555555-5555-5555-5555-555555555556', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', now(), 'other');
  EXCEPTION WHEN others THEN
    v_sqlstate := SQLSTATE;
  END;
  IF v_sqlstate IS NULL THEN
    RAISE EXCEPTION 'FAIL(d6): vistoriador inserted stage history for another inspection';
  END IF;
  RAISE NOTICE 'PASS(d6): vistoriador blocked from other stage history (SQLSTATE %)', v_sqlstate;
END $$;

-- Route history: own OK
DO $$
BEGIN
  INSERT INTO public.inspection_route_history (organization_id, inspection_id, from_user_id, to_user_id, routed_by, routed_at, note)
  VALUES ('11111111-1111-1111-1111-111111111111', '66666666-6666-6666-6666-666666666666',
          'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',
          'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', now(), 'own');
  RAISE NOTICE 'PASS(d7): vistoriador inserted own route history';
EXCEPTION WHEN others THEN
  RAISE EXCEPTION 'FAIL(d7): vistoriador cannot insert own route history (SQLSTATE % : %)', SQLSTATE, SQLERRM;
END $$;

-- Route history: another user's inspection (same org, owned by Admin A) rejected
DO $$
DECLARE
  v_sqlstate text;
BEGIN
  BEGIN
    INSERT INTO public.inspection_route_history (organization_id, inspection_id, from_user_id, to_user_id, routed_by, routed_at, note)
    VALUES ('11111111-1111-1111-1111-111111111111', '77777777-7777-7777-7777-777777777777',
            'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',
            'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', now(), 'other');
  EXCEPTION WHEN others THEN
    v_sqlstate := SQLSTATE;
  END;
  IF v_sqlstate IS NULL THEN
    RAISE EXCEPTION 'FAIL(d8): vistoriador inserted route history for another inspection';
  END IF;
  RAISE NOTICE 'PASS(d8): vistoriador blocked from other route history (SQLSTATE %)', v_sqlstate;
END $$;

-- Tags: own inspection OK (insert + delete)
DO $$
BEGIN
  INSERT INTO public.inspection_tags (organization_id, inspection_id, tag_id)
  VALUES ('11111111-1111-1111-1111-111111111111', '66666666-6666-6666-6666-666666666666',
          '99999999-9999-9999-9999-999999999999')
  ON CONFLICT DO NOTHING;
  DELETE FROM public.inspection_tags
  WHERE inspection_id = '66666666-6666-6666-6666-666666666666'
    AND tag_id = '99999999-9999-9999-9999-999999999999';
  RAISE NOTICE 'PASS(d9): vistoriador wrote tags for own inspection';
EXCEPTION WHEN others THEN
  RAISE EXCEPTION 'FAIL(d9): vistoriador cannot write own tags (SQLSTATE % : %)', SQLSTATE, SQLERRM;
END $$;

-- Tags: another user's inspection rejected
DO $$
DECLARE
  v_sqlstate text;
BEGIN
  BEGIN
    INSERT INTO public.inspection_tags (organization_id, inspection_id, tag_id)
    VALUES ('11111111-1111-1111-1111-111111111111', '77777777-7777-7777-7777-777777777777',
            '99999999-9999-9999-9999-999999999999');
  EXCEPTION WHEN others THEN
    v_sqlstate := SQLSTATE;
  END;
  IF v_sqlstate IS NULL THEN
    RAISE EXCEPTION 'FAIL(d10): vistoriador inserted tags for another inspection';
  END IF;
  RAISE NOTICE 'PASS(d10): vistoriador blocked from other tags (SQLSTATE %)', v_sqlstate;
END $$;

-- ============================================================================
-- (e) Admin of org A cannot read or update org B memberships
-- ============================================================================

SELECT pg_temp.acting_as('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');

DO $$
DECLARE
  v_count int;
BEGIN
  SELECT count(*) INTO v_count FROM public.memberships
  WHERE organization_id = '22222222-2222-2222-2222-222222222222';
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'FAIL(e1): admin A can read org B memberships (% rows)', v_count;
  END IF;
  RAISE NOTICE 'PASS(e1): admin A cannot read org B memberships (0 rows)';
END $$;

DO $$
DECLARE
  v_count int;
BEGIN
  UPDATE public.memberships SET role = 'admin' WHERE organization_id = '22222222-2222-2222-2222-222222222222';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'FAIL(e2): admin A updated org B membership (% rows)', v_count;
  END IF;
  RAISE NOTICE 'PASS(e2): admin A cannot update org B memberships (0 rows)';
END $$;

-- Admin A nao pode inserir na org B (WITH CHECK por organizacao)
DO $$
DECLARE v_sqlstate text;
BEGIN
  BEGIN
    INSERT INTO public.properties (id, organization_id, code, address, created_at, updated_at)
    VALUES ('33333333-3333-3333-3333-333333333399', '22222222-2222-2222-2222-222222222222',
            'PROP-INJECT', 'Injected by admin A', now(), now());
  EXCEPTION WHEN others THEN
    v_sqlstate := SQLSTATE;
  END;
  IF v_sqlstate IS NULL THEN
    RAISE EXCEPTION 'FAIL(e4): admin A inseriu imovel na org B';
  END IF;
  IF v_sqlstate <> '42501' THEN
    RAISE EXCEPTION 'FAIL(e4): esperado SQLSTATE 42501, obtido %', v_sqlstate;
  END IF;
  RAISE NOTICE 'PASS(e4): admin A nao insere na org B (SQLSTATE %)', v_sqlstate;
END $$;

-- Admin A nao pode alterar/excluir dados da org B por ID
DO $$
DECLARE v_count int;
BEGIN
  UPDATE public.properties SET address = 'Hacked' WHERE id = '44444444-4444-4444-4444-444444444444';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'FAIL(e5): admin A atualizou imovel da org B (% rows)', v_count;
  END IF;

  DELETE FROM public.inspections WHERE id = '88888888-8888-8888-8888-888888888888';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'FAIL(e5): admin A excluiu vistoria da org B (% rows)', v_count;
  END IF;
  RAISE NOTICE 'PASS(e5): admin A UPDATE/DELETE cross-org por ID afetaram 0 linhas';
END $$;

-- Admin A CAN update org A memberships (still has access)
DO $$
DECLARE
  v_count int;
BEGIN
  UPDATE public.memberships SET role = 'vistoriador'
  WHERE user_id = 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee'
    AND organization_id = '11111111-1111-1111-1111-111111111111';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'FAIL(e3): admin A cannot update org A membership (% rows)', v_count;
  END IF;
  RAISE NOTICE 'PASS(e3): admin A updated org A membership (1 row)';
END $$;

-- ============================================================================
-- (f) Inactive user sees 0 rows on every table it would query
-- ============================================================================

SELECT pg_temp.acting_as('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee');

DO $$
DECLARE
  v_props int; v_insp int; v_mems int; v_rooms int; v_items int;
  v_reviews int; v_configs int; v_notifs int; v_batches int; v_audits int;
  v_tags int; v_stage_h int; v_route_h int; v_profiles int; v_orgs int;
BEGIN
  SELECT count(*) INTO v_props FROM public.properties;
  SELECT count(*) INTO v_insp FROM public.inspections;
  SELECT count(*) INTO v_mems FROM public.memberships;
  SELECT count(*) INTO v_rooms FROM public.inspection_rooms;
  SELECT count(*) INTO v_items FROM public.inspection_items;
  SELECT count(*) INTO v_reviews FROM public.inspection_reviews;
  SELECT count(*) INTO v_configs FROM public.notification_configs;
  SELECT count(*) INTO v_notifs FROM public.notifications;
  SELECT count(*) INTO v_batches FROM public.import_batches;
  SELECT count(*) INTO v_audits FROM public.audit_logs;
  SELECT count(*) INTO v_tags FROM public.inspection_tags;
  SELECT count(*) INTO v_stage_h FROM public.inspection_stage_history;
  SELECT count(*) INTO v_route_h FROM public.inspection_route_history;
  SELECT count(*) INTO v_profiles FROM public.profiles;
  SELECT count(*) INTO v_orgs FROM public.organizations;

  -- O proprio perfil continua visivel (profiles_select_self nao depende de
  -- membership ativa); todo o restante depende de current_org_ids()/papel.
  IF v_props <> 0 OR v_insp <> 0 OR v_mems <> 0 OR v_rooms <> 0 OR v_items <> 0
     OR v_reviews <> 0 OR v_configs <> 0 OR v_notifs <> 0 OR v_batches <> 0 OR v_audits <> 0
     OR v_tags <> 0 OR v_stage_h <> 0 OR v_route_h <> 0 OR v_profiles <> 1 OR v_orgs <> 0 THEN
    RAISE EXCEPTION 'FAIL(f): inactive user sees data props=% insp=% mems=% rooms=% items=% reviews=% configs=% notifs=% batches=% audits=% tags=% stage_h=% route_h=% profiles=% orgs=%',
      v_props, v_insp, v_mems, v_rooms, v_items, v_reviews, v_configs, v_notifs, v_batches, v_audits,
      v_tags, v_stage_h, v_route_h, v_profiles, v_orgs;
  END IF;
  RAISE NOTICE 'PASS(f): inactive user sees only own profile; 0 rows on the other 14 tables';
END $$;

-- ============================================================================
-- (g) Last active admin protection
--     g1: single admin cannot be demoted / disabled / deleted
--     g2: a second admin can be added, then the first can be demoted
-- ============================================================================

SELECT pg_temp.acting_as('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');

DO $$
DECLARE
  v_sqlstate text;
BEGIN
  BEGIN
    UPDATE public.memberships SET role = 'vistoriador'
    WHERE user_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
      AND organization_id = '11111111-1111-1111-1111-111111111111';
  EXCEPTION WHEN others THEN
    v_sqlstate := SQLSTATE;
  END;
  IF v_sqlstate IS NULL THEN
    RAISE EXCEPTION 'FAIL(g1a): last active admin was demoted';
  END IF;
  IF v_sqlstate <> '42501' THEN
    RAISE EXCEPTION 'FAIL(g1a): expected SQLSTATE 42501, got %', v_sqlstate;
  END IF;
  RAISE NOTICE 'PASS(g1a): demoting the last active admin blocked (SQLSTATE %)', v_sqlstate;
END $$;

DO $$
DECLARE
  v_sqlstate text;
BEGIN
  BEGIN
    UPDATE public.memberships SET status = 'inactive'
    WHERE user_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
      AND organization_id = '11111111-1111-1111-1111-111111111111';
  EXCEPTION WHEN others THEN
    v_sqlstate := SQLSTATE;
  END;
  IF v_sqlstate IS NULL THEN
    RAISE EXCEPTION 'FAIL(g1b): last active admin was disabled';
  END IF;
  IF v_sqlstate <> '42501' THEN
    RAISE EXCEPTION 'FAIL(g1b): expected SQLSTATE 42501, got %', v_sqlstate;
  END IF;
  RAISE NOTICE 'PASS(g1b): disabling the last active admin blocked (SQLSTATE %)', v_sqlstate;
END $$;

DO $$
DECLARE
  v_sqlstate text;
BEGIN
  BEGIN
    DELETE FROM public.memberships
    WHERE user_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
      AND organization_id = '11111111-1111-1111-1111-111111111111';
  EXCEPTION WHEN others THEN
    v_sqlstate := SQLSTATE;
  END;
  IF v_sqlstate IS NULL THEN
    RAISE EXCEPTION 'FAIL(g1c): last active admin was deleted';
  END IF;
  IF v_sqlstate <> '42501' THEN
    RAISE EXCEPTION 'FAIL(g1c): expected SQLSTATE 42501, got %', v_sqlstate;
  END IF;
  RAISE NOTICE 'PASS(g1c): deleting the last active admin blocked (SQLSTATE %)', v_sqlstate;
END $$;

-- g2: DELETE of a NON-admin member must SUCCEED (trigger must RETURN OLD on delete)
DO $$
DECLARE
  v_count int;
BEGIN
  DELETE FROM public.memberships
  WHERE user_id = 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee'
    AND organization_id = '11111111-1111-1111-1111-111111111111';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'FAIL(g2): admin could not delete a non-admin member (% rows)', v_count;
  END IF;
  RAISE NOTICE 'PASS(g2): admin deleted a non-admin member (1 row)';
END $$;

-- g3: add a second admin, then the first admin can be demoted
DO $$
DECLARE
  v_count int;
BEGIN
  INSERT INTO public.memberships (id, user_id, organization_id, role, status, invited_by, invited_at, accepted_at, created_at, updated_at)
  VALUES ('a0000000-0000-0000-0000-000000000005', 'ffffffff-ffff-ffff-ffff-ffffffffffff',
          '11111111-1111-1111-1111-111111111111', 'admin', 'active',
          'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', now(), now(), now(), now());
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'FAIL(g3a): admin could not add a second admin (% rows)', v_count;
  END IF;
  RAISE NOTICE 'PASS(g3a): admin added a second admin (1 row)';
END $$;

DO $$
DECLARE
  v_count int; v_role public.app_role;
BEGIN
  UPDATE public.memberships SET role = 'vistoriador'
  WHERE user_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
    AND organization_id = '11111111-1111-1111-1111-111111111111';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  SELECT role INTO v_role FROM public.memberships
  WHERE user_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
    AND organization_id = '11111111-1111-1111-1111-111111111111';
  IF v_count <> 1 OR v_role <> 'vistoriador' THEN
    RAISE EXCEPTION 'FAIL(g3b): with two admins the first could not be demoted (rows=%, role=%)', v_count, v_role;
  END IF;
  RAISE NOTICE 'PASS(g3b): with two admins the first was demoted (1 row)';
END $$;

-- g4: the remaining (now only) admin is protected again
SELECT pg_temp.acting_as('ffffffff-ffff-ffff-ffff-ffffffffffff');

DO $$
DECLARE
  v_sqlstate text;
BEGIN
  BEGIN
    UPDATE public.memberships SET role = 'vistoriador'
    WHERE user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff'
      AND organization_id = '11111111-1111-1111-1111-111111111111';
  EXCEPTION WHEN others THEN
    v_sqlstate := SQLSTATE;
  END;
  IF v_sqlstate IS NULL THEN
    RAISE EXCEPTION 'FAIL(g4): the new last active admin was demoted';
  END IF;
  IF v_sqlstate <> '42501' THEN
    RAISE EXCEPTION 'FAIL(g4): expected SQLSTATE 42501, got %', v_sqlstate;
  END IF;
  RAISE NOTICE 'PASS(g4): demoting the new last active admin blocked (SQLSTATE %)', v_sqlstate;
END $$;

-- ============================================================================
-- (h) Notifications: only `read` may change
-- ============================================================================

SELECT pg_temp.acting_as('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb');

DO $$
DECLARE
  v_count int; v_read boolean;
BEGIN
  UPDATE public.notifications SET read = true
  WHERE user_id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb' AND dedupe_key = 'rls-test-key-1';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  SELECT read INTO v_read FROM public.notifications
  WHERE user_id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb' AND dedupe_key = 'rls-test-key-1';
  IF v_count <> 1 OR v_read IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'FAIL(h1): could not set read flag (rows=%, read=%)', v_count, v_read;
  END IF;
  RAISE NOTICE 'PASS(h1): read flag updated (1 row)';
END $$;

DO $$
DECLARE
  v_sqlstate text;
BEGIN
  BEGIN
    UPDATE public.notifications SET title = 'Hacked'
    WHERE user_id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb' AND dedupe_key = 'rls-test-key-1';
  EXCEPTION WHEN others THEN
    v_sqlstate := SQLSTATE;
  END;
  IF v_sqlstate IS NULL THEN
    RAISE EXCEPTION 'FAIL(h2): title update on notification was ALLOWED';
  END IF;
  IF v_sqlstate <> '42501' THEN
    RAISE EXCEPTION 'FAIL(h2): expected SQLSTATE 42501, got %', v_sqlstate;
  END IF;
  RAISE NOTICE 'PASS(h2): non-read column update rejected (SQLSTATE %)', v_sqlstate;
END $$;

-- ============================================================================
-- (i) Audit logs: admin only
-- ============================================================================

SELECT pg_temp.acting_as('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb');

DO $$
DECLARE
  v_count int;
BEGIN
  SELECT count(*) INTO v_count FROM public.audit_logs;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'FAIL(i1): non-admin can read audit logs (% rows)', v_count;
  END IF;
  RAISE NOTICE 'PASS(i1): non-admin sees 0 audit log rows';
END $$;

-- O admin A foi rebaixado em (g3b); o segundo admin (Admin A2) e' quem continua
-- como administrador ativo da org A.
SELECT pg_temp.acting_as('ffffffff-ffff-ffff-ffff-ffffffffffff');

DO $$
DECLARE
  v_count int;
BEGIN
  SELECT count(*) INTO v_count FROM public.audit_logs;
  IF v_count < 1 THEN
    RAISE EXCEPTION 'FAIL(i2): admin cannot read audit logs (0 rows)';
  END IF;
  RAISE NOTICE 'PASS(i2): admin sees % audit log rows', v_count;
END $$;

-- ============================================================================
-- (j) Anonymous: sem JWT e com papel `anon`. Nao pode ler nem escrever.
-- ============================================================================

DO $$
DECLARE
  v_props jsonb; v_insp jsonb; v_mems jsonb;
BEGIN
  v_props := pg_temp.anon_try('SELECT jsonb_build_object(''n'', count(*)) FROM public.properties', 'read');
  v_insp := pg_temp.anon_try('SELECT jsonb_build_object(''n'', count(*)) FROM public.inspections', 'read');
  v_mems := pg_temp.anon_try('SELECT jsonb_build_object(''n'', count(*)) FROM public.memberships', 'read');

  IF v_props ? 'error' THEN
    IF v_props->>'sqlstate' <> '42501' THEN
      RAISE EXCEPTION 'FAIL(anon-read-properties): erro inesperado %', v_props;
    END IF;
  ELSIF (v_props->'value'->>'n')::int <> 0 THEN
    RAISE EXCEPTION 'FAIL(anon-read-properties): anon leu imoveis: %', v_props;
  END IF;

  IF v_insp ? 'error' THEN
    IF v_insp->>'sqlstate' <> '42501' THEN
      RAISE EXCEPTION 'FAIL(anon-read-inspections): erro inesperado %', v_insp;
    END IF;
  ELSIF (v_insp->'value'->>'n')::int <> 0 THEN
    RAISE EXCEPTION 'FAIL(anon-read-inspections): anon leu vistorias: %', v_insp;
  END IF;

  IF v_mems ? 'error' THEN
    IF v_mems->>'sqlstate' <> '42501' THEN
      RAISE EXCEPTION 'FAIL(anon-read-memberships): erro inesperado %', v_mems;
    END IF;
  ELSIF (v_mems->'value'->>'n')::int <> 0 THEN
    RAISE EXCEPTION 'FAIL(anon-read-memberships): anon leu membros: %', v_mems;
  END IF;

  RAISE NOTICE 'PASS(anon-read): anon nao le nenhuma linha (0 linhas ou privilegio negado)';
END $$;

DO $$
DECLARE v jsonb;
BEGIN
  v := pg_temp.anon_try($q$
    INSERT INTO public.properties (id, organization_id, code, address, created_at, updated_at)
    VALUES ('33333333-3333-3333-3333-3333333333aa', '11111111-1111-1111-1111-111111111111',
            'ANON-1', 'Injected by anon', now(), now())
  $q$, 'write');
  IF NOT (v ? 'error') THEN
    RAISE EXCEPTION 'FAIL(anon-insert): anon inseriu imovel: %', v;
  END IF;
  IF v->>'sqlstate' <> '42501' THEN
    RAISE EXCEPTION 'FAIL(anon-insert): esperado SQLSTATE 42501, obtido %', v;
  END IF;
  RAISE NOTICE 'PASS(anon-insert): INSERT anon rejeitado (SQLSTATE 42501)';
END $$;

DO $$
DECLARE v jsonb;
BEGIN
  v := pg_temp.anon_try($q$
    UPDATE public.inspections SET title = 'Hacked'
    WHERE id = '66666666-6666-6666-6666-666666666666'
  $q$, 'write');
  IF v ? 'error' THEN
    IF v->>'sqlstate' <> '42501' THEN
      RAISE EXCEPTION 'FAIL(anon-update): erro inesperado %', v;
    END IF;
  ELSIF (v->>'rows')::int <> 0 THEN
    RAISE EXCEPTION 'FAIL(anon-update): anon alterou % linhas', v->>'rows';
  END IF;

  v := pg_temp.anon_try($q$
    DELETE FROM public.inspections
    WHERE id = '66666666-6666-6666-6666-666666666666'
  $q$, 'write');
  IF v ? 'error' THEN
    IF v->>'sqlstate' <> '42501' THEN
      RAISE EXCEPTION 'FAIL(anon-delete): erro inesperado %', v;
    END IF;
  ELSIF (v->>'rows')::int <> 0 THEN
    RAISE EXCEPTION 'FAIL(anon-delete): anon excluiu % linhas', v->>'rows';
  END IF;
  RAISE NOTICE 'PASS(anon-write): UPDATE/DELETE anon nao alteram nada (0 linhas ou 42501)';
END $$;

-- ============================================================================
-- ROLLBACK - nothing persists
-- ============================================================================

ROLLBACK;

-- ============================================================================
-- Post-rollback verification: no test data survived
-- ============================================================================

DO $$
DECLARE
  v_orgs int; v_users int; v_props int; v_mems int;
BEGIN
  SELECT count(*) INTO v_orgs FROM public.organizations WHERE name IN ('Org A', 'Org B');
  SELECT count(*) INTO v_users FROM auth.users WHERE email LIKE 'rls-test-%@example.invalid';
  SELECT count(*) INTO v_props FROM public.properties WHERE code IN ('PROP-A1', 'PROP-B1');
  SELECT count(*) INTO v_mems FROM public.memberships
  WHERE user_id IN (
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',
    'cccccccc-cccc-cccc-cccc-cccccccccccc', 'dddddddd-dddd-dddd-dddd-dddddddddddd',
    'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'ffffffff-ffff-ffff-ffff-ffffffffffff');

  IF v_orgs <> 0 OR v_users <> 0 OR v_props <> 0 OR v_mems <> 0 THEN
    RAISE EXCEPTION 'FAIL(cleanup): test data survived (orgs=% users=% props=% mems=%)',
      v_orgs, v_users, v_props, v_mems;
  END IF;
  RAISE NOTICE 'PASS(cleanup): no test data survived (orgs=0 users=0 props=0 mems=0)';
END $$;
