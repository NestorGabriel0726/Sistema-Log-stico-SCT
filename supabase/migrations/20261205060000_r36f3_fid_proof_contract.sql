-- R3.6-F3: private FID proof contract. FIXTURE_ONLY; no real eligibility.
-- No production runtime identity, public RPC, credentials or transport.
SET LOCAL createrole_self_grant = '';
DO $$
DECLARE rid oid; owner_id oid;
BEGIN
 IF current_user <> 'postgres' THEN RAISE EXCEPTION 'UNEXPECTED_PROOF_OWNER'; END IF;
 SELECT oid INTO STRICT owner_id FROM pg_catalog.pg_roles WHERE rolname='postgres';
 IF NOT EXISTS(SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='sct_fid_proof_fixture') THEN
  CREATE ROLE sct_fid_proof_fixture NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOBYPASSRLS NOREPLICATION;
 END IF;
 SELECT oid INTO STRICT rid FROM pg_catalog.pg_roles WHERE rolname='sct_fid_proof_fixture';
 IF EXISTS(SELECT 1 FROM pg_catalog.pg_roles WHERE oid=rid AND
  (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolinherit OR rolbypassrls OR rolreplication))
 OR EXISTS(SELECT 1 FROM pg_catalog.pg_auth_members m WHERE m.member=rid OR
  (m.roleid=rid AND (m.member<>owner_id OR m.inherit_option)))
 THEN RAISE EXCEPTION 'UNSAFE_PROOF_FIXTURE_ROLE'; END IF;
 GRANT sct_fid_proof_fixture TO postgres WITH INHERIT FALSE, SET TRUE;
 IF NOT pg_catalog.pg_has_role('postgres','sct_fid_proof_fixture','SET')
 OR EXISTS(SELECT 1 FROM pg_catalog.pg_auth_members m WHERE m.member=rid OR
  (m.roleid=rid AND (m.member<>owner_id OR m.inherit_option)))
 OR EXISTS(SELECT 1 FROM pg_catalog.pg_roles r WHERE r.rolname IN
  ('anon','authenticated','service_role','authenticator','sct_push_worker_simulated')
  AND pg_catalog.pg_has_role(r.oid,rid,'MEMBER'))
 THEN RAISE EXCEPTION 'UNSAFE_PROOF_FIXTURE_MEMBERSHIP'; END IF;
END $$;

CREATE SCHEMA sct_fid_private;
REVOKE ALL ON SCHEMA sct_fid_private FROM PUBLIC,anon,authenticated,service_role,authenticator,sct_push_worker_simulated;
CREATE TABLE sct_fid_private.control(
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
 mode text NOT NULL DEFAULT 'FIXTURE_ONLY' CHECK(mode='FIXTURE_ONLY'),
 enabled boolean NOT NULL DEFAULT false
);
INSERT INTO sct_fid_private.control(singleton) VALUES(true);
CREATE TABLE sct_fid_private.allowlist(
 id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
 user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
 congregation_id uuid NOT NULL REFERENCES public.congregations(id) ON DELETE CASCADE,
 project text NOT NULL CHECK(project ~ '^[a-z][a-z0-9-]{5,62}$'),
 app text NOT NULL CHECK(app ~ '^[a-zA-Z][a-zA-Z0-9_]+([.][a-zA-Z][a-zA-Z0-9_]+)+$' AND length(app)<=200),
 installation_id uuid NOT NULL,
 key_hash text NOT NULL CHECK(key_hash ~ '^[0-9a-f]{64}$'),
 enabled boolean NOT NULL DEFAULT false,
 UNIQUE(project,app,installation_id),
 UNIQUE(project,app,key_hash)
);
-- One explicitly authorized installation per allowlist entry. A change of
-- account/environment requires retiring the old entry and fresh consent.
CREATE TABLE sct_fid_private.scopes(
 id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
 session_id uuid NOT NULL UNIQUE REFERENCES sct_device_private.bindings(session_id) ON DELETE CASCADE,
 user_id uuid NOT NULL, congregation_id uuid NOT NULL, device_id uuid NOT NULL,
 generation bigint NOT NULL, revision bigint NOT NULL,
 allow_id uuid NOT NULL REFERENCES sct_fid_private.allowlist(id) ON DELETE CASCADE,
 project text NOT NULL, app text NOT NULL, installation_id uuid NOT NULL,
 public_key text NOT NULL CHECK(public_key ~ '^04[0-9a-f]{128}$'),
 key_hash text NOT NULL CHECK(key_hash ~ '^[0-9a-f]{64}$'),
 consent_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);
CREATE FUNCTION sct_fid_private.envelope_valid(e jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path='' AS $$
 SELECT coalesce(pg_catalog.jsonb_typeof(e)='object'
 AND pg_catalog.jsonb_typeof(e->'v')='number' AND e->>'v'='1'
 AND pg_catalog.jsonb_typeof(e->'keyId')='string' AND e->>'keyId' ~ '^[A-Za-z0-9_.-]{1,80}$'
 AND pg_catalog.jsonb_typeof(e->'wrapIv')='string' AND e->>'wrapIv' ~ '^[0-9a-f]{24}$'
 AND pg_catalog.jsonb_typeof(e->'wrappedKey')='string' AND e->>'wrappedKey' ~ '^[0-9a-f]{96}$'
 AND pg_catalog.jsonb_typeof(e->'iv')='string' AND e->>'iv' ~ '^[0-9a-f]{24}$'
 AND pg_catalog.jsonb_typeof(e->'ciphertext')='string' AND e->>'ciphertext' ~ '^([0-9a-f]{2})+$' AND length(e->>'ciphertext') BETWEEN 34 AND 512
 AND (e-'v'-'keyId'-'wrapIv'-'wrappedKey'-'iv'-'ciphertext')='{}'::jsonb,false)
$$;
CREATE TABLE sct_fid_private.challenges(
 id uuid PRIMARY KEY, scope_id uuid NOT NULL UNIQUE REFERENCES sct_fid_private.scopes(id) ON DELETE CASCADE,
 fid_hash text NOT NULL CHECK(fid_hash ~ '^[0-9a-f]{64}$'),
 nonce_hash text NOT NULL CHECK(nonce_hash ~ '^[0-9a-f]{64}$'),
 fid_box jsonb NOT NULL CHECK(sct_fid_private.envelope_valid(fid_box)),
 nonce_box jsonb NOT NULL CHECK(sct_fid_private.envelope_valid(nonce_box)),
 created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
 expires_at timestamptz NOT NULL, started_at timestamptz,
 CHECK(expires_at>created_at)
);
CREATE TABLE sct_fid_private.proofs(
 id uuid PRIMARY KEY, scope_id uuid NOT NULL UNIQUE REFERENCES sct_fid_private.scopes(id) ON DELETE CASCADE,
 project text NOT NULL, app text NOT NULL, installation_id uuid NOT NULL,
 fid_hash text NOT NULL CHECK(fid_hash ~ '^[0-9a-f]{64}$'),
 fid_box jsonb NOT NULL CHECK(sct_fid_private.envelope_valid(fid_box)),
 verified_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
 expires_at timestamptz NOT NULL,
 UNIQUE(project,app,fid_hash), UNIQUE(project,app,installation_id),
 CHECK(expires_at>verified_at)
);
-- History is deliberately independent of auth.sessions; no plaintext FID,
-- IP, nonce or key. Limits count reservations, not successful deliveries.
CREATE TABLE sct_fid_private.attempts(
 id uuid PRIMARY KEY, session_id uuid NOT NULL,user_id uuid NOT NULL,congregation_id uuid NOT NULL,
 fid_hash text NOT NULL CHECK(fid_hash ~ '^[0-9a-f]{64}$'),
 ip_hash text NOT NULL CHECK(ip_hash ~ '^[0-9a-f]{64}$'),
 created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);
CREATE INDEX r36f3_attempt_time ON sct_fid_private.attempts(created_at);
CREATE INDEX r36f3_attempt_user ON sct_fid_private.attempts(user_id,created_at);
CREATE INDEX r36f3_attempt_session ON sct_fid_private.attempts(session_id,created_at);
CREATE INDEX r36f3_attempt_fid ON sct_fid_private.attempts(fid_hash,created_at);
CREATE INDEX r36f3_attempt_ip ON sct_fid_private.attempts(ip_hash,created_at);
ALTER TABLE sct_fid_private.control ENABLE ROW LEVEL SECURITY;
ALTER TABLE sct_fid_private.allowlist ENABLE ROW LEVEL SECURITY;
ALTER TABLE sct_fid_private.scopes ENABLE ROW LEVEL SECURITY;
ALTER TABLE sct_fid_private.challenges ENABLE ROW LEVEL SECURITY;
ALTER TABLE sct_fid_private.proofs ENABLE ROW LEVEL SECURITY;
ALTER TABLE sct_fid_private.attempts ENABLE ROW LEVEL SECURITY;
-- No proof in this phase can be classified as an actual destination.
CREATE VIEW sct_fid_private.real_destinations WITH (security_invoker=true) AS
 SELECT id,scope_id FROM sct_fid_private.proofs WHERE false;

CREATE FUNCTION sct_fid_private.retire_binding() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NEW.generation<>OLD.generation OR NEW.revision<>OLD.revision OR NEW.closed
 OR NEW.congregation_id IS DISTINCT FROM OLD.congregation_id
 OR NEW.user_id IS DISTINCT FROM OLD.user_id OR NEW.device_id IS DISTINCT FROM OLD.device_id
 OR NEW.secure_mode IS DISTINCT FROM OLD.secure_mode THEN
  DELETE FROM sct_fid_private.scopes WHERE session_id=OLD.session_id;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER r36f3_binding_retired AFTER UPDATE ON sct_device_private.bindings
 FOR EACH ROW EXECUTE FUNCTION sct_fid_private.retire_binding();
CREATE FUNCTION sct_fid_private.retire_allowlist() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NEW IS DISTINCT FROM OLD THEN DELETE FROM sct_fid_private.scopes WHERE allow_id=OLD.id; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER r36f3_allowlist_retired AFTER UPDATE ON sct_fid_private.allowlist
 FOR EACH ROW EXECUTE FUNCTION sct_fid_private.retire_allowlist();
CREATE FUNCTION sct_fid_private.retire_control() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF TG_OP='DELETE' THEN
  DELETE FROM sct_fid_private.scopes; RETURN OLD;
 END IF;
 IF NOT NEW.enabled THEN DELETE FROM sct_fid_private.scopes; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER r36f3_control_retired AFTER UPDATE OR DELETE ON sct_fid_private.control
 FOR EACH ROW EXECUTE FUNCTION sct_fid_private.retire_control();

CREATE FUNCTION sct_fid_private.enabled_guard() RETURNS void
LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
 PERFORM 1 FROM sct_fid_private.control WHERE singleton AND enabled AND mode='FIXTURE_ONLY' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FID_PROOF_DENIED' USING ERRCODE='42501'; END IF;
END $$;
CREATE FUNCTION sct_fid_private.scope_guard(p_scope uuid) RETURNS sct_fid_private.scopes
LANGUAGE plpgsql SET search_path='' AS $$
DECLARE s sct_fid_private.scopes%ROWTYPE; sid uuid;
BEGIN
 SELECT * INTO s FROM sct_fid_private.scopes WHERE id=p_scope;
 IF NOT FOUND OR s.user_id IS DISTINCT FROM auth.uid() THEN
  RAISE EXCEPTION 'FID_PROOF_DENIED' USING ERRCODE='42501'; END IF;
 sid:=sct_device_private.r36_require_context(s.congregation_id,s.generation,s.revision);
 IF sid<>s.session_id THEN RAISE EXCEPTION 'FID_PROOF_DENIED' USING ERRCODE='42501'; END IF;
 PERFORM sct_fid_private.enabled_guard();
 PERFORM 1 FROM sct_fid_private.allowlist a WHERE a.id=s.allow_id AND a.enabled
  AND a.user_id=s.user_id AND a.congregation_id=s.congregation_id AND a.project=s.project
  AND a.app=s.app AND a.installation_id=s.installation_id AND a.key_hash=s.key_hash FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FID_PROOF_DENIED' USING ERRCODE='42501'; END IF;
 SELECT * INTO s FROM sct_fid_private.scopes WHERE id=p_scope AND session_id=sid FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FID_PROOF_DENIED' USING ERRCODE='42501'; END IF;
 RETURN s;
END $$;
-- Only the fixture verifier role can call these private contracts. In F3
-- a disposable owner sets verified claims; no public or real runtime bridge.
CREATE FUNCTION sct_fid_private.open_scope(p_env uuid,p_gen bigint,p_rev bigint,p_project text,p_app text,
 p_install uuid,p_key text,p_consent boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid; a sct_fid_private.allowlist%ROWTYPE; s sct_fid_private.scopes%ROWTYPE; h text;
BEGIN
 sid:=sct_device_private.r36_require_context(p_env,p_gen,p_rev);
 PERFORM sct_fid_private.enabled_guard();
 IF p_consent IS DISTINCT FROM true OR p_key IS NULL OR p_key !~ '^04[0-9a-f]{128}$'
 THEN RAISE EXCEPTION 'FID_PROOF_DENIED' USING ERRCODE='42501'; END IF;
 h:=pg_catalog.encode(pg_catalog.sha256(pg_catalog.decode(p_key,'hex')),'hex');
 SELECT * INTO a FROM sct_fid_private.allowlist WHERE enabled AND user_id=auth.uid()
  AND congregation_id=p_env AND project=p_project AND app=p_app AND installation_id=p_install AND key_hash=h FOR SHARE;
 IF NOT FOUND OR EXISTS(SELECT 1 FROM sct_fid_private.scopes WHERE session_id=sid)
 THEN RAISE EXCEPTION 'FID_PROOF_DENIED' USING ERRCODE='42501'; END IF;
 INSERT INTO sct_fid_private.scopes(session_id,user_id,congregation_id,device_id,generation,revision,
  allow_id,project,app,installation_id,public_key,key_hash)
 SELECT sid,auth.uid(),p_env,b.device_id,p_gen,p_rev,a.id,a.project,a.app,a.installation_id,p_key,h
 FROM sct_device_private.bindings b WHERE b.session_id=sid RETURNING * INTO s;
 RETURN pg_catalog.to_jsonb(s);
END $$;
CREATE FUNCTION sct_fid_private.read_scope(p_scope uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN RETURN pg_catalog.to_jsonb(sct_fid_private.scope_guard(p_scope)); END $$;

CREATE FUNCTION sct_fid_private.begin_challenge(p_scope uuid,p_id uuid,p_fid_hash text,p_nonce_hash text,
 p_fid_box jsonb,p_nonce_box jsonb,p_ip_hash text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s sct_fid_private.scopes%ROWTYPE; t timestamptz;
BEGIN
 s:=sct_fid_private.scope_guard(p_scope); t:=pg_catalog.clock_timestamp();
 IF p_id IS NULL OR p_fid_hash IS NULL OR p_fid_hash !~ '^[0-9a-f]{64}$'
 OR p_nonce_hash IS NULL OR p_nonce_hash !~ '^[0-9a-f]{64}$'
 OR p_ip_hash IS NULL OR p_ip_hash !~ '^[0-9a-f]{64}$'
 OR NOT sct_fid_private.envelope_valid(p_fid_box) OR NOT sct_fid_private.envelope_valid(p_nonce_box)
 THEN RAISE EXCEPTION 'FID_PROOF_DENIED' USING ERRCODE='42501'; END IF;
 DELETE FROM sct_fid_private.challenges WHERE expires_at<=t;
 -- Existing active proof is never displaced by a pending challenge.
 IF EXISTS(SELECT 1 FROM sct_fid_private.challenges WHERE scope_id=s.id)
 OR EXISTS(SELECT 1 FROM sct_fid_private.proofs p WHERE p.project=s.project AND p.app=s.app
  AND p.scope_id<>s.id AND p.expires_at>t AND (p.fid_hash=p_fid_hash OR p.installation_id=s.installation_id))
 OR (SELECT count(*) FROM sct_fid_private.attempts WHERE created_at>t-interval '1 hour' AND user_id=s.user_id)>=5
 OR (SELECT count(*) FROM sct_fid_private.attempts WHERE created_at>t-interval '1 hour' AND session_id=s.session_id)>=5
 OR (SELECT count(*) FROM sct_fid_private.attempts WHERE created_at>t-interval '1 hour' AND fid_hash=p_fid_hash)>=5
 OR (SELECT count(*) FROM sct_fid_private.attempts WHERE created_at>t-interval '1 hour' AND ip_hash=p_ip_hash)>=5
 OR (SELECT count(*) FROM sct_fid_private.attempts WHERE created_at>t-interval '24 hours')>=200
 OR (SELECT count(*) FROM sct_fid_private.attempts)>=1000
 THEN RAISE EXCEPTION 'FID_PROOF_DENIED' USING ERRCODE='42501'; END IF;
 INSERT INTO sct_fid_private.attempts(id,session_id,user_id,congregation_id,fid_hash,ip_hash)
 VALUES(p_id,s.session_id,s.user_id,s.congregation_id,p_fid_hash,p_ip_hash);
 INSERT INTO sct_fid_private.challenges(id,scope_id,fid_hash,nonce_hash,fid_box,nonce_box,expires_at)
 VALUES(p_id,s.id,p_fid_hash,p_nonce_hash,p_fid_box,p_nonce_box,t+interval '5 minutes');
 RETURN p_id;
END $$;
CREATE FUNCTION sct_fid_private.start_challenge(p_scope uuid,p_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s sct_fid_private.scopes%ROWTYPE; c sct_fid_private.challenges%ROWTYPE;
BEGIN
 s:=sct_fid_private.scope_guard(p_scope);
 UPDATE sct_fid_private.challenges SET started_at=pg_catalog.clock_timestamp()
 WHERE id=p_id AND scope_id=s.id AND started_at IS NULL AND expires_at>pg_catalog.clock_timestamp()
 RETURNING * INTO c;
 IF NOT FOUND THEN RAISE EXCEPTION 'FID_PROOF_DENIED' USING ERRCODE='42501'; END IF;
 RETURN pg_catalog.to_jsonb(c);
END $$;
CREATE FUNCTION sct_fid_private.read_challenge(p_scope uuid,p_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s sct_fid_private.scopes%ROWTYPE; c sct_fid_private.challenges%ROWTYPE;
BEGIN
 s:=sct_fid_private.scope_guard(p_scope);
 SELECT * INTO c FROM sct_fid_private.challenges WHERE id=p_id AND scope_id=s.id
  AND started_at IS NOT NULL AND expires_at>pg_catalog.clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'FID_PROOF_DENIED' USING ERRCODE='42501'; END IF;
 RETURN pg_catalog.to_jsonb(c);
END $$;
-- TRUST BOUNDARY: caller is the isolated signature-verifying role, not
-- the client. It verifies ECDSA and decrypts AEAD BEFORE calling this CAS.
-- SQL rechecks nonce digest, exact immutable scope, started and expiry.
CREATE FUNCTION sct_fid_private.complete_verified(p_scope uuid,p_id uuid,p_nonce_hash text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s sct_fid_private.scopes%ROWTYPE; c sct_fid_private.challenges%ROWTYPE; t timestamptz;
BEGIN
 s:=sct_fid_private.scope_guard(p_scope); t:=pg_catalog.clock_timestamp();
 SELECT * INTO c FROM sct_fid_private.challenges WHERE id=p_id AND scope_id=s.id FOR UPDATE;
 IF NOT FOUND OR c.started_at IS NULL OR c.expires_at<=t OR c.nonce_hash IS DISTINCT FROM p_nonce_hash
 THEN RAISE EXCEPTION 'FID_PROOF_DENIED' USING ERRCODE='42501'; END IF;
 -- Conservative pilot: no live cross-scope takeover, even after proof.
 -- Explicit retirement/expiry + a fresh challenge is required. Same
 -- scope FID rotation is atomic and preserves the previous proof until CAS.
 IF EXISTS(SELECT 1 FROM sct_fid_private.proofs p WHERE p.project=s.project AND p.app=s.app
  AND p.scope_id<>s.id AND p.expires_at>t AND (p.fid_hash=c.fid_hash OR p.installation_id=s.installation_id))
 THEN RAISE EXCEPTION 'FID_PROOF_DENIED' USING ERRCODE='42501'; END IF;
 DELETE FROM sct_fid_private.proofs p WHERE p.scope_id=s.id OR
  (p.project=s.project AND p.app=s.app AND p.expires_at<=t
   AND (p.fid_hash=c.fid_hash OR p.installation_id=s.installation_id));
 INSERT INTO sct_fid_private.proofs(id,scope_id,project,app,installation_id,fid_hash,fid_box,expires_at)
 VALUES(c.id,s.id,s.project,s.app,s.installation_id,c.fid_hash,c.fid_box,t+interval '24 hours');
 -- A pending competing claim cannot be replayed after the winner retires.
 DELETE FROM sct_fid_private.challenges ch USING sct_fid_private.scopes other
 WHERE ch.scope_id=other.id AND (ch.scope_id=s.id OR
  (other.project=s.project AND other.app=s.app AND (ch.fid_hash=c.fid_hash OR other.installation_id=s.installation_id)));
 RETURN c.id;
END $$;
CREATE FUNCTION sct_fid_private.read_proof(p_scope uuid,p_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s sct_fid_private.scopes%ROWTYPE; p sct_fid_private.proofs%ROWTYPE;
BEGIN
 s:=sct_fid_private.scope_guard(p_scope);
 SELECT * INTO p FROM sct_fid_private.proofs WHERE id=p_id AND scope_id=s.id AND expires_at>pg_catalog.clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'FID_PROOF_DENIED' USING ERRCODE='42501'; END IF;
 RETURN pg_catalog.to_jsonb(p);
END $$;
CREATE FUNCTION sct_fid_private.rotate_box(p_scope uuid,p_id uuid,p_old jsonb,p_new jsonb) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s sct_fid_private.scopes%ROWTYPE; n integer;
BEGIN
 s:=sct_fid_private.scope_guard(p_scope);
 IF NOT sct_fid_private.envelope_valid(p_new) OR p_new->>'keyId' IS NOT DISTINCT FROM p_old->>'keyId'
 OR p_new->>'iv' IS DISTINCT FROM p_old->>'iv' OR p_new->>'ciphertext' IS DISTINCT FROM p_old->>'ciphertext'
 THEN RAISE EXCEPTION 'FID_PROOF_DENIED' USING ERRCODE='42501'; END IF;
 UPDATE sct_fid_private.proofs SET fid_box=p_new WHERE id=p_id AND scope_id=s.id
  AND expires_at>pg_catalog.clock_timestamp() AND fid_box=p_old;
 GET DIAGNOSTICS n=ROW_COUNT; RETURN n=1;
END $$;
CREATE FUNCTION sct_fid_private.revoke_scope(p_scope uuid) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid; n integer;
BEGIN
 sid:=sct_device_private.require_session();
 PERFORM pg_catalog.pg_advisory_xact_lock(351005::bigint);
 DELETE FROM sct_fid_private.scopes WHERE id=p_scope AND session_id=sid AND user_id=auth.uid();
 GET DIAGNOSTICS n=ROW_COUNT; RETURN n=1;
END $$;

REVOKE ALL ON ALL TABLES IN SCHEMA sct_fid_private FROM PUBLIC,anon,authenticated,service_role,authenticator,sct_push_worker_simulated,sct_fid_proof_fixture;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA sct_fid_private FROM PUBLIC,anon,authenticated,service_role,authenticator,sct_push_worker_simulated,sct_fid_proof_fixture;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA sct_fid_private FROM PUBLIC,anon,authenticated,service_role,authenticator,sct_push_worker_simulated,sct_fid_proof_fixture;
GRANT USAGE ON SCHEMA sct_fid_private TO sct_fid_proof_fixture;
GRANT EXECUTE ON FUNCTION sct_fid_private.open_scope(uuid,bigint,bigint,text,text,uuid,text,boolean),
 sct_fid_private.read_scope(uuid),sct_fid_private.begin_challenge(uuid,uuid,text,text,jsonb,jsonb,text),
 sct_fid_private.start_challenge(uuid,uuid),sct_fid_private.read_challenge(uuid,uuid),
 sct_fid_private.complete_verified(uuid,uuid,text),sct_fid_private.read_proof(uuid,uuid),
 sct_fid_private.rotate_box(uuid,uuid,jsonb,jsonb),sct_fid_private.revoke_scope(uuid)
 TO sct_fid_proof_fixture;
