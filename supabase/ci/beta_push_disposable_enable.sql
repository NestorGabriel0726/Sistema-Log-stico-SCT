-- Controlled disposable only: temporarily enable Push enqueue + device RPCs for historical suites.
UPDATE sct_push_private.beta_policy
 SET push_enqueue_enabled = true, device_register_enabled = true
 WHERE singleton;
UPDATE sct_push_private.worker_control
 SET circuit_open = false, opened_at = NULL
 WHERE singleton AND circuit_open;
