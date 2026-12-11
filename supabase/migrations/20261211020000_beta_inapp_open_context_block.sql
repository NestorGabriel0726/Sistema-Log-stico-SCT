-- Beta in-app-only successor: fail-closed open_notification_device_context.
-- Prior 76 migrations remain byte-intact. Re-asserts _impl REVOKE and FID/enrollment
-- fail-closed posture. close/clear/session revoke paths stay available for logout cleanup.
-- Disposable CI may flip device_register_enabled; defaults stay fail-closed.

ALTER FUNCTION public.open_notification_device_context(uuid)
 RENAME TO open_notification_device_context_impl;
CREATE FUNCTION public.open_notification_device_context(p_congregation_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
 IF NOT coalesce((SELECT device_register_enabled FROM sct_push_private.beta_policy WHERE singleton), false) THEN
  RAISE EXCEPTION 'PUSH_DISABLED' USING ERRCODE = 'P0001';
 END IF;
 RETURN public.open_notification_device_context_impl(p_congregation_id);
END;
$$;
REVOKE ALL ON FUNCTION public.open_notification_device_context(uuid)
 FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.open_notification_device_context(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.open_notification_device_context_impl(uuid)
 FROM PUBLIC, anon, authenticated, service_role;

-- Re-assert renamed _impl paths remain non-executable by client roles.
REVOKE ALL ON FUNCTION public.register_notification_device_impl(uuid, bigint, bigint, text, text)
 FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.begin_notification_device_proof_impl(uuid, bigint, bigint, text, text)
 FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.select_secure_notification_device_context_impl(uuid, bigint, bigint)
 FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_notification_device_consent_impl(uuid, bigint, bigint, boolean)
 FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.complete_notification_device_proof_impl(uuid, bigint, bigint, uuid, text)
 FROM PUBLIC, anon, authenticated, service_role;

-- FID / enrollment remain fail-closed for Beta operational defaults.
DELETE FROM sct_fid_private.allowlist;
UPDATE sct_fid_private.control SET enabled = false WHERE singleton;
UPDATE sct_push_private.worker_control
 SET circuit_open = true, opened_at = pg_catalog.clock_timestamp(), run_id = NULL, run_until = NULL
 WHERE singleton AND NOT circuit_open;
