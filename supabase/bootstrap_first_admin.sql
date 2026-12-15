-- Bootstrap do primeiro administrador — VistoImobi
-- =================================================
-- Execução única no Supabase SQL Editor.
--
-- PASSOS:
-- 1. Crie o usuário em Authentication → Users (email confirmado).
-- 2. Substitua os dois valores abaixo (v_email, v_organization_name).
-- 3. Execute este script UMA VEZ.
-- 4. Resultado esperado: 1 organization, 1 profile, 1 membership (role=admin, status=active), 1 audit_log.
-- 5. Segunda execução FALHA de propósito (exceção "admin já existe"), sem alterar dados.
--
-- NÃO USE sintaxe :'email' do psql — este script roda direto no SQL Editor.

DO $bootstrap$
DECLARE
    -- EDITAR AQUI — substitua pelo e-mail real do primeiro admin
    v_email text := 'admin@example.com';
    -- EDITAR AQUI — nome da organização inicial
    v_organization_name text := 'Minha imobiliária';

    v_user_id uuid;
    v_org_id uuid;
    v_membership_id uuid;
    v_admin_exists boolean;
BEGIN
    -- Lock de execução única (chave fixa bigint)
    PERFORM pg_advisory_xact_lock(987654321098765432);

    -- Verifica se já existe admin ativo (proteção contra reexecução)
    SELECT EXISTS (
        SELECT 1
        FROM public.memberships m
        WHERE m.role = 'admin'::public.app_role
          AND m.status = 'active'::public.member_status
    ) INTO v_admin_exists;

    IF v_admin_exists THEN
        RAISE EXCEPTION 'Bootstrap abortado: já existe um administrador ativo (membership role=admin, status=active). Segunda execução não é permitida.';
    END IF;

    -- Localiza o usuário em auth.users pelo e-mail (case-insensitive, trim)
    SELECT id INTO v_user_id
    FROM auth.users
    WHERE lower(trim(email)) = lower(trim(v_email));

    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Usuário não encontrado em auth.users para o e-mail: %', v_email;
    END IF;

    -- Cria a organização
    INSERT INTO public.organizations (name)
    VALUES (v_organization_name)
    RETURNING id INTO v_org_id;

    -- Upsert do profile (id = auth.users.id, PK com FK cascade)
    INSERT INTO public.profiles (id, full_name)
    VALUES (v_user_id, split_part(v_email, '@', 1))
    ON CONFLICT (id) DO UPDATE SET
        full_name = COALESCE(profiles.full_name, EXCLUDED.full_name),
        updated_at = now();

    -- Cria a membership como admin ativo
    INSERT INTO public.memberships (user_id, organization_id, role, status, accepted_at)
    VALUES (v_user_id, v_org_id, 'admin'::public.app_role, 'active'::public.member_status, now())
    RETURNING id INTO v_membership_id;

    -- Auditoria do bootstrap
    INSERT INTO public.audit_logs (
        organization_id,
        user_id,
        action,
        entity_type,
        entity_id,
        new_data
    ) VALUES (
        v_org_id,
        v_user_id,
        'bootstrap.first_admin',
        'membership',
        v_membership_id,
        jsonb_build_object(
            'email', v_email,
            'organization', v_organization_name,
            'role', 'admin',
            'status', 'active'
        )
    );

    RAISE NOTICE 'Bootstrap concluído: organization_id=%, membership_id=%', v_org_id, v_membership_id;
END
$bootstrap$;