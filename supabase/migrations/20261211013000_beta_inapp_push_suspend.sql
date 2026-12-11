-- Beta in-app-only: suspend Push enqueue and device registration by default.
-- Preserves public.notifications internal triggers and revoke/logout/session RPCs.
-- Prior 75 migrations remain byte-intact; this file only adds a successor gate.
-- Controlled disposable CI may flip policy flags; defaults stay fail-closed.

CREATE TABLE sct_push_private.beta_policy (
 singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
 push_enqueue_enabled boolean NOT NULL DEFAULT false,
 device_register_enabled boolean NOT NULL DEFAULT false
);
INSERT INTO sct_push_private.beta_policy(singleton, push_enqueue_enabled, device_register_enabled)
 VALUES (true, false, false);
ALTER TABLE sct_push_private.beta_policy ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON sct_push_private.beta_policy FROM PUBLIC, anon, authenticated, service_role, sct_push_worker_simulated;

CREATE OR REPLACE FUNCTION sct_push_private.enqueue() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
 IF NOT coalesce((SELECT push_enqueue_enabled FROM sct_push_private.beta_policy WHERE singleton), false) THEN
  RETURN NEW;
 END IF;
 IF NEW.occurrence_key IS NOT NULL AND NEW.congregation_id IS NOT NULL THEN
  INSERT INTO sct_push_private.outbox(notification_id, created_at, expires_at)
  VALUES (NEW.id, NEW.created_at, NEW.created_at + interval '15 minutes')
  ON CONFLICT (notification_id) DO NOTHING;
 END IF;
 RETURN NEW;
END;
$$;

-- Keep trigger name; body is gated. Do not drop internal notification emitters.
DO $$
BEGIN
 IF NOT EXISTS (
   SELECT 1 FROM pg_trigger t
   JOIN pg_class c ON c.oid = t.tgrelid
   JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE t.tgname = 'r36c_enqueue_notification' AND n.nspname = 'public' AND c.relname = 'notifications'
 ) THEN
  CREATE TRIGGER r36c_enqueue_notification AFTER INSERT ON public.notifications
   FOR EACH ROW EXECUTE FUNCTION sct_push_private.enqueue();
 END IF;
END $$;

UPDATE sct_push_private.worker_control
 SET circuit_open = true, opened_at = pg_catalog.clock_timestamp(), run_id = NULL, run_until = NULL
 WHERE singleton;

DELETE FROM sct_fid_private.allowlist;
UPDATE sct_fid_private.control SET enabled = false WHERE singleton;

ALTER FUNCTION public.register_notification_device(uuid, bigint, bigint, text, text)
 RENAME TO register_notification_device_impl;
CREATE FUNCTION public.register_notification_device(p_congregation_id uuid, p_generation bigint,
 p_revision bigint, p_platform text, p_token text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
 IF NOT coalesce((SELECT device_register_enabled FROM sct_push_private.beta_policy WHERE singleton), false) THEN
  RAISE EXCEPTION 'PUSH_DISABLED' USING ERRCODE = 'P0001';
 END IF;
 RETURN public.register_notification_device_impl(p_congregation_id, p_generation, p_revision, p_platform, p_token);
END;
$$;
REVOKE ALL ON FUNCTION public.register_notification_device(uuid, bigint, bigint, text, text)
 FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.register_notification_device(uuid, bigint, bigint, text, text) TO authenticated;
REVOKE ALL ON FUNCTION public.register_notification_device_impl(uuid, bigint, bigint, text, text)
 FROM PUBLIC, anon, authenticated, service_role;

ALTER FUNCTION public.begin_notification_device_proof(uuid, bigint, bigint, text, text)
 RENAME TO begin_notification_device_proof_impl;
CREATE FUNCTION public.begin_notification_device_proof(p_congregation_id uuid, p_generation bigint,
 p_revision bigint, p_platform text, p_token text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
 IF NOT coalesce((SELECT device_register_enabled FROM sct_push_private.beta_policy WHERE singleton), false) THEN
  RAISE EXCEPTION 'PUSH_DISABLED' USING ERRCODE = 'P0001';
 END IF;
 RETURN public.begin_notification_device_proof_impl(p_congregation_id, p_generation, p_revision, p_platform, p_token);
END;
$$;
REVOKE ALL ON FUNCTION public.begin_notification_device_proof(uuid, bigint, bigint, text, text)
 FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.begin_notification_device_proof(uuid, bigint, bigint, text, text) TO authenticated;
REVOKE ALL ON FUNCTION public.begin_notification_device_proof_impl(uuid, bigint, bigint, text, text)
 FROM PUBLIC, anon, authenticated, service_role;

ALTER FUNCTION public.select_secure_notification_device_context(uuid, bigint, bigint)
 RENAME TO select_secure_notification_device_context_impl;
CREATE FUNCTION public.select_secure_notification_device_context(p_congregation_id uuid, p_generation bigint, p_revision bigint)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
 IF NOT coalesce((SELECT device_register_enabled FROM sct_push_private.beta_policy WHERE singleton), false) THEN
  RAISE EXCEPTION 'PUSH_DISABLED' USING ERRCODE = 'P0001';
 END IF;
 RETURN public.select_secure_notification_device_context_impl(p_congregation_id, p_generation, p_revision);
END;
$$;
REVOKE ALL ON FUNCTION public.select_secure_notification_device_context(uuid, bigint, bigint)
 FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.select_secure_notification_device_context(uuid, bigint, bigint) TO authenticated;
REVOKE ALL ON FUNCTION public.select_secure_notification_device_context_impl(uuid, bigint, bigint)
 FROM PUBLIC, anon, authenticated, service_role;

ALTER FUNCTION public.set_notification_device_consent(uuid, bigint, bigint, boolean)
 RENAME TO set_notification_device_consent_impl;
CREATE FUNCTION public.set_notification_device_consent(p_congregation_id uuid, p_generation bigint, p_revision bigint, p_granted boolean)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
 IF coalesce(p_granted, false) AND NOT coalesce((SELECT device_register_enabled FROM sct_push_private.beta_policy WHERE singleton), false) THEN
  RAISE EXCEPTION 'PUSH_DISABLED' USING ERRCODE = 'P0001';
 END IF;
 RETURN public.set_notification_device_consent_impl(p_congregation_id, p_generation, p_revision, p_granted);
END;
$$;
REVOKE ALL ON FUNCTION public.set_notification_device_consent(uuid, bigint, bigint, boolean)
 FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_notification_device_consent(uuid, bigint, bigint, boolean) TO authenticated;
REVOKE ALL ON FUNCTION public.set_notification_device_consent_impl(uuid, bigint, bigint, boolean)
 FROM PUBLIC, anon, authenticated, service_role;

ALTER FUNCTION public.complete_notification_device_proof(uuid, bigint, bigint, uuid, text)
 RENAME TO complete_notification_device_proof_impl;
CREATE FUNCTION public.complete_notification_device_proof(p_congregation_id uuid, p_generation bigint, p_revision bigint, p_challenge_id uuid, p_nonce text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
 IF NOT coalesce((SELECT device_register_enabled FROM sct_push_private.beta_policy WHERE singleton), false) THEN
  RAISE EXCEPTION 'PUSH_DISABLED' USING ERRCODE = 'P0001';
 END IF;
 RETURN public.complete_notification_device_proof_impl(p_congregation_id, p_generation, p_revision, p_challenge_id, p_nonce);
END;
$$;
REVOKE ALL ON FUNCTION public.complete_notification_device_proof(uuid, bigint, bigint, uuid, text)
 FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.complete_notification_device_proof(uuid, bigint, bigint, uuid, text) TO authenticated;
REVOKE ALL ON FUNCTION public.complete_notification_device_proof_impl(uuid, bigint, bigint, uuid, text)
 FROM PUBLIC, anon, authenticated, service_role;

-- close_notification_device_session / clear_secure_* / open_* session paths unchanged.
