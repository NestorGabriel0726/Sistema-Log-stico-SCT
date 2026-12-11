-- Beta in-app-only successor: gate outbox expansion while Push is suspended.
-- Prior 77 migrations remain byte-intact. Pending outbox history is preserved
-- (no destructive delete); expand_one/expand_batch return 0 without mutating
-- outbox state when push_enqueue_enabled is false. Disposable CI may flip the
-- policy flag; defaults stay fail-closed.

CREATE OR REPLACE FUNCTION sct_push_private.expand_one(p_notification_id uuid) RETURNS integer
LANGUAGE plpgsql SET search_path='' AS $$
DECLARE r sct_push_private.outbox%ROWTYPE; inserted integer;
BEGIN
 IF NOT coalesce((SELECT push_enqueue_enabled FROM sct_push_private.beta_policy WHERE singleton), false) THEN
  RETURN 0;
 END IF;
 SELECT * INTO r FROM sct_push_private.outbox WHERE notification_id=p_notification_id FOR UPDATE;
 IF NOT FOUND OR r.state<>'pending' THEN RETURN 0; END IF;
 IF r.expires_at<=pg_catalog.clock_timestamp() THEN
  UPDATE sct_push_private.outbox SET state='expired',resolved_at=pg_catalog.clock_timestamp() WHERE notification_id=p_notification_id;
  RETURN 0;
 END IF;
 IF NOT sct_push_private.notice_eligible(p_notification_id) THEN
  UPDATE sct_push_private.outbox SET state='suppressed',resolved_at=pg_catalog.clock_timestamp() WHERE notification_id=p_notification_id;
  RETURN 0;
 END IF;
 INSERT INTO sct_push_private.jobs(notification_id,device_id,session_id,user_id,congregation_id,generation,revision,
  proof_id,platform,available_at,expires_at)
 SELECT n.id,b.device_id,b.session_id,b.user_id,b.congregation_id,b.generation,b.revision,
  b.proof_id,b.platform,pg_catalog.clock_timestamp(),r.expires_at
 FROM public.notifications n
 JOIN sct_device_private.simulated_verified_bindings b
 ON b.user_id=n.recipient_user_id AND b.congregation_id=n.congregation_id
 JOIN sct_device_private.proven_simulated p ON p.session_id=b.session_id AND p.proof_id=b.proof_id
 JOIN sct_device_private.proof_consent c ON c.session_id=b.session_id
 WHERE n.id=p_notification_id AND p.verified_at<=n.created_at AND c.granted_at<=n.created_at
 AND sct_push_private.notice_eligible(n.id)
 ON CONFLICT(notification_id,device_id) DO NOTHING;
 GET DIAGNOSTICS inserted=ROW_COUNT;
 UPDATE sct_push_private.outbox SET state=CASE WHEN inserted>0 THEN 'expanded' ELSE 'suppressed' END,
  resolved_at=pg_catalog.clock_timestamp() WHERE notification_id=p_notification_id;
 RETURN inserted;
END; $$;

CREATE OR REPLACE FUNCTION sct_push_private.expand_batch(p_limit integer DEFAULT 50) RETURNS integer
LANGUAGE plpgsql SET search_path='' AS $$
DECLARE r record; total integer:=0;
BEGIN
 IF NOT coalesce((SELECT push_enqueue_enabled FROM sct_push_private.beta_policy WHERE singleton), false) THEN
  RETURN 0;
 END IF;
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'INVALID_OUTBOX_LIMIT' USING ERRCODE='22023'; END IF;
 FOR r IN SELECT notification_id FROM sct_push_private.outbox WHERE state='pending'
  ORDER BY created_at,notification_id LIMIT p_limit FOR UPDATE SKIP LOCKED
 LOOP total:=total+sct_push_private.expand_one(r.notification_id); END LOOP;
 RETURN total;
END; $$;

-- Reaffirm fail-closed operational defaults without wiping historical outbox.
UPDATE sct_push_private.worker_control
 SET circuit_open = true, opened_at = pg_catalog.clock_timestamp(), run_id = NULL, run_until = NULL
 WHERE singleton AND NOT circuit_open;
DELETE FROM sct_fid_private.allowlist;
UPDATE sct_fid_private.control SET enabled = false WHERE singleton;
