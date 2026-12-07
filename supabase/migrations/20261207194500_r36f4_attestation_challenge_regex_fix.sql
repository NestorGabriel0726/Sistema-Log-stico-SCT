-- I8 fix: PostgreSQL POSIX regex rejects upper bound > 255 in {m,n}.
-- Do not modify 20261207190000_*; replace validators via new versioned migration.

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
  hx text;
BEGIN
  hx := lower(btrim(COALESCE(p_challenge_hex, '')));
  IF hx IS NULL OR char_length(hx) < 32 OR char_length(hx) > 256
     OR hx !~ '^[0-9a-f]+$'
     OR p_account_id IS NULL OR char_length(btrim(p_account_id)) < 1
     OR p_environment_id IS NULL OR char_length(btrim(p_environment_id)) < 1
     OR p_installation_id IS NULL
     OR p_session_id IS NULL OR char_length(btrim(p_session_id)) < 1
     OR p_public_key_hex IS NULL OR lower(btrim(p_public_key_hex)) !~ '^[0-9a-f]{130}$'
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
      hx, btrim(p_account_id), btrim(p_environment_id), p_installation_id,
      btrim(p_session_id), lower(btrim(p_public_key_hex)), p_binding_key, exp, t);
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'ATTESTATION_DENIED' USING ERRCODE = '42501';
  END;

  RETURN exp;
END;
$$;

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
  hx text;
BEGIN
  hx := lower(btrim(COALESCE(p_challenge_hex, '')));
  IF hx IS NULL OR char_length(hx) < 32 OR char_length(hx) > 256
     OR hx !~ '^[0-9a-f]+$'
     OR p_binding_key IS NULL OR char_length(p_binding_key) < 1
  THEN RAISE EXCEPTION 'ATTESTATION_DENIED' USING ERRCODE = '42501'; END IF;

  SELECT * INTO row
  FROM sct_attestation_private.challenges
  WHERE challenge_hex = hx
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

-- Table CHECK also used {32,256}; replace with length + charset (new constraint).
ALTER TABLE sct_attestation_private.challenges DROP CONSTRAINT IF EXISTS challenges_challenge_hex_check;
ALTER TABLE sct_attestation_private.challenges
  ADD CONSTRAINT challenges_challenge_hex_check
  CHECK (
    char_length(challenge_hex) BETWEEN 32 AND 256
    AND challenge_hex ~ '^[0-9a-f]+$'
  );

REVOKE ALL ON FUNCTION sct_attestation_private.issue_challenge(text,text,text,uuid,text,text,text,bigint)
  FROM PUBLIC, anon, authenticated, service_role, authenticator;
REVOKE ALL ON FUNCTION sct_attestation_private.consume_challenge(text,text,timestamptz)
  FROM PUBLIC, anon, authenticated, service_role, authenticator;
GRANT EXECUTE ON FUNCTION sct_attestation_private.issue_challenge(text,text,text,uuid,text,text,text,bigint)
  TO sct_attestation_fixture;
GRANT EXECUTE ON FUNCTION sct_attestation_private.consume_challenge(text,text,timestamptz)
  TO sct_attestation_fixture;
