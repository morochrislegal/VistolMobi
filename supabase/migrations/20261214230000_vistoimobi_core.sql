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

CREATE OR REPLACE FUNCTION public.has_role(p_user_id uuid, p_roles public.app_role[])
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.memberships m
    WHERE m.user_id = p_user_id
      AND m.status = 'active'
      AND m.role = ANY(p_roles)
  );
$$;

CREATE OR REPLACE FUNCTION public.is_org_admin(p_user_id uuid)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.memberships m
    WHERE m.user_id = p_user_id
      AND m.status = 'active'
      AND m.role = 'admin'
  );
$$;

-- ============================================
-- TRIGGER FUNCTION: enforce_org_membership()
-- auth.users has no organization_id, so user references (assigned_to,
-- reviewer_id, from_user_id, to_user_id, routed_by, inspector_id) cannot use
-- a composite FK. This trigger checks the referenced user has an active
-- membership in the same organization as the row.
-- ============================================

CREATE OR REPLACE FUNCTION public.enforce_org_membership()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_user uuid;
  v_org uuid;
BEGIN
  v_org := NEW.organization_id;

  FOREACH v_user IN ARRAY ARRAY[
    CASE WHEN TG_TABLE_NAME = 'inspections' THEN NEW.inspector_id END,
    CASE WHEN TG_TABLE_NAME = 'inspections' THEN NEW.assigned_to END,
    CASE WHEN TG_TABLE_NAME = 'inspection_reviews' THEN NEW.reviewer_id END,
    CASE WHEN TG_TABLE_NAME = 'inspection_route_history' THEN NEW.from_user_id END,
    CASE WHEN TG_TABLE_NAME = 'inspection_route_history' THEN NEW.to_user_id END,
    CASE WHEN TG_TABLE_NAME = 'inspection_route_history' THEN NEW.routed_by END,
    CASE WHEN TG_TABLE_NAME = 'inspection_stage_history' THEN NEW.changed_by END,
    CASE WHEN TG_TABLE_NAME = 'notifications' THEN NEW.user_id END,
    CASE WHEN TG_TABLE_NAME = 'import_batches' THEN NEW.imported_by END
  ]
  LOOP
    IF v_user IS NULL THEN
      CONTINUE;
    END IF;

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
  UNIQUE (user_id, organization_id),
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
  description text,
  display_order integer NOT NULL DEFAULT 0,
  is_default boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization_id, name),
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
  UNIQUE (organization_id, id),
  FOREIGN KEY (organization_id, inspection_id) REFERENCES public.inspections (organization_id, id) ON DELETE CASCADE
);

-- 10. inspection_items
CREATE TABLE IF NOT EXISTS public.inspection_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  room_id uuid NOT NULL,
  name text NOT NULL,
  description text,
  condition text,
  photos jsonb DEFAULT '[]'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization_id, id),
  FOREIGN KEY (organization_id, room_id) REFERENCES public.inspection_rooms (organization_id, id) ON DELETE CASCADE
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
  FOREIGN KEY (organization_id, to_stage_id) REFERENCES public.stages (organization_id, id) ON DELETE CASCADE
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
  FOREIGN KEY (organization_id, inspection_id) REFERENCES public.inspections (organization_id, id) ON DELETE CASCADE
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
  title text NOT NULL,
  message text,
  data jsonb DEFAULT '{}'::jsonb,
  dedupe_key text,
  read boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization_id, dedupe_key)
);

-- 16. audit_logs
CREATE TABLE IF NOT EXISTS public.audit_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  action text NOT NULL,
  entity_type text NOT NULL,
  entity_id uuid,
  old_data jsonb,
  new_data jsonb,
  ip_address inet,
  user_agent text,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- 17. import_batches
CREATE TABLE IF NOT EXISTS public.import_batches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  imported_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  source_hash text NOT NULL,
  file_name text,
  file_size bigint,
  record_count integer NOT NULL DEFAULT 0,
  success_count integer NOT NULL DEFAULT 0,
  error_count integer NOT NULL DEFAULT 0,
  errors jsonb DEFAULT '[]'::jsonb,
  status text NOT NULL DEFAULT 'pending',
  started_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization_id, id)
);

-- ============================================
-- INDEXES
-- ============================================

CREATE INDEX IF NOT EXISTS idx_organizations_created_at ON public.organizations (created_at);
CREATE INDEX IF NOT EXISTS idx_profiles_updated_at ON public.profiles (updated_at);
CREATE INDEX IF NOT EXISTS idx_memberships_user_id ON public.memberships (user_id);
CREATE INDEX IF NOT EXISTS idx_memberships_organization_id ON public.memberships (organization_id);
CREATE INDEX IF NOT EXISTS idx_memberships_user_org ON public.memberships (user_id, organization_id);
CREATE INDEX IF NOT EXISTS idx_properties_organization_id ON public.properties (organization_id);
CREATE INDEX IF NOT EXISTS idx_properties_updated_at ON public.properties (updated_at);
CREATE INDEX IF NOT EXISTS idx_stages_organization_id ON public.stages (organization_id);
CREATE INDEX IF NOT EXISTS idx_stages_display_order ON public.stages (organization_id, display_order);
CREATE INDEX IF NOT EXISTS idx_tags_organization_id ON public.tags (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspections_organization_id ON public.inspections (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspections_property_id ON public.inspections (property_id);
CREATE INDEX IF NOT EXISTS idx_inspections_inspector_id ON public.inspections (inspector_id);
CREATE INDEX IF NOT EXISTS idx_inspections_assigned_to ON public.inspections (assigned_to);
CREATE INDEX IF NOT EXISTS idx_inspections_stage_id ON public.inspections (stage_id);
CREATE INDEX IF NOT EXISTS idx_inspections_updated_at ON public.inspections (updated_at);
CREATE INDEX IF NOT EXISTS idx_inspections_inspection_date ON public.inspections (inspection_date);
CREATE INDEX IF NOT EXISTS idx_inspection_tags_organization_id ON public.inspection_tags (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspection_rooms_inspection_id ON public.inspection_rooms (inspection_id);
CREATE INDEX IF NOT EXISTS idx_inspection_rooms_organization_id ON public.inspection_rooms (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspection_items_room_id ON public.inspection_items (room_id);
CREATE INDEX IF NOT EXISTS idx_inspection_items_organization_id ON public.inspection_items (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspection_stage_history_inspection_id ON public.inspection_stage_history (inspection_id);
CREATE INDEX IF NOT EXISTS idx_inspection_stage_history_organization_id ON public.inspection_stage_history (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspection_stage_history_changed_at ON public.inspection_stage_history (changed_at);
CREATE INDEX IF NOT EXISTS idx_inspection_route_history_inspection_id ON public.inspection_route_history (inspection_id);
CREATE INDEX IF NOT EXISTS idx_inspection_route_history_organization_id ON public.inspection_route_history (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspection_route_history_routed_at ON public.inspection_route_history (routed_at);
CREATE INDEX IF NOT EXISTS idx_inspection_reviews_inspection_id ON public.inspection_reviews (inspection_id);
CREATE INDEX IF NOT EXISTS idx_inspection_reviews_organization_id ON public.inspection_reviews (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspection_reviews_reviewer_id ON public.inspection_reviews (reviewer_id);
CREATE INDEX IF NOT EXISTS idx_inspection_reviews_reviewed_at ON public.inspection_reviews (reviewed_at);
CREATE INDEX IF NOT EXISTS idx_notifications_organization_id ON public.notifications (organization_id);
CREATE INDEX IF NOT EXISTS idx_notifications_user_id ON public.notifications (user_id);
CREATE INDEX IF NOT EXISTS idx_notifications_read ON public.notifications (user_id, read);
CREATE INDEX IF NOT EXISTS idx_notifications_created_at ON public.notifications (created_at);
CREATE INDEX IF NOT EXISTS idx_audit_logs_organization_id ON public.audit_logs (organization_id);
CREATE INDEX IF NOT EXISTS idx_audit_logs_user_id ON public.audit_logs (user_id);
CREATE INDEX IF NOT EXISTS idx_audit_logs_created_at ON public.audit_logs (created_at);
CREATE INDEX IF NOT EXISTS idx_audit_logs_entity ON public.audit_logs (entity_type, entity_id);
CREATE INDEX IF NOT EXISTS idx_import_batches_organization_id ON public.import_batches (organization_id);
CREATE INDEX IF NOT EXISTS idx_import_batches_status ON public.import_batches (status);
CREATE INDEX IF NOT EXISTS idx_import_batches_source_hash ON public.import_batches (source_hash);

-- ============================================
-- TRIGGERS for updated_at
-- ============================================

DROP TRIGGER IF EXISTS trigger_set_updated_at ON public.organizations;
CREATE TRIGGER trigger_set_updated_at
  BEFORE UPDATE ON public.organizations
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS trigger_set_updated_at ON public.profiles;
CREATE TRIGGER trigger_set_updated_at
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS trigger_set_updated_at ON public.memberships;
CREATE TRIGGER trigger_set_updated_at
  BEFORE UPDATE ON public.memberships
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS trigger_set_updated_at ON public.properties;
CREATE TRIGGER trigger_set_updated_at
  BEFORE UPDATE ON public.properties
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS trigger_set_updated_at ON public.stages;
CREATE TRIGGER trigger_set_updated_at
  BEFORE UPDATE ON public.stages
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS trigger_set_updated_at ON public.tags;
CREATE TRIGGER trigger_set_updated_at
  BEFORE UPDATE ON public.tags
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS trigger_set_updated_at ON public.inspections;
CREATE TRIGGER trigger_set_updated_at
  BEFORE UPDATE ON public.inspections
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS trigger_set_updated_at ON public.inspection_rooms;
CREATE TRIGGER trigger_set_updated_at
  BEFORE UPDATE ON public.inspection_rooms
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS trigger_set_updated_at ON public.inspection_items;
CREATE TRIGGER trigger_set_updated_at
  BEFORE UPDATE ON public.inspection_items
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS trigger_set_updated_at ON public.inspection_reviews;
CREATE TRIGGER trigger_set_updated_at
  BEFORE UPDATE ON public.inspection_reviews
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS trigger_set_updated_at ON public.notification_configs;
CREATE TRIGGER trigger_set_updated_at
  BEFORE UPDATE ON public.notification_configs
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS trigger_set_updated_at ON public.import_batches;
CREATE TRIGGER trigger_set_updated_at
  BEFORE UPDATE ON public.import_batches
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ============================================
-- TRIGGERS for org-scoped user references
-- ============================================

DROP TRIGGER IF EXISTS trigger_enforce_org_membership ON public.inspections;
CREATE TRIGGER trigger_enforce_org_membership
  BEFORE INSERT OR UPDATE ON public.inspections
  FOR EACH ROW EXECUTE FUNCTION public.enforce_org_membership();

DROP TRIGGER IF EXISTS trigger_enforce_org_membership ON public.inspection_reviews;
CREATE TRIGGER trigger_enforce_org_membership
  BEFORE INSERT OR UPDATE ON public.inspection_reviews
  FOR EACH ROW EXECUTE FUNCTION public.enforce_org_membership();

DROP TRIGGER IF EXISTS trigger_enforce_org_membership ON public.inspection_route_history;
CREATE TRIGGER trigger_enforce_org_membership
  BEFORE INSERT OR UPDATE ON public.inspection_route_history
  FOR EACH ROW EXECUTE FUNCTION public.enforce_org_membership();

DROP TRIGGER IF EXISTS trigger_enforce_org_membership ON public.inspection_stage_history;
CREATE TRIGGER trigger_enforce_org_membership
  BEFORE INSERT OR UPDATE ON public.inspection_stage_history
  FOR EACH ROW EXECUTE FUNCTION public.enforce_org_membership();

DROP TRIGGER IF EXISTS trigger_enforce_org_membership ON public.notifications;
CREATE TRIGGER trigger_enforce_org_membership
  BEFORE INSERT OR UPDATE ON public.notifications
  FOR EACH ROW EXECUTE FUNCTION public.enforce_org_membership();

DROP TRIGGER IF EXISTS trigger_enforce_org_membership ON public.import_batches;
CREATE TRIGGER trigger_enforce_org_membership
  BEFORE INSERT OR UPDATE ON public.import_batches
  FOR EACH ROW EXECUTE FUNCTION public.enforce_org_membership();

-- ============================================
-- ROW LEVEL SECURITY
-- ============================================

ALTER TABLE public.organizations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.memberships ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.properties ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stages ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tags ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inspections ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inspection_tags ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inspection_rooms ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inspection_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inspection_stage_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inspection_route_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inspection_reviews ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.notification_configs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.import_batches ENABLE ROW LEVEL SECURITY;

-- ============================================
-- GRANTS
-- ============================================

GRANT USAGE ON SCHEMA public TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO authenticated;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO authenticated;

REVOKE EXECUTE ON FUNCTION public.current_org_ids() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.current_org_ids() TO authenticated;

REVOKE EXECUTE ON FUNCTION public.has_role(uuid, public.app_role[]) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.has_role(uuid, public.app_role[]) TO authenticated;

REVOKE EXECUTE ON FUNCTION public.is_org_admin(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.is_org_admin(uuid) TO authenticated;

REVOKE EXECUTE ON FUNCTION public.set_updated_at() FROM public, anon, authenticated;

REVOKE EXECUTE ON FUNCTION public.enforce_org_membership() FROM public, anon, authenticated;

-- ============================================
-- RLS POLICIES
-- Portable idempotent pattern: DROP POLICY IF EXISTS then CREATE POLICY.
-- ============================================

-- organizations
DROP POLICY IF EXISTS organizations_select_own ON public.organizations;
CREATE POLICY organizations_select_own ON public.organizations
  FOR SELECT TO authenticated
  USING (id IN (SELECT public.current_org_ids()));

-- profiles
DROP POLICY IF EXISTS profiles_select_own ON public.profiles;
CREATE POLICY profiles_select_own ON public.profiles
  FOR SELECT TO authenticated
  USING (id = auth.uid());

DROP POLICY IF EXISTS profiles_update_own ON public.profiles;
CREATE POLICY profiles_update_own ON public.profiles
  FOR UPDATE TO authenticated
  USING (id = auth.uid())
  WITH CHECK (id = auth.uid());

-- memberships
DROP POLICY IF EXISTS memberships_select_own ON public.memberships;
CREATE POLICY memberships_select_own ON public.memberships
  FOR SELECT TO authenticated
  USING (user_id = auth.uid());

-- properties
DROP POLICY IF EXISTS properties_select_org ON public.properties;
CREATE POLICY properties_select_org ON public.properties
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

DROP POLICY IF EXISTS properties_insert_org ON public.properties;
CREATE POLICY properties_insert_org ON public.properties
  FOR INSERT TO authenticated
  WITH CHECK (organization_id IN (SELECT public.current_org_ids()));

DROP POLICY IF EXISTS properties_update_org ON public.properties;
CREATE POLICY properties_update_org ON public.properties
  FOR UPDATE TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()))
  WITH CHECK (organization_id IN (SELECT public.current_org_ids()));

-- stages
DROP POLICY IF EXISTS stages_select_org ON public.stages;
CREATE POLICY stages_select_org ON public.stages
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

-- tags
DROP POLICY IF EXISTS tags_select_org ON public.tags;
CREATE POLICY tags_select_org ON public.tags
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

-- inspections
DROP POLICY IF EXISTS inspections_select_org ON public.inspections;
CREATE POLICY inspections_select_org ON public.inspections
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

DROP POLICY IF EXISTS inspections_insert_own ON public.inspections;
CREATE POLICY inspections_insert_own ON public.inspections
  FOR INSERT TO authenticated
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND inspector_id = auth.uid()
  );

DROP POLICY IF EXISTS inspections_update_own ON public.inspections;
CREATE POLICY inspections_update_own ON public.inspections
  FOR UPDATE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND inspector_id = auth.uid()
  )
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND inspector_id = auth.uid()
  );

-- inspection_tags
DROP POLICY IF EXISTS inspection_tags_select_org ON public.inspection_tags;
CREATE POLICY inspection_tags_select_org ON public.inspection_tags
  FOR SELECT TO authenticated
  USING (
    inspection_id IN (
      SELECT id FROM public.inspections
      WHERE organization_id IN (SELECT public.current_org_ids())
    )
  );

-- inspection_rooms
DROP POLICY IF EXISTS inspection_rooms_select_org ON public.inspection_rooms;
CREATE POLICY inspection_rooms_select_org ON public.inspection_rooms
  FOR SELECT TO authenticated
  USING (
    inspection_id IN (
      SELECT id FROM public.inspections
      WHERE organization_id IN (SELECT public.current_org_ids())
    )
  );

DROP POLICY IF EXISTS inspection_rooms_insert_org ON public.inspection_rooms;
CREATE POLICY inspection_rooms_insert_org ON public.inspection_rooms
  FOR INSERT TO authenticated
  WITH CHECK (
    inspection_id IN (
      SELECT id FROM public.inspections
      WHERE organization_id IN (SELECT public.current_org_ids())
        AND inspector_id = auth.uid()
    )
  );

DROP POLICY IF EXISTS inspection_rooms_update_org ON public.inspection_rooms;
CREATE POLICY inspection_rooms_update_org ON public.inspection_rooms
  FOR UPDATE TO authenticated
  USING (
    inspection_id IN (
      SELECT id FROM public.inspections
      WHERE organization_id IN (SELECT public.current_org_ids())
        AND inspector_id = auth.uid()
    )
  )
  WITH CHECK (
    inspection_id IN (
      SELECT id FROM public.inspections
      WHERE organization_id IN (SELECT public.current_org_ids())
        AND inspector_id = auth.uid()
    )
  );

-- inspection_items
DROP POLICY IF EXISTS inspection_items_select_org ON public.inspection_items;
CREATE POLICY inspection_items_select_org ON public.inspection_items
  FOR SELECT TO authenticated
  USING (
    room_id IN (
      SELECT ir.id FROM public.inspection_rooms ir
      JOIN public.inspections i ON i.id = ir.inspection_id
      WHERE i.organization_id IN (SELECT public.current_org_ids())
    )
  );

DROP POLICY IF EXISTS inspection_items_insert_org ON public.inspection_items;
CREATE POLICY inspection_items_insert_org ON public.inspection_items
  FOR INSERT TO authenticated
  WITH CHECK (
    room_id IN (
      SELECT ir.id FROM public.inspection_rooms ir
      JOIN public.inspections i ON i.id = ir.inspection_id
      WHERE i.organization_id IN (SELECT public.current_org_ids())
        AND i.inspector_id = auth.uid()
    )
  );

DROP POLICY IF EXISTS inspection_items_update_org ON public.inspection_items;
CREATE POLICY inspection_items_update_org ON public.inspection_items
  FOR UPDATE TO authenticated
  USING (
    room_id IN (
      SELECT ir.id FROM public.inspection_rooms ir
      JOIN public.inspections i ON i.id = ir.inspection_id
      WHERE i.organization_id IN (SELECT public.current_org_ids())
        AND i.inspector_id = auth.uid()
    )
  )
  WITH CHECK (
    room_id IN (
      SELECT ir.id FROM public.inspection_rooms ir
      JOIN public.inspections i ON i.id = ir.inspection_id
      WHERE i.organization_id IN (SELECT public.current_org_ids())
        AND i.inspector_id = auth.uid()
    )
  );

-- inspection_stage_history
DROP POLICY IF EXISTS inspection_stage_history_select_org ON public.inspection_stage_history;
CREATE POLICY inspection_stage_history_select_org ON public.inspection_stage_history
  FOR SELECT TO authenticated
  USING (
    inspection_id IN (
      SELECT id FROM public.inspections
      WHERE organization_id IN (SELECT public.current_org_ids())
    )
  );

-- inspection_route_history
DROP POLICY IF EXISTS inspection_route_history_select_org ON public.inspection_route_history;
CREATE POLICY inspection_route_history_select_org ON public.inspection_route_history
  FOR SELECT TO authenticated
  USING (
    inspection_id IN (
      SELECT id FROM public.inspections
      WHERE organization_id IN (SELECT public.current_org_ids())
    )
  );

-- inspection_reviews
DROP POLICY IF EXISTS inspection_reviews_select_org ON public.inspection_reviews;
CREATE POLICY inspection_reviews_select_org ON public.inspection_reviews
  FOR SELECT TO authenticated
  USING (
    inspection_id IN (
      SELECT id FROM public.inspections
      WHERE organization_id IN (SELECT public.current_org_ids())
    )
  );

DROP POLICY IF EXISTS inspection_reviews_insert_reviewer ON public.inspection_reviews;
CREATE POLICY inspection_reviews_insert_reviewer ON public.inspection_reviews
  FOR INSERT TO authenticated
  WITH CHECK (
    reviewer_id = auth.uid()
    AND public.has_role(auth.uid(), ARRAY['revisor'::public.app_role, 'admin'::public.app_role])
  );

-- notification_configs
DROP POLICY IF EXISTS notification_configs_select_org ON public.notification_configs;
CREATE POLICY notification_configs_select_org ON public.notification_configs
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

DROP POLICY IF EXISTS notification_configs_update_admin ON public.notification_configs;
CREATE POLICY notification_configs_update_admin ON public.notification_configs
  FOR UPDATE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  )
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

-- notifications
DROP POLICY IF EXISTS notifications_select_own ON public.notifications;
CREATE POLICY notifications_select_own ON public.notifications
  FOR SELECT TO authenticated
  USING (user_id = auth.uid());

DROP POLICY IF EXISTS notifications_update_own ON public.notifications;
CREATE POLICY notifications_update_own ON public.notifications
  FOR UPDATE TO authenticated
  USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

-- audit_logs
DROP POLICY IF EXISTS audit_logs_select_org ON public.audit_logs;
CREATE POLICY audit_logs_select_org ON public.audit_logs
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

-- import_batches
DROP POLICY IF EXISTS import_batches_select_org ON public.import_batches;
CREATE POLICY import_batches_select_org ON public.import_batches
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

DROP POLICY IF EXISTS import_batches_insert_admin ON public.import_batches;
CREATE POLICY import_batches_insert_admin ON public.import_batches
  FOR INSERT TO authenticated
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

DROP POLICY IF EXISTS import_batches_update_admin ON public.import_batches;
CREATE POLICY import_batches_update_admin ON public.import_batches
  FOR UPDATE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  )
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );
