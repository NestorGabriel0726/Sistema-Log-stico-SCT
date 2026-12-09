-- Disposable hypothesis: avoid generic plan reuse between targeted and event reads.
-- No migration or hosted activation. All SQL, ownership, ACL and RLS stay intact.
BEGIN;
DO $check$
DECLARE before_row jsonb; after_row jsonb; config text[];
BEGIN
  IF current_user<>'postgres' OR current_database()<>'postgres'
    OR NOT EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations WHERE version='20261209212729')
  THEN RAISE EXCEPTION 'R42_PLAN_CONTEXT'; END IF;
  SELECT to_jsonb(p)-'proconfig',p.proconfig INTO STRICT before_row,config
    FROM pg_catalog.pg_proc p
    WHERE p.oid='sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)'::regprocedure;
  IF config IS DISTINCT FROM ARRAY['search_path=""']::text[]
    OR (before_row->>'prosecdef')::boolean IS DISTINCT FROM true
    OR (SELECT rolname FROM pg_catalog.pg_roles WHERE oid=(before_row->>'proowner')::oid)
      IS DISTINCT FROM 'sct_financial_snapshot_executor'
  THEN RAISE EXCEPTION 'R42_PLAN_CATALOG_DRIFT'; END IF;
  ALTER FUNCTION sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)
    SET plan_cache_mode = 'force_custom_plan';
  SELECT to_jsonb(p)-'proconfig',p.proconfig INTO STRICT after_row,config
    FROM pg_catalog.pg_proc p
    WHERE p.oid='sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)'::regprocedure;
  IF before_row IS DISTINCT FROM after_row
    OR config IS DISTINCT FROM ARRAY['search_path=""','plan_cache_mode=force_custom_plan']::text[]
  THEN RAISE EXCEPTION 'R42_PLAN_UNSAFE_DELTA'; END IF;
END;
$check$;
COMMIT;
\echo PASS: R4.2-C2M.1 scoped custom plan candidate exact non-config catalog identity
