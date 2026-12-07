-- R3.6-F4 I8: transactional Android Key Attestation challenge store (fixture).
-- Does not modify prior F3 migrations. No hosted mutation. Production attestation
-- acceptance remains blocked in application code (I6_PRODUCTION_ACCEPTANCE).

DO $$
DECLARE rid oid;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='sct_attestation_fixture') THEN
  CREATE ROLE sct_attestation_fixture NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOBYPASSRLS NOREPLICATION;
 END IF;
 SELECT oid INTO STRICT rid FROM pg_catalog.pg_roles WHERE rolname='sct_attestation_fixture';
 IF (SELECT rolsuper OR rolbypassrls OR rolinherit OR rolcanlogin OR rolcreaterole OR rolcreatedb OR rolreplication
     FROM pg_catalog.pg_roles WHERE oid=rid)
 THEN RAISE EXCEPTION 'SCT_ATTESTATION_ROLE_INSECURE'; END IF;
 GRANT sct_attestation_fixture TO postgres WITH INHERIT FALSE, SET TRUE;
END $$;

CREATE SCHEMA IF NOT EXISTS sct_attestation_private;
REVOKE ALL ON SCHEMA sct_attestation_private FROM PUBLIC, anon, authenticated, service_role, authenticator;
GRANT USAGE ON SCHEMA sct_attestation_private TO sct_attestation_fixture;

CREATE TABLE IF NOT EXISTS sct_attestation_private.challenges (
  challenge_hex text PRIMARY KEY CHECK (challenge_hex ~ '^[0-9a-f]{32,256}$'),
  account_id text NOT NULL CHECK (char_length(account_id) BETWEEN 1 AND 128),
  environment_id text NOT NULL CHECK (char_length(environment_id) BETWEEN 1 AND 128),
  installation_id uuid NOT NULL,
  session_id text NOT NULL CHECK (char_length(session_id) BETWEEN 1 AND 128),
  public_key_hex text NOT NULL CHECK (public_key_hex ~ '^[0-9a-f]{130}$'),
  binding_key text NOT NULL CHECK (char_length(binding_key) BETWEEN 1 AND 1024),
  expires_at timestamptz NOT NULL,
  consumed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (expires_at > created_at)
);

CREATE INDEX IF NOT EXISTS sct_attestation_challenges_env_exp
  ON sct_attestation_private.challenges (environment_id, expires_at);
CREATE INDEX IF NOT EXISTS sct_attestation_challenges_binding
  ON sct_attestation_private.challenges (binding_key);

REVOKE ALL ON TABLE sct_attestation_private.challenges FROM PUBLIC, anon, authenticated, service_role, authenticator, sct_attestation_fixture;

-- Atomic issue: collision and binding validation; server clock via clock_timestamp().
CREATE OR REPLACE FUNCTION sct_attestation_private.issue_challenge(
  p_challenge_hex text,
  p_account_id text,
  p_environment_id text,
  p_installation_id uuid,
  p_session_id text,
  p_public_key_hex text,
  p_binding_key text,
  p_ttl_ms bigint
) RETURNS timestamptz
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  t timestamptz := clock_timestamp();
  exp timestamptz;
BEGIN
  IF p_challenge_hex IS NULL OR p_challenge_hex !~ '^[0-9a-f]{32,256}$'
     OR p_account_id IS NULL OR char_length(btrim(p_account_id)) < 1
     OR p_environment_id IS NULL OR char_length(btrim(p_environment_id)) < 1
     OR p_installation_id IS NULL
     OR p_session_id IS NULL OR char_length(btrim(p_session_id)) < 1
     OR p_public_key_hex IS NULL OR p_public_key_hex !~ '^[0-9a-f]{130}$'
     OR p_binding_key IS NULL OR char_length(p_binding_key) < 1
     OR p_ttl_ms IS NULL OR p_ttl_ms < 1 OR p_ttl_ms > 86400000
  THEN RAISE EXCEPTION 'ATTESTATION_DENIED' USING ERRCODE = '42501'; END IF;

  DELETE FROM sct_attestation_private.challenges WHERE expires_at <= t AND consumed_at IS NULL;

  exp := t + make_interval(secs => (p_ttl_ms::numeric / 1000.0));

  BEGIN
    INSERT INTO sct_attestation_private.challenges(
      challenge_hex, account_id, environment_id, installation_id, session_id,
      public_key_hex, binding_key, expires_at, created_at)
    VALUES (
      lower(p_challenge_hex), btrim(p_account_id), btrim(p_environment_id), p_installation_id,
      btrim(p_session_id), lower(p_public_key_hex), p_binding_key, exp, t);
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'ATTESTATION_DENIED' USING ERRCODE = '42501';
  END;

  RETURN exp;
END;
$$;

-- Single-use consume with row lock; binding must match exactly; expired/unknown deny.
CREATE OR REPLACE FUNCTION sct_attestation_private.consume_challenge(
  p_challenge_hex text,
  p_binding_key text,
  p_now timestamptz DEFAULT NULL
) RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  t timestamptz := COALESCE(p_now, clock_timestamp());
  row sct_attestation_private.challenges%ROWTYPE;
BEGIN
  IF p_challenge_hex IS NULL OR p_challenge_hex !~ '^[0-9a-f]{32,256}$'
     OR p_binding_key IS NULL OR char_length(p_binding_key) < 1
  THEN RAISE EXCEPTION 'ATTESTATION_DENIED' USING ERRCODE = '42501'; END IF;

  SELECT * INTO row
  FROM sct_attestation_private.challenges
  WHERE challenge_hex = lower(p_challenge_hex)
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'ATTESTATION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF row.consumed_at IS NOT NULL THEN
    RAISE EXCEPTION 'ATTESTATION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF row.expires_at <= t THEN
    RAISE EXCEPTION 'ATTESTATION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF row.binding_key IS DISTINCT FROM p_binding_key THEN
    RAISE EXCEPTION 'ATTESTATION_DENIED' USING ERRCODE = '42501';
  END IF;

  UPDATE sct_attestation_private.challenges
  SET consumed_at = t
  WHERE challenge_hex = row.challenge_hex AND consumed_at IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ATTESTATION_DENIED' USING ERRCODE = '42501';
  END IF;
  RETURN true;
END;
$$;

REVOKE ALL ON FUNCTION sct_attestation_private.issue_challenge(text,text,text,uuid,text,text,text,bigint)
  FROM PUBLIC, anon, authenticated, service_role, authenticator;
REVOKE ALL ON FUNCTION sct_attestation_private.consume_challenge(text,text,timestamptz)
  FROM PUBLIC, anon, authenticated, service_role, authenticator;
GRANT EXECUTE ON FUNCTION sct_attestation_private.issue_challenge(text,text,text,uuid,text,text,text,bigint)
  TO sct_attestation_fixture;
GRANT EXECUTE ON FUNCTION sct_attestation_private.consume_challenge(text,text,timestamptz)
  TO sct_attestation_fixture;
