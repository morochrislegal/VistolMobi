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
COMMIT;