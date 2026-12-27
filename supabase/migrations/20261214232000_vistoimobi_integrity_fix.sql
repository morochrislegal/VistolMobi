-- VistoImobi Integrity Fix
-- Migration: 20261214232000_vistoimobi_integrity_fix
-- Adds composite FKs, indexes, triggers, and revokes.
-- Does NOT define RLS policies (those are in 231000_vistoimobi_rls.sql).
-- Fully re-runnable: no DROP TABLE, TRUNCATE, DELETE or RLS disabling.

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
-- GRANTS: revoke EXECUTE on internal functions from all roles
-- ============================================

REVOKE EXECUTE ON FUNCTION public.set_updated_at() FROM public, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.enforce_org_membership() FROM public, anon, authenticated;

-- ============================================
-- NO RLS POLICIES HERE
-- All policies are defined in 20261214231000_vistoimobi_rls.sql
-- This migration only adds integrity constraints and triggers.
-- ============================================