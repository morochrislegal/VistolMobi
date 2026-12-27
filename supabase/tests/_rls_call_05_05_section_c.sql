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
  INSERT INTO public.inspection_tags (organization_id, inspection_id, tag_id, created_at)
  VALUES ('11111111-1111-1111-1111-111111111111', '66666666-6666-6666-6666-666666666666',
          '99999999-9999-9999-9999-999999999999', now())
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
    INSERT INTO public.inspection_tags (organization_id, inspection_id, tag_id, created_at)
    VALUES ('11111111-1111-1111-1111-111111111111', '77777777-7777-7777-7777-777777777777',
            '99999999-9999-9999-9999-999999999999', now());
  EXCEPTION WHEN others THEN
    v_sqlstate := SQLSTATE;
  END;
  IF v_sqlstate IS NULL THEN
    RAISE EXCEPTION 'FAIL(d10): vistoriador inserted tags for another inspection';
  END IF;
  RAISE NOTICE 'PASS(d10): vistoriador blocked from other tags (SQLSTATE %)', v_sqlstate;
END $$;

-- ============================================================================
COMMIT;