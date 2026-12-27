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
  PERFORM set_config('request.jwt.claims', '{}', true);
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

COMMIT;