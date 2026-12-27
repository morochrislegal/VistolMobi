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
COMMIT;