-- Validate the exact versioned operational retention SQL using reserved names
-- in a rollback-only transaction. Existing disposable scheduler remains active.
BEGIN;
DO $native$
BEGIN
  IF session_user<>'supabase_admin' OR current_user<>'supabase_admin'
    OR inet_server_addr() IS NOT NULL OR current_database()<>'postgres'
  THEN RAISE EXCEPTION 'R42_RETENTION_NATIVE_CONTEXT'; END IF;
END;
$native$;
SET LOCAL ROLE postgres;
DO $guard$
BEGIN
  IF current_user<>'postgres' OR current_database()<>'postgres'
    OR NOT EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations WHERE version='20261209212729')
    OR NOT EXISTS (
      SELECT 1 FROM cron.job j JOIN cron.job_run_details d ON d.jobid=j.jobid
      WHERE j.jobname='sct-r42-disposable-purge' AND j.username='postgres'
        AND j.database='postgres' AND j.active AND d.status='succeeded')
    OR EXISTS (SELECT 1 FROM cron.job WHERE jobname IN
      ('sct-r42-financial-purge','sct-r42-financial-history-retention','sct-r42-retention-control'))
  THEN RAISE EXCEPTION 'R42_RETENTION_CONTEXT'; END IF;
  IF NOT pg_catalog.has_table_privilege(current_user,'cron.job_run_details','SELECT')
    OR NOT pg_catalog.has_table_privilege(current_user,'cron.job_run_details','DELETE')
  THEN RAISE EXCEPTION 'R42_RETENTION_OWNER_ACL'; END IF;
END;
$guard$;
\echo R42_RETENTION_OWNER_CONTEXT_OK
SELECT cron.schedule('sct-r42-retention-control','0 0 1 1 *','SELECT 1') AS control_id \gset
SELECT cron.schedule('sct-r42-financial-purge','0 0 1 1 *','SELECT sct_financial_snapshot_private.purge_stale()') AS purge_id \gset
-- Synthetic terminal history for both reserved names; no job can run before rollback.
SELECT cron.schedule('sct-r42-financial-history-retention','0 0 1 1 *','SELECT 1') AS retention_id \gset
RESET ROLE;
\echo R42_RETENTION_FIXTURE_ADMIN
INSERT INTO cron.job_run_details(jobid,database,username,command,status,return_message,start_time,end_time)
SELECT j.jobid,j.database,j.username,j.command,
  CASE WHEN n=2001 THEN 'failed' ELSE 'succeeded' END,
  'R42_C2M_FIXTURE',now()-interval '9 days',now()-interval '8 days'
FROM cron.job j CROSS JOIN generate_series(1,2001) n
WHERE j.jobid=CASE WHEN n<=1000 THEN :purge_id ELSE :retention_id END AND j.username='postgres';
INSERT INTO cron.job_run_details(jobid,database,username,command,status,return_message,start_time,end_time)
SELECT j.jobid,j.database,j.username,j.command,x.status,'R42_C2M_PROTECTED',
  now()-interval '9 days',x.end_time
FROM cron.job j CROSS JOIN (VALUES
  ('succeeded',now()-interval '1 day'),
  ('running',now()-interval '8 days'),
  ('failed',NULL::timestamptz)) x(status,end_time)
WHERE j.jobid=:purge_id AND j.username='postgres';
INSERT INTO cron.job_run_details(jobid,database,username,command,status,return_message,start_time,end_time)
SELECT j.jobid,j.database,j.username,j.command,'succeeded','R42_C2M_CONTROL',
  now()-interval '9 days',now()-interval '8 days'
FROM cron.job j WHERE j.jobid=:control_id OR j.jobname='sct-r42-disposable-purge';
SET LOCAL ROLE postgres;
\echo R42_RETENTION_FIXTURE_INSERTED
DO $before$
BEGIN
  IF (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_FIXTURE')<>2001
    OR (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_PROTECTED')<>3
    OR (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_CONTROL')<>2
  THEN RAISE EXCEPTION 'R42_RETENTION_FIXTURE'; END IF;
END;
$before$;
\echo R42_RETENTION_OWNER_DELETE_FIRST
\ir r42_financial_history_retention.sql
DO $bounded$
BEGIN
  IF (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_FIXTURE')<>1
    OR (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_PROTECTED')<>3
    OR (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_CONTROL')<>2
  THEN RAISE EXCEPTION 'R42_RETENTION_BOUND'; END IF;
END;
$bounded$;
\echo R42_RETENTION_OWNER_DELETE_SECOND
\ir r42_financial_history_retention.sql
DO $done$
BEGIN
  IF (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_FIXTURE')<>0
    OR (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_PROTECTED')<>3
    OR (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_CONTROL')<>2
  THEN RAISE EXCEPTION 'R42_RETENTION_SCOPE'; END IF;
END;
$done$;
ROLLBACK;
SET ROLE postgres;
DO $cleanup$
BEGIN
  IF EXISTS (SELECT 1 FROM cron.job_run_details WHERE return_message IN
      ('R42_C2M_FIXTURE','R42_C2M_PROTECTED','R42_C2M_CONTROL'))
    OR EXISTS (SELECT 1 FROM cron.job WHERE jobname IN ('sct-r42-retention-control','sct-r42-financial-purge','sct-r42-financial-history-retention'))
  THEN RAISE EXCEPTION 'R42_RETENTION_RESIDUE'; END IF;
END;
$cleanup$;
RESET ROLE;
\echo PASS: R4.2-C2N exact versioned operational retention both reserved jobs disposable exclusion protected history and rollback
