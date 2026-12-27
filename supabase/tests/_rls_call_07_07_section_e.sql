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
SELECT pg_temp.acting_as('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee');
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
COMMIT;