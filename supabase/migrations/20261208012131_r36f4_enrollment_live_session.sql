-- F4 diagnostic session check candidate. No new roles, login, grants to clients,
-- public RPC or direct access to auth tables. Only the existing verifier can call.
-- This preliminary boolean check is deliberately read-only and does not lock Auth
-- rows. The 66th migration retains its independent transactional finalization locks.
CREATE FUNCTION sct_enrollment_gateway_private.check_session(p_account uuid,p_env uuid,p_session uuid)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $session$
BEGIN
 PERFORM sct_enrollment_gateway_private.assert_identity(p_account,p_session);
 IF p_env IS NULL OR (auth.jwt()->>'sub') IS DISTINCT FROM p_account::text
    OR (auth.jwt()->>'role') IS DISTINCT FROM 'authenticated'
    OR (auth.jwt()->>'is_anonymous')='true'
 THEN RETURN false; END IF;
 RETURN EXISTS(
  SELECT 1
  FROM auth.sessions s
  JOIN public.congregation_members m ON m.user_id=s.user_id
  WHERE s.id=p_session AND s.user_id=p_account
    AND (s.not_after IS NULL OR s.not_after>pg_catalog.clock_timestamp())
    AND m.congregation_id=p_env AND m.status='ACTIVE'
 );
END $session$;
REVOKE ALL ON FUNCTION sct_enrollment_gateway_private.check_session(uuid,uuid,uuid)
 FROM PUBLIC,anon,authenticated,authenticator,service_role,sct_attestation_fixture,sct_fid_proof_fixture,sct_enroll_trust_ci,sct_enroll_verify_ci;
GRANT EXECUTE ON FUNCTION sct_enrollment_gateway_private.check_session(uuid,uuid,uuid) TO sct_enroll_verify_ci;
