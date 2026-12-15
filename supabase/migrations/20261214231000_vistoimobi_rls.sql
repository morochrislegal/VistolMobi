-- VistoImobi Row Level Security Policies
-- Idempotent policy replacement for all tables
-- Run with: supabase migration apply --project-ref iwmccutxypxnfmjvhyoa

-- ============================================================================
-- Helper: Drop all existing policies on VistoImobi tables (idempotent)
-- ============================================================================

DO $$
DECLARE
  pol RECORD;
  visto_tables constant text[] := ARRAY[
    'organizations', 'profiles', 'memberships', 'properties', 'stages', 'tags',
    'inspections', 'inspection_rooms', 'inspection_items', 'inspection_tags',
    'inspection_stage_history', 'inspection_route_history', 'inspection_reviews',
    'notification_configs', 'notifications', 'import_batches', 'audit_logs'
  ];
  t text;
BEGIN
  FOREACH t IN ARRAY visto_tables
  LOOP
    FOR pol IN SELECT policyname FROM pg_policies WHERE schemaname = 'public' AND tablename = t
    LOOP
      EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', pol.policyname, t);
    END LOOP;
  END LOOP;
END $$;

-- ============================================================================
-- organizations
-- admin: full read/write inside its own org
-- ============================================================================

CREATE POLICY organizations_select_admin ON public.organizations
  FOR SELECT TO authenticated
  USING (id IN (SELECT public.current_org_ids()) AND public.is_org_admin(auth.uid()));

CREATE POLICY organizations_insert_admin ON public.organizations
  FOR INSERT TO authenticated
  WITH CHECK (public.is_org_admin(auth.uid()));

CREATE POLICY organizations_update_admin ON public.organizations
  FOR UPDATE TO authenticated
  USING (id IN (SELECT public.current_org_ids()) AND public.is_org_admin(auth.uid()))
  WITH CHECK (id IN (SELECT public.current_org_ids()) AND public.is_org_admin(auth.uid()));

-- ============================================================================
-- profiles
-- user sees own profile; org members see profiles of same-org members
-- ============================================================================

CREATE POLICY profiles_select_self ON public.profiles
  FOR SELECT TO authenticated
  USING (id = auth.uid());

CREATE POLICY profiles_select_org_members ON public.profiles
  FOR SELECT TO authenticated
  USING (
    id IN (
      SELECT m.user_id
      FROM public.memberships m
      WHERE m.organization_id IN (SELECT public.current_org_ids())
        AND m.status = 'active'
    )
  );

CREATE POLICY profiles_update_self ON public.profiles
  FOR UPDATE TO authenticated
  USING (id = auth.uid())
  WITH CHECK (id = auth.uid());

-- ============================================================================
-- memberships
-- - user can SELECT own row
-- - org admins can SELECT rows of their org
-- - NO direct INSERT/UPDATE/DELETE for non-admins
-- - admins' writes go through trigger guard_membership_changes
-- ============================================================================

CREATE POLICY memberships_select_own ON public.memberships
  FOR SELECT TO authenticated
  USING (user_id = auth.uid());

CREATE POLICY memberships_select_admin ON public.memberships
  FOR SELECT TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

CREATE POLICY memberships_insert_admin ON public.memberships
  FOR INSERT TO authenticated
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

CREATE POLICY memberships_update_admin ON public.memberships
  FOR UPDATE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  )
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

CREATE POLICY memberships_delete_admin ON public.memberships
  FOR DELETE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

-- ============================================================================
-- properties, stages, tags
-- admin: full CRUD inside its own org
-- vistoriador/revisor: SELECT only
-- ============================================================================

CREATE POLICY properties_select_org ON public.properties
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

CREATE POLICY properties_insert_admin ON public.properties
  FOR INSERT TO authenticated
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

CREATE POLICY properties_update_admin ON public.properties
  FOR UPDATE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  )
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

CREATE POLICY properties_delete_admin ON public.properties
  FOR DELETE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

CREATE POLICY stages_select_org ON public.stages
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

CREATE POLICY stages_insert_admin ON public.stages
  FOR INSERT TO authenticated
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

CREATE POLICY stages_update_admin ON public.stages
  FOR UPDATE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  )
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

CREATE POLICY stages_delete_admin ON public.stages
  FOR DELETE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

CREATE POLICY tags_select_org ON public.tags
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

CREATE POLICY tags_insert_admin ON public.tags
  FOR INSERT TO authenticated
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

CREATE POLICY tags_update_admin ON public.tags
  FOR UPDATE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  )
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

CREATE POLICY tags_delete_admin ON public.tags
  FOR DELETE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

-- ============================================================================
-- inspections
-- All roles: SELECT own org
-- vistoriador: INSERT assigned_to=self, UPDATE own inspections only (where assigned_to = auth.uid())
-- admin: full CRUD
-- revisor: SELECT only (no UPDATE on inspections table)
-- ============================================================================

CREATE POLICY inspections_select_org ON public.inspections
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

CREATE POLICY inspections_insert_vistoriador ON public.inspections
  FOR INSERT TO authenticated
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND assigned_to = auth.uid()
    AND public.has_role(auth.uid(), ARRAY['vistoriador'::app_role, 'admin'::app_role])
  );

CREATE POLICY inspections_update_vistoriador ON public.inspections
  FOR UPDATE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND (
      (assigned_to = auth.uid() AND public.has_role(auth.uid(), ARRAY['vistoriador'::app_role]))
      OR public.is_org_admin(auth.uid())
    )
  )
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND (
      (assigned_to = auth.uid() AND public.has_role(auth.uid(), ARRAY['vistoriador'::app_role]))
      OR public.is_org_admin(auth.uid())
    )
  );

CREATE POLICY inspections_delete_admin ON public.inspections
  FOR DELETE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

-- ============================================================================
-- inspection_rooms
-- vistoriador: INSERT/UPDATE only on rooms of their own inspections (where assigned_to = auth.uid())
-- admin: full CRUD
-- ============================================================================

CREATE POLICY inspection_rooms_select_org ON public.inspection_rooms
  FOR SELECT TO authenticated
  USING (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.organization_id IN (SELECT public.current_org_ids())
    )
  );

CREATE POLICY inspection_rooms_insert_vistoriador ON public.inspection_rooms
  FOR INSERT TO authenticated
  WITH CHECK (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.organization_id IN (SELECT public.current_org_ids())
        AND i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), ARRAY['vistoriador'::app_role, 'admin'::app_role])
    )
  );

CREATE POLICY inspection_rooms_update_vistoriador ON public.inspection_rooms
  FOR UPDATE TO authenticated
  USING (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.organization_id IN (SELECT public.current_org_ids())
        AND i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), ARRAY['vistoriador'::app_role])
    )
    OR public.is_org_admin(auth.uid())
  )
  WITH CHECK (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.organization_id IN (SELECT public.current_org_ids())
        AND i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), ARRAY['vistoriador'::app_role])
    )
    OR public.is_org_admin(auth.uid())
  );

CREATE POLICY inspection_rooms_delete_admin ON public.inspection_rooms
  FOR DELETE TO authenticated
  USING (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.organization_id IN (SELECT public.current_org_ids())
    )
    AND public.is_org_admin(auth.uid())
  );

-- ============================================================================
-- inspection_items
-- vistoriador: INSERT/UPDATE only on items of their own inspections' rooms (where assigned_to = auth.uid())
-- admin: full CRUD
-- ============================================================================

CREATE POLICY inspection_items_select_org ON public.inspection_items
  FOR SELECT TO authenticated
  USING (
    room_id IN (
      SELECT ir.id FROM public.inspection_rooms ir
      JOIN public.inspections i ON i.id = ir.inspection_id
      WHERE i.organization_id IN (SELECT public.current_org_ids())
    )
  );

CREATE POLICY inspection_items_insert_vistoriador ON public.inspection_items
  FOR INSERT TO authenticated
  WITH CHECK (
    room_id IN (
      SELECT ir.id FROM public.inspection_rooms ir
      JOIN public.inspections i ON i.id = ir.inspection_id
      WHERE i.organization_id IN (SELECT public.current_org_ids())
        AND i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), ARRAY['vistoriador'::app_role, 'admin'::app_role])
    )
  );

CREATE POLICY inspection_items_update_vistoriador ON public.inspection_items
  FOR UPDATE TO authenticated
  USING (
    room_id IN (
      SELECT ir.id FROM public.inspection_rooms ir
      JOIN public.inspections i ON i.id = ir.inspection_id
      WHERE i.organization_id IN (SELECT public.current_org_ids())
        AND i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), ARRAY['vistoriador'::app_role])
    )
    OR public.is_org_admin(auth.uid())
  )
  WITH CHECK (
    room_id IN (
      SELECT ir.id FROM public.inspection_rooms ir
      JOIN public.inspections i ON i.id = ir.inspection_id
      WHERE i.organization_id IN (SELECT public.current_org_ids())
        AND i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), ARRAY['vistoriador'::app_role])
    )
    OR public.is_org_admin(auth.uid())
  );

CREATE POLICY inspection_items_delete_admin ON public.inspection_items
  FOR DELETE TO authenticated
  USING (
    room_id IN (
      SELECT ir.id FROM public.inspection_rooms ir
      JOIN public.inspections i ON i.id = ir.inspection_id
      WHERE i.organization_id IN (SELECT public.current_org_ids())
    )
    AND public.is_org_admin(auth.uid())
  );

-- ============================================================================
-- inspection_tags
-- All roles: SELECT own org
-- vistoriador/admin: INSERT/UPDATE/DELETE on tags of their own inspections (where assigned_to = auth.uid())
-- ============================================================================

CREATE POLICY inspection_tags_select_org ON public.inspection_tags
  FOR SELECT TO authenticated
  USING (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.organization_id IN (SELECT public.current_org_ids())
    )
  );

CREATE POLICY inspection_tags_insert_vistoriador ON public.inspection_tags
  FOR INSERT TO authenticated
  WITH CHECK (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.organization_id IN (SELECT public.current_org_ids())
        AND i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), ARRAY['vistoriador'::app_role, 'admin'::app_role])
    )
  );

CREATE POLICY inspection_tags_update_vistoriador ON public.inspection_tags
  FOR UPDATE TO authenticated
  USING (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.organization_id IN (SELECT public.current_org_ids())
        AND i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), ARRAY['vistoriador'::app_role])
    )
    OR public.is_org_admin(auth.uid())
  )
  WITH CHECK (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.organization_id IN (SELECT public.current_org_ids())
        AND i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), ARRAY['vistoriador'::app_role])
    )
    OR public.is_org_admin(auth.uid())
  );

CREATE POLICY inspection_tags_delete_vistoriador ON public.inspection_tags
  FOR DELETE TO authenticated
  USING (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.organization_id IN (SELECT public.current_org_ids())
        AND i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), ARRAY['vistoriador'::app_role])
    )
    OR public.is_org_admin(auth.uid())
  );

-- ============================================================================
-- inspection_stage_history
-- All roles: SELECT own org
-- vistoriador/admin: INSERT on history of their own inspections (where assigned_to = auth.uid())
-- revisor: read only
-- ============================================================================

CREATE POLICY inspection_stage_history_select_org ON public.inspection_stage_history
  FOR SELECT TO authenticated
  USING (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.organization_id IN (SELECT public.current_org_ids())
    )
  );

CREATE POLICY inspection_stage_history_insert_vistoriador ON public.inspection_stage_history
  FOR INSERT TO authenticated
  WITH CHECK (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.organization_id IN (SELECT public.current_org_ids())
        AND i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), ARRAY['vistoriador'::app_role, 'admin'::app_role])
    )
  );

-- ============================================================================
-- inspection_route_history
-- All roles: SELECT own org
-- vistoriador/admin: INSERT on history of their own inspections (where assigned_to = auth.uid())
-- revisor: read only
-- ============================================================================

CREATE POLICY inspection_route_history_select_org ON public.inspection_route_history
  FOR SELECT TO authenticated
  USING (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.organization_id IN (SELECT public.current_org_ids())
    )
  );

CREATE POLICY inspection_route_history_insert_vistoriador ON public.inspection_route_history
  FOR INSERT TO authenticated
  WITH CHECK (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.organization_id IN (SELECT public.current_org_ids())
        AND i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), ARRAY['vistoriador'::app_role, 'admin'::app_role])
    )
  );

-- ============================================================================
-- inspection_reviews
-- revisor/admin: INSERT via RPC only (no direct INSERT policy)
-- All roles: SELECT own org
-- ============================================================================

CREATE POLICY inspection_reviews_select_org ON public.inspection_reviews
  FOR SELECT TO authenticated
  USING (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.organization_id IN (SELECT public.current_org_ids())
    )
  );

-- NO inspection_reviews_insert_reviewer policy - reviews only via RPC

-- ============================================================================
-- notification_configs
-- admin: full CRUD inside its own org
-- other roles: SELECT only
-- ============================================================================

CREATE POLICY notification_configs_select_org ON public.notification_configs
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

CREATE POLICY notification_configs_insert_admin ON public.notification_configs
  FOR INSERT TO authenticated
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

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

CREATE POLICY notification_configs_delete_admin ON public.notification_configs
  FOR DELETE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

-- ============================================================================
-- notifications
-- User sees only their own rows within their org
-- User can INSERT own notifications (dedupe_key required)
-- User can UPDATE only the `read` flag
-- ============================================================================

CREATE POLICY notifications_select_own ON public.notifications
  FOR SELECT TO authenticated
  USING (
    user_id = auth.uid()
    AND organization_id IN (SELECT public.current_org_ids())
  );

CREATE POLICY notifications_insert_own ON public.notifications
  FOR INSERT TO authenticated
  WITH CHECK (
    user_id = auth.uid()
    AND organization_id IN (SELECT public.current_org_ids())
    AND dedupe_key IS NOT NULL
  );

-- UPDATE restricted to read column via trigger
CREATE POLICY notifications_update_read_only ON public.notifications
  FOR UPDATE TO authenticated
  USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

-- ============================================================================
-- import_batches
-- admin: full CRUD inside its own org
-- other roles: SELECT only
-- ============================================================================

CREATE POLICY import_batches_select_org ON public.import_batches
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

CREATE POLICY import_batches_insert_admin ON public.import_batches
  FOR INSERT TO authenticated
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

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

CREATE POLICY import_batches_delete_admin ON public.import_batches
  FOR DELETE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

-- ============================================================================
-- audit_logs
-- admin: SELECT only inside its own org
-- NO INSERT/UPDATE/DELETE for authenticated (server/trigger writes only)
-- ============================================================================

CREATE POLICY audit_logs_select_admin ON public.audit_logs
  FOR SELECT TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid())
  );

-- ============================================================================
-- Trigger: guard_membership_changes
-- Blocks:
--   (a) any role/status change by a non-admin
--   (b) granting 'admin' by a non-admin
--   (c) demoting/disabling/deleting the LAST active admin of the organization
-- Applies non-admin restrictions only when auth.uid() is present (not service role)
-- ALWAYS applies last-admin protection
-- ============================================================================

CREATE OR REPLACE FUNCTION public.guard_membership_changes()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_current_user uuid := auth.uid();
  v_is_admin boolean;
  v_active_admin_count int;
  v_target_org uuid;
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_target_org := OLD.organization_id;
  ELSE
    v_target_org := NEW.organization_id;
  END IF;

  IF v_current_user IS NOT NULL THEN
    v_is_admin := public.is_org_admin(v_current_user);

    IF NOT v_is_admin THEN
      IF TG_OP = 'UPDATE' THEN
        IF OLD.role IS DISTINCT FROM NEW.role THEN
          RAISE EXCEPTION 'Only organization admins can change member roles' USING ERRCODE = '42501';
        END IF;
        IF OLD.status IS DISTINCT FROM NEW.status THEN
          RAISE EXCEPTION 'Only organization admins can change member status' USING ERRCODE = '42501';
        END IF;
      END IF;

      IF TG_OP = 'INSERT' AND NEW.role = 'admin' THEN
        RAISE EXCEPTION 'Only organization admins can grant admin role' USING ERRCODE = '42501';
      END IF;
    END IF;
  END IF;

  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    SELECT COUNT(*) INTO v_active_admin_count
    FROM public.memberships m
    WHERE m.organization_id = v_target_org
      AND m.role = 'admin'
      AND m.status = 'active';

    IF v_active_admin_count = 1 THEN
      IF TG_OP = 'DELETE' THEN
        IF OLD.role = 'admin' AND OLD.status = 'active' THEN
          RAISE EXCEPTION 'Cannot delete the last active admin of the organization' USING ERRCODE = '42501';
        END IF;
      ELSIF TG_OP = 'UPDATE' THEN
        IF OLD.role = 'admin' AND NEW.role IS DISTINCT FROM 'admin' THEN
          RAISE EXCEPTION 'Cannot demote the last active admin of the organization' USING ERRCODE = '42501';
        END IF;
        IF OLD.role = 'admin' AND OLD.status = 'active' AND NEW.status IS DISTINCT FROM 'active' THEN
          RAISE EXCEPTION 'Cannot deactivate the last active admin of the organization' USING ERRCODE = '42501';
        END IF;
      END IF;
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trigger_guard_membership_changes ON public.memberships;
CREATE TRIGGER trigger_guard_membership_changes
  BEFORE INSERT OR UPDATE OR DELETE ON public.memberships
  FOR EACH ROW EXECUTE FUNCTION public.guard_membership_changes();

-- ============================================================================
-- Trigger: notifications_guard_update
-- Enforces that non-service callers can only update the `read` column (and updated_at)
-- ============================================================================

CREATE OR REPLACE FUNCTION public.notifications_guard_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_current_user uuid := auth.uid();
BEGIN
  IF v_current_user IS NULL THEN
    RETURN NEW;
  END IF;

  IF OLD.id IS DISTINCT FROM NEW.id
     OR OLD.organization_id IS DISTINCT FROM NEW.organization_id
     OR OLD.user_id IS DISTINCT FROM NEW.user_id
     OR OLD.type IS DISTINCT FROM NEW.type
     OR OLD.title IS DISTINCT FROM NEW.title
     OR OLD.message IS DISTINCT FROM NEW.message
     OR OLD.data IS DISTINCT FROM NEW.data
     OR OLD.dedupe_key IS DISTINCT FROM NEW.dedupe_key
     OR OLD.created_at IS DISTINCT FROM NEW.created_at
  THEN
    RAISE EXCEPTION 'Only the read flag can be updated on notifications' USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trigger_notifications_guard_update ON public.notifications;
CREATE TRIGGER trigger_notifications_guard_update
  BEFORE UPDATE ON public.notifications
  FOR EACH ROW EXECUTE FUNCTION public.notifications_guard_update();

-- ============================================================================
-- RPC: public.set_inspection_review
-- Validates caller has ACTIVE membership in inspection's org with role revisor or admin
-- Validates review_status against CHECK constraint values
-- Updates inspection.review_status, inserts inspection_reviews row, writes audit_logs
-- ============================================================================

CREATE OR REPLACE FUNCTION public.set_inspection_review(
  p_inspection_id uuid,
  p_review_status text,
  p_notes text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_inspection_org uuid;
  v_caller_user uuid := auth.uid();
  v_valid_status boolean;
  v_old_review_status text;
  v_inspector_id uuid;
BEGIN
  IF v_caller_user IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  SELECT i.organization_id, i.review_status, i.inspector_id
  INTO v_inspection_org, v_old_review_status, v_inspector_id
  FROM public.inspections i
  WHERE i.id = p_inspection_id;

  IF v_inspection_org IS NULL THEN
    RAISE EXCEPTION 'Inspection not found' USING ERRCODE = '42704';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.memberships m
    WHERE m.user_id = v_caller_user
      AND m.organization_id = v_inspection_org
      AND m.status = 'active'
      AND m.role = ANY(ARRAY['revisor'::app_role, 'admin'::app_role])
  ) THEN
    RAISE EXCEPTION 'Only active revisors or admins of the organization can review inspections' USING ERRCODE = '42501';
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM pg_constraint c
    JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = ANY(c.conkey)
    WHERE c.conrelid = 'public.inspections'::regclass
      AND c.contype = 'c'
      AND a.attname = 'review_status'
      AND pg_get_constraintdef(c.oid) LIKE '%' || p_review_status || '%'
  ) INTO v_valid_status;

  IF NOT v_valid_status THEN
    RAISE EXCEPTION 'Invalid review_status: %. Allowed: pendente, aprovado, reprovado', p_review_status USING ERRCODE = '22023';
  END IF;

  UPDATE public.inspections
  SET review_status = p_review_status,
      updated_at = now()
  WHERE id = p_inspection_id;

  INSERT INTO public.inspection_reviews (
    inspection_id,
    reviewer_id,
    reviewed_at,
    findings,
    approved,
    organization_id
  ) VALUES (
    p_inspection_id,
    v_caller_user,
    now(),
    COALESCE(p_notes, '[]')::jsonb,
    (p_review_status = 'aprovado'),
    v_inspection_org
  );

  INSERT INTO public.audit_logs (
    organization_id,
    user_id,
    action,
    entity_type,
    entity_id,
    old_data,
    new_data
  ) VALUES (
    v_inspection_org,
    v_caller_user,
    'review',
    'inspection',
    p_inspection_id,
    jsonb_build_object('review_status', v_old_review_status),
    jsonb_build_object('review_status', p_review_status, 'notes', p_notes)
  );

EXCEPTION
  WHEN OTHERS THEN
    RAISE EXCEPTION 'Failed to set inspection review: %', SQLERRM USING ERRCODE = SQLSTATE;
END;
$function$;

REVOKE EXECUTE ON FUNCTION public.set_inspection_review(uuid, text, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.set_inspection_review(uuid, text, text) TO authenticated;

-- ============================================================================
-- REVOKE EXECUTE on rls_auto_enable from anon and authenticated
-- Keep the function and its event trigger intact
-- ============================================================================

REVOKE EXECUTE ON FUNCTION public.rls_auto_enable() FROM anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.rls_auto_enable() FROM PUBLIC;

-- ============================================================================
-- Ensure RLS is enabled on all tables (idempotent)
-- ============================================================================

DO $$
DECLARE
  t RECORD;
BEGIN
  FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'public'
  LOOP
    EXECUTE format('ALTER TABLE IF EXISTS public.%I ENABLE ROW LEVEL SECURITY', t.tablename);
  END LOOP;
END $$;

-- ============================================================================
-- Verify policies were created
-- ============================================================================

DO $$
DECLARE
  expected_policies constant text[] := ARRAY[
    'organizations_select_admin',
    'organizations_insert_admin',
    'organizations_update_admin',
    'profiles_select_self',
    'profiles_select_org_members',
    'profiles_update_self',
    'memberships_select_own',
    'memberships_select_admin',
    'memberships_insert_admin',
    'memberships_update_admin',
    'memberships_delete_admin',
    'properties_select_org',
    'properties_insert_admin',
    'properties_update_admin',
    'properties_delete_admin',
    'stages_select_org',
    'stages_insert_admin',
    'stages_update_admin',
    'stages_delete_admin',
    'tags_select_org',
    'tags_insert_admin',
    'tags_update_admin',
    'tags_delete_admin',
    'inspections_select_org',
    'inspections_insert_vistoriador',
    'inspections_update_vistoriador',
    'inspections_delete_admin',
    'inspection_rooms_select_org',
    'inspection_rooms_insert_vistoriador',
    'inspection_rooms_update_vistoriador',
    'inspection_rooms_delete_admin',
    'inspection_items_select_org',
    'inspection_items_insert_vistoriador',
    'inspection_items_update_vistoriador',
    'inspection_items_delete_admin',
    'inspection_tags_select_org',
    'inspection_tags_insert_vistoriador',
    'inspection_tags_update_vistoriador',
    'inspection_tags_delete_vistoriador',
    'inspection_stage_history_select_org',
    'inspection_stage_history_insert_vistoriador',
    'inspection_route_history_select_org',
    'inspection_route_history_insert_vistoriador',
    'inspection_reviews_select_org',
    'notification_configs_select_org',
    'notification_configs_insert_admin',
    'notification_configs_update_admin',
    'notification_configs_delete_admin',
    'notifications_select_own',
    'notifications_insert_own',
    'notifications_update_read_only',
    'import_batches_select_org',
    'import_batches_insert_admin',
    'import_batches_update_admin',
    'import_batches_delete_admin',
    'audit_logs_select_admin'
  ];
  missing_policies text[];
  p text;
BEGIN
  missing_policies := ARRAY[]::text[];
  FOREACH p IN ARRAY expected_policies
  LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND policyname = p) THEN
      missing_policies := array_append(missing_policies, p);
    END IF;
  END LOOP;

  IF array_length(missing_policies, 1) > 0 THEN
    RAISE EXCEPTION 'Missing policies: %', array_to_string(missing_policies, ', ');
  END IF;
END $$;