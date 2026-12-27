-- VistoImobi Row Level Security Policies
-- Migration: 20261214231000_vistoimobi_rls
-- Idempotent policy replacement for the 17 VistoImobi app tables.
-- Fully re-runnable: no DROP TABLE, TRUNCATE, DELETE or RLS disabling.
--
-- rls_auto_enable(): auto-RLS for NEW public tables is a Supabase-hosted,
-- platform-managed event trigger. Creating an event trigger needs superuser,
-- which hosted `postgres` is not, so this migration only revokes direct EXECUTE
-- and audits the function (see its section near the end) instead of creating it.

-- ============================================
-- APP TABLE LIST (only these 17 tables are touched)
-- ============================================

-- ============================================
-- STEP 1: Drop every existing policy on the 17 app tables
-- ============================================

DO $$
DECLARE
  pol RECORD;
  app_tables constant text[] := ARRAY[
    'organizations', 'profiles', 'memberships', 'properties', 'stages', 'tags',
    'inspections', 'inspection_rooms', 'inspection_items', 'inspection_tags',
    'inspection_stage_history', 'inspection_route_history', 'inspection_reviews',
    'notification_configs', 'notifications', 'import_batches', 'audit_logs'
  ];
  t text;
BEGIN
  FOREACH t IN ARRAY app_tables
  LOOP
    FOR pol IN SELECT policyname FROM pg_policies WHERE schemaname = 'public' AND tablename = t
    LOOP
      EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', pol.policyname, t);
    END LOOP;
  END LOOP;
END $$;

-- ============================================
-- STEP 2: Explicit DROP of known LEGACY policy names
-- (in case a prior migration recreated them outside the app-table loop)
-- ============================================

DROP POLICY IF EXISTS organizations_select_own ON public.organizations;
DROP POLICY IF EXISTS organizations_insert_admin ON public.organizations;
DROP POLICY IF EXISTS organizations_update_admin ON public.organizations;
DROP POLICY IF EXISTS profiles_select_own ON public.profiles;
DROP POLICY IF EXISTS profiles_update_own ON public.profiles;
DROP POLICY IF EXISTS properties_insert_org ON public.properties;
DROP POLICY IF EXISTS properties_update_org ON public.properties;
DROP POLICY IF EXISTS properties_delete_org ON public.properties;
DROP POLICY IF EXISTS stages_insert_org ON public.stages;
DROP POLICY IF EXISTS stages_update_org ON public.stages;
DROP POLICY IF EXISTS tags_insert_org ON public.tags;
DROP POLICY IF EXISTS tags_update_org ON public.tags;
DROP POLICY IF EXISTS inspections_insert_own ON public.inspections;
DROP POLICY IF EXISTS inspections_update_own ON public.inspections;
DROP POLICY IF EXISTS inspections_delete_own ON public.inspections;
DROP POLICY IF EXISTS inspection_rooms_insert_org ON public.inspection_rooms;
DROP POLICY IF EXISTS inspection_rooms_update_org ON public.inspection_rooms;
DROP POLICY IF EXISTS inspection_items_insert_org ON public.inspection_items;
DROP POLICY IF EXISTS inspection_items_update_org ON public.inspection_items;
DROP POLICY IF EXISTS inspection_tags_insert_org ON public.inspection_tags;
DROP POLICY IF EXISTS inspection_tags_update_org ON public.inspection_tags;
DROP POLICY IF EXISTS inspection_reviews_insert_reviewer ON public.inspection_reviews;
DROP POLICY IF EXISTS notifications_update_own ON public.notifications;
DROP POLICY IF EXISTS audit_logs_select_org ON public.audit_logs;

-- ============================================
-- STEP 3: organizations
-- No INSERT policy for authenticated: orgs are created only by owner/bootstrap SQL.
-- ============================================

CREATE POLICY organizations_select_admin ON public.organizations
  FOR SELECT TO authenticated
  USING (
    id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid(), id)
  );

CREATE POLICY organizations_update_admin ON public.organizations
  FOR UPDATE TO authenticated
  USING (
    id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid(), id)
  )
  WITH CHECK (
    id IN (SELECT public.current_org_ids())
    AND public.is_org_admin(auth.uid(), id)
  );

-- ============================================
-- STEP 4: profiles
-- Self, plus profiles of active members of the caller's organizations.
-- ============================================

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

-- ============================================
-- STEP 5: memberships
-- - user can SELECT own row (only while their membership is active)
-- - org admins can SELECT rows of their own org
-- - writes restricted to admins of the SAME org; guard trigger enforces the rest
-- ============================================

CREATE POLICY memberships_select_own ON public.memberships
  FOR SELECT TO authenticated
  USING (
    user_id = auth.uid()
    AND status = 'active'
  );

CREATE POLICY memberships_select_admin ON public.memberships
  FOR SELECT TO authenticated
  USING (
    public.is_org_admin(auth.uid(), organization_id)
  );

CREATE POLICY memberships_insert_admin ON public.memberships
  FOR INSERT TO authenticated
  WITH CHECK (
    public.is_org_admin(auth.uid(), organization_id)
  );

CREATE POLICY memberships_update_admin ON public.memberships
  FOR UPDATE TO authenticated
  USING (
    public.is_org_admin(auth.uid(), organization_id)
  )
  WITH CHECK (
    public.is_org_admin(auth.uid(), organization_id)
  );

CREATE POLICY memberships_delete_admin ON public.memberships
  FOR DELETE TO authenticated
  USING (
    public.is_org_admin(auth.uid(), organization_id)
  );

-- ============================================
-- STEP 6: properties, stages, tags - admin only writes
-- ============================================

CREATE POLICY properties_select_org ON public.properties
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

CREATE POLICY properties_insert_admin ON public.properties
  FOR INSERT TO authenticated
  WITH CHECK (
    public.is_org_admin(auth.uid(), organization_id)
  );

CREATE POLICY properties_update_admin ON public.properties
  FOR UPDATE TO authenticated
  USING (
    public.is_org_admin(auth.uid(), organization_id)
  )
  WITH CHECK (
    public.is_org_admin(auth.uid(), organization_id)
  );

CREATE POLICY properties_delete_admin ON public.properties
  FOR DELETE TO authenticated
  USING (
    public.is_org_admin(auth.uid(), organization_id)
  );

CREATE POLICY stages_select_org ON public.stages
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

CREATE POLICY stages_insert_admin ON public.stages
  FOR INSERT TO authenticated
  WITH CHECK (
    public.is_org_admin(auth.uid(), organization_id)
  );

CREATE POLICY stages_update_admin ON public.stages
  FOR UPDATE TO authenticated
  USING (
    public.is_org_admin(auth.uid(), organization_id)
  )
  WITH CHECK (
    public.is_org_admin(auth.uid(), organization_id)
  );

CREATE POLICY stages_delete_admin ON public.stages
  FOR DELETE TO authenticated
  USING (
    public.is_org_admin(auth.uid(), organization_id)
  );

CREATE POLICY tags_select_org ON public.tags
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

CREATE POLICY tags_insert_admin ON public.tags
  FOR INSERT TO authenticated
  WITH CHECK (
    public.is_org_admin(auth.uid(), organization_id)
  );

CREATE POLICY tags_update_admin ON public.tags
  FOR UPDATE TO authenticated
  USING (
    public.is_org_admin(auth.uid(), organization_id)
  )
  WITH CHECK (
    public.is_org_admin(auth.uid(), organization_id)
  );

CREATE POLICY tags_delete_admin ON public.tags
  FOR DELETE TO authenticated
  USING (
    public.is_org_admin(auth.uid(), organization_id)
  );

-- ============================================
-- STEP 7: inspections
-- Ownership for a vistoriador is assigned_to = auth.uid().
-- An admin manages any inspection in their OWN org (no auto-assignment).
-- Actor column inspector_id must equal auth.uid() for non-admins (enforced
-- by enforce_org_membership trigger); admins may set any active member.
-- review_status is NOT writable here - see trigger guard_review_status.
-- ============================================

CREATE POLICY inspections_select_org ON public.inspections
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

CREATE POLICY inspections_insert_vistoriador ON public.inspections
  FOR INSERT TO authenticated
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND assigned_to = auth.uid()
    AND inspector_id = auth.uid()
    AND public.has_role(auth.uid(), organization_id, ARRAY['vistoriador'::app_role])
  );

CREATE POLICY inspections_insert_admin ON public.inspections
  FOR INSERT TO authenticated
  WITH CHECK (
    public.is_org_admin(auth.uid(), organization_id)
  );

CREATE POLICY inspections_update_vistoriador ON public.inspections
  FOR UPDATE TO authenticated
  USING (
    organization_id IN (SELECT public.current_org_ids())
    AND assigned_to = auth.uid()
    AND public.has_role(auth.uid(), organization_id, ARRAY['vistoriador'::app_role])
  )
  WITH CHECK (
    organization_id IN (SELECT public.current_org_ids())
    AND assigned_to = auth.uid()
    AND public.has_role(auth.uid(), organization_id, ARRAY['vistoriador'::app_role])
  );

CREATE POLICY inspections_update_admin ON public.inspections
  FOR UPDATE TO authenticated
  USING (
    public.is_org_admin(auth.uid(), organization_id)
  )
  WITH CHECK (
    public.is_org_admin(auth.uid(), organization_id)
  );

CREATE POLICY inspections_delete_admin ON public.inspections
  FOR DELETE TO authenticated
  USING (
    public.is_org_admin(auth.uid(), organization_id)
  );

-- ============================================
-- STEP 8: inspection_rooms
-- Vistoriador: only rooms of inspections assigned to them.
-- Admin: rooms of inspections in their OWN org (org predicate outside the OR).
-- ============================================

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
      WHERE i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), i.organization_id, ARRAY['vistoriador'::app_role])
    )
  );

CREATE POLICY inspection_rooms_insert_admin ON public.inspection_rooms
  FOR INSERT TO authenticated
  WITH CHECK (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE public.is_org_admin(auth.uid(), i.organization_id)
    )
  );

CREATE POLICY inspection_rooms_update_vistoriador ON public.inspection_rooms
  FOR UPDATE TO authenticated
  USING (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), i.organization_id, ARRAY['vistoriador'::app_role])
    )
  )
  WITH CHECK (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), i.organization_id, ARRAY['vistoriador'::app_role])
    )
  );

CREATE POLICY inspection_rooms_update_admin ON public.inspection_rooms
  FOR UPDATE TO authenticated
  USING (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE public.is_org_admin(auth.uid(), i.organization_id)
    )
  )
  WITH CHECK (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE public.is_org_admin(auth.uid(), i.organization_id)
    )
  );

CREATE POLICY inspection_rooms_delete_admin ON public.inspection_rooms
  FOR DELETE TO authenticated
  USING (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE public.is_org_admin(auth.uid(), i.organization_id)
    )
  );

-- ============================================
-- STEP 9: inspection_items
-- ============================================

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
      WHERE i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), i.organization_id, ARRAY['vistoriador'::app_role])
    )
  );

CREATE POLICY inspection_items_insert_admin ON public.inspection_items
  FOR INSERT TO authenticated
  WITH CHECK (
    room_id IN (
      SELECT ir.id FROM public.inspection_rooms ir
      JOIN public.inspections i ON i.id = ir.inspection_id
      WHERE public.is_org_admin(auth.uid(), i.organization_id)
    )
  );

CREATE POLICY inspection_items_update_vistoriador ON public.inspection_items
  FOR UPDATE TO authenticated
  USING (
    room_id IN (
      SELECT ir.id FROM public.inspection_rooms ir
      JOIN public.inspections i ON i.id = ir.inspection_id
      WHERE i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), i.organization_id, ARRAY['vistoriador'::app_role])
    )
  )
  WITH CHECK (
    room_id IN (
      SELECT ir.id FROM public.inspection_rooms ir
      JOIN public.inspections i ON i.id = ir.inspection_id
      WHERE i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), i.organization_id, ARRAY['vistoriador'::app_role])
    )
  );

CREATE POLICY inspection_items_update_admin ON public.inspection_items
  FOR UPDATE TO authenticated
  USING (
    room_id IN (
      SELECT ir.id FROM public.inspection_rooms ir
      JOIN public.inspections i ON i.id = ir.inspection_id
      WHERE public.is_org_admin(auth.uid(), i.organization_id)
    )
  )
  WITH CHECK (
    room_id IN (
      SELECT ir.id FROM public.inspection_rooms ir
      JOIN public.inspections i ON i.id = ir.inspection_id
      WHERE public.is_org_admin(auth.uid(), i.organization_id)
    )
  );

CREATE POLICY inspection_items_delete_admin ON public.inspection_items
  FOR DELETE TO authenticated
  USING (
    room_id IN (
      SELECT ir.id FROM public.inspection_rooms ir
      JOIN public.inspections i ON i.id = ir.inspection_id
      WHERE public.is_org_admin(auth.uid(), i.organization_id)
    )
  );

-- ============================================
-- STEP 10: inspection_tags
-- ============================================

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
      WHERE i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), i.organization_id, ARRAY['vistoriador'::app_role])
    )
  );

CREATE POLICY inspection_tags_insert_admin ON public.inspection_tags
  FOR INSERT TO authenticated
  WITH CHECK (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE public.is_org_admin(auth.uid(), i.organization_id)
    )
  );

CREATE POLICY inspection_tags_update_vistoriador ON public.inspection_tags
  FOR UPDATE TO authenticated
  USING (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), i.organization_id, ARRAY['vistoriador'::app_role])
    )
  )
  WITH CHECK (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), i.organization_id, ARRAY['vistoriador'::app_role])
    )
  );

CREATE POLICY inspection_tags_update_admin ON public.inspection_tags
  FOR UPDATE TO authenticated
  USING (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE public.is_org_admin(auth.uid(), i.organization_id)
    )
  )
  WITH CHECK (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE public.is_org_admin(auth.uid(), i.organization_id)
    )
  );

CREATE POLICY inspection_tags_delete_vistoriador ON public.inspection_tags
  FOR DELETE TO authenticated
  USING (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), i.organization_id, ARRAY['vistoriador'::app_role])
    )
  );

CREATE POLICY inspection_tags_delete_admin ON public.inspection_tags
  FOR DELETE TO authenticated
  USING (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE public.is_org_admin(auth.uid(), i.organization_id)
    )
  );

-- ============================================
-- STEP 11: inspection_stage_history
-- Vistoriador may append history for inspections assigned to them.
-- ============================================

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
    changed_by = auth.uid()
    AND inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), i.organization_id, ARRAY['vistoriador'::app_role])
    )
  );

CREATE POLICY inspection_stage_history_insert_admin ON public.inspection_stage_history
  FOR INSERT TO authenticated
  WITH CHECK (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE public.is_org_admin(auth.uid(), i.organization_id)
    )
  );

-- ============================================
-- STEP 12: inspection_route_history
-- Vistoriador may append route history for inspections assigned to them.
-- routed_by must equal auth.uid() for non-admins (enforced by trigger too).
-- ============================================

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
    routed_by = auth.uid()
    AND inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.assigned_to = auth.uid()
        AND public.has_role(auth.uid(), i.organization_id, ARRAY['vistoriador'::app_role])
    )
  );

CREATE POLICY inspection_route_history_insert_admin ON public.inspection_route_history
  FOR INSERT TO authenticated
  WITH CHECK (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE public.is_org_admin(auth.uid(), i.organization_id)
    )
  );

-- ============================================
-- STEP 13: inspection_reviews
-- NO INSERT policy: reviews are recorded ONLY through set_inspection_review RPC.
-- ============================================

CREATE POLICY inspection_reviews_select_org ON public.inspection_reviews
  FOR SELECT TO authenticated
  USING (
    inspection_id IN (
      SELECT i.id FROM public.inspections i
      WHERE i.organization_id IN (SELECT public.current_org_ids())
    )
  );

-- ============================================
-- STEP 14: notification_configs
-- ============================================

CREATE POLICY notification_configs_select_org ON public.notification_configs
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

CREATE POLICY notification_configs_insert_admin ON public.notification_configs
  FOR INSERT TO authenticated
  WITH CHECK (
    public.is_org_admin(auth.uid(), organization_id)
  );

CREATE POLICY notification_configs_update_admin ON public.notification_configs
  FOR UPDATE TO authenticated
  USING (
    public.is_org_admin(auth.uid(), organization_id)
  )
  WITH CHECK (
    public.is_org_admin(auth.uid(), organization_id)
  );

CREATE POLICY notification_configs_delete_admin ON public.notification_configs
  FOR DELETE TO authenticated
  USING (
    public.is_org_admin(auth.uid(), organization_id)
  );

-- ============================================
-- STEP 15: notifications
-- Own rows only, within an org where the caller is an active member.
-- UPDATE restricted to the `read` flag by trigger.
-- ============================================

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

CREATE POLICY notifications_update_read_only ON public.notifications
  FOR UPDATE TO authenticated
  USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

-- ============================================
-- STEP 16: import_batches
-- ============================================

CREATE POLICY import_batches_select_org ON public.import_batches
  FOR SELECT TO authenticated
  USING (organization_id IN (SELECT public.current_org_ids()));

CREATE POLICY import_batches_insert_admin ON public.import_batches
  FOR INSERT TO authenticated
  WITH CHECK (
    public.is_org_admin(auth.uid(), organization_id)
  );

CREATE POLICY import_batches_update_admin ON public.import_batches
  FOR UPDATE TO authenticated
  USING (
    public.is_org_admin(auth.uid(), organization_id)
  )
  WITH CHECK (
    public.is_org_admin(auth.uid(), organization_id)
  );

CREATE POLICY import_batches_delete_admin ON public.import_batches
  FOR DELETE TO authenticated
  USING (
    public.is_org_admin(auth.uid(), organization_id)
  );

-- ============================================
-- STEP 17: audit_logs
-- SELECT for admins of the org only. No INSERT/UPDATE/DELETE for authenticated.
-- ============================================

CREATE POLICY audit_logs_select_admin ON public.audit_logs
  FOR SELECT TO authenticated
  USING (
    public.is_org_admin(auth.uid(), organization_id)
  );

-- ============================================
-- TRIGGER: guard_membership_changes
-- - non-admin cannot change role/status
-- - non-admin cannot grant the admin role
-- - the LAST active admin of an org cannot be demoted, disabled or deleted
-- auth.uid() IS NULL means a privileged/server context: the non-admin rules
-- are skipped, the last-admin rule always applies.
-- ============================================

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
    v_is_admin := public.is_org_admin(v_current_user, v_target_org);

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

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trigger_guard_membership_changes ON public.memberships;
CREATE TRIGGER trigger_guard_membership_changes
  BEFORE INSERT OR UPDATE OR DELETE ON public.memberships
  FOR EACH ROW EXECUTE FUNCTION public.guard_membership_changes();

-- ============================================
-- TRIGGER: guard_review_status
-- review_status may only be changed through set_inspection_review().
-- SECURITY INVOKER on purpose: the trigger must see the EFFECTIVE user of the
-- statement. Inside the SECURITY DEFINER RPC that user is the RPC owner; a
-- direct UPDATE from PostgREST runs as `authenticated` and is rejected.
-- A custom GUC (vistoimobi.review_rpc) is NOT used as the gate: any role can
-- forge it with set_config(), which would let a user approve their own
-- inspection without a review row and without an audit trail.
-- ============================================

CREATE OR REPLACE FUNCTION public.guard_review_status()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_rpc_owner name;
BEGIN
  IF NEW.review_status IS DISTINCT FROM OLD.review_status THEN
    SELECT pg_get_userbyid(p.proowner) INTO v_rpc_owner
    FROM pg_proc p
    WHERE p.oid = to_regprocedure('public.set_inspection_review(uuid,text,text)');

    -- fail closed: no RPC owner resolved -> nobody but the owner may write
    IF v_rpc_owner IS NULL OR current_user <> v_rpc_owner THEN
      RAISE EXCEPTION 'review_status can only be changed via set_inspection_review()'
        USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trigger_guard_review_status ON public.inspections;
CREATE TRIGGER trigger_guard_review_status
  BEFORE UPDATE ON public.inspections
  FOR EACH ROW EXECUTE FUNCTION public.guard_review_status();

-- ============================================
-- TRIGGER: notifications_guard_update
-- Non-service callers may only change the `read` flag.
-- ============================================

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

-- ============================================
-- RPC: public.set_inspection_review(p_inspection_id uuid, p_review_status text, p_notes text)
-- SECURITY DEFINER. Caller must be an ACTIVE revisor/admin of the inspection's
-- org. Updates review_status, appends an inspection_reviews row and writes an
-- audit_logs row.
-- ============================================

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
  v_old_review_status text;
BEGIN
  IF v_caller_user IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  SELECT i.organization_id, i.review_status
  INTO v_inspection_org, v_old_review_status
  FROM public.inspections i
  WHERE i.id = p_inspection_id;

  IF v_inspection_org IS NULL THEN
    RAISE EXCEPTION 'Inspection not found' USING ERRCODE = '42704';
  END IF;

  IF NOT public.has_role(v_caller_user, v_inspection_org, ARRAY['revisor'::app_role, 'admin'::app_role]) THEN
    RAISE EXCEPTION 'Only active revisors or admins of the organization can review inspections' USING ERRCODE = '42501';
  END IF;

  IF p_review_status IS NULL OR p_review_status NOT IN ('pendente', 'aprovado', 'reprovado') THEN
    RAISE EXCEPTION 'Invalid review_status: %. Allowed: pendente, aprovado, reprovado', p_review_status USING ERRCODE = '22023';
  END IF;

  -- guard_review_status lets this write through because this function is
  -- SECURITY DEFINER: the UPDATE runs with the function owner as current_user.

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
    CASE WHEN p_notes IS NULL OR p_notes = '' THEN '[]'::jsonb ELSE to_jsonb(p_notes) END,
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

-- ============================================
-- rls_auto_enable(): auto-RLS on new public tables (platform-managed)
-- Supabase hosted ships this EVENT TRIGGER function plus its ddl_command_end
-- event trigger already created by the platform; its job is to ENABLE RLS on
-- tables created later in schema public. CREATE EVENT TRIGGER requires
-- superuser and hosted `postgres` is not superuser, so this migration does NOT
-- create or replace the function/trigger (that would fail or fight the
-- platform). Direct EXECUTE is revoked below as defense in depth: an event
-- trigger function cannot be invoked directly by a user anyway, and RLS is
-- never disabled here. Absence of the function (plain PostgreSQL) is tolerated.
-- ============================================

DO $$
DECLARE
  f RECORD;
BEGIN
  SELECT p.oid, p.prosecdef, p.proconfig, pg_get_functiondef(p.oid) AS def
  INTO f
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'rls_auto_enable';

  IF f.oid IS NULL THEN
    RAISE NOTICE 'rls_auto_enable(): not present on this database; auto-RLS on new public tables is unavailable (expected outside Supabase hosted)';
    RETURN;
  END IF;

  EXECUTE 'REVOKE EXECUTE ON FUNCTION public.rls_auto_enable() FROM anon, authenticated, PUBLIC';

  IF NOT f.prosecdef THEN
    RAISE WARNING 'rls_auto_enable() is not SECURITY DEFINER; review its privileges';
  END IF;
  IF f.proconfig IS NULL OR NOT EXISTS (
    SELECT 1 FROM unnest(f.proconfig) AS c WHERE c = 'search_path=' OR c LIKE 'search_path=""%' OR c = 'search_path=pg_catalog'
  ) THEN
    RAISE WARNING 'rls_auto_enable() search_path is not pinned to an empty/safe path: %', f.proconfig;
  END IF;
  IF f.def ILIKE '%DISABLE ROW LEVEL SECURITY%' THEN
    RAISE WARNING 'rls_auto_enable() can DISABLE RLS; it must only enable it';
  END IF;
END $$;

REVOKE EXECUTE ON FUNCTION public.guard_membership_changes() FROM public, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.guard_review_status() FROM public, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.notifications_guard_update() FROM public, anon, authenticated;

-- ============================================
-- Ensure RLS is enabled on the 17 app tables only
-- ============================================

DO $$
DECLARE
  t text;
  app_tables constant text[] := ARRAY[
    'organizations', 'profiles', 'memberships', 'properties', 'stages', 'tags',
    'inspections', 'inspection_rooms', 'inspection_items', 'inspection_tags',
    'inspection_stage_history', 'inspection_route_history', 'inspection_reviews',
    'notification_configs', 'notifications', 'import_batches', 'audit_logs'
  ];
BEGIN
  FOREACH t IN ARRAY app_tables
  LOOP
    EXECUTE format('ALTER TABLE IF EXISTS public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
END $$;

-- ============================================
-- FINAL VERIFICATION
-- 1. every expected (table, policy) pair must exist
-- 2. no known legacy policy may remain
-- ============================================

DO $$
DECLARE
  expected_pairs constant text[][] := ARRAY[
    ARRAY['organizations', 'organizations_select_admin'],
    ARRAY['organizations', 'organizations_update_admin'],
    ARRAY['profiles', 'profiles_select_self'],
    ARRAY['profiles', 'profiles_select_org_members'],
    ARRAY['profiles', 'profiles_update_self'],
    ARRAY['memberships', 'memberships_select_own'],
    ARRAY['memberships', 'memberships_select_admin'],
    ARRAY['memberships', 'memberships_insert_admin'],
    ARRAY['memberships', 'memberships_update_admin'],
    ARRAY['memberships', 'memberships_delete_admin'],
    ARRAY['properties', 'properties_select_org'],
    ARRAY['properties', 'properties_insert_admin'],
    ARRAY['properties', 'properties_update_admin'],
    ARRAY['properties', 'properties_delete_admin'],
    ARRAY['stages', 'stages_select_org'],
    ARRAY['stages', 'stages_insert_admin'],
    ARRAY['stages', 'stages_update_admin'],
    ARRAY['stages', 'stages_delete_admin'],
    ARRAY['tags', 'tags_select_org'],
    ARRAY['tags', 'tags_insert_admin'],
    ARRAY['tags', 'tags_update_admin'],
    ARRAY['tags', 'tags_delete_admin'],
    ARRAY['inspections', 'inspections_select_org'],
    ARRAY['inspections', 'inspections_insert_vistoriador'],
    ARRAY['inspections', 'inspections_insert_admin'],
    ARRAY['inspections', 'inspections_update_vistoriador'],
    ARRAY['inspections', 'inspections_update_admin'],
    ARRAY['inspections', 'inspections_delete_admin'],
    ARRAY['inspection_rooms', 'inspection_rooms_select_org'],
    ARRAY['inspection_rooms', 'inspection_rooms_insert_vistoriador'],
    ARRAY['inspection_rooms', 'inspection_rooms_insert_admin'],
    ARRAY['inspection_rooms', 'inspection_rooms_update_vistoriador'],
    ARRAY['inspection_rooms', 'inspection_rooms_update_admin'],
    ARRAY['inspection_rooms', 'inspection_rooms_delete_admin'],
    ARRAY['inspection_items', 'inspection_items_select_org'],
    ARRAY['inspection_items', 'inspection_items_insert_vistoriador'],
    ARRAY['inspection_items', 'inspection_items_insert_admin'],
    ARRAY['inspection_items', 'inspection_items_update_vistoriador'],
    ARRAY['inspection_items', 'inspection_items_update_admin'],
    ARRAY['inspection_items', 'inspection_items_delete_admin'],
    ARRAY['inspection_tags', 'inspection_tags_select_org'],
    ARRAY['inspection_tags', 'inspection_tags_insert_vistoriador'],
    ARRAY['inspection_tags', 'inspection_tags_insert_admin'],
    ARRAY['inspection_tags', 'inspection_tags_update_vistoriador'],
    ARRAY['inspection_tags', 'inspection_tags_update_admin'],
    ARRAY['inspection_tags', 'inspection_tags_delete_vistoriador'],
    ARRAY['inspection_tags', 'inspection_tags_delete_admin'],
    ARRAY['inspection_stage_history', 'inspection_stage_history_select_org'],
    ARRAY['inspection_stage_history', 'inspection_stage_history_insert_vistoriador'],
    ARRAY['inspection_stage_history', 'inspection_stage_history_insert_admin'],
    ARRAY['inspection_route_history', 'inspection_route_history_select_org'],
    ARRAY['inspection_route_history', 'inspection_route_history_insert_vistoriador'],
    ARRAY['inspection_route_history', 'inspection_route_history_insert_admin'],
    ARRAY['inspection_reviews', 'inspection_reviews_select_org'],
    ARRAY['notification_configs', 'notification_configs_select_org'],
    ARRAY['notification_configs', 'notification_configs_insert_admin'],
    ARRAY['notification_configs', 'notification_configs_update_admin'],
    ARRAY['notification_configs', 'notification_configs_delete_admin'],
    ARRAY['notifications', 'notifications_select_own'],
    ARRAY['notifications', 'notifications_insert_own'],
    ARRAY['notifications', 'notifications_update_read_only'],
    ARRAY['import_batches', 'import_batches_select_org'],
    ARRAY['import_batches', 'import_batches_insert_admin'],
    ARRAY['import_batches', 'import_batches_update_admin'],
    ARRAY['import_batches', 'import_batches_delete_admin'],
    ARRAY['audit_logs', 'audit_logs_select_admin']
  ];
  legacy_pairs constant text[][] := ARRAY[
    ARRAY['organizations', 'organizations_select_own'],
    ARRAY['organizations', 'organizations_insert_admin'],
    ARRAY['profiles', 'profiles_select_own'],
    ARRAY['profiles', 'profiles_update_own'],
    ARRAY['properties', 'properties_insert_org'],
    ARRAY['properties', 'properties_update_org'],
    ARRAY['properties', 'properties_delete_org'],
    ARRAY['stages', 'stages_insert_org'],
    ARRAY['stages', 'stages_update_org'],
    ARRAY['tags', 'tags_insert_org'],
    ARRAY['tags', 'tags_update_org'],
    ARRAY['inspections', 'inspections_insert_own'],
    ARRAY['inspections', 'inspections_update_own'],
    ARRAY['inspections', 'inspections_delete_own'],
    ARRAY['inspection_rooms', 'inspection_rooms_insert_org'],
    ARRAY['inspection_rooms', 'inspection_rooms_update_org'],
    ARRAY['inspection_items', 'inspection_items_insert_org'],
    ARRAY['inspection_items', 'inspection_items_update_org'],
    ARRAY['inspection_tags', 'inspection_tags_insert_org'],
    ARRAY['inspection_tags', 'inspection_tags_update_org'],
    ARRAY['inspection_reviews', 'inspection_reviews_insert_reviewer'],
    ARRAY['notifications', 'notifications_update_own'],
    ARRAY['audit_logs', 'audit_logs_select_org']
  ];
  missing text := '';
  leftovers text := '';
  p text[];
BEGIN
  FOREACH p SLICE 1 IN ARRAY expected_pairs
  LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_policies
      WHERE schemaname = 'public' AND tablename = p[1] AND policyname = p[2]
    ) THEN
      missing := missing || p[1] || '.' || p[2] || ', ';
    END IF;
  END LOOP;

  FOREACH p SLICE 1 IN ARRAY legacy_pairs
  LOOP
    IF EXISTS (
      SELECT 1 FROM pg_policies
      WHERE schemaname = 'public' AND tablename = p[1] AND policyname = p[2]
    ) THEN
      leftovers := leftovers || p[1] || '.' || p[2] || ', ';
    END IF;
  END LOOP;

  IF missing <> '' THEN
    RAISE EXCEPTION 'Missing expected policies: %', rtrim(missing, ', ');
  END IF;
  IF leftovers <> '' THEN
    RAISE EXCEPTION 'Legacy policies still present: %', rtrim(leftovers, ', ');
  END IF;
END $$;