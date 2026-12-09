-- Real pg_cron catalog; disposable fixture only, rolled back.
BEGIN;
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
END;
$guard$;
SELECT cron.schedule('sct-r42-retention-control','0 0 1 1 *','SELECT 1') AS control_id \gset
INSERT INTO cron.job_run_details(jobid,database,username,command,status,return_message,start_time,end_time)
SELECT j.jobid,j.database,j.username,j.command,
  CASE WHEN n=2001 THEN 'failed' ELSE 'succeeded' END,
  'R42_C2M_FIXTURE',now()-interval '9 days',now()-interval '8 days'
FROM cron.job j CROSS JOIN generate_series(1,2001) n
WHERE j.jobname='sct-r42-disposable-purge' AND j.username='postgres';
INSERT INTO cron.job_run_details(jobid,database,username,command,status,return_message,start_time,end_time)
SELECT j.jobid,j.database,j.username,j.command,x.status,'R42_C2M_PROTECTED',
  now()-interval '9 days',x.end_time
FROM cron.job j CROSS JOIN (VALUES
  ('succeeded',now()-interval '1 day'),
  ('running',now()-interval '8 days'),
  ('failed',NULL::timestamptz)) x(status,end_time)
WHERE j.jobname='sct-r42-disposable-purge' AND j.username='postgres';
INSERT INTO cron.job_run_details(jobid,database,username,command,status,return_message,start_time,end_time)
SELECT j.jobid,j.database,j.username,j.command,'succeeded','R42_C2M_CONTROL',
  now()-interval '9 days',now()-interval '8 days'
FROM cron.job j WHERE j.jobid=:control_id;
DO $before$
BEGIN
  IF (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_FIXTURE')<>2001
    OR (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_PROTECTED')<>3
    OR (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_CONTROL')<>1
  THEN RAISE EXCEPTION 'R42_RETENTION_FIXTURE'; END IF;
END;
$before$;
\ir r42_cron_retention_candidate.sql
DO $bounded$
BEGIN
  IF (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_FIXTURE')<>1
    OR (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_PROTECTED')<>3
    OR (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_CONTROL')<>1
  THEN RAISE EXCEPTION 'R42_RETENTION_BOUND'; END IF;
END;
$bounded$;
\ir r42_cron_retention_candidate.sql
DO $done$
BEGIN
  IF (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_FIXTURE')<>0
    OR (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_PROTECTED')<>3
    OR (SELECT count(*) FROM cron.job_run_details WHERE return_message='R42_C2M_CONTROL')<>1
  THEN RAISE EXCEPTION 'R42_RETENTION_SCOPE'; END IF;
END;
$done$;
ROLLBACK;
DO $cleanup$
BEGIN
  IF EXISTS (SELECT 1 FROM cron.job_run_details WHERE return_message IN
      ('R42_C2M_FIXTURE','R42_C2M_PROTECTED','R42_C2M_CONTROL'))
    OR EXISTS (SELECT 1 FROM cron.job WHERE jobname='sct-r42-retention-control')
  THEN RAISE EXCEPTION 'R42_RETENTION_RESIDUE'; END IF;
END;
$cleanup$;
\echo PASS: R4.2-C2M bounded 2000-run retention terminal-only exact job scope protected history and rollback
