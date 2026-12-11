BEGIN;
SELECT plan(12);

SELECT ok(EXISTS(SELECT 1 FROM sct_push_private.beta_policy WHERE singleton
  AND push_enqueue_enabled IS FALSE AND device_register_enabled IS FALSE),
  'beta policy defaults fail-closed');
SELECT ok((SELECT circuit_open FROM sct_push_private.worker_control WHERE singleton),
  'worker circuit open');
SELECT is((SELECT count(*) FROM sct_fid_private.allowlist), 0::bigint, 'FID allowlist empty');
SELECT ok(NOT (SELECT enabled FROM sct_fid_private.control WHERE singleton), 'FID control disabled');
SELECT ok(EXISTS(SELECT 1 FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
  JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE t.tgname='r36c_enqueue_notification' AND n.nspname='public' AND c.relname='notifications'
    AND NOT t.tgisinternal), 'enqueue trigger retained for gated body');
SELECT ok(EXISTS(SELECT 1 FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
  JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE t.tgname='sct_notification_from_audit' AND n.nspname='public'),
  'internal notification trigger preserved');

INSERT INTO auth.users(id,email) VALUES ('e3760000-0000-4000-8000-000000000001','beta-push-off@example.test');
INSERT INTO public.profiles(id,email,full_name) SELECT id,email,email FROM auth.users WHERE id='e3760000-0000-4000-8000-000000000001' ON CONFLICT(id) DO NOTHING;
INSERT INTO public.congregations(id,name,city,state) VALUES ('e3760000-0000-4000-8000-000000000002','Beta Off','Salvador','BA');
INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES
 ('e3760000-0000-4000-8000-000000000002','e3760000-0000-4000-8000-000000000001','ADMIN','ACTIVE');
INSERT INTO auth.sessions(id,user_id,created_at,updated_at) VALUES
 ('e3760000-0000-4000-8000-000000000003','e3760000-0000-4000-8000-000000000001',now(),now());

DO $$ BEGIN
  PERFORM sct_notification_private.emit('e3760000-0000-4000-8000-000000000002',NULL,'ACCESS_CHANGED','ACCESS','{}','beta:off','e3760000-0000-4000-8000-000000000001');
END $$;
SELECT ok(EXISTS(SELECT 1 FROM public.notifications WHERE occurrence_key='beta:off'),
  'in-app notification still emitted');
SELECT is((SELECT count(*) FROM sct_push_private.outbox r
  JOIN public.notifications n ON n.id=r.notification_id WHERE n.occurrence_key='beta:off'), 0::bigint,
  'Push outbox not enqueued when suspended');

SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='e3760000-0000-4000-8000-000000000001';
SET LOCAL request.jwt.claims='{"sub":"e3760000-0000-4000-8000-000000000001","role":"authenticated","session_id":"e3760000-0000-4000-8000-000000000003"}';
SELECT throws_ok($$SELECT public.register_notification_device('e3760000-0000-4000-8000-000000000002',1,0,'ANDROID','beta-disabled-token-xx')$$,
  'P0001', 'PUSH_DISABLED', 'register fail-closed');
SELECT throws_ok($$SELECT public.select_secure_notification_device_context('e3760000-0000-4000-8000-000000000002',0,0)$$,
  'P0001', 'PUSH_DISABLED', 'secure select fail-closed');
SELECT lives_ok($$SELECT public.close_notification_device_session()$$, 'close session preserved');
RESET ROLE;

SELECT ok(sct_push_private.worker_acquire() IS NULL, 'worker acquire denied while circuit open');

SELECT * FROM finish();
ROLLBACK;
