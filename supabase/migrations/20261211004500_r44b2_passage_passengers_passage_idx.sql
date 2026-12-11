-- R4.4B2c follow-up: index supporting nest-loop LATERAL on
-- passage_passengers.passage_id. Homologated margin CAPTURE_PLAN under
-- always-LATERAL showed Seq Scan ×1205 loops / shared_hit↑ vs baseline
-- hash join; catalog has no index on passage_id (only PK id and UNIQUE
-- event_passenger_id). Payments LATERAL already has idx_payments_passage.
-- Equivalence: access path only; no RLS/auth/timeout/volume/finance change.
BEGIN;
DO $idx$
BEGIN
  IF current_user <> 'postgres' OR session_user <> 'postgres' OR current_database()<>'postgres'
    OR (SELECT count(*) FROM supabase_migrations.schema_migrations)<>74
    OR NOT EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations WHERE version='20261211001500')
    OR to_regclass('public.passage_passengers') IS NULL
  THEN RAISE EXCEPTION 'R44_PASSAGE_PASSENGERS_IDX_CONTEXT'; END IF;
  -- Refuse if an equivalent access path already exists (including PK/UNIQUE).
  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_index i
    JOIN pg_catalog.pg_class c ON c.oid=i.indrelid
    JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND c.relname='passage_passengers' AND i.indisvalid
      AND pg_catalog.pg_get_indexdef(i.indexrelid) ILIKE '%(passage_id)%'
  ) THEN RAISE EXCEPTION 'R44_PASSAGE_PASSENGERS_IDX_DRIFT'; END IF;
END;
$idx$;
CREATE INDEX idx_passage_passengers_passage
  ON public.passage_passengers (passage_id);
DO $check$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND c.relname='idx_passage_passengers_passage' AND c.relkind='i'
  ) THEN RAISE EXCEPTION 'R44_PASSAGE_PASSENGERS_IDX_MISSING'; END IF;
  RAISE NOTICE 'R44_PASSAGE_PASSENGERS_IDX_OK';
END;
$check$;
COMMIT;
