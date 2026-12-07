-- I14 disposable PostgreSQL diagnostic fixture. NOT a deployable migration.
-- Only invoked by Database Validation against its local disposable instance.
BEGIN;
CREATE SCHEMA sct_i14_ci;
REVOKE ALL ON SCHEMA sct_i14_ci FROM PUBLIC, anon, authenticated, service_role, authenticator;
GRANT USAGE ON SCHEMA sct_i14_ci TO sct_attestation_fixture;
CREATE TABLE sct_i14_ci.scopes (
  account_id uuid NOT NULL, environment_id uuid NOT NULL, session_id uuid NOT NULL,
  active boolean NOT NULL DEFAULT true,
  PRIMARY KEY(account_id,environment_id,session_id)
);
CREATE TABLE sct_i14_ci.reservations (
  installation_id uuid PRIMARY KEY,
  account_id uuid NOT NULL, environment_id uuid NOT NULL, session_id uuid NOT NULL,
  nonce_hash text NOT NULL UNIQUE CHECK(nonce_hash ~ '^[0-9a-f]{64}$'),
  created_at timestamptz NOT NULL, expires_at timestamptz NOT NULL CHECK(expires_at>created_at),
  state text NOT NULL CHECK(state IN ('RESERVED','VERIFYING','DIAGNOSTIC_VERIFIED','REJECTED','REVOKED')),
  public_key_hex text CHECK(public_key_hex ~ '^04[0-9a-f]{128}$'),
  attempt_id uuid UNIQUE,
  requires_fence boolean NOT NULL DEFAULT false,
  crl_revision bigint,
  jwks_revision bigint,
  CHECK((crl_revision IS NULL)=(jwks_revision IS NULL)),
  CHECK(NOT requires_fence OR state <> 'DIAGNOSTIC_VERIFIED' OR crl_revision IS NOT NULL),
  FOREIGN KEY(account_id,environment_id,session_id) REFERENCES sct_i14_ci.scopes(account_id,environment_id,session_id),
  CHECK((public_key_hex IS NULL)=(attempt_id IS NULL)),
  CHECK(state <> 'RESERVED' OR attempt_id IS NULL),
  CHECK(state NOT IN ('VERIFYING','DIAGNOSTIC_VERIFIED','REJECTED') OR attempt_id IS NOT NULL)
);
-- Shared diagnostic source epochs. Each trusted fixture environment has its own namespace.
CREATE TABLE sct_i14_ci.trust_sources (
  environment_id uuid NOT NULL,
  kind text NOT NULL CHECK(kind IN ('crl','jwks')),
  revision bigint NOT NULL CHECK(revision>0),
  ready boolean NOT NULL,
  expires_at timestamptz,
  PRIMARY KEY(environment_id,kind),
  CHECK(ready=(expires_at IS NOT NULL))
);
ALTER TABLE sct_i14_ci.trust_sources ENABLE ROW LEVEL SECURITY;
ALTER TABLE sct_i14_ci.scopes ENABLE ROW LEVEL SECURITY;
ALTER TABLE sct_i14_ci.reservations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ALL TABLES IN SCHEMA sct_i14_ci FROM PUBLIC, anon, authenticated, service_role, authenticator, sct_attestation_fixture;

-- Trusted fixture role only. Scope row lock is always acquired before installation row.
-- Scope entries are synthetic and provisioned by the test harness, not Auth claims.
CREATE FUNCTION sct_i14_ci.reserve(p_account uuid,p_env uuid,p_session uuid,p_install uuid,p_hash text,p_ttl integer)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE enabled boolean; t timestamptz;
BEGIN
  IF p_account IS NULL OR p_env IS NULL OR p_session IS NULL OR p_install IS NULL OR p_hash IS NULL
     OR p_hash !~ '^[0-9a-f]{64}$' OR p_ttl IS NULL OR p_ttl<1 OR p_ttl>300000 THEN RETURN false; END IF;
  SELECT active INTO enabled FROM sct_i14_ci.scopes
    WHERE account_id=p_account AND environment_id=p_env AND session_id=p_session FOR UPDATE;
  IF enabled IS DISTINCT FROM true THEN RETURN false; END IF;
  t:=clock_timestamp();
  INSERT INTO sct_i14_ci.reservations(installation_id,account_id,environment_id,session_id,nonce_hash,created_at,expires_at,state)
    VALUES(p_install,p_account,p_env,p_session,p_hash,t,t+p_ttl*interval '1 millisecond','RESERVED')
    ON CONFLICT DO NOTHING;
  RETURN FOUND;
END $$;

CREATE FUNCTION sct_i14_ci.claim(p_account uuid,p_env uuid,p_session uuid,p_install uuid,p_hash text,p_key text,p_attempt uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE enabled boolean; r sct_i14_ci.reservations%ROWTYPE;
BEGIN
  IF p_hash IS NULL OR p_hash !~ '^[0-9a-f]{64}$' OR p_key IS NULL OR p_key !~ '^04[0-9a-f]{128}$'
     OR p_attempt IS NULL THEN RETURN false; END IF;
  SELECT active INTO enabled FROM sct_i14_ci.scopes
    WHERE account_id=p_account AND environment_id=p_env AND session_id=p_session FOR UPDATE;
  IF enabled IS DISTINCT FROM true THEN RETURN false; END IF;
  SELECT * INTO r FROM sct_i14_ci.reservations WHERE installation_id=p_install
    AND account_id=p_account AND environment_id=p_env AND session_id=p_session FOR UPDATE;
  IF NOT FOUND THEN RETURN false; END IF;
  IF r.state<>'RESERVED' OR r.nonce_hash<>p_hash OR r.expires_at<=clock_timestamp() THEN RETURN false; END IF;
  BEGIN
    UPDATE sct_i14_ci.reservations SET state='VERIFYING',public_key_hex=p_key,attempt_id=p_attempt
      WHERE installation_id=p_install;
  EXCEPTION WHEN unique_violation THEN RETURN false;
  END;
  RETURN true;
END $$;

-- p_verified is a result from the trusted test verifier, not a client assertion.
-- No grant of real operational capability; terminal rejection is durable.
CREATE FUNCTION sct_i14_ci.finish(p_account uuid,p_env uuid,p_session uuid,p_install uuid,p_attempt uuid,p_key text,p_verified boolean)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE enabled boolean; r sct_i14_ci.reservations%ROWTYPE;
BEGIN
  SELECT active INTO enabled FROM sct_i14_ci.scopes
    WHERE account_id=p_account AND environment_id=p_env AND session_id=p_session FOR UPDATE;
  IF NOT FOUND THEN RETURN 'DENIED'; END IF;
  SELECT * INTO r FROM sct_i14_ci.reservations WHERE installation_id=p_install
    AND account_id=p_account AND environment_id=p_env AND session_id=p_session FOR UPDATE;
  IF NOT FOUND THEN RETURN 'DENIED'; END IF;
  IF r.requires_fence OR r.state<>'VERIFYING' OR r.attempt_id IS DISTINCT FROM p_attempt
     OR r.public_key_hex IS DISTINCT FROM p_key THEN RETURN 'DENIED'; END IF;
  IF enabled IS DISTINCT FROM true OR r.expires_at<=clock_timestamp() OR p_verified IS DISTINCT FROM true THEN
    UPDATE sct_i14_ci.reservations SET state='REJECTED' WHERE installation_id=p_install;
    RETURN 'REJECTED';
  END IF;
  UPDATE sct_i14_ci.reservations SET state='DIAGNOSTIC_VERIFIED' WHERE installation_id=p_install;
  RETURN 'DIAGNOSTIC_VERIFIED';
END $$;

-- Per-installation tombstone; no re-enrollment using the retired ID.
CREATE FUNCTION sct_i14_ci.revoke(p_account uuid,p_env uuid,p_session uuid,p_install uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM 1 FROM sct_i14_ci.scopes
    WHERE account_id=p_account AND environment_id=p_env AND session_id=p_session FOR UPDATE;
  IF NOT FOUND THEN RETURN false; END IF;
  UPDATE sct_i14_ci.reservations SET state='REVOKED' WHERE installation_id=p_install
    AND account_id=p_account AND environment_id=p_env AND session_id=p_session;
  RETURN FOUND;
END $$;
-- A refresh invalidates the preceding epoch BEFORE any external fetch.
-- A superseded publisher cannot restore its older result (compare-and-set).
CREATE FUNCTION sct_i14_ci.begin_trust_refresh(p_env uuid,p_kind text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $i14$
DECLARE rev bigint;
BEGIN
  IF p_env IS NULL OR p_kind IS NULL OR p_kind NOT IN ('crl','jwks') OR
     NOT EXISTS(SELECT 1 FROM sct_i14_ci.scopes WHERE environment_id=p_env) THEN RETURN NULL; END IF;
  INSERT INTO sct_i14_ci.trust_sources AS t(environment_id,kind,revision,ready)
    VALUES(p_env,p_kind,1,false)
    ON CONFLICT(environment_id,kind) DO UPDATE SET revision=t.revision+1,ready=false,expires_at=NULL
    RETURNING revision INTO rev;
  RETURN rev;
END $i14$;
CREATE FUNCTION sct_i14_ci.publish_trust_refresh(p_env uuid,p_kind text,p_revision bigint,p_deadline_ms bigint)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $i14$
DECLARE r sct_i14_ci.trust_sources%ROWTYPE; deadline timestamptz; t timestamptz;
BEGIN
  IF p_deadline_ms IS NULL OR p_deadline_ms<1 OR p_deadline_ms>253402300799000 THEN RETURN false; END IF;
  SELECT * INTO r FROM sct_i14_ci.trust_sources WHERE environment_id=p_env AND kind=p_kind FOR UPDATE;
  IF NOT FOUND THEN RETURN false; END IF;
  IF r.ready OR r.revision IS DISTINCT FROM p_revision THEN RETURN false; END IF;
  t:=clock_timestamp();deadline:=to_timestamp(p_deadline_ms::double precision/1000.0);
  IF deadline<=t OR deadline>t+interval '1 hour 5 seconds' THEN RETURN false; END IF;
  UPDATE sct_i14_ci.trust_sources SET ready=true,expires_at=deadline WHERE environment_id=p_env AND kind=p_kind;
  RETURN true;
END $i14$;
CREATE FUNCTION sct_i14_ci.reserve_fenced(p_account uuid,p_env uuid,p_session uuid,p_install uuid,p_hash text,p_ttl integer)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $i14$
BEGIN
  IF NOT sct_i14_ci.reserve(p_account,p_env,p_session,p_install,p_hash,p_ttl) THEN RETURN false; END IF;
  UPDATE sct_i14_ci.reservations SET requires_fence=true WHERE installation_id=p_install;
  RETURN FOUND;
END $i14$;
-- All source rows are locked in a fixed order, then scope and reservation.
-- A refresh that commits first invalidates stale evidence. A finalization that
-- commits first is only historical diagnostic evidence, never reusable authorization.
CREATE FUNCTION sct_i14_ci.finish_fenced(p_account uuid,p_env uuid,p_session uuid,p_install uuid,
  p_attempt uuid,p_key text,p_verified boolean,p_crl bigint,p_jwks bigint,p_token_exp bigint)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $i14$
DECLARE c sct_i14_ci.trust_sources%ROWTYPE; j sct_i14_ci.trust_sources%ROWTYPE;
        r sct_i14_ci.reservations%ROWTYPE; enabled boolean; t timestamptz;
BEGIN
  SELECT * INTO c FROM sct_i14_ci.trust_sources WHERE environment_id=p_env AND kind='crl' FOR UPDATE;
  SELECT * INTO j FROM sct_i14_ci.trust_sources WHERE environment_id=p_env AND kind='jwks' FOR UPDATE;
  SELECT active INTO enabled FROM sct_i14_ci.scopes WHERE account_id=p_account AND environment_id=p_env AND session_id=p_session FOR UPDATE;
  IF NOT FOUND THEN RETURN 'DENIED'; END IF;
  SELECT * INTO r FROM sct_i14_ci.reservations WHERE installation_id=p_install
    AND account_id=p_account AND environment_id=p_env AND session_id=p_session FOR UPDATE;
  IF NOT FOUND THEN RETURN 'DENIED'; END IF;
  IF NOT r.requires_fence OR r.state<>'VERIFYING' OR r.attempt_id IS DISTINCT FROM p_attempt
     OR r.public_key_hex IS DISTINCT FROM p_key THEN RETURN 'DENIED'; END IF;
  t:=clock_timestamp();
  IF enabled IS DISTINCT FROM true OR r.expires_at<=t OR p_verified IS DISTINCT FROM true
     OR c.ready IS DISTINCT FROM true OR j.ready IS DISTINCT FROM true
     OR c.revision IS DISTINCT FROM p_crl OR j.revision IS DISTINCT FROM p_jwks
     OR c.expires_at IS NULL OR j.expires_at IS NULL OR c.expires_at<=t OR j.expires_at<=t
     OR p_token_exp IS NULL OR p_token_exp<=extract(epoch FROM t) THEN
    UPDATE sct_i14_ci.reservations SET state='REJECTED' WHERE installation_id=p_install;
    RETURN 'REJECTED';
  END IF;
  UPDATE sct_i14_ci.reservations SET state='DIAGNOSTIC_VERIFIED',crl_revision=p_crl,jwks_revision=p_jwks
    WHERE installation_id=p_install;
  RETURN 'DIAGNOSTIC_VERIFIED';
END $i14$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA sct_i14_ci FROM PUBLIC, anon, authenticated, service_role, authenticator;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA sct_i14_ci TO sct_attestation_fixture;
COMMIT;
