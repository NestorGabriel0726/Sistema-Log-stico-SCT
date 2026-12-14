-- Asserts the applied M84 candidate. Fails closed unless this session was
-- marked by the local runner and the server hostname is a disposable stack.
\set ON_ERROR_STOP on

DO $$
DECLARE
  marker text;
  history bigint;
  tip text;
  deps integer;
  pre_request text;
BEGIN
  BEGIN
    marker := btrim(pg_catalog.pg_read_file('/tmp/sct-m84-disposable'));
  EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'REFUSING_WITHOUT_DISPOSABLE_MARKER';
  END;
  IF marker IS DISTINCT FROM 'disposable' THEN
    RAISE EXCEPTION 'REFUSING_WITHOUT_DISPOSABLE_MARKER';
  END IF;
  SELECT count(*), max(version) INTO history, tip FROM supabase_migrations.schema_migrations;
  IF history <> 83 OR tip IS DISTINCT FROM '20261213005021' THEN
    RAISE EXCEPTION 'REFUSING_UNEXPECTED_HISTORY';
  END IF;
  IF to_regprocedure('public.can_access_receipt_storage_path_role(text,text)') IS NOT NULL THEN
    RAISE EXCEPTION 'OLD_FUNCTION_STILL_CALLABLE';
  END IF;
  SELECT count(*) INTO deps
  FROM pg_policy pol
  JOIN pg_depend d ON d.classid = 'pg_policy'::regclass
   AND d.objid = pol.oid
   AND d.refobjid = 'public.can_access_receipt_storage_path(text,text)'::regprocedure
  WHERE pol.polname IN (
    'Only financial staff can select payment receipts in storage',
    'Financial staff can upload payment receipts to storage',
    'Financial staff can insert receipt metadata'
  );
  IF deps <> 3 THEN
    RAISE EXCEPTION 'RECEIPT_POLICY_DEPENDENCIES_MISSING';
  END IF;
  IF to_regclass('pg_policy') IS NOT NULL
    AND NOT EXISTS (SELECT 1 FROM pg_policy WHERE polname = 'r54_receipt_upload_fence') THEN
    RAISE EXCEPTION 'M81_RESTRICTIVE_POLICY_MISSING';
  END IF;
  SELECT cfg INTO pre_request
  FROM pg_roles r
  CROSS JOIN LATERAL unnest(coalesce(r.rolconfig, ARRAY[]::text[])) cfg
  WHERE r.rolname = 'authenticator' AND cfg LIKE 'pgrst.db_pre_request=%';
  IF pre_request IS DISTINCT FROM 'pgrst.db_pre_request=public.sct_reject_revoked_session' THEN
    RAISE EXCEPTION 'PRE_REQUEST_NOT_ARMED';
  END IF;
  IF has_function_privilege('anon', 'sct_session_private.session_is_live()', 'EXECUTE')
    OR has_function_privilege('authenticated', 'sct_session_private.session_is_live()', 'EXECUTE')
    OR has_function_privilege('anon', 'public.sct_session_is_live()', 'EXECUTE')
    OR EXISTS (
      SELECT 1 FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'sct_session_is_live'
        AND p.proacl::text ~ '(^|\{|,)=X/'
    )
  THEN
    RAISE EXCEPTION 'SESSION_FUNCTION_ACL_TOO_WIDE';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_roles r ON r.oid = p.proowner
    WHERE p.oid = to_regprocedure('public.can_access_receipt_storage_path(text,text)')
      AND has_schema_privilege(r.rolname, 'sct_session_private', 'USAGE')
      AND has_function_privilege(
        r.rolname, 'sct_session_private.session_is_live()', 'EXECUTE'
      )
  ) THEN
    RAISE EXCEPTION 'RECEIPT_OWNER_MISSING_PRIVATE_EXECUTE';
  END IF;
END $$;

BEGIN;
INSERT INTO auth.users (id, aud, role, email, email_confirmed_at, raw_app_meta_data, raw_user_meta_data)
VALUES ('11111111-1111-4111-8111-111111111111', 'authenticated', 'authenticated',
        'm84-disposable@example.com', now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb);
INSERT INTO auth.sessions (id, user_id, created_at, updated_at)
VALUES ('22222222-2222-4222-8222-222222222222', '11111111-1111-4111-8111-111111111111', now(), now());

SELECT set_config('request.jwt.claims',
  '{"aud":"authenticated","sub":"11111111-1111-4111-8111-111111111111","role":"authenticated","session_id":"22222222-2222-4222-8222-222222222222"}',
  true);
DO $$
BEGIN
  IF public.sct_session_is_live() IS NOT TRUE THEN
    RAISE EXCEPTION 'LIVE_SESSION_REJECTED';
  END IF;
  PERFORM public.sct_reject_revoked_session();
END $$;

UPDATE auth.sessions SET not_after = clock_timestamp() - interval '1 minute'
WHERE id = '22222222-2222-4222-8222-222222222222';
DO $$
BEGIN
  IF public.sct_session_is_live() IS NOT FALSE THEN
    RAISE EXCEPTION 'EXPIRED_SESSION_ACCEPTED';
  END IF;
  BEGIN
    PERFORM public.sct_reject_revoked_session();
    RAISE EXCEPTION 'EXPIRED_GATE_SHOULD_HAVE_REJECTED';
  EXCEPTION WHEN invalid_authorization_specification THEN
    IF SQLERRM <> 'SESSION_REVOKED' THEN RAISE; END IF;
  END;
END $$;
UPDATE auth.sessions SET not_after = NULL WHERE id = '22222222-2222-4222-8222-222222222222';

UPDATE auth.users SET banned_until = clock_timestamp() + interval '1 hour'
WHERE id = '11111111-1111-4111-8111-111111111111';
DO $$
BEGIN
  IF public.sct_session_is_live() IS NOT FALSE THEN
    RAISE EXCEPTION 'BANNED_SESSION_ACCEPTED';
  END IF;
END $$;
UPDATE auth.users SET banned_until = NULL WHERE id = '11111111-1111-4111-8111-111111111111';

SELECT set_config('request.jwt.claims',
  '{"aud":"authenticated","sub":"11111111-1111-4111-8111-111111111111","role":"authenticated","session_id":"33333333-3333-4333-8333-333333333333"}',
  true);
DO $$
BEGIN
  IF public.sct_session_is_live() IS NOT FALSE THEN
    RAISE EXCEPTION 'FOREIGN_SESSION_ACCEPTED';
  END IF;
END $$;

SELECT set_config('request.jwt.claims',
  '{"aud":"authenticated","sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}',
  true);
DO $$
BEGIN
  IF public.sct_session_is_live() IS NOT FALSE THEN
    RAISE EXCEPTION 'MISSING_SESSION_ACCEPTED';
  END IF;
END $$;

SELECT set_config('request.jwt.claims',
  '{"aud":"authenticated","sub":"11111111-1111-4111-8111-111111111111","role":"authenticated","session_id":"not-a-uuid"}',
  true);
DO $$
BEGIN
  IF public.sct_session_is_live() IS NOT FALSE THEN
    RAISE EXCEPTION 'INVALID_SESSION_ACCEPTED';
  END IF;
END $$;

SELECT set_config('request.jwt.claims', '{"role":"anon"}', true);
DO $$
BEGIN
  PERFORM public.sct_reject_revoked_session();
  IF public.sct_session_is_live() IS NOT FALSE THEN
    RAISE EXCEPTION 'ANON_LOOKED_LIVE';
  END IF;
  BEGIN
    PERFORM public.peek_environment_invitation('00000000-0000-4000-8000-000000000001'::uuid, 'not-a-valid-token');
    RAISE EXCEPTION 'PEEK_SHOULD_HAVE_RAISED';
  EXCEPTION
    WHEN OTHERS THEN
      IF SQLERRM NOT IN ('INVALID_INVITATION_TOKEN', 'INVITATION_NOT_FOUND') THEN
        RAISE;
      END IF;
  END;
END $$;

SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);
DO $$
BEGIN
  PERFORM public.sct_reject_revoked_session();
END $$;

SELECT set_config('request.jwt.claims', '{"role":"authenticator"}', true);
DO $$
BEGIN
  BEGIN
    PERFORM public.sct_reject_revoked_session();
    RAISE EXCEPTION 'UNEXPECTED_ROLE_ACCEPTED';
  EXCEPTION WHEN invalid_authorization_specification THEN
    IF SQLERRM <> 'SESSION_REVOKED' THEN RAISE; END IF;
  END;
END $$;

SELECT set_config('request.jwt.claims', '{"role":"authenticated"}', true);
DO $$
BEGIN
  IF public.can_access_receipt_storage_path('not/a/path', 'SELECT') IS NOT FALSE THEN
    RAISE EXCEPTION 'STORAGE_WITHOUT_SESSION_ACCEPTED';
  END IF;
END $$;

SELECT set_config('request.jwt.claims',
  '{"aud":"authenticated","sub":"11111111-1111-4111-8111-111111111111","role":"authenticated","session_id":"22222222-2222-4222-8222-222222222222"}',
  true);
DELETE FROM auth.sessions WHERE id = '22222222-2222-4222-8222-222222222222';
DO $$
BEGIN
  IF public.sct_session_is_live() IS NOT FALSE THEN
    RAISE EXCEPTION 'DELETED_SESSION_STILL_LIVE';
  END IF;
  BEGIN
    PERFORM public.sct_reject_revoked_session();
    RAISE EXCEPTION 'POST_REVOCATION_STATEMENT_ACCEPTED';
  EXCEPTION WHEN invalid_authorization_specification THEN
    IF SQLERRM <> 'SESSION_REVOKED' THEN RAISE; END IF;
  END;
END $$;

ROLLBACK;

DO $$
BEGIN
  IF (SELECT count(*) FROM pg_extension WHERE extname IN ('pg_graphql', 'graphql')) <> 0 THEN
    RAISE EXCEPTION 'GRAPHQL_PRESENT_WITHOUT_A_DEDICATED_PROOF';
  END IF;
END $$;
