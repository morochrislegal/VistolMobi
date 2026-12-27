-- VistoImobi Axis Enum Values — Separate Migration for Safe Enum Extension
-- Migration: 20261214232500_vistoimobi_axis_values
-- Adds enum values required by the app BEFORE they are used in 233000.
-- PostgreSQL requires ALTER TYPE ADD VALUE to commit before the new values
-- can be used in DEFAULT expressions or column definitions in the same transaction.
-- This migration runs first (timestamp 232500 < 233000) and commits independently.
-- IF NOT EXISTS keeps it re-runnable; a real failure must surface, so there are no
-- exception handlers swallowing errors here.

ALTER TYPE public.inspection_axis ADD VALUE IF NOT EXISTS 'normal';
ALTER TYPE public.inspection_axis ADD VALUE IF NOT EXISTS 'juridico';
ALTER TYPE public.inspection_axis ADD VALUE IF NOT EXISTS 'manutencao';
