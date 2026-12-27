-- VistoImobi Legacy Helper Revocation
-- Migration: 20261214235000_vistoimobi_legacy_helper_revoke
--
-- Problema: instalações antigas criaram helpers que verificam papel SEM o
-- organization_id:
--   public.is_org_admin(p_user_id uuid)                     -> "é admin em ALGUMA organização?"
--   public.has_role(p_user_id uuid, p_roles app_role[])     -> "tem o papel em ALGUMA organização?"
-- As duas são SECURITY DEFINER e ficaram com EXECUTE para `authenticated`,
-- então qualquer usuário logado podia consultar papéis fora da própria
-- organização. As policies atuais usam apenas as assinaturas de dois argumentos,
-- então estas sobrecargas não são necessárias para o app.
--
-- Ação: REVOKE de EXECUTE (não destrutivo; nenhuma tabela/dado é removido).
-- Não usamos DROP FUNCTION para não quebrar instalações que ainda tenham
-- policy antiga referenciando a assinatura: com EXECUTE revogado, uma policy
-- dessas falha FECHADA (erro de permissão) em vez de liberar acesso cruzado.

DO $$
BEGIN
  IF to_regprocedure('public.is_org_admin(uuid)') IS NOT NULL THEN
    EXECUTE 'REVOKE EXECUTE ON FUNCTION public.is_org_admin(uuid) FROM public, anon, authenticated';
  END IF;
  IF to_regprocedure('public.has_role(uuid,public.app_role[])') IS NOT NULL THEN
    EXECUTE 'REVOKE EXECUTE ON FUNCTION public.has_role(uuid,public.app_role[]) FROM public, anon, authenticated';
  END IF;
END $$;

-- Verificação: nenhuma das assinaturas corretas pode perder o grant de
-- `authenticated`, porque as policies dependem delas.
DO $$
BEGIN
  IF to_regprocedure('public.is_org_admin(uuid,uuid)') IS NOT NULL THEN
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.is_org_admin(uuid,uuid) TO authenticated';
  END IF;
  IF to_regprocedure('public.has_role(uuid,uuid,public.app_role[])') IS NOT NULL THEN
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.has_role(uuid,uuid,public.app_role[]) TO authenticated';
  END IF;
  IF to_regprocedure('public.current_org_ids()') IS NOT NULL THEN
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.current_org_ids() TO authenticated';
  END IF;
END $$;
