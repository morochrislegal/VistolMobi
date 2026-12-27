-- VistoImobi Core Schema
-- Migration: 20261214230000_vistoimobi_core
-- Creates 17 tables, 4 enums, trigger function, and 3 authorization helpers.
-- Fully re-runnable: no DROP TABLE, TRUNCATE, DELETE or RLS disabling.

-- ============================================
-- ENUMS (duplicate-safe)
-- ============================================

DO $$ BEGIN
  CREATE TYPE public.app_role AS ENUM ('admin', 'vistoriador', 'revisor');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
  CREATE TYPE public.member_status AS ENUM ('pending', 'active', 'inactive');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
  CREATE TYPE public.inspection_axis AS ENUM ('horizontal', 'vertical');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
  CREATE TYPE public.inspection_status AS ENUM ('rascunho', 'em_andamento', 'concluida', 'cancelada');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- ============================================
-- TRIGGER FUNCTION: set_updated_at()
-- Plain trigger function: no SECURITY DEFINER, no EXECUTE grant.
-- ============================================

CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;

-- ============================================
-- HELPER FUNCTIONS (SECURITY DEFINER, fixed search_path)
-- ============================================

-- current_org_ids: returns active organization IDs for the current user
CREATE OR REPLACE FUNCTION public.current_org_ids()
RETURNS SETOF uuid
LANGUAGE sql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT m.organization_id
  FROM public.memberships m
  WHERE m.user_id = auth.uid()
    AND m.status = 'active';
$$;

-- has_role: checks if user has any of the given roles in a specific organization
CREATE OR REPLACE FUNCTION public.has_role(p_user_id uuid, p_org_id uuid, p_roles public.app_role[])
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.memberships m
    WHERE m.user_id = p_user_id
      AND m.organization_id = p_org_id
      AND m.status = 'active'
      AND m.role = ANY(p_roles)
  );
$$;

-- is_org_admin: checks if user is an active admin in a specific organization
CREATE OR REPLACE FUNCTION public.is_org_admin(p_user_id uuid, p_org_id uuid)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.memberships m
    WHERE m.user_id = p_user_id
      AND m.organization_id = p_org_id
      AND m.status = 'active'
      AND m.role = 'admin'
  );
$$;

-- ============================================
-- TRIGGER FUNCTION: enforce_org_membership()
-- Checks that all user references in the row belong to active members
-- of the same organization. For non-admin callers, also enforces that
-- actor columns (inspector_id, assigned_to, reviewer_id, changed_by,
-- routed_by, from_user_id, to_user_id, user_id, imported_by) equal
-- auth.uid() so users cannot impersonate other members.
-- ============================================

CREATE OR REPLACE FUNCTION public.enforce_org_membership()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_user uuid;
  v_old_user uuid;
  v_org uuid;
  v_current_user uuid := auth.uid();
  v_is_admin boolean;
  v_new_users uuid[];
  v_old_users uuid[];
  i integer;
BEGIN
  v_org := NEW.organization_id;

  -- Determine if current caller is admin of this organization
  IF v_current_user IS NOT NULL THEN
    v_is_admin := public.is_org_admin(v_current_user, v_org);
  ELSE
    v_is_admin := false; -- service role context, but we still check membership
  END IF;

  v_new_users := ARRAY[
    CASE WHEN TG_TABLE_NAME = 'inspections' THEN NEW.inspector_id END,
    CASE WHEN TG_TABLE_NAME = 'inspections' THEN NEW.assigned_to END,
    CASE WHEN TG_TABLE_NAME = 'inspection_reviews' THEN NEW.reviewer_id END,
    CASE WHEN TG_TABLE_NAME = 'inspection_route_history' THEN NEW.from_user_id END,
    CASE WHEN TG_TABLE_NAME = 'inspection_route_history' THEN NEW.to_user_id END,
    CASE WHEN TG_TABLE_NAME = 'inspection_route_history' THEN NEW.routed_by END,
    CASE WHEN TG_TABLE_NAME = 'inspection_stage_history' THEN NEW.changed_by END,
    CASE WHEN TG_TABLE_NAME = 'notifications' THEN NEW.user_id END,
    CASE WHEN TG_TABLE_NAME = 'import_batches' THEN NEW.imported_by END
  ];

  -- OLD is only assigned on UPDATE; do not touch it on INSERT.
  IF TG_OP = 'UPDATE' THEN
    v_old_users := ARRAY[
      CASE WHEN TG_TABLE_NAME = 'inspections' THEN OLD.inspector_id END,
      CASE WHEN TG_TABLE_NAME = 'inspections' THEN OLD.assigned_to END,
      CASE WHEN TG_TABLE_NAME = 'inspection_reviews' THEN OLD.reviewer_id END,
      CASE WHEN TG_TABLE_NAME = 'inspection_route_history' THEN OLD.from_user_id END,
      CASE WHEN TG_TABLE_NAME = 'inspection_route_history' THEN OLD.to_user_id END,
      CASE WHEN TG_TABLE_NAME = 'inspection_route_history' THEN OLD.routed_by END,
      CASE WHEN TG_TABLE_NAME = 'inspection_stage_history' THEN OLD.changed_by END,
      CASE WHEN TG_TABLE_NAME = 'notifications' THEN OLD.user_id END,
      CASE WHEN TG_TABLE_NAME = 'import_batches' THEN OLD.imported_by END
    ];
  ELSE
    v_old_users := ARRAY_FILL(NULL::uuid, ARRAY[array_length(v_new_users, 1)]);
  END IF;

  FOR i IN 1 .. COALESCE(array_length(v_new_users, 1), 0)
  LOOP
    v_user := v_new_users[i];
    v_old_user := v_old_users[i];
    IF v_user IS NULL THEN
      CONTINUE;
    END IF;

    -- Check membership
    IF NOT EXISTS (
      SELECT 1
      FROM public.memberships m
      WHERE m.user_id = v_user
        AND m.organization_id = v_org
        AND m.status = 'active'
    ) THEN
      RAISE EXCEPTION 'user % is not an active member of organization %', v_user, v_org
        USING ERRCODE = '23514';
    END IF;

    -- For non-admin callers, an actor column may only be SET to auth.uid().
    -- Unchanged actor columns keep their original owner: without this, the
    -- SECURITY DEFINER review RPC could never update review_status on an
    -- inspection assigned to a vistoriador (the revisor is not the inspector).
    IF NOT v_is_admin AND v_current_user IS NOT NULL THEN
      IF v_user <> v_current_user
         AND (TG_OP = 'INSERT' OR v_user IS DISTINCT FROM v_old_user) THEN
        RAISE EXCEPTION 'non-admin users cannot reference other members in actor columns'
          USING ERRCODE = '42501';
      END IF;
    END IF;
  END LOOP;

  RETURN NEW;
END;
$$;

-- ============================================
-- TABLES
-- ============================================

-- 1. organizations
CREATE TABLE IF NOT EXISTS public.organizations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  legal_info jsonb DEFAULT '{}'::jsonb,
  maintenance_config jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- 2. profiles
CREATE TABLE IF NOT EXISTS public.profiles (
  id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  full_name text,
  avatar_url text,
  phone text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- 3. memberships
-- UNIQUE(user_id) enforces one membership per user as per spec
CREATE TABLE IF NOT EXISTS public.memberships (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  role public.app_role NOT NULL,
  status public.member_status NOT NULL DEFAULT 'pending',
  invited_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  invited_at timestamptz NOT NULL DEFAULT now(),
  accepted_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id),
  UNIQUE (organization_id, id)
);

-- 4. properties
CREATE TABLE IF NOT EXISTS public.properties (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  code text NOT NULL,
  address text,
  city text,
  state text,
  zip_code text,
  legal jsonb DEFAULT '{}'::jsonb,
  version integer NOT NULL DEFAULT 1,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization_id, code),
  UNIQUE (organization_id, id)
);

-- 5. stages
CREATE TABLE IF NOT EXISTS public.stages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  name text NOT NULL,
  display_order integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization_id, id)
);

-- 6. tags
CREATE TABLE IF NOT EXISTS public.tags (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  name text NOT NULL,
  color text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization_id, name),
  UNIQUE (organization_id, id)
);

-- 7. inspections
CREATE TABLE IF NOT EXISTS public.inspections (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  property_id uuid NOT NULL,
  inspector_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  assigned_to uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  stage_id uuid,
  title text,
  description text,
  inspection_date date NOT NULL DEFAULT CURRENT_DATE,
  axis public.inspection_axis NOT NULL DEFAULT 'horizontal',
  status public.inspection_status NOT NULL DEFAULT 'rascunho',
  review_status text NOT NULL DEFAULT 'pendente'
    CHECK (review_status IN ('pendente', 'aprovado', 'reprovado')),
  version integer NOT NULL DEFAULT 1,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization_id, id),
  FOREIGN KEY (organization_id, property_id) REFERENCES public.properties (organization_id, id) ON DELETE CASCADE,
  FOREIGN KEY (organization_id, stage_id) REFERENCES public.stages (organization_id, id) ON DELETE SET NULL
);

-- 8. inspection_tags
CREATE TABLE IF NOT EXISTS public.inspection_tags (
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  inspection_id uuid NOT NULL,
  tag_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (inspection_id, tag_id),
  FOREIGN KEY (organization_id, inspection_id) REFERENCES public.inspections (organization_id, id) ON DELETE CASCADE,
  FOREIGN KEY (organization_id, tag_id) REFERENCES public.tags (organization_id, id) ON DELETE CASCADE
);

-- 9. inspection_rooms
CREATE TABLE IF NOT EXISTS public.inspection_rooms (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  inspection_id uuid NOT NULL,
  name text NOT NULL,
  description text,
  display_order integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (organization_id, inspection_id) REFERENCES public.inspections (organization_id, id) ON DELETE CASCADE,
  UNIQUE (organization_id, id)
);

-- 10. inspection_items
CREATE TABLE IF NOT EXISTS public.inspection_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  room_id uuid NOT NULL,
  name text NOT NULL,
  description text,
  status text NOT NULL DEFAULT 'pendente',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (organization_id, room_id) REFERENCES public.inspection_rooms (organization_id, id) ON DELETE CASCADE,
  UNIQUE (organization_id, id)
);

-- 11. inspection_stage_history
CREATE TABLE IF NOT EXISTS public.inspection_stage_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  inspection_id uuid NOT NULL,
  from_stage_id uuid,
  to_stage_id uuid NOT NULL,
  changed_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  changed_at timestamptz NOT NULL DEFAULT now(),
  note text,
  FOREIGN KEY (organization_id, inspection_id) REFERENCES public.inspections (organization_id, id) ON DELETE CASCADE,
  FOREIGN KEY (organization_id, from_stage_id) REFERENCES public.stages (organization_id, id) ON DELETE SET NULL,
  FOREIGN KEY (organization_id, to_stage_id) REFERENCES public.stages (organization_id, id) ON DELETE CASCADE,
  UNIQUE (organization_id, id)
);

-- 12. inspection_route_history
CREATE TABLE IF NOT EXISTS public.inspection_route_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  inspection_id uuid NOT NULL,
  from_user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  to_user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  routed_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  routed_at timestamptz NOT NULL DEFAULT now(),
  note text,
  FOREIGN KEY (organization_id, inspection_id) REFERENCES public.inspections (organization_id, id) ON DELETE CASCADE,
  UNIQUE (organization_id, id)
);

-- 13. inspection_reviews
CREATE TABLE IF NOT EXISTS public.inspection_reviews (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  inspection_id uuid NOT NULL,
  reviewer_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  reviewed_at timestamptz NOT NULL DEFAULT now(),
  overall_rating integer CHECK (overall_rating BETWEEN 1 AND 5),
  findings jsonb DEFAULT '[]'::jsonb,
  approved boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (organization_id, inspection_id) REFERENCES public.inspections (organization_id, id) ON DELETE CASCADE
);

-- 14. notification_configs
CREATE TABLE IF NOT EXISTS public.notification_configs (
  organization_id uuid PRIMARY KEY REFERENCES public.organizations(id) ON DELETE CASCADE,
  email_enabled boolean NOT NULL DEFAULT false,
  email_recipients jsonb DEFAULT '[]'::jsonb,
  push_enabled boolean NOT NULL DEFAULT false,
  in_app_enabled boolean NOT NULL DEFAULT true,
  config jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- 15. notifications
CREATE TABLE IF NOT EXISTS public.notifications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  type text NOT NULL,
  title text,
  message text,
  data jsonb DEFAULT '{}'::jsonb,
  read boolean NOT NULL DEFAULT false,
  dedupe_key text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization_id, dedupe_key)
);

-- 16. import_batches
CREATE TABLE IF NOT EXISTS public.import_batches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  imported_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  source_file text,
  status text NOT NULL DEFAULT 'processing',
  summary jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization_id, id)
);

-- 17. audit_logs
CREATE TABLE IF NOT EXISTS public.audit_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  action text NOT NULL,
  entity_type text NOT NULL,
  entity_id uuid NOT NULL,
  old_data jsonb,
  new_data jsonb,
  ip_address inet,
  user_agent text,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- ============================================
-- INDEXES for common lookups
-- ============================================

CREATE INDEX IF NOT EXISTS idx_inspections_organization_id ON public.inspections (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspections_assigned_to ON public.inspections (assigned_to);
CREATE INDEX IF NOT EXISTS idx_inspections_inspector_id ON public.inspections (inspector_id);
CREATE INDEX IF NOT EXISTS idx_inspection_rooms_organization_id ON public.inspection_rooms (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspection_items_organization_id ON public.inspection_items (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspection_tags_organization_id ON public.inspection_tags (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspection_stage_history_organization_id ON public.inspection_stage_history (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspection_route_history_organization_id ON public.inspection_route_history (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspection_reviews_organization_id ON public.inspection_reviews (organization_id);

-- ============================================
-- TRIGGERS for updated_at
-- ============================================

DO $$
DECLARE
  t RECORD;
BEGIN
  FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'public' AND tablename NOT IN ('organizations','profiles','memberships')
  LOOP
    IF EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = t.tablename AND column_name = 'updated_at'
    ) THEN
      EXECUTE format('DROP TRIGGER IF EXISTS trigger_set_updated_at ON public.%I', t.tablename);
      EXECUTE format('CREATE TRIGGER trigger_set_updated_at BEFORE UPDATE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.set_updated_at()', t.tablename);
    END IF;
  END LOOP;
END $$;

-- ============================================
-- ENABLE ROW LEVEL SECURITY on all tables
-- ============================================

DO $$
DECLARE
  t RECORD;
BEGIN
  FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'public'
  LOOP
    EXECUTE format('ALTER TABLE IF EXISTS public.%I ENABLE ROW LEVEL SECURITY', t.tablename);
  END LOOP;
END $$;

-- ============================================
-- REVOKE EXECUTE on internal SECURITY DEFINER functions
-- ============================================

REVOKE EXECUTE ON FUNCTION public.set_updated_at() FROM public, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.enforce_org_membership() FROM public, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.current_org_ids() FROM public, anon;
REVOKE EXECUTE ON FUNCTION public.has_role(uuid, uuid, public.app_role[]) FROM public, anon;
REVOKE EXECUTE ON FUNCTION public.is_org_admin(uuid, uuid) FROM public, anon;

-- These three helpers are referenced by RLS policy expressions, which are
-- evaluated with the QUERYING role's privileges. REVOKE ... FROM public strips
-- the implicit PUBLIC grant, so authenticated needs an explicit EXECUTE grant;
-- relying on Supabase's ALTER DEFAULT PRIVILEGES would break on plain Postgres.
GRANT EXECUTE ON FUNCTION public.current_org_ids() TO authenticated;
GRANT EXECUTE ON FUNCTION public.has_role(uuid, uuid, public.app_role[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_org_admin(uuid, uuid) TO authenticated;