-- F4 restricted diagnostic service boundary candidate; no production credentials or deployment.
-- PostgreSQL 16+ grants a non-superuser CREATEROLE creator ADMIN on its new role.
-- Allow only that mandatory bootstrap grant to postgres, never INHERIT or SET.
-- All other role memberships and unsafe attributes remain prohibited.
SET LOCAL createrole_self_grant = '';
DO $roles$
DECLARE n text; r pg_catalog.pg_roles%ROWTYPE; owner_id oid;
BEGIN
 IF current_user <> 'postgres' THEN RAISE EXCEPTION 'ENROLLMENT_UNEXPECTED_MIGRATION_OWNER'; END IF;
 SELECT oid INTO STRICT owner_id FROM pg_catalog.pg_roles WHERE rolname='postgres';
 FOREACH n IN ARRAY ARRAY['sct_enroll_trust_ci','sct_enroll_verify_ci'] LOOP
  IF NOT EXISTS(SELECT 1 FROM pg_catalog.pg_roles WHERE rolname=n) THEN
   EXECUTE format('CREATE ROLE %I NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOBYPASSRLS NOREPLICATION',n);
  END IF;
  SELECT * INTO STRICT r FROM pg_catalog.pg_roles WHERE rolname=n;
  IF r.rolcanlogin OR r.rolsuper OR r.rolcreatedb OR r.rolcreaterole OR r.rolinherit OR r.rolbypassrls OR r.rolreplication
  THEN RAISE EXCEPTION 'ENROLLMENT_UNSAFE_DIAGNOSTIC_ROLE_ATTRIBUTES: %', n; END IF;
  IF EXISTS(SELECT 1 FROM pg_catalog.pg_auth_members m WHERE m.member=r.oid OR
    (m.roleid=r.oid AND NOT (m.member=owner_id AND m.grantor=10::oid AND m.admin_option AND NOT m.inherit_option AND NOT m.set_option)))
  THEN RAISE EXCEPTION 'ENROLLMENT_UNSAFE_DIAGNOSTIC_ROLE_MEMBERSHIP: %', n; END IF;
  IF EXISTS(SELECT 1 FROM pg_catalog.pg_roles x WHERE x.rolname IN
     ('anon','authenticated','authenticator','service_role','sct_attestation_fixture','sct_fid_proof_fixture','sct_push_worker_simulated')
     AND pg_catalog.pg_has_role(x.oid,r.oid,'MEMBER'))
  THEN RAISE EXCEPTION 'ENROLLMENT_UNSAFE_DIAGNOSTIC_ROLE_TRANSITIVE: %', n; END IF;
  RAISE NOTICE 'ENROLLMENT_ROLE_GUARD_OK: % (bootstrap admin-only membership permitted)', n;
 END LOOP;
END $roles$;
CREATE SCHEMA sct_enrollment_gateway_private;
REVOKE ALL ON SCHEMA sct_enrollment_gateway_private FROM PUBLIC, anon, authenticated, authenticator, service_role, sct_attestation_fixture, sct_fid_proof_fixture;
GRANT USAGE ON SCHEMA sct_enrollment_gateway_private TO sct_enroll_trust_ci,sct_enroll_verify_ci;

-- Only an independently authenticated, explicitly SET ROLE service connection can
-- use a wrapper. JWT claims are set by the trusted verifier after signature and
-- live-session validation, never copied unchecked from an HTTP request.
CREATE FUNCTION sct_enrollment_gateway_private.assert_role(expected text)
RETURNS void LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $gateway$
BEGIN
 IF expected NOT IN ('sct_enroll_trust_ci','sct_enroll_verify_ci')
 OR current_setting('role',true) IS DISTINCT FROM expected
 OR NOT pg_catalog.pg_has_role(session_user,expected,'SET')
 THEN RAISE EXCEPTION 'ENROLLMENT_DIAGNOSTIC_DENIED' USING ERRCODE='42501'; END IF;
END $gateway$;
CREATE FUNCTION sct_enrollment_gateway_private.assert_identity(p_account uuid,p_session uuid)
RETURNS void LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $gateway$
BEGIN
 PERFORM sct_enrollment_gateway_private.assert_role('sct_enroll_verify_ci');
 IF p_account IS NULL OR p_session IS NULL OR auth.uid() IS DISTINCT FROM p_account
 OR (auth.jwt()->>'session_id') IS DISTINCT FROM p_session::text
 THEN RAISE EXCEPTION 'ENROLLMENT_DIAGNOSTIC_DENIED' USING ERRCODE='42501'; END IF;
END $gateway$;

-- Narrow privileged wrappers over already validated owner-only operations.
-- None are exposed to PostgREST; no service role or client grants.
CREATE FUNCTION sct_enrollment_gateway_private.begin_refresh(p_kind text,p_url text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $gateway$
BEGIN
 PERFORM sct_enrollment_gateway_private.assert_role('sct_enroll_trust_ci');
 RETURN sct_enrollment_private.begin_refresh(p_kind,p_url);
END $gateway$;
CREATE FUNCTION sct_enrollment_gateway_private.publish_refresh(p_kind text,p_url text,p_rev bigint,p_hash text,p_deadline timestamptz)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $gateway$
BEGIN
 PERFORM sct_enrollment_gateway_private.assert_role('sct_enroll_trust_ci');
 RETURN sct_enrollment_private.publish_refresh(p_kind,p_url,p_rev,p_hash,p_deadline);
END $gateway$;
CREATE FUNCTION sct_enrollment_gateway_private.reserve(p_account uuid,p_env uuid,p_session uuid,p_install uuid,p_hash text,p_ttl integer)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $gateway$
BEGIN
 PERFORM sct_enrollment_gateway_private.assert_identity(p_account,p_session);
 RETURN sct_enrollment_private.reserve(p_account,p_env,p_session,p_install,p_hash,p_ttl);
END $gateway$;
CREATE FUNCTION sct_enrollment_gateway_private.claim(p_account uuid,p_env uuid,p_session uuid,p_install uuid,p_hash text,p_key text,p_attempt uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $gateway$
BEGIN
 PERFORM sct_enrollment_gateway_private.assert_identity(p_account,p_session);
 RETURN sct_enrollment_private.claim(p_account,p_env,p_session,p_install,p_hash,p_key,p_attempt);
END $gateway$;
CREATE FUNCTION sct_enrollment_gateway_private.finish(p_account uuid,p_env uuid,p_session uuid,p_install uuid,p_attempt uuid,p_key text,p_verified boolean,p_crl bigint,p_crl_hash text,p_jwks bigint,p_jwks_hash text,p_token_exp bigint)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $gateway$
BEGIN
 PERFORM sct_enrollment_gateway_private.assert_identity(p_account,p_session);
 RETURN sct_enrollment_private.finish(p_account,p_env,p_session,p_install,p_attempt,p_key,p_verified,p_crl,p_crl_hash,p_jwks,p_jwks_hash,p_token_exp);
END $gateway$;
CREATE FUNCTION sct_enrollment_gateway_private.retire(p_account uuid,p_env uuid,p_session uuid,p_install uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $gateway$
BEGIN
 PERFORM sct_enrollment_gateway_private.assert_identity(p_account,p_session);
 RETURN sct_enrollment_private.retire(p_account,p_env,p_session,p_install);
END $gateway$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA sct_enrollment_gateway_private FROM PUBLIC,anon,authenticated,authenticator,service_role,sct_attestation_fixture,sct_fid_proof_fixture,sct_enroll_trust_ci,sct_enroll_verify_ci;
GRANT EXECUTE ON FUNCTION sct_enrollment_gateway_private.begin_refresh(text,text),sct_enrollment_gateway_private.publish_refresh(text,text,bigint,text,timestamptz) TO sct_enroll_trust_ci;
GRANT EXECUTE ON FUNCTION sct_enrollment_gateway_private.reserve(uuid,uuid,uuid,uuid,text,integer),sct_enrollment_gateway_private.claim(uuid,uuid,uuid,uuid,text,text,uuid),sct_enrollment_gateway_private.finish(uuid,uuid,uuid,uuid,uuid,text,boolean,bigint,text,bigint,text,bigint),sct_enrollment_gateway_private.retire(uuid,uuid,uuid,uuid) TO sct_enroll_verify_ci;
