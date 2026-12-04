-- R3.6-C: transaction-only outbox, simulated destinations exclusively.
-- No HTTP, scheduler, worker identity, external delivery or client API.
CREATE SCHEMA sct_push_private;
REVOKE ALL ON SCHEMA sct_push_private FROM PUBLIC,anon,authenticated,service_role;

CREATE TABLE sct_push_private.outbox (
 notification_id uuid PRIMARY KEY REFERENCES public.notifications(id) ON DELETE CASCADE,
 state text NOT NULL DEFAULT 'pending' CHECK(state IN ('pending','expanded','suppressed','expired')),
 created_at timestamptz NOT NULL,
 expires_at timestamptz NOT NULL,
 resolved_at timestamptz,
 CHECK(expires_at>created_at),
 CHECK((state='pending')=(resolved_at IS NULL))
);
CREATE INDEX r36c_root_pending ON sct_push_private.outbox(created_at,notification_id) WHERE state='pending';

CREATE TABLE sct_push_private.jobs (
 id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
 notification_id uuid NOT NULL REFERENCES sct_push_private.outbox(notification_id) ON DELETE CASCADE,
 device_id uuid NOT NULL, session_id uuid NOT NULL, user_id uuid NOT NULL, congregation_id uuid NOT NULL,
 generation bigint NOT NULL CHECK(generation>0), revision bigint NOT NULL CHECK(revision>=0),
 proof_id uuid NOT NULL,
 platform text NOT NULL CHECK(platform IN ('ANDROID','IOS','WEB','WINDOWS','MACOS')),
 transport text NOT NULL DEFAULT 'SIMULATED' CHECK(transport='SIMULATED'),
 state text NOT NULL DEFAULT 'pending' CHECK(state IN ('pending','leased','retry_wait','simulated_completed','suppressed','permanent_failure','expired','ambiguous')),
 attempt_count integer NOT NULL DEFAULT 0 CHECK(attempt_count BETWEEN 0 AND 5),
 available_at timestamptz NOT NULL,
 expires_at timestamptz NOT NULL,
 lease_id uuid, lease_until timestamptz, started_at timestamptz,
 resolved_at timestamptz,
 UNIQUE(notification_id,device_id),
 CHECK((state='leased' AND lease_id IS NOT NULL AND lease_until IS NOT NULL)
   OR (state<>'leased' AND lease_id IS NULL AND lease_until IS NULL AND started_at IS NULL)),
 CHECK((state IN ('simulated_completed','suppressed','permanent_failure','expired','ambiguous'))=(resolved_at IS NOT NULL))
);
CREATE INDEX r36c_claim ON sct_push_private.jobs(available_at,id) WHERE state IN ('pending','retry_wait');
CREATE INDEX r36c_leased ON sct_push_private.jobs(lease_until,id) WHERE state='leased';
CREATE INDEX r36c_expiry ON sct_push_private.jobs(expires_at,id) WHERE state IN ('pending','retry_wait','leased');
ALTER TABLE sct_push_private.outbox ENABLE ROW LEVEL SECURITY;
ALTER TABLE sct_push_private.jobs ENABLE ROW LEVEL SECURITY;

-- Existing notification INSERT and enqueue commit/rollback together.
-- No historical backfill; UPDATE (including read_at) never enqueues.
CREATE FUNCTION sct_push_private.enqueue() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NEW.occurrence_key IS NOT NULL AND NEW.congregation_id IS NOT NULL THEN
  INSERT INTO sct_push_private.outbox(notification_id,created_at,expires_at)
  VALUES(NEW.id,NEW.created_at,NEW.created_at+interval '15 minutes')
  ON CONFLICT(notification_id) DO NOTHING;
 END IF;
 RETURN NEW;
END; $$;
CREATE TRIGGER r36c_enqueue_notification AFTER INSERT ON public.notifications
 FOR EACH ROW EXECUTE FUNCTION sct_push_private.enqueue();

-- Use the R3.2 recipient predicate, not auth.uid() of a worker or a
-- newly invented permission matrix. No event navigation for archived events.
CREATE FUNCTION sct_push_private.notice_eligible(p_id uuid) RETURNS boolean
LANGUAGE sql VOLATILE SET search_path='' AS $$
 SELECT EXISTS(SELECT 1 FROM public.notifications n
 WHERE n.id=p_id AND n.occurrence_key IS NOT NULL AND n.congregation_id IS NOT NULL
 AND n.read_at IS NULL AND n.created_at<=pg_catalog.clock_timestamp()
 AND sct_notification_private.eligible(n.recipient_user_id,n.congregation_id,n.event_id,n.audience,n.scope_vehicle_ids)
 AND (n.audience='ACCESS' OR EXISTS(SELECT 1 FROM public.events e
    WHERE e.id=n.event_id AND e.congregation_id=n.congregation_id AND e.status<>'ARCHIVED')))
$$;

-- The R3.6-B projection verifies live session/membership, consent, proof,
-- generation and revision. Join proof metadata only, never decrypt tokens.
CREATE FUNCTION sct_push_private.job_eligible(p_id uuid) RETURNS boolean
LANGUAGE sql VOLATILE SET search_path='' AS $$
 SELECT EXISTS(SELECT 1 FROM sct_push_private.jobs j
 JOIN public.notifications n ON n.id=j.notification_id
 JOIN sct_device_private.simulated_verified_bindings b
 ON b.session_id=j.session_id AND b.device_id=j.device_id AND b.user_id=j.user_id
 AND b.congregation_id=j.congregation_id AND b.generation=j.generation AND b.revision=j.revision
 AND b.proof_id=j.proof_id AND b.platform=j.platform
 JOIN sct_device_private.proven_simulated p ON p.session_id=b.session_id AND p.proof_id=b.proof_id
 JOIN sct_device_private.proof_consent c ON c.session_id=b.session_id
 WHERE j.id=p_id AND j.transport='SIMULATED' AND j.expires_at>pg_catalog.clock_timestamp()
 AND n.recipient_user_id=j.user_id AND n.congregation_id=j.congregation_id
 AND p.verified_at<=n.created_at AND c.granted_at<=n.created_at
 AND sct_push_private.notice_eligible(n.id))
$$;

-- Expand only once; row lock serializes callers. A verified installation
-- registered after notification creation never receives an old job.
CREATE FUNCTION sct_push_private.expand_one(p_notification_id uuid) RETURNS integer
LANGUAGE plpgsql SET search_path='' AS $$
DECLARE r sct_push_private.outbox%ROWTYPE; inserted integer;
BEGIN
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

CREATE FUNCTION sct_push_private.expand_batch(p_limit integer DEFAULT 50) RETURNS integer
LANGUAGE plpgsql SET search_path='' AS $$
DECLARE r record; total integer:=0;
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'INVALID_OUTBOX_LIMIT' USING ERRCODE='22023'; END IF;
 FOR r IN SELECT notification_id FROM sct_push_private.outbox WHERE state='pending'
  ORDER BY created_at,notification_id LIMIT p_limit FOR UPDATE SKIP LOCKED
 LOOP total:=total+sct_push_private.expand_one(r.notification_id); END LOOP;
 RETURN total;
END; $$;

-- Bounded maintenance: expiry/revocation and crash recovery. Once the
-- attempt-start boundary is crossed, an abandoned lease is ambiguous,
-- never automatically retried. No network I/O in this migration.
CREATE FUNCTION sct_push_private.recover_jobs(p_limit integer DEFAULT 50,p_notification_id uuid DEFAULT NULL)
RETURNS integer LANGUAGE plpgsql SET search_path='' AS $$
DECLARE j sct_push_private.jobs%ROWTYPE; next_state text; total integer:=0;
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'INVALID_OUTBOX_LIMIT' USING ERRCODE='22023'; END IF;
 FOR j IN SELECT x.* FROM sct_push_private.jobs x WHERE x.state IN ('pending','retry_wait','leased')
  AND (p_notification_id IS NULL OR x.notification_id=p_notification_id)
  AND (x.expires_at<=pg_catalog.clock_timestamp() OR (x.state='leased' AND x.lease_until<=pg_catalog.clock_timestamp())
   OR NOT sct_push_private.job_eligible(x.id))
  ORDER BY x.expires_at,x.id LIMIT p_limit FOR UPDATE OF x SKIP LOCKED
 LOOP
  next_state:=CASE WHEN j.started_at IS NOT NULL THEN 'ambiguous'
   WHEN j.expires_at<=pg_catalog.clock_timestamp() THEN 'expired'
   WHEN NOT sct_push_private.job_eligible(j.id) THEN 'suppressed'
   WHEN j.attempt_count>=5 THEN 'permanent_failure' ELSE 'pending' END;
  UPDATE sct_push_private.jobs SET state=next_state,lease_id=NULL,lease_until=NULL,started_at=NULL,
   available_at=pg_catalog.clock_timestamp(),
   resolved_at=CASE WHEN next_state='pending' THEN NULL ELSE pg_catalog.clock_timestamp() END
   WHERE id=j.id;
  total:=total+1;
 END LOOP;
 RETURN total;
END; $$;

-- Claim only current, verified SIMULATED jobs. Return opaque handles;
-- no token, nonce, JWT, notification content, provider address or key.
CREATE FUNCTION sct_push_private.claim(p_limit integer DEFAULT 50,p_notification_id uuid DEFAULT NULL)
RETURNS TABLE(job_id uuid,notification_id uuid,lease_id uuid)
LANGUAGE plpgsql SET search_path='' AS $$
DECLARE j sct_push_private.jobs%ROWTYPE; fence uuid;
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'INVALID_OUTBOX_LIMIT' USING ERRCODE='22023'; END IF;
 FOR j IN SELECT x.* FROM sct_push_private.jobs x
  WHERE x.state IN ('pending','retry_wait') AND x.available_at<=pg_catalog.clock_timestamp()
  AND (p_notification_id IS NULL OR x.notification_id=p_notification_id)
  ORDER BY x.available_at,x.id LIMIT p_limit FOR UPDATE OF x SKIP LOCKED
 LOOP
  IF j.expires_at<=pg_catalog.clock_timestamp() OR NOT sct_push_private.job_eligible(j.id) OR j.attempt_count>=5 THEN
   UPDATE sct_push_private.jobs SET state=CASE WHEN j.expires_at<=pg_catalog.clock_timestamp() THEN 'expired'
    WHEN j.attempt_count>=5 THEN 'permanent_failure' ELSE 'suppressed' END,
    resolved_at=pg_catalog.clock_timestamp() WHERE id=j.id;
   CONTINUE;
  END IF;
  fence:=pg_catalog.gen_random_uuid();
  UPDATE sct_push_private.jobs AS x SET state='leased',lease_id=fence,
   lease_until=least(j.expires_at,pg_catalog.clock_timestamp()+interval '90 seconds')
   WHERE x.id=j.id;
  job_id:=j.id; notification_id:=j.notification_id; lease_id:=fence;
  RETURN NEXT;
 END LOOP;
END; $$;

-- Fence the start of a simulated attempt; recheck after claim. False is
-- fail closed, including a replay or late worker. No real send is possible.
CREATE FUNCTION sct_push_private.begin_simulated_attempt(p_job uuid,p_lease uuid)
RETURNS boolean LANGUAGE plpgsql SET search_path='' AS $$
DECLARE j sct_push_private.jobs%ROWTYPE;
BEGIN
 SELECT * INTO j FROM sct_push_private.jobs WHERE id=p_job FOR UPDATE;
 IF NOT FOUND OR j.state<>'leased' OR j.lease_id IS DISTINCT FROM p_lease
 OR j.lease_until<=pg_catalog.clock_timestamp() OR j.started_at IS NOT NULL THEN RETURN false; END IF;
 IF NOT sct_push_private.job_eligible(j.id) OR j.attempt_count>=5 THEN
  UPDATE sct_push_private.jobs SET state='suppressed',lease_id=NULL,lease_until=NULL,
   resolved_at=pg_catalog.clock_timestamp() WHERE id=j.id;
  RETURN false;
 END IF;
 UPDATE sct_push_private.jobs SET started_at=pg_catalog.clock_timestamp(),attempt_count=attempt_count+1 WHERE id=j.id;
 RETURN true;
END; $$;

-- Only explicit simulated outcomes. Provider classification/backoff policy
-- belongs to D. An explicit retry delay is bounded, with a five-start cap.
CREATE FUNCTION sct_push_private.finish_simulated_attempt(p_job uuid,p_lease uuid,p_outcome text,p_delay_seconds integer DEFAULT NULL)
RETURNS boolean LANGUAGE plpgsql SET search_path='' AS $$
DECLARE j sct_push_private.jobs%ROWTYPE; next_state text; due timestamptz;
BEGIN
 IF p_outcome IS NULL OR p_outcome NOT IN ('simulated_completed','retry_wait','permanent_failure','ambiguous')
 OR (p_outcome='retry_wait' AND (p_delay_seconds IS NULL OR p_delay_seconds NOT BETWEEN 60 AND 480))
 OR (p_outcome<>'retry_wait' AND p_delay_seconds IS NOT NULL)
 THEN RAISE EXCEPTION 'INVALID_SIMULATED_OUTCOME' USING ERRCODE='22023'; END IF;
 SELECT * INTO j FROM sct_push_private.jobs WHERE id=p_job FOR UPDATE;
 IF NOT FOUND OR j.state<>'leased' OR j.lease_id IS DISTINCT FROM p_lease
 OR j.lease_until<=pg_catalog.clock_timestamp() OR j.started_at IS NULL THEN RETURN false; END IF;
 due:=pg_catalog.clock_timestamp()+pg_catalog.make_interval(secs=>coalesce(p_delay_seconds,0));
 next_state:=CASE WHEN NOT sct_push_private.job_eligible(j.id) THEN 'ambiguous'
 WHEN p_outcome='retry_wait' AND j.attempt_count>=5 THEN 'permanent_failure'
 WHEN p_outcome='retry_wait' AND due>=j.expires_at THEN 'expired'
 ELSE p_outcome END;
 UPDATE sct_push_private.jobs SET state=next_state,lease_id=NULL,lease_until=NULL,started_at=NULL,
  available_at=due,resolved_at=CASE WHEN next_state='retry_wait' THEN NULL ELSE pg_catalog.clock_timestamp() END WHERE id=j.id;
 RETURN true;
END; $$;

-- Terminal metadata retention, bounded and manually invoked in C.
-- Never delete notification history or an in-flight job.
CREATE FUNCTION sct_push_private.purge_terminal(p_limit integer DEFAULT 50)
RETURNS integer LANGUAGE plpgsql SET search_path='' AS $$
DECLARE removed integer;
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'INVALID_OUTBOX_LIMIT' USING ERRCODE='22023'; END IF;
 WITH doomed AS (
  SELECT r.notification_id FROM sct_push_private.outbox r
  WHERE r.resolved_at<pg_catalog.clock_timestamp()-interval '30 days'
   AND NOT EXISTS(SELECT 1 FROM sct_push_private.jobs j WHERE j.notification_id=r.notification_id
    AND (j.resolved_at IS NULL OR j.resolved_at>=pg_catalog.clock_timestamp()-interval '30 days'))
  ORDER BY r.resolved_at,r.notification_id LIMIT p_limit FOR UPDATE OF r SKIP LOCKED
 ) DELETE FROM sct_push_private.outbox r USING doomed d WHERE r.notification_id=d.notification_id;
 GET DIAGNOSTICS removed=ROW_COUNT; RETURN removed;
END; $$;

-- Neither authenticated nor service_role may inspect or mutate the queue.
-- Only the local database owner invokes simulated processing in C.
REVOKE ALL ON ALL TABLES IN SCHEMA sct_push_private FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA sct_push_private FROM PUBLIC,anon,authenticated,service_role;
