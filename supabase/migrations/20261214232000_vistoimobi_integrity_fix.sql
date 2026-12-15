-- VistoImobi Integrity Fix Migration
-- Migration: 20261214232000_vistoimobi_integrity_fix
-- Corrective statements to bring the already-applied database to the final schema.
-- Fully idempotent: safe to run on fresh or current database.

-- ============================================
-- ENUMS (duplicate-safe)
-- ============================================

DO $$ BEGIN
  CREATE TYPE public.inspection_status AS ENUM ('rascunho', 'em_andamento', 'concluida', 'cancelada');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- ============================================
-- TRIGGER FUNCTION: set_updated_at() -> SECURITY INVOKER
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
-- TRIGGER FUNCTION: enforce_org_membership()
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
-- ADD organization_id to child tables that lack it
-- ============================================

ALTER TABLE public.inspection_tags
  ADD COLUMN IF NOT EXISTS organization_id uuid
  REFERENCES public.organizations(id) ON DELETE CASCADE;

ALTER TABLE public.inspection_rooms
  ADD COLUMN IF NOT EXISTS organization_id uuid
  REFERENCES public.organizations(id) ON DELETE CASCADE;

ALTER TABLE public.inspection_items
  ADD COLUMN IF NOT EXISTS organization_id uuid
  REFERENCES public.organizations(id) ON DELETE CASCADE;

ALTER TABLE public.inspection_stage_history
  ADD COLUMN IF NOT EXISTS organization_id uuid
  REFERENCES public.organizations(id) ON DELETE CASCADE;

ALTER TABLE public.inspection_route_history
  ADD COLUMN IF NOT EXISTS organization_id uuid
  REFERENCES public.organizations(id) ON DELETE CASCADE;

ALTER TABLE public.inspection_reviews
  ADD COLUMN IF NOT EXISTS organization_id uuid
  REFERENCES public.organizations(id) ON DELETE CASCADE;

-- ============================================
-- BACKFILL organization_id from parent table relationships
-- ============================================

UPDATE public.inspection_tags it
SET organization_id = i.organization_id
FROM public.inspections i
WHERE it.inspection_id = i.id
  AND it.organization_id IS NULL;

UPDATE public.inspection_rooms ir
SET organization_id = i.organization_id
FROM public.inspections i
WHERE ir.inspection_id = i.id
  AND ir.organization_id IS NULL;

UPDATE public.inspection_items ii
SET organization_id = ir.organization_id
FROM public.inspection_rooms ir
WHERE ii.room_id = ir.id
  AND ii.organization_id IS NULL;

UPDATE public.inspection_stage_history ish
SET organization_id = i.organization_id
FROM public.inspections i
WHERE ish.inspection_id = i.id
  AND ish.organization_id IS NULL;

UPDATE public.inspection_route_history irh
SET organization_id = i.organization_id
FROM public.inspections i
WHERE irh.inspection_id = i.id
  AND irh.organization_id IS NULL;

UPDATE public.inspection_reviews ir
SET organization_id = i.organization_id
FROM public.inspections i
WHERE ir.inspection_id = i.id
  AND ir.organization_id IS NULL;

-- Make organization_id NOT NULL after backfill
ALTER TABLE public.inspection_tags ALTER COLUMN organization_id SET NOT NULL;
ALTER TABLE public.inspection_rooms ALTER COLUMN organization_id SET NOT NULL;
ALTER TABLE public.inspection_items ALTER COLUMN organization_id SET NOT NULL;
ALTER TABLE public.inspection_stage_history ALTER COLUMN organization_id SET NOT NULL;
ALTER TABLE public.inspection_route_history ALTER COLUMN organization_id SET NOT NULL;
ALTER TABLE public.inspection_reviews ALTER COLUMN organization_id SET NOT NULL;

-- ============================================
-- ADD UNIQUE (organization_id, id) on parent tables for composite FKs
-- ============================================

-- PostgreSQL não aceita ADD CONSTRAINT IF NOT EXISTS e DROP CONSTRAINT quebraria
-- as FKs compostas que dependem destas constraints. Criar apenas se ausente.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'memberships_org_id_unique') THEN
    ALTER TABLE public.memberships ADD CONSTRAINT memberships_org_id_unique UNIQUE (organization_id, id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'properties_org_id_unique') THEN
    ALTER TABLE public.properties ADD CONSTRAINT properties_org_id_unique UNIQUE (organization_id, id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'stages_org_id_unique') THEN
    ALTER TABLE public.stages ADD CONSTRAINT stages_org_id_unique UNIQUE (organization_id, id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'tags_org_id_unique') THEN
    ALTER TABLE public.tags ADD CONSTRAINT tags_org_id_unique UNIQUE (organization_id, id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'inspections_org_id_unique') THEN
    ALTER TABLE public.inspections ADD CONSTRAINT inspections_org_id_unique UNIQUE (organization_id, id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'inspection_rooms_org_id_unique') THEN
    ALTER TABLE public.inspection_rooms ADD CONSTRAINT inspection_rooms_org_id_unique UNIQUE (organization_id, id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'inspection_items_org_id_unique') THEN
    ALTER TABLE public.inspection_items ADD CONSTRAINT inspection_items_org_id_unique UNIQUE (organization_id, id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'import_batches_org_id_unique') THEN
    ALTER TABLE public.import_batches ADD CONSTRAINT import_batches_org_id_unique UNIQUE (organization_id, id);
  END IF;
END $$;

-- ============================================
-- REPLACE single-column FKs with composite FKs (org_id + ref)
-- ============================================

-- inspections.property_id
ALTER TABLE public.inspections
  DROP CONSTRAINT IF EXISTS inspections_property_id_fkey,
  ADD CONSTRAINT inspections_property_id_fkey
    FOREIGN KEY (organization_id, property_id)
    REFERENCES public.properties (organization_id, id) ON DELETE CASCADE;

-- inspections.stage_id
ALTER TABLE public.inspections
  DROP CONSTRAINT IF EXISTS inspections_stage_id_fkey,
  ADD CONSTRAINT inspections_stage_id_fkey
    FOREIGN KEY (organization_id, stage_id)
    REFERENCES public.stages (organization_id, id) ON DELETE SET NULL;

-- inspection_tags.inspection_id
ALTER TABLE public.inspection_tags
  DROP CONSTRAINT IF EXISTS inspection_tags_inspection_id_fkey,
  ADD CONSTRAINT inspection_tags_inspection_id_fkey
    FOREIGN KEY (organization_id, inspection_id)
    REFERENCES public.inspections (organization_id, id) ON DELETE CASCADE;

-- inspection_tags.tag_id
ALTER TABLE public.inspection_tags
  DROP CONSTRAINT IF EXISTS inspection_tags_tag_id_fkey,
  ADD CONSTRAINT inspection_tags_tag_id_fkey
    FOREIGN KEY (organization_id, tag_id)
    REFERENCES public.tags (organization_id, id) ON DELETE CASCADE;

-- inspection_rooms.inspection_id
ALTER TABLE public.inspection_rooms
  DROP CONSTRAINT IF EXISTS inspection_rooms_inspection_id_fkey,
  ADD CONSTRAINT inspection_rooms_inspection_id_fkey
    FOREIGN KEY (organization_id, inspection_id)
    REFERENCES public.inspections (organization_id, id) ON DELETE CASCADE;

-- inspection_items.room_id
ALTER TABLE public.inspection_items
  DROP CONSTRAINT IF EXISTS inspection_items_room_id_fkey,
  ADD CONSTRAINT inspection_items_room_id_fkey
    FOREIGN KEY (organization_id, room_id)
    REFERENCES public.inspection_rooms (organization_id, id) ON DELETE CASCADE;

-- inspection_stage_history.inspection_id
ALTER TABLE public.inspection_stage_history
  DROP CONSTRAINT IF EXISTS inspection_stage_history_inspection_id_fkey,
  ADD CONSTRAINT inspection_stage_history_inspection_id_fkey
    FOREIGN KEY (organization_id, inspection_id)
    REFERENCES public.inspections (organization_id, id) ON DELETE CASCADE;

-- inspection_stage_history.from_stage_id
ALTER TABLE public.inspection_stage_history
  DROP CONSTRAINT IF EXISTS inspection_stage_history_from_stage_id_fkey,
  ADD CONSTRAINT inspection_stage_history_from_stage_id_fkey
    FOREIGN KEY (organization_id, from_stage_id)
    REFERENCES public.stages (organization_id, id) ON DELETE SET NULL;

-- inspection_stage_history.to_stage_id
ALTER TABLE public.inspection_stage_history
  DROP CONSTRAINT IF EXISTS inspection_stage_history_to_stage_id_fkey,
  ADD CONSTRAINT inspection_stage_history_to_stage_id_fkey
    FOREIGN KEY (organization_id, to_stage_id)
    REFERENCES public.stages (organization_id, id) ON DELETE CASCADE;

-- inspection_route_history.inspection_id
ALTER TABLE public.inspection_route_history
  DROP CONSTRAINT IF EXISTS inspection_route_history_inspection_id_fkey,
  ADD CONSTRAINT inspection_route_history_inspection_id_fkey
    FOREIGN KEY (organization_id, inspection_id)
    REFERENCES public.inspections (organization_id, id) ON DELETE CASCADE;

-- inspection_reviews.inspection_id
ALTER TABLE public.inspection_reviews
  DROP CONSTRAINT IF EXISTS inspection_reviews_inspection_id_fkey,
  ADD CONSTRAINT inspection_reviews_inspection_id_fkey
    FOREIGN KEY (organization_id, inspection_id)
    REFERENCES public.inspections (organization_id, id) ON DELETE CASCADE;

-- ============================================
-- FIX inspections table: status type, add review_status, assigned_to
-- ============================================

-- Add inspection_status column with correct type
ALTER TABLE public.inspections
  ADD COLUMN IF NOT EXISTS inspection_status public.inspection_status;

-- Copy old status to new column if it exists (mapping old app_role values)
UPDATE public.inspections
SET inspection_status = CASE status
  WHEN 'admin' THEN 'rascunho'
  WHEN 'vistoriador' THEN 'em_andamento'
  WHEN 'revisor' THEN 'concluida'
  ELSE 'rascunho'
END
WHERE inspection_status IS NULL;

-- Set default and make NOT NULL
ALTER TABLE public.inspections
  ALTER COLUMN inspection_status SET DEFAULT 'rascunho',
  ALTER COLUMN inspection_status SET NOT NULL;

-- Drop old status column and rename inspection_status to status
ALTER TABLE public.inspections DROP COLUMN IF EXISTS status;
ALTER TABLE public.inspections RENAME COLUMN inspection_status TO status;

-- Add review_status
ALTER TABLE public.inspections
  ADD COLUMN IF NOT EXISTS review_status text NOT NULL DEFAULT 'pendente';

-- Add CHECK constraint for review_status
ALTER TABLE public.inspections
  DROP CONSTRAINT IF EXISTS inspections_review_status_check,
  ADD CONSTRAINT inspections_review_status_check
    CHECK (review_status IN ('pendente', 'aprovado', 'reprovado'));

-- Add assigned_to
ALTER TABLE public.inspections
  ADD COLUMN IF NOT EXISTS assigned_to uuid REFERENCES auth.users(id) ON DELETE SET NULL;

-- ============================================
-- ADD notifications.dedupe_key with UNIQUE constraint
-- ============================================

ALTER TABLE public.notifications
  ADD COLUMN IF NOT EXISTS dedupe_key text;

ALTER TABLE public.notifications
  DROP CONSTRAINT IF EXISTS notifications_org_dedupe_key_unique,
  ADD CONSTRAINT notifications_org_dedupe_key_unique UNIQUE (organization_id, dedupe_key);

-- ============================================
-- INDEXES for new columns and composite FKs
-- ============================================

CREATE INDEX IF NOT EXISTS idx_inspection_tags_organization_id ON public.inspection_tags (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspection_rooms_organization_id ON public.inspection_rooms (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspection_items_organization_id ON public.inspection_items (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspection_stage_history_organization_id ON public.inspection_stage_history (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspection_route_history_organization_id ON public.inspection_route_history (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspection_reviews_organization_id ON public.inspection_reviews (organization_id);
CREATE INDEX IF NOT EXISTS idx_inspections_assigned_to ON public.inspections (assigned_to);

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
-- GRANTS: revoke EXECUTE on set_updated_at and enforce_org_membership from all roles
-- ============================================

REVOKE EXECUTE ON FUNCTION public.set_updated_at() FROM public, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.enforce_org_membership() FROM public, anon, authenticated;

-- ============================================
-- RLS POLICIES: portable idempotent pattern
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
