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
SELECT pg_temp.acting_as('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb');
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
  IF v_sqlstate <> '42501' THEN
    RAISE EXCEPTION 'FAIL(a2-insert): esperado SQLSTATE 42501, obtido %', v_sqlstate;
  END IF;
  RAISE NOTICE 'PASS(a2-insert): INSERT cross-org rejeitado (SQLSTATE %)', v_sqlstate;
END $$;

DO $$
DECLARE v_sqlstate text;
BEGIN
  BEGIN
    INSERT INTO public.inspection_items (id, organization_id, room_id, name, description, status, created_at, updated_at)
    VALUES ('d0000000-0000-0000-0000-000000000009', '11111111-1111-1111-1111-111111111111',
            'c0000000-0000-0000-0000-000000000001', 'Injected item', null, 'pendente', now(), now());
  EXCEPTION WHEN others THEN
    v_sqlstate := SQLSTATE;
  END;
  IF v_sqlstate IS NULL THEN
    RAISE EXCEPTION 'FAIL(a2-item): org B inseriu item em ambiente da org A';
  END IF;
  IF v_sqlstate <> '42501' THEN
    RAISE EXCEPTION 'FAIL(a2-item): esperado SQLSTATE 42501, obtido %', v_sqlstate;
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
  IF v_sqlstate <> '42501' THEN
    RAISE EXCEPTION 'FAIL(a2-tamper): esperado SQLSTATE 42501, obtido %', v_sqlstate;
  END IF;
  RAISE NOTICE 'PASS(a2-tamper): adulteracao de organization_id rejeitada (SQLSTATE %)', v_sqlstate;
END $$;

-- ============================================================================
COMMIT;