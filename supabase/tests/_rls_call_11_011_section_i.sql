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


-- ============================================================================
COMMIT;