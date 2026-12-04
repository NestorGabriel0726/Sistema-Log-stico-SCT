-- R3.6-B. No network adapter, dispatch queue, external credential or real delivery.
-- Preserve R3.5 logical metadata/CAS but remove every recoverable legacy token.
ALTER TABLE sct_device_private.bindings ADD COLUMN secure_mode boolean NOT NULL DEFAULT false;
UPDATE sct_device_private.bindings SET token='logical-only' WHERE token IS NOT NULL;
ALTER TABLE sct_device_private.bindings ADD CONSTRAINT r36b_logical_token_only
 CHECK(token IS NULL OR token='logical-only');
ALTER VIEW sct_device_private.active_bindings RENAME TO logical_bindings;
-- No legacy or simulated registration can be used as a real destination.
CREATE VIEW sct_device_private.active_bindings WITH (security_invoker=true) AS
 SELECT session_id,user_id,congregation_id,device_id,platform,token,expires_at
 FROM sct_device_private.logical_bindings WHERE false;
REVOKE ALL ON sct_device_private.active_bindings FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION public.open_notification_device_context(p_congregation_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid; b sct_device_private.bindings%ROWTYPE;
BEGIN
 sid:=sct_device_private.require_session();
 PERFORM sct_device_private.require_member(p_congregation_id);
 PERFORM pg_catalog.pg_advisory_xact_lock(351005::bigint);
 INSERT INTO sct_device_private.bindings(session_id,user_id,congregation_id)
 VALUES(sid,auth.uid(),p_congregation_id) ON CONFLICT(session_id) DO NOTHING;
 SELECT * INTO STRICT b FROM sct_device_private.bindings WHERE session_id=sid FOR UPDATE;
 IF b.closed OR b.user_id<>auth.uid() THEN RAISE EXCEPTION 'DEVICE_SESSION_CLOSED' USING ERRCODE='42501'; END IF;
 IF b.secure_mode THEN RAISE EXCEPTION 'DEVICE_PROOF_REQUIRED' USING ERRCODE='42501'; END IF;
 IF b.congregation_id IS DISTINCT FROM p_congregation_id THEN
   UPDATE sct_device_private.bindings SET congregation_id=p_congregation_id,
     generation=generation+1, revision=0, token=NULL,token_hash=NULL, platform=NULL, expires_at=NULL,
     updated_at=pg_catalog.clock_timestamp() WHERE session_id=sid RETURNING * INTO b;
 END IF;
 RETURN pg_catalog.jsonb_build_object('device_id',b.device_id,'generation',b.generation,
   'revision',b.revision,'active',b.token IS NOT NULL AND b.expires_at>pg_catalog.clock_timestamp());
END;
$$;
CREATE OR REPLACE FUNCTION public.register_notification_device(p_congregation_id uuid,p_generation bigint,
 p_revision bigint,p_platform text,p_token text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid; b sct_device_private.bindings%ROWTYPE;
BEGIN
 sid:=sct_device_private.require_session();
 PERFORM sct_device_private.require_member(p_congregation_id);
 IF p_generation IS NULL OR p_revision IS NULL OR p_platform IS NULL OR
    p_platform NOT IN ('ANDROID','IOS','WEB','WINDOWS','MACOS') OR p_token IS NULL OR
    pg_catalog.length(p_token)<16 OR pg_catalog.length(p_token)>4096 OR p_token ~ '[[:space:][:cntrl:]]'
 THEN RAISE EXCEPTION 'INVALID_DEVICE_REGISTRATION' USING ERRCODE='22023'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(351005::bigint);
 SELECT * INTO b FROM sct_device_private.bindings WHERE session_id=sid FOR UPDATE;
 IF NOT FOUND OR b.closed OR b.user_id<>auth.uid() OR b.congregation_id IS DISTINCT FROM p_congregation_id
   OR b.generation<>p_generation OR b.revision<>p_revision
 THEN RAISE EXCEPTION 'STALE_DEVICE_CONTEXT' USING ERRCODE='42501'; END IF;
 IF b.secure_mode THEN RAISE EXCEPTION 'DEVICE_PROOF_REQUIRED' USING ERRCODE='42501'; END IF;
 -- An expired binding cannot keep a token reserved. Retain revision history.
 UPDATE sct_device_private.bindings SET token=NULL,token_hash=NULL,platform=NULL,expires_at=NULL,
   revision=revision+1,updated_at=pg_catalog.clock_timestamp()
 WHERE session_id<>sid AND token_hash=pg_catalog.sha256(pg_catalog.convert_to(p_token,'UTF8')) AND expires_at<=pg_catalog.clock_timestamp();
 BEGIN
   UPDATE sct_device_private.bindings SET token='logical-only',token_hash=pg_catalog.sha256(pg_catalog.convert_to(p_token,'UTF8')),platform=p_platform,
     revision=revision+1,expires_at=pg_catalog.clock_timestamp()+interval '7 days',
     updated_at=pg_catalog.clock_timestamp() WHERE session_id=sid RETURNING revision INTO b.revision;
 EXCEPTION WHEN unique_violation THEN
   RAISE EXCEPTION 'DEVICE_TOKEN_UNAVAILABLE' USING ERRCODE='42501';
 END;
 RETURN b.revision;
END;
$$;
CREATE OR REPLACE FUNCTION public.clear_notification_device_context(p_congregation_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid;
BEGIN
 sid:=sct_device_private.require_session();
 PERFORM pg_catalog.pg_advisory_xact_lock(351005::bigint);
 UPDATE sct_device_private.bindings SET congregation_id=NULL,generation=generation+1,
  revision=0,token=NULL,token_hash=NULL,platform=NULL,expires_at=NULL,updated_at=pg_catalog.clock_timestamp()
 WHERE session_id=sid AND user_id=auth.uid() AND congregation_id=p_congregation_id AND NOT closed AND NOT secure_mode;
END;
$$;
-- Crypto wrappers use the installed extension namespace, not search_path.
DO $block$
DECLARE ns text;
BEGIN
 SELECT n.nspname INTO STRICT ns FROM pg_catalog.pg_extension e
 JOIN pg_catalog.pg_namespace n ON n.oid=e.extnamespace WHERE e.extname='pgcrypto';
 EXECUTE pg_catalog.format($ddl$CREATE FUNCTION sct_device_private.r36_random(n integer)
 RETURNS bytea LANGUAGE sql VOLATILE SET search_path='' AS 'SELECT %I.gen_random_bytes($1)'$ddl$,ns);
 EXECUTE pg_catalog.format($ddl$CREATE FUNCTION sct_device_private.r36_encrypt(value text,key text)
 RETURNS bytea LANGUAGE sql VOLATILE SET search_path='' AS 'SELECT %I.pgp_sym_encrypt($1,$2,''cipher-algo=aes256,compress-algo=0'')'$ddl$,ns);
 EXECUTE pg_catalog.format($ddl$CREATE FUNCTION sct_device_private.r36_decrypt(value bytea,key text)
 RETURNS text LANGUAGE sql STABLE SET search_path='' AS 'SELECT %I.pgp_sym_decrypt($1,$2)'$ddl$,ns);
END;
$block$;
CREATE TABLE sct_device_private.proof_keys (
 id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
 secret text NOT NULL, current_key boolean NOT NULL DEFAULT true
);
CREATE UNIQUE INDEX r36_one_current_key ON sct_device_private.proof_keys(current_key) WHERE current_key;
INSERT INTO sct_device_private.proof_keys(secret) VALUES(pg_catalog.encode(sct_device_private.r36_random(32),'hex'));
CREATE TABLE sct_device_private.proof_consent (
 session_id uuid PRIMARY KEY REFERENCES sct_device_private.bindings(session_id) ON DELETE CASCADE,
 generation bigint NOT NULL, revision bigint NOT NULL,
 granted_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);
CREATE TABLE sct_device_private.proof_challenges (
 id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
 session_id uuid UNIQUE NOT NULL REFERENCES sct_device_private.bindings(session_id) ON DELETE CASCADE,
 user_id uuid NOT NULL, congregation_id uuid NOT NULL, generation bigint NOT NULL, revision bigint NOT NULL,
 platform text NOT NULL, token_hash bytea NOT NULL, token_cipher bytea NOT NULL,
 key_id uuid NOT NULL REFERENCES sct_device_private.proof_keys(id),
 wrapped_key bytea NOT NULL, nonce_cipher bytea NOT NULL, nonce_hash bytea NOT NULL,
 created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
 expires_at timestamptz NOT NULL, delivered_at timestamptz
);
CREATE TABLE sct_device_private.proof_attempts (
 id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
 -- Retain the one-hour rate history even after a session is deleted.
 session_id uuid NOT NULL,
 user_id uuid NOT NULL, token_hash bytea NOT NULL,
 created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);
CREATE INDEX r36_attempt_time ON sct_device_private.proof_attempts(created_at);
CREATE INDEX r36_attempt_user ON sct_device_private.proof_attempts(user_id,created_at);
CREATE INDEX r36_attempt_token ON sct_device_private.proof_attempts(token_hash,created_at);
CREATE TABLE sct_device_private.proven_simulated (
 session_id uuid PRIMARY KEY REFERENCES sct_device_private.bindings(session_id) ON DELETE CASCADE,
 proof_id uuid UNIQUE NOT NULL, generation bigint NOT NULL, revision bigint NOT NULL,
 platform text NOT NULL, token_hash bytea UNIQUE NOT NULL, token_cipher bytea NOT NULL,
 key_id uuid NOT NULL REFERENCES sct_device_private.proof_keys(id), wrapped_key bytea NOT NULL,
 verified_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
 expires_at timestamptz NOT NULL
);
ALTER TABLE sct_device_private.proof_keys ENABLE ROW LEVEL SECURITY;
ALTER TABLE sct_device_private.proof_consent ENABLE ROW LEVEL SECURITY;
ALTER TABLE sct_device_private.proof_challenges ENABLE ROW LEVEL SECURITY;
ALTER TABLE sct_device_private.proof_attempts ENABLE ROW LEVEL SECURITY;
ALTER TABLE sct_device_private.proven_simulated ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ALL TABLES IN SCHEMA sct_device_private FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA sct_device_private FROM PUBLIC,anon,authenticated,service_role;

-- Binding retirement (including R3.5 close/unregister and membership trigger)
-- destroys proof and pending challenge transactionally.
CREATE FUNCTION sct_device_private.r36_invalidate() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NEW.generation<>OLD.generation OR NEW.revision<>OLD.revision OR NEW.closed
 OR NEW.congregation_id IS DISTINCT FROM OLD.congregation_id THEN
  DELETE FROM sct_device_private.proof_challenges WHERE session_id=OLD.session_id;
  DELETE FROM sct_device_private.proven_simulated WHERE session_id=OLD.session_id;
  DELETE FROM sct_device_private.proof_consent WHERE session_id=OLD.session_id;
 END IF;
 RETURN NEW;
END; $$;
REVOKE ALL ON FUNCTION sct_device_private.r36_invalidate() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER r36_binding_retired AFTER UPDATE ON sct_device_private.bindings
 FOR EACH ROW EXECUTE FUNCTION sct_device_private.r36_invalidate();

CREATE FUNCTION public.notification_device_context_status() RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid; b sct_device_private.bindings%ROWTYPE;
BEGIN
 sid:=sct_device_private.require_session();
 SELECT * INTO b FROM sct_device_private.bindings WHERE session_id=sid AND user_id=auth.uid();
 IF NOT FOUND THEN RETURN pg_catalog.jsonb_build_object('generation',0,'revision',0,'secure',false,'closed',false); END IF;
 RETURN pg_catalog.jsonb_build_object('device_id',b.device_id,'congregation_id',b.congregation_id,
  'generation',b.generation,'revision',b.revision,'secure',b.secure_mode,'closed',b.closed);
END; $$;

-- No read-then-mutate fallback: caller presents captured server epoch.
CREATE FUNCTION public.select_secure_notification_device_context(p_congregation_id uuid,p_generation bigint,p_revision bigint)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid; b sct_device_private.bindings%ROWTYPE;
BEGIN
 sid:=sct_device_private.require_session(); PERFORM sct_device_private.require_member(p_congregation_id);
 PERFORM pg_catalog.pg_advisory_xact_lock(351005::bigint);
 SELECT * INTO b FROM sct_device_private.bindings WHERE session_id=sid FOR UPDATE;
 IF NOT FOUND THEN
  IF p_generation IS DISTINCT FROM 0::bigint OR p_revision IS DISTINCT FROM 0::bigint THEN
   RAISE EXCEPTION 'STALE_DEVICE_CONTEXT' USING ERRCODE='42501'; END IF;
  INSERT INTO sct_device_private.bindings(session_id,user_id,congregation_id,secure_mode)
   VALUES(sid,auth.uid(),p_congregation_id,true) RETURNING * INTO b;
 ELSE
  IF b.closed OR b.user_id<>auth.uid() OR b.generation IS DISTINCT FROM p_generation
   OR b.revision IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'STALE_DEVICE_CONTEXT' USING ERRCODE='42501'; END IF;
  UPDATE sct_device_private.bindings SET secure_mode=true,congregation_id=p_congregation_id,
   generation=generation+1,revision=0,token=NULL,token_hash=NULL,platform=NULL,expires_at=NULL,
   updated_at=pg_catalog.clock_timestamp() WHERE session_id=sid RETURNING * INTO b;
 END IF;
 RETURN pg_catalog.jsonb_build_object('device_id',b.device_id,'generation',b.generation,'revision',b.revision,'active',false);
END; $$;

CREATE FUNCTION public.clear_secure_notification_device_context(p_congregation_id uuid,p_generation bigint,p_revision bigint)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid; n integer;
BEGIN
 sid:=sct_device_private.require_session(); PERFORM pg_catalog.pg_advisory_xact_lock(351005::bigint);
 UPDATE sct_device_private.bindings SET congregation_id=NULL,generation=generation+1,revision=0,
  token=NULL,token_hash=NULL,platform=NULL,expires_at=NULL,updated_at=pg_catalog.clock_timestamp()
 WHERE session_id=sid AND user_id=auth.uid() AND NOT closed AND congregation_id=p_congregation_id
  -- Generation is the departure fence. A completed rotation in this same
  -- generation must not prevent departure, but A-B-A always changes generation.
  AND generation=p_generation AND p_revision>=0 AND revision>=p_revision;
 GET DIAGNOSTICS n=ROW_COUNT; RETURN n=1;
END; $$;

CREATE FUNCTION sct_device_private.r36_require_context(p_congregation_id uuid,p_generation bigint,p_revision bigint)
RETURNS uuid LANGUAGE plpgsql SET search_path='' AS $$
DECLARE sid uuid;
BEGIN
 sid:=sct_device_private.require_session(); PERFORM sct_device_private.require_member(p_congregation_id);
 PERFORM pg_catalog.pg_advisory_xact_lock(351005::bigint);
 PERFORM 1 FROM sct_device_private.bindings b WHERE b.session_id=sid AND b.user_id=auth.uid()
  AND b.secure_mode AND NOT b.closed AND b.congregation_id=p_congregation_id
  AND b.generation=p_generation AND b.revision=p_revision FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'STALE_DEVICE_CONTEXT' USING ERRCODE='42501'; END IF;
 RETURN sid;
END; $$;

-- Consent is explicit, revision-fenced, and opt-out retires all proof state.
CREATE FUNCTION public.set_notification_device_consent(p_congregation_id uuid,p_generation bigint,p_revision bigint,p_granted boolean)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid; rev bigint;
BEGIN
 sid:=sct_device_private.r36_require_context(p_congregation_id,p_generation,p_revision);
 IF p_granted IS NULL THEN RAISE EXCEPTION 'INVALID_CONSENT' USING ERRCODE='22023'; END IF;
 UPDATE sct_device_private.bindings SET revision=revision+1 WHERE session_id=sid RETURNING revision INTO rev;
 IF p_granted THEN INSERT INTO sct_device_private.proof_consent(session_id,generation,revision)
 VALUES(sid,p_generation,rev); END IF;
 RETURN rev;
END; $$;

CREATE FUNCTION public.begin_notification_device_proof(p_congregation_id uuid,p_generation bigint,p_revision bigint,p_platform text,p_token text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid; h bytea; nonce text; dek text; k sct_device_private.proof_keys%ROWTYPE; cid uuid;
BEGIN
 sid:=sct_device_private.r36_require_context(p_congregation_id,p_generation,p_revision);
 IF NOT EXISTS(SELECT 1 FROM sct_device_private.proof_consent WHERE session_id=sid
   AND generation=p_generation AND revision=p_revision) THEN RAISE EXCEPTION 'DEVICE_CONSENT_REQUIRED' USING ERRCODE='42501'; END IF;
 IF p_platform IS NULL OR p_platform NOT IN ('ANDROID','IOS','WEB','WINDOWS','MACOS')
  OR p_token IS NULL OR pg_catalog.length(p_token)<16 OR pg_catalog.length(p_token)>4096
  OR p_token ~ '[[:space:][:cntrl:]]' THEN RAISE EXCEPTION 'INVALID_DEVICE_REGISTRATION' USING ERRCODE='22023'; END IF;
 h:=pg_catalog.sha256(pg_catalog.convert_to(p_token,'UTF8'));
 DELETE FROM sct_device_private.proof_attempts WHERE created_at<pg_catalog.clock_timestamp()-interval '1 hour';
 DELETE FROM sct_device_private.proof_challenges WHERE expires_at<=pg_catalog.clock_timestamp();
 DELETE FROM sct_device_private.proven_simulated WHERE expires_at<=pg_catalog.clock_timestamp();
 IF EXISTS(SELECT 1 FROM sct_device_private.proof_challenges WHERE session_id=sid)
 OR (SELECT count(*) FROM sct_device_private.proof_attempts WHERE user_id=auth.uid())>=5
 OR (SELECT count(*) FROM sct_device_private.proof_attempts WHERE token_hash=h)>=5
 THEN RAISE EXCEPTION 'DEVICE_PROOF_LIMIT' USING ERRCODE='42501'; END IF;
 SELECT * INTO STRICT k FROM sct_device_private.proof_keys WHERE current_key;
 dek:=pg_catalog.encode(sct_device_private.r36_random(32),'hex');
 nonce:=pg_catalog.encode(sct_device_private.r36_random(32),'hex');
 INSERT INTO sct_device_private.proof_attempts(session_id,user_id,token_hash) VALUES(sid,auth.uid(),h);
 INSERT INTO sct_device_private.proof_challenges(session_id,user_id,congregation_id,generation,revision,
   platform,token_hash,token_cipher,key_id,wrapped_key,nonce_cipher,nonce_hash,expires_at)
 VALUES(sid,auth.uid(),p_congregation_id,p_generation,p_revision,p_platform,h,
   sct_device_private.r36_encrypt(p_token,dek),k.id,sct_device_private.r36_encrypt(dek,k.secret),
   sct_device_private.r36_encrypt(nonce,dek),pg_catalog.sha256(pg_catalog.convert_to(nonce,'UTF8')),
   pg_catalog.clock_timestamp()+interval '5 minutes') RETURNING id INTO cid;
 RETURN cid; -- never returns nonce or token
END; $$;

-- A private in-memory transport analogue for isolated tests. No grant to
-- any API role, no provider call; challenge is delivered only once to the
-- simulated endpoint that knows the token. No real eligibility is minted.
CREATE FUNCTION sct_device_private.simulate_proof_delivery(p_id uuid,p_endpoint_token text)
RETURNS text LANGUAGE plpgsql SET search_path='' AS $$
DECLARE c sct_device_private.proof_challenges%ROWTYPE; secret text; dek text;
BEGIN
 SELECT * INTO c FROM sct_device_private.proof_challenges WHERE id=p_id FOR UPDATE;
 IF NOT FOUND OR c.delivered_at IS NOT NULL OR c.expires_at<=pg_catalog.clock_timestamp()
 OR c.token_hash IS DISTINCT FROM pg_catalog.sha256(pg_catalog.convert_to(p_endpoint_token,'UTF8'))
 THEN RAISE EXCEPTION 'DEVICE_PROOF_DENIED' USING ERRCODE='42501'; END IF;
 SELECT k.secret INTO STRICT secret FROM sct_device_private.proof_keys k WHERE k.id=c.key_id;
 dek:=sct_device_private.r36_decrypt(c.wrapped_key,secret);
 UPDATE sct_device_private.proof_challenges SET delivered_at=pg_catalog.clock_timestamp() WHERE id=p_id;
 RETURN sct_device_private.r36_decrypt(c.nonce_cipher,dek);
END; $$;
REVOKE ALL ON FUNCTION sct_device_private.simulate_proof_delivery(uuid,text) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.complete_notification_device_proof(p_congregation_id uuid,p_generation bigint,p_revision bigint,p_challenge_id uuid,p_nonce text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid; c sct_device_private.proof_challenges%ROWTYPE; rev bigint;
BEGIN
 sid:=sct_device_private.r36_require_context(p_congregation_id,p_generation,p_revision);
 SELECT * INTO c FROM sct_device_private.proof_challenges WHERE id=p_challenge_id AND session_id=sid FOR UPDATE;
 IF NOT FOUND OR c.user_id<>auth.uid() OR c.congregation_id<>p_congregation_id OR c.generation<>p_generation
  OR c.revision<>p_revision OR c.delivered_at IS NULL OR c.expires_at<=pg_catalog.clock_timestamp()
  OR p_nonce IS NULL OR pg_catalog.length(p_nonce)<>64 OR
  c.nonce_hash IS DISTINCT FROM pg_catalog.sha256(pg_catalog.convert_to(p_nonce,'UTF8'))
  OR NOT EXISTS(SELECT 1 FROM sct_device_private.proof_consent WHERE session_id=sid AND generation=p_generation AND revision=p_revision)
 THEN RAISE EXCEPTION 'DEVICE_PROOF_DENIED' USING ERRCODE='42501'; END IF;
 -- Proof permits atomic takeover of this simulated endpoint. Legacy hash
 -- reservations are not delivery grants. Invalidate competing proof/revision.
 UPDATE sct_device_private.bindings b SET revision=b.revision+1
 WHERE b.session_id<>sid AND EXISTS(SELECT 1 FROM sct_device_private.proven_simulated p WHERE p.session_id=b.session_id AND p.token_hash=c.token_hash);
 UPDATE sct_device_private.bindings SET revision=revision+1 WHERE session_id=sid RETURNING revision INTO rev;
 INSERT INTO sct_device_private.proof_consent(session_id,generation,revision) VALUES(sid,p_generation,rev);
 INSERT INTO sct_device_private.proven_simulated(session_id,proof_id,generation,revision,platform,token_hash,token_cipher,key_id,wrapped_key,expires_at)
 VALUES(sid,c.id,p_generation,rev,c.platform,c.token_hash,c.token_cipher,c.key_id,c.wrapped_key,pg_catalog.clock_timestamp()+interval '24 hours');
 RETURN rev;
END; $$;

-- A separate projection proves simulated state only. The dispatch-facing
-- active_bindings view stays empty even for a successful simulated proof.
CREATE VIEW sct_device_private.simulated_verified_bindings WITH (security_invoker=true) AS
 SELECT b.session_id,b.user_id,b.congregation_id,b.device_id,b.generation,b.revision,p.proof_id,p.platform,p.expires_at
 FROM sct_device_private.bindings b JOIN sct_device_private.proven_simulated p USING(session_id)
 JOIN sct_device_private.proof_consent c USING(session_id)
 JOIN auth.sessions s ON s.id=b.session_id AND s.user_id=b.user_id
 JOIN public.congregation_members m ON m.user_id=b.user_id AND m.congregation_id=b.congregation_id
 WHERE b.secure_mode AND NOT b.closed AND p.generation=b.generation AND p.revision=b.revision
 AND c.generation=b.generation AND c.revision=b.revision AND p.expires_at>pg_catalog.clock_timestamp()
 AND (s.not_after IS NULL OR s.not_after>pg_catalog.clock_timestamp()) AND m.status='ACTIVE';

REVOKE ALL ON ALL TABLES IN SCHEMA sct_device_private FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA sct_device_private FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.notification_device_context_status(),
 public.select_secure_notification_device_context(uuid,bigint,bigint),
 public.clear_secure_notification_device_context(uuid,bigint,bigint),
 public.set_notification_device_consent(uuid,bigint,bigint,boolean),
 public.begin_notification_device_proof(uuid,bigint,bigint,text,text),
 public.complete_notification_device_proof(uuid,bigint,bigint,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.notification_device_context_status(),
 public.select_secure_notification_device_context(uuid,bigint,bigint),
 public.clear_secure_notification_device_context(uuid,bigint,bigint),
 public.set_notification_device_consent(uuid,bigint,bigint,boolean),
 public.begin_notification_device_proof(uuid,bigint,bigint,text,text),
 public.complete_notification_device_proof(uuid,bigint,bigint,uuid,text) TO authenticated;
