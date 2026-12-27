-- import_batches was missing the updated_at column while the
-- trigger_set_updated_at BEFORE UPDATE trigger still references it
-- (NEW.updated_at), so every UPDATE on import_batches failed with
-- 42703: record "new" has no field "updated_at".  The column exists in
-- the core schema (20261214230000); this migration re-adds it idempotently
-- on databases where the table was created without it.
ALTER TABLE public.import_batches
  ADD COLUMN IF NOT EXISTS updated_at timestamptz NOT NULL DEFAULT now();
