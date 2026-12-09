-- Bounded owner-only history retention. Disposable validation; no activation.
WITH victims AS MATERIALIZED (
  SELECT d.runid
  FROM cron.job_run_details d
  JOIN cron.job j ON j.jobid=d.jobid AND j.username=d.username
    AND j.database=d.database AND j.command=d.command
  WHERE current_user='postgres' AND current_database()='postgres'
    AND j.username='postgres' AND j.database='postgres'
    AND j.jobname IN ('sct-r42-disposable-purge',
      'sct-r42-financial-purge','sct-r42-financial-history-retention')
    AND d.status IN ('succeeded','failed')
    AND d.end_time < pg_catalog.now()-interval '7 days'
  ORDER BY d.end_time,d.runid
  LIMIT 2000
  FOR UPDATE OF d SKIP LOCKED
), deleted AS (
  DELETE FROM cron.job_run_details d USING victims v
  WHERE d.runid=v.runid RETURNING d.runid
)
SELECT pg_catalog.count(*) AS removed FROM deleted;
