-- Disposable hypothesis: avoid generic plan reuse between targeted and event reads.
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
CREATE TEMP TABLE r42_plan_before ON COMMIT DROP AS
SELECT to_jsonb(p)-'proconfig' AS attributes
FROM pg_catalog.pg_proc p
WHERE p.oid='sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)'::regprocedure;
-- Migration 70 already grants postgres SET TRUE, INHERIT FALSE.
-- Execute as existing owner, then restore the original installer role.
SET LOCAL ROLE sct_financial_snapshot_executor;
ALTER FUNCTION sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)
  SET plan_cache_mode = 'force_custom_plan';
RESET ROLE;
DO $verify$
BEGIN
  IF current_user<>'postgres' OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p CROSS JOIN pg_temp.r42_plan_before b
    WHERE p.oid='sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)'::regprocedure
      AND (to_jsonb(p)-'proconfig')=b.attributes
      AND p.proconfig=ARRAY['search_path=""','plan_cache_mode=force_custom_plan']::text[]
  ) THEN RAISE EXCEPTION 'R42_PLAN_UNSAFE_DELTA'; END IF;
END;
$verify$;
COMMIT;
\echo PASS: R4.2-C2M.1 scoped custom plan candidate exact non-config catalog identity
