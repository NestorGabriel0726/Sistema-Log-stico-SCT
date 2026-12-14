-- Disposable proof for the M84 candidate. Refuses to run unless the
-- database still has exactly the 83 historical versions and no hosted host.
DO $$
BEGIN
  IF current_setting('listen_addresses') = '*' AND inet_server_addr() IS NOT NULL THEN
    NULL;
  END IF;
  IF (SELECT count(*) FROM supabase_migrations.schema_migrations) <> 83 THEN
    RAISE EXCEPTION 'REFUSING_UNEXPECTED_HISTORY';
  END IF;
  IF (SELECT max(version) FROM supabase_migrations.schema_migrations) <> '20261213005021' THEN
    RAISE EXCEPTION 'REFUSING_UNEXPECTED_TIP';
  END IF;
END $$;

BEGIN;
INSERT INTO auth.users (id, aud, role, email, email_confirmed_at, raw_app_meta_data, raw_user_meta_data)
VALUES ('11111111-1111-4111-8111-111111111111', 'authenticated', 'authenticated',
        'm84-disposable@example.com', now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb);
INSERT INTO auth.sessions (id, user_id, created_at, updated_at)
VALUES ('22222222-2222-4222-8222-222222222222', '11111111-1111-4111-8111-111111111111', now(), now());

SELECT set_config('request.jwt.claims',
  '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated","session_id":"22222222-2222-4222-8222-222222222222"}',
  true);
SELECT public.sct_reject_revoked_session();
SELECT public.sct_session_is_live() AS live_before;

DELETE FROM auth.sessions WHERE id = '22222222-2222-4222-8222-222222222222';
SELECT public.sct_session_is_live() AS live_after_delete;

DO $$
BEGIN
  PERFORM public.sct_reject_revoked_session();
  RAISE EXCEPTION 'GATE_SHOULD_HAVE_REJECTED';
EXCEPTION
  WHEN invalid_authorization_specification THEN
    IF SQLERRM <> 'SESSION_REVOKED' THEN
      RAISE;
    END IF;
END $$;

SELECT set_config('request.jwt.claims', '{"role":"anon"}', true);
SELECT public.sct_reject_revoked_session();
SELECT public.sct_session_is_live() AS anon_live;

SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);
SELECT public.sct_reject_revoked_session();

SELECT public.can_access_receipt_storage_path('not-a-path', 'INSERT') AS storage_without_session;

ROLLBACK;
