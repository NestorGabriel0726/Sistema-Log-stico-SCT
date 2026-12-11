-- Restore Beta fail-closed defaults after disposable Push suites.
UPDATE sct_push_private.beta_policy
 SET push_enqueue_enabled = false, device_register_enabled = false
 WHERE singleton;
UPDATE sct_push_private.worker_control
 SET circuit_open = true, opened_at = pg_catalog.clock_timestamp(), run_id = NULL, run_until = NULL
 WHERE singleton;
DELETE FROM sct_fid_private.allowlist;
UPDATE sct_fid_private.control SET enabled = false WHERE singleton;
