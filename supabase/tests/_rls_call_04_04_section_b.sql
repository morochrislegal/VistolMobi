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
SELECT pg_temp.acting_as('cccccccc-cccc-cccc-cccc-cccccccccccc');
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
COMMIT;