-- R3.6-D. Simulation only. No runtime login or external secret is provisioned.
-- PG16+ automatically grants ADMIN on a new role to a non-superuser
-- CREATEROLE creator. This is not an API or runtime membership.
SET LOCAL createrole_self_grant = '';
DO $$
DECLARE worker_oid oid; owner_oid oid;
BEGIN
 IF current_user <> 'postgres' THEN RAISE EXCEPTION 'UNEXPECTED_WORKER_MIGRATION_OWNER'; END IF;
 SELECT oid INTO STRICT owner_oid FROM pg_catalog.pg_roles WHERE rolname='postgres';
 IF NOT EXISTS(SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='sct_push_worker_simulated') THEN
  CREATE ROLE sct_push_worker_simulated NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOBYPASSRLS NOREPLICATION;
 END IF;
 SELECT oid INTO STRICT worker_oid FROM pg_catalog.pg_roles WHERE rolname='sct_push_worker_simulated';
 IF EXISTS(SELECT 1 FROM pg_catalog.pg_roles WHERE oid=worker_oid
   AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolinherit OR rolbypassrls OR rolreplication))
 OR EXISTS(SELECT 1 FROM pg_catalog.pg_auth_members m WHERE m.member=worker_oid
    OR (m.roleid=worker_oid AND (m.member<>owner_oid OR m.inherit_option)))
 THEN RAISE EXCEPTION 'UNSAFE_SIMULATED_WORKER_ROLE'; END IF;
 -- Explicit owner-only SET ROLE for disposable acceptance and administration.
 -- The already privileged database owner does not inherit worker privileges.
 GRANT sct_push_worker_simulated TO postgres WITH INHERIT FALSE, SET TRUE;
 IF EXISTS(SELECT 1 FROM pg_catalog.pg_auth_members m WHERE m.member=worker_oid
    OR (m.roleid=worker_oid AND (m.member<>owner_oid OR m.inherit_option)))
 OR NOT pg_catalog.pg_has_role('postgres','sct_push_worker_simulated','SET')
 OR EXISTS(SELECT 1 FROM pg_catalog.pg_roles r WHERE r.rolname IN ('anon','authenticated','service_role','authenticator')
    AND pg_catalog.pg_has_role(r.oid,worker_oid,'MEMBER'))
 THEN RAISE EXCEPTION 'UNSAFE_SIMULATED_WORKER_ROLE_MEMBERSHIP'; END IF;
END; $$;
ALTER TABLE sct_push_private.jobs ADD COLUMN worker_run_id uuid,
 ADD COLUMN outcome_class text CHECK(outcome_class IN ('accepted','transient','configuration','unregistered','invalid_argument','ambiguous'));
CREATE TABLE sct_push_private.worker_control (
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
 run_id uuid, run_until timestamptz,
 circuit_open boolean NOT NULL DEFAULT false,
 opened_at timestamptz,
 CHECK((run_id IS NULL)=(run_until IS NULL)),
 CHECK(circuit_open=(opened_at IS NOT NULL))
);
INSERT INTO sct_push_private.worker_control(singleton) VALUES(true);
ALTER TABLE sct_push_private.worker_control ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON sct_push_private.worker_control FROM PUBLIC,anon,authenticated,service_role,sct_push_worker_simulated;
-- Allow Retry-After beyond the normal 480s backoff, bounded by job TTL.
-- All previous R3.6-C fencing, authority checks and five-start limit remain.
CREATE OR REPLACE FUNCTION sct_push_private.finish_simulated_attempt(p_job uuid,p_lease uuid,p_outcome text,p_delay_seconds integer DEFAULT NULL)
RETURNS boolean LANGUAGE plpgsql SET search_path='' AS $$
DECLARE j sct_push_private.jobs%ROWTYPE; next_state text; due timestamptz;
BEGIN
 IF p_outcome IS NULL OR p_outcome NOT IN ('simulated_completed','retry_wait','permanent_failure','ambiguous')
 OR (p_outcome='retry_wait' AND (p_delay_seconds IS NULL OR p_delay_seconds NOT BETWEEN 60 AND 900))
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

CREATE FUNCTION sct_push_private.worker_guard(p_run uuid) RETURNS boolean
LANGUAGE plpgsql SET search_path='' AS $$
DECLARE c sct_push_private.worker_control%ROWTYPE;
BEGIN
 SELECT * INTO c FROM sct_push_private.worker_control WHERE singleton FOR UPDATE;
 RETURN coalesce(p_run IS NOT NULL AND c.run_id IS NOT DISTINCT FROM p_run
  AND c.run_until>pg_catalog.clock_timestamp() AND NOT c.circuit_open,false);
END; $$;

CREATE FUNCTION sct_push_private.worker_acquire() RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE c sct_push_private.worker_control%ROWTYPE; fence uuid;
BEGIN
 SELECT * INTO c FROM sct_push_private.worker_control WHERE singleton FOR UPDATE;
 IF NOT FOUND OR c.circuit_open OR (c.run_until IS NOT NULL AND c.run_until>pg_catalog.clock_timestamp()) THEN RETURN NULL; END IF;
 fence:=pg_catalog.gen_random_uuid();
 UPDATE sct_push_private.worker_control SET run_id=fence,run_until=pg_catalog.clock_timestamp()+interval '60 seconds' WHERE singleton;
 RETURN fence;
END; $$;

CREATE FUNCTION sct_push_private.worker_maintain(p_run uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE recovered integer; expanded integer; purged integer;
BEGIN
 IF NOT sct_push_private.worker_guard(p_run) THEN RETURN NULL; END IF;
 recovered:=sct_push_private.recover_jobs(50,NULL);
 expanded:=sct_push_private.expand_batch(50);
 purged:=sct_push_private.purge_terminal(50);
 RETURN pg_catalog.jsonb_build_object('recovered',recovered,'expanded',expanded,'purged',purged);
END; $$;

CREATE FUNCTION sct_push_private.worker_claim(p_run uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE j record;
BEGIN
 IF NOT sct_push_private.worker_guard(p_run) THEN RETURN NULL; END IF;
 SELECT * INTO j FROM sct_push_private.claim(1,NULL);
 IF NOT FOUND THEN RETURN NULL; END IF;
 UPDATE sct_push_private.jobs SET worker_run_id=p_run,outcome_class=NULL WHERE id=j.job_id;
 RETURN pg_catalog.jsonb_build_object('id',j.job_id,'lease',j.lease_id);
END; $$;

CREATE FUNCTION sct_push_private.worker_begin(p_run uuid,p_job uuid,p_lease uuid) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE j sct_push_private.jobs%ROWTYPE;
BEGIN
 IF NOT sct_push_private.worker_guard(p_run) THEN RETURN NULL; END IF;
 SELECT * INTO j FROM sct_push_private.jobs WHERE id=p_job FOR UPDATE;
 IF NOT FOUND OR j.worker_run_id IS DISTINCT FROM p_run OR j.lease_id IS DISTINCT FROM p_lease THEN RETURN NULL; END IF;
 IF NOT sct_push_private.begin_simulated_attempt(p_job,p_lease) THEN RETURN NULL; END IF;
 RETURN j.attempt_count+1;
END; $$;

CREATE FUNCTION sct_push_private.worker_finish(p_run uuid,p_job uuid,p_lease uuid,p_kind text,p_delay integer DEFAULT NULL)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE j sct_push_private.jobs%ROWTYPE; outcome text; actual text;
BEGIN
 IF p_kind IS NULL OR p_kind NOT IN ('accepted','transient','configuration','unregistered','invalid_argument','ambiguous')
 OR (p_kind='transient' AND (p_delay IS NULL OR p_delay NOT BETWEEN 60 AND 900))
 OR (p_kind<>'transient' AND p_delay IS NOT NULL)
 THEN RAISE EXCEPTION 'INVALID_SIMULATED_CLASSIFICATION' USING ERRCODE='22023'; END IF;
 IF NOT sct_push_private.worker_guard(p_run) THEN RETURN NULL; END IF;
 SELECT * INTO j FROM sct_push_private.jobs WHERE id=p_job FOR UPDATE;
 IF NOT FOUND OR j.worker_run_id IS DISTINCT FROM p_run OR j.lease_id IS DISTINCT FROM p_lease THEN RETURN NULL; END IF;
 outcome:=CASE p_kind WHEN 'accepted' THEN 'simulated_completed' WHEN 'transient' THEN 'retry_wait'
  WHEN 'ambiguous' THEN 'ambiguous' ELSE 'permanent_failure' END;
 IF NOT sct_push_private.finish_simulated_attempt(p_job,p_lease,outcome,p_delay) THEN RETURN NULL; END IF;
 UPDATE sct_push_private.jobs SET outcome_class=p_kind,worker_run_id=NULL WHERE id=p_job RETURNING state INTO actual;
 -- Only confirmed invalidation of the exact simulated proof. Never delete
 -- a token on generic INVALID_ARGUMENT or a different generation/revision.
 IF p_kind='unregistered' AND actual='permanent_failure' THEN
  UPDATE sct_device_private.bindings b SET revision=b.revision+1,updated_at=pg_catalog.clock_timestamp()
  WHERE b.session_id=j.session_id AND b.device_id=j.device_id AND b.user_id=j.user_id
   AND b.congregation_id=j.congregation_id AND b.generation=j.generation AND b.revision=j.revision
   AND b.secure_mode AND NOT b.closed AND EXISTS(
    SELECT 1 FROM sct_device_private.proven_simulated p WHERE p.session_id=b.session_id AND p.proof_id=j.proof_id
     AND p.generation=j.generation AND p.revision=j.revision);
 END IF;
 IF p_kind='configuration' THEN
  UPDATE sct_push_private.worker_control SET circuit_open=true,opened_at=pg_catalog.clock_timestamp() WHERE singleton;
 END IF;
 RETURN actual;
END; $$;

CREATE FUNCTION sct_push_private.worker_release(p_run uuid) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE n integer;
BEGIN
 UPDATE sct_push_private.worker_control SET run_id=NULL,run_until=NULL WHERE singleton AND run_id=p_run;
 GET DIAGNOSTICS n=ROW_COUNT; RETURN n=1;
END; $$;

CREATE FUNCTION sct_push_private.worker_metrics() RETURNS jsonb
LANGUAGE sql SECURITY DEFINER SET search_path='' AS $$
 SELECT pg_catalog.jsonb_build_object(
  'circuit_open',(SELECT circuit_open FROM sct_push_private.worker_control WHERE singleton),
  'states',coalesce((SELECT pg_catalog.jsonb_object_agg(state,n) FROM
    (SELECT state,count(*) n FROM sct_push_private.jobs GROUP BY state) q),'{}'::jsonb),
  'attempts',(SELECT coalesce(sum(attempt_count),0) FROM sct_push_private.jobs),
  'oldest_pending_seconds',(SELECT coalesce(greatest(0,extract(epoch FROM pg_catalog.clock_timestamp()-min(created_at)))::bigint,0) FROM sct_push_private.outbox WHERE state='pending'),
  'real_deliveries',0)
$$;
-- No API role, including service_role, receives any worker capability.
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA sct_push_private FROM PUBLIC,anon,authenticated,service_role,sct_push_worker_simulated;
REVOKE ALL ON ALL TABLES IN SCHEMA sct_push_private FROM PUBLIC,anon,authenticated,service_role,sct_push_worker_simulated;
GRANT USAGE ON SCHEMA sct_push_private TO sct_push_worker_simulated;
GRANT EXECUTE ON FUNCTION sct_push_private.worker_acquire(),
 sct_push_private.worker_maintain(uuid),sct_push_private.worker_claim(uuid),
 sct_push_private.worker_begin(uuid,uuid,uuid),sct_push_private.worker_finish(uuid,uuid,uuid,text,integer),
 sct_push_private.worker_release(uuid),sct_push_private.worker_metrics() TO sct_push_worker_simulated;
