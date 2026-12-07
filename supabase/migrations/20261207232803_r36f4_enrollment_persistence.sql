-- Candidate for the versioned F4 enrollment storage. No hosted application.
-- No runtime role, public endpoint, provider, activation or delivery grant.
CREATE SCHEMA sct_enrollment_private;
REVOKE ALL ON SCHEMA sct_enrollment_private FROM PUBLIC, anon, authenticated, service_role, authenticator, sct_attestation_fixture, sct_fid_proof_fixture;

-- One trust namespace per database/project. CRL is shared, JWKS issuer must be
-- provisioned by a trusted bootstrap after separate authorization (initially NULL).
CREATE TABLE sct_enrollment_private.trust_sources (
 kind text PRIMARY KEY CHECK(kind IN ('crl','jwks')),
 source_url text,
 revision bigint NOT NULL DEFAULT 0 CHECK(revision>=0),
 ready boolean NOT NULL DEFAULT false,
 document_hash text CHECK(document_hash ~ '^[0-9a-f]{64}$'),
 expires_at timestamptz,
 CHECK((kind='crl' AND source_url IS NOT DISTINCT FROM 'https://android.googleapis.com/attestation/status')
    OR (kind='jwks' AND (source_url IS NULL OR source_url ~ '^https://[a-z0-9]{20}\.supabase\.co/auth/v1/\.well-known/jwks\.json$'))),
 CHECK((ready AND revision>0 AND source_url IS NOT NULL AND document_hash IS NOT NULL AND expires_at IS NOT NULL)
    OR (NOT ready AND document_hash IS NULL AND expires_at IS NULL))
);
INSERT INTO sct_enrollment_private.trust_sources(kind,source_url)
 VALUES('crl','https://android.googleapis.com/attestation/status'),('jwks',NULL);

-- No FK cascade on auth.sessions: retired IDs must not be reusable after logout.
-- No nonce plaintext, FID, private key, JWT, certificate chain or device metadata.
CREATE TABLE sct_enrollment_private.reservations (
 installation_id uuid PRIMARY KEY,
 account_id uuid NOT NULL,
 environment_id uuid NOT NULL,
 session_id uuid NOT NULL,
 nonce_hash text NOT NULL UNIQUE CHECK(nonce_hash ~ '^[0-9a-f]{64}$'),
 created_at timestamptz NOT NULL,
 expires_at timestamptz NOT NULL CHECK(expires_at>created_at AND expires_at<=created_at+interval '5 minutes'),
 state text NOT NULL CHECK(state IN ('RESERVED','VERIFYING','DIAGNOSTIC_VERIFIED','REJECTED','REVOKED')),
 public_key_hex text CHECK(public_key_hex ~ '^04[0-9a-f]{128}$'),
 attempt_id uuid UNIQUE,
 crl_revision bigint CHECK(crl_revision>0),
 jwks_revision bigint CHECK(jwks_revision>0),
 crl_document_hash text CHECK(crl_document_hash ~ '^[0-9a-f]{64}$'),
 jwks_document_hash text CHECK(jwks_document_hash ~ '^[0-9a-f]{64}$'),
 verified_at timestamptz,
 CHECK((public_key_hex IS NULL)=(attempt_id IS NULL)),
 CHECK(state <> 'RESERVED' OR attempt_id IS NULL),
 CHECK(state NOT IN ('VERIFYING','DIAGNOSTIC_VERIFIED','REJECTED') OR attempt_id IS NOT NULL),
 CHECK((crl_revision IS NULL)=(jwks_revision IS NULL) AND (crl_revision IS NULL)=(verified_at IS NULL)),
 CHECK((verified_at IS NULL)=(crl_document_hash IS NULL) AND (verified_at IS NULL)=(jwks_document_hash IS NULL)),
 CHECK(state <> 'DIAGNOSTIC_VERIFIED' OR verified_at IS NOT NULL)
);
CREATE INDEX sct_enrollment_active_scope_idx ON sct_enrollment_private.reservations(account_id,environment_id,expires_at)
 WHERE state IN ('RESERVED','VERIFYING');
ALTER TABLE sct_enrollment_private.trust_sources ENABLE ROW LEVEL SECURITY;
ALTER TABLE sct_enrollment_private.reservations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ALL TABLES IN SCHEMA sct_enrollment_private FROM PUBLIC, anon, authenticated, service_role, authenticator, sct_attestation_fixture, sct_fid_proof_fixture;

-- Owner-only candidate. The caller must be trusted; these are NOT JWT/RPC endpoints.
-- Check real session ownership and real active membership under locks. Neither a
-- claim nor the preflight synthetic scope table is accepted as authorization.
CREATE FUNCTION sct_enrollment_private.lock_live_scope(p_account uuid,p_env uuid,p_session uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $i14$
DECLARE deadline timestamptz;
BEGIN
 SELECT not_after INTO deadline FROM auth.sessions WHERE id=p_session AND user_id=p_account FOR SHARE;
 IF NOT FOUND THEN RETURN false; END IF;
 PERFORM 1 FROM public.congregation_members WHERE congregation_id=p_env AND user_id=p_account AND status='ACTIVE' FOR UPDATE;
 IF NOT FOUND THEN RETURN false; END IF;
 RETURN deadline IS NULL OR deadline>clock_timestamp();
END $i14$;

CREATE FUNCTION sct_enrollment_private.reserve(p_account uuid,p_env uuid,p_session uuid,p_install uuid,p_hash text,p_ttl integer)
RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $i14$
DECLARE t timestamptz;
BEGIN
 IF p_install IS NULL OR p_hash IS NULL OR p_hash !~ '^[0-9a-f]{64}$' OR p_ttl IS NULL OR p_ttl<1 OR p_ttl>300000
    OR NOT sct_enrollment_private.lock_live_scope(p_account,p_env,p_session) THEN RETURN false; END IF;
 t:=clock_timestamp();
 -- Conservative diagnostic bound; durable tombstones are not deleted here.
 IF (SELECT count(*) FROM sct_enrollment_private.reservations WHERE account_id=p_account AND environment_id=p_env
      AND state IN ('RESERVED','VERIFYING') AND expires_at>t)>=8 THEN RETURN false; END IF;
 INSERT INTO sct_enrollment_private.reservations(installation_id,account_id,environment_id,session_id,nonce_hash,created_at,expires_at,state)
 VALUES(p_install,p_account,p_env,p_session,p_hash,t,t+p_ttl*interval '1 millisecond','RESERVED') ON CONFLICT DO NOTHING;
 RETURN FOUND;
END $i14$;

CREATE FUNCTION sct_enrollment_private.claim(p_account uuid,p_env uuid,p_session uuid,p_install uuid,p_hash text,p_key text,p_attempt uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $i14$
DECLARE r sct_enrollment_private.reservations%ROWTYPE;
BEGIN
 IF p_hash IS NULL OR p_hash !~ '^[0-9a-f]{64}$' OR p_key IS NULL OR p_key !~ '^04[0-9a-f]{128}$' OR p_attempt IS NULL
    OR NOT sct_enrollment_private.lock_live_scope(p_account,p_env,p_session) THEN RETURN false; END IF;
 SELECT * INTO r FROM sct_enrollment_private.reservations WHERE installation_id=p_install AND account_id=p_account
   AND environment_id=p_env AND session_id=p_session FOR UPDATE;
 IF NOT FOUND OR r.state<>'RESERVED' OR r.nonce_hash<>p_hash OR r.expires_at<=clock_timestamp() THEN RETURN false; END IF;
 BEGIN
  UPDATE sct_enrollment_private.reservations SET state='VERIFYING',public_key_hex=p_key,attempt_id=p_attempt WHERE installation_id=p_install;
 EXCEPTION WHEN unique_violation THEN RETURN false;
 END;
 RETURN true;
END $i14$;

CREATE FUNCTION sct_enrollment_private.begin_refresh(p_kind text,p_url text)
RETURNS bigint LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $i14$
DECLARE rev bigint;
BEGIN
 IF p_url IS NULL THEN RETURN NULL; END IF;
 UPDATE sct_enrollment_private.trust_sources SET revision=revision+1,ready=false,document_hash=NULL,expires_at=NULL
   WHERE kind=p_kind AND source_url=p_url RETURNING revision INTO rev;
 RETURN rev;
END $i14$;
CREATE FUNCTION sct_enrollment_private.publish_refresh(p_kind text,p_url text,p_rev bigint,p_hash text,p_deadline timestamptz)
RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $i14$
DECLARE r sct_enrollment_private.trust_sources%ROWTYPE; t timestamptz;
BEGIN
 SELECT * INTO r FROM sct_enrollment_private.trust_sources WHERE kind=p_kind FOR UPDATE;
 IF NOT FOUND OR r.ready OR r.source_url IS NULL OR r.source_url IS DISTINCT FROM p_url OR r.revision IS DISTINCT FROM p_rev
    OR r.revision<=0 OR p_hash IS NULL OR p_hash !~ '^[0-9a-f]{64}$' THEN RETURN false; END IF;
 t:=clock_timestamp();
 IF p_deadline IS NULL OR p_deadline<=t OR p_deadline>t+interval '1 hour' THEN RETURN false; END IF;
 UPDATE sct_enrollment_private.trust_sources SET ready=true,document_hash=p_hash,expires_at=p_deadline WHERE kind=p_kind;
 RETURN true;
END $i14$;

-- Lock order: global CRL -> project JWKS -> session -> membership -> reservation.
-- Historical diagnostic only. This function cannot activate a device or dispatch.
CREATE FUNCTION sct_enrollment_private.finish(p_account uuid,p_env uuid,p_session uuid,p_install uuid,p_attempt uuid,
 p_key text,p_verified boolean,p_crl bigint,p_crl_hash text,p_jwks bigint,p_jwks_hash text,p_token_exp bigint)
RETURNS text LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $i14$
DECLARE c sct_enrollment_private.trust_sources%ROWTYPE; j sct_enrollment_private.trust_sources%ROWTYPE;
 r sct_enrollment_private.reservations%ROWTYPE; live boolean; t timestamptz;
BEGIN
 SELECT * INTO c FROM sct_enrollment_private.trust_sources WHERE kind='crl' FOR UPDATE;
 SELECT * INTO j FROM sct_enrollment_private.trust_sources WHERE kind='jwks' FOR UPDATE;
 live:=sct_enrollment_private.lock_live_scope(p_account,p_env,p_session);
 SELECT * INTO r FROM sct_enrollment_private.reservations WHERE installation_id=p_install AND account_id=p_account
   AND environment_id=p_env AND session_id=p_session FOR UPDATE;
 IF NOT FOUND OR r.state<>'VERIFYING' OR r.attempt_id IS DISTINCT FROM p_attempt OR r.public_key_hex IS DISTINCT FROM p_key THEN RETURN 'DENIED'; END IF;
 -- Session expiry can advance while waiting for the installation lock.
 IF live IS TRUE THEN live:=sct_enrollment_private.lock_live_scope(p_account,p_env,p_session); END IF;
 t:=clock_timestamp();
 IF live IS DISTINCT FROM true OR r.expires_at<=t OR p_verified IS DISTINCT FROM true OR
    c.ready IS DISTINCT FROM true OR j.ready IS DISTINCT FROM true OR
    c.revision IS DISTINCT FROM p_crl OR j.revision IS DISTINCT FROM p_jwks OR
    c.document_hash IS DISTINCT FROM p_crl_hash OR j.document_hash IS DISTINCT FROM p_jwks_hash OR
    c.expires_at IS NULL OR j.expires_at IS NULL OR c.expires_at<=t OR j.expires_at<=t OR
    p_token_exp IS NULL OR p_token_exp<=extract(epoch FROM t) THEN
  UPDATE sct_enrollment_private.reservations SET state='REJECTED' WHERE installation_id=p_install;
  RETURN 'REJECTED';
 END IF;
 UPDATE sct_enrollment_private.reservations SET state='DIAGNOSTIC_VERIFIED',crl_revision=p_crl,jwks_revision=p_jwks,crl_document_hash=p_crl_hash,jwks_document_hash=p_jwks_hash,verified_at=t WHERE installation_id=p_install;
 RETURN 'DIAGNOSTIC_VERIFIED';
END $i14$;
CREATE FUNCTION sct_enrollment_private.retire(p_account uuid,p_env uuid,p_session uuid,p_install uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $i14$
BEGIN
 -- Trusted owner can retire an exact existing scope even after logout.
 UPDATE sct_enrollment_private.reservations SET state='REVOKED' WHERE installation_id=p_install AND account_id=p_account AND environment_id=p_env AND session_id=p_session;
 RETURN FOUND;
END $i14$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA sct_enrollment_private FROM PUBLIC, anon, authenticated, service_role, authenticator, sct_attestation_fixture, sct_fid_proof_fixture;
