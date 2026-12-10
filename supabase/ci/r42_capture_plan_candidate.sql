-- Verify the unchanged release baseline; JIT unavailable in the prior runtime.
-- No migration or hosted activation. No privilege/role membership changes.
BEGIN;
DO $check$
BEGIN
  IF current_user<>'postgres' OR current_database()<>'postgres'
    OR NOT EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations WHERE version='20261209212729')
    OR NOT pg_catalog.pg_has_role(current_user,'sct_financial_snapshot_executor','SET')
  THEN RAISE EXCEPTION 'R42_PLAN_CONTEXT'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_roles r ON r.oid=p.proowner
    WHERE p.oid='sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)'::regprocedure
      AND p.proconfig=ARRAY['search_path=""']::text[] AND p.prosecdef
      AND r.rolname='sct_financial_snapshot_executor'
      AND NOT r.rolcanlogin AND NOT r.rolbypassrls AND NOT r.rolsuper
  ) THEN RAISE EXCEPTION 'R42_PLAN_CATALOG_DRIFT'; END IF;
END;
$check$;
COMMIT;
\echo PASS: R4.2-C2M.4 unchanged baseline capture catalog identity
