-- Versioned R4.2 operational SQL. Not a migration or authorization to execute.
-- Future owner-only retention; never run against hosted databases during R4.2.
-- SELECT and DELETE suffice. FOR UPDATE would require an unnecessary UPDATE grant.
-- Recheck terminal status, cutoff and exact job at deletion; overlapping runs
-- may delete fewer rows, never more than the 2000 selected for this statement.
WITH victims AS MATERIALIZED (
  SELECT d.runid
  FROM cron.job_run_details d
  JOIN cron.job j ON j.jobid=d.jobid AND j.username=d.username
    AND j.database=d.database AND j.command=d.command
  WHERE current_user='postgres' AND current_database()='postgres'
    AND j.username='postgres' AND j.database='postgres'
    AND j.jobname IN ('sct-r42-financial-purge','sct-r42-financial-history-retention')
    AND d.status IN ('succeeded','failed')
    AND d.end_time < pg_catalog.now()-interval '7 days'
  ORDER BY d.end_time,d.runid
  LIMIT 2000
), deleted AS (
  DELETE FROM cron.job_run_details d USING victims v
  WHERE d.runid=v.runid
    AND d.username=current_user AND d.database=current_database()
    AND d.status IN ('succeeded','failed')
    AND d.end_time < pg_catalog.now()-interval '7 days'
    AND EXISTS (SELECT 1 FROM cron.job j WHERE j.jobid=d.jobid
      AND j.username=d.username AND j.database=d.database AND j.command=d.command
      AND j.jobname IN ('sct-r42-financial-purge','sct-r42-financial-history-retention'))
  RETURNING d.runid
)
SELECT pg_catalog.count(*) AS removed FROM deleted;
