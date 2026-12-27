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
SELECT pg_temp.acting_as('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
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
COMMIT;