-- Disposable corrective candidate, not a migration or a test fallback.
-- Change only the capture function's local planning configuration.
BEGIN;
DO $guard$
DECLARE target oid := 'sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)'::regprocedure;
DECLARE before_row jsonb;
DECLARE after_row jsonb;
BEGIN
  IF current_user<>'postgres' OR session_user<>'postgres' OR current_database()<>'postgres'
    OR (SELECT count(*) FROM supabase_migrations.schema_migrations)<>79
    OR NOT pg_catalog.pg_has_role(current_user,'sct_financial_snapshot_executor','SET') THEN
    RAISE EXCEPTION 'R54_PLAN_CONTEXT';
  END IF;
  SELECT to_jsonb(p) INTO before_row FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_roles r ON r.oid=p.proowner
    WHERE p.oid=target AND p.proconfig=ARRAY['search_path=""']::text[]
      AND p.prosecdef AND r.rolname='sct_financial_snapshot_executor'
      AND NOT r.rolcanlogin AND NOT r.rolbypassrls AND NOT r.rolsuper;
  IF before_row IS NULL THEN RAISE EXCEPTION 'R54_PLAN_BASELINE_DRIFT'; END IF;
  EXECUTE 'SET LOCAL ROLE sct_financial_snapshot_executor';
  EXECUTE 'ALTER FUNCTION sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid) SET plan_cache_mode = force_generic_plan';
  EXECUTE 'RESET ROLE';
  SELECT to_jsonb(p) INTO after_row FROM pg_catalog.pg_proc p WHERE p.oid=target
    AND p.proconfig=ARRAY['search_path=""','plan_cache_mode=force_generic_plan']::text[];
  IF after_row IS NULL OR (after_row-'proconfig') IS DISTINCT FROM (before_row-'proconfig') THEN
    RAISE EXCEPTION 'R54_PLAN_CATALOG_DRIFT';
  END IF;
END;
$guard$;
COMMIT;
\echo PASS: R54 capture candidate scoped generic plan exact catalog except proconfig
