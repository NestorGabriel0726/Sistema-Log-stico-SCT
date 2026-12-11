BEGIN;
SELECT plan(28);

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
SELECT ok(NOT has_function_privilege('authenticated',
  'public.open_notification_device_context_impl(uuid)','EXECUTE'),
  'open _impl denied to authenticated');
SELECT ok(NOT has_function_privilege('authenticated',
  'public.register_notification_device_impl(uuid,bigint,bigint,text,text)','EXECUTE'),
  'register _impl denied to authenticated');
SELECT ok(NOT has_function_privilege('authenticated',
  'sct_fid_private.open_scope(uuid,bigint,bigint,text,text,uuid,text,boolean)','EXECUTE'),
  'FID open_scope denied to authenticated');
SELECT ok(NOT has_function_privilege('authenticated',
  'sct_enrollment_private.reserve(uuid,uuid,uuid,uuid,text,integer)','EXECUTE'),
  'enrollment reserve denied to authenticated');

INSERT INTO auth.users(id,email) VALUES
 ('e3760000-0000-4000-8000-000000000001','beta-push-off@example.test'),
 ('e3760000-0000-4000-8000-000000000010','beta-push-off-b@example.test');
INSERT INTO public.profiles(id,email,full_name) SELECT id,email,email FROM auth.users
 WHERE id IN ('e3760000-0000-4000-8000-000000000001','e3760000-0000-4000-8000-000000000010')
 ON CONFLICT(id) DO NOTHING;
INSERT INTO public.congregations(id,name,city,state) VALUES
 ('e3760000-0000-4000-8000-000000000002','Beta Off','Salvador','BA');
INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES
 ('e3760000-0000-4000-8000-000000000002','e3760000-0000-4000-8000-000000000001','ADMIN','ACTIVE'),
 ('e3760000-0000-4000-8000-000000000002','e3760000-0000-4000-8000-000000000010','MEMBER','ACTIVE');
INSERT INTO auth.sessions(id,user_id,created_at,updated_at) VALUES
 ('e3760000-0000-4000-8000-000000000003','e3760000-0000-4000-8000-000000000001',now(),now()),
 ('e3760000-0000-4000-8000-000000000011','e3760000-0000-4000-8000-000000000010',now(),now());

-- Real emit: two recipients, outbox0/jobs0, no backfill.
DO $$ BEGIN
  PERFORM sct_notification_private.emit('e3760000-0000-4000-8000-000000000002',NULL,'ACCESS_CHANGED','ACCESS','{}','beta:off:a','e3760000-0000-4000-8000-000000000001');
  PERFORM sct_notification_private.emit('e3760000-0000-4000-8000-000000000002',NULL,'ACCESS_CHANGED','ACCESS','{}','beta:off:b','e3760000-0000-4000-8000-000000000010');
END $$;
SELECT is((SELECT count(*) FROM public.notifications
  WHERE occurrence_key IN ('beta:off:a','beta:off:b')), 2::bigint,
  'in-app notifications emitted to distinct recipients');
SELECT is((SELECT count(*) FROM sct_push_private.outbox r
  JOIN public.notifications n ON n.id=r.notification_id
  WHERE n.occurrence_key IN ('beta:off:a','beta:off:b')), 0::bigint,
  'Push outbox zero after real emits');
SELECT is((SELECT count(*) FROM sct_push_private.jobs j
  JOIN public.notifications n ON n.id=j.notification_id
  WHERE n.occurrence_key IN ('beta:off:a','beta:off:b')), 0::bigint,
  'Push jobs zero after real emits');
-- Scope backfill denial to Beta emits (do not require a globally empty outbox
-- after controlled disposable historical suites left unrelated roots).
SELECT is(sct_push_private.expand_one((SELECT id FROM public.notifications WHERE occurrence_key='beta:off:a')), 0,
  'no backfill expansion for suspended beta emit a');
SELECT is(sct_push_private.expand_one((SELECT id FROM public.notifications WHERE occurrence_key='beta:off:b')), 0,
  'no backfill expansion for suspended beta emit b');
SELECT is((SELECT count(*) FROM sct_push_private.jobs j
  JOIN public.notifications n ON n.id=j.notification_id
  WHERE n.occurrence_key IN ('beta:off:a','beta:off:b')), 0::bigint,
  'expand_one leaves beta jobs zero');

-- Dedup + concurrency-safe unique occurrence (double emit same key).
DO $$ BEGIN
  PERFORM sct_notification_private.emit('e3760000-0000-4000-8000-000000000002',NULL,'ACCESS_CHANGED','ACCESS','{}','beta:dedup','e3760000-0000-4000-8000-000000000001');
  PERFORM sct_notification_private.emit('e3760000-0000-4000-8000-000000000002',NULL,'ACCESS_CHANGED','ACCESS','{}','beta:dedup','e3760000-0000-4000-8000-000000000001');
END $$;
SELECT is((SELECT count(*) FROM public.notifications WHERE occurrence_key='beta:dedup'), 1::bigint,
  'occurrence_key dedup keeps single in-app row');
SELECT is((SELECT count(*) FROM sct_push_private.outbox r
  JOIN public.notifications n ON n.id=r.notification_id WHERE n.occurrence_key='beta:dedup'), 0::bigint,
  'dedup emit leaves outbox zero');

-- Rollback: subtransaction abort must not leave notification or outbox root.
DO $$
BEGIN
  PERFORM sct_notification_private.emit('e3760000-0000-4000-8000-000000000002',NULL,'ACCESS_CHANGED','ACCESS','{}','beta:rollback','e3760000-0000-4000-8000-000000000001');
  RAISE EXCEPTION 'beta_rollback_probe';
EXCEPTION WHEN raise_exception THEN
  NULL;
END $$;
SELECT is((SELECT count(*) FROM public.notifications WHERE occurrence_key='beta:rollback'), 0::bigint,
  'rolled-back emit leaves no in-app row');
SELECT is((SELECT count(*) FROM sct_push_private.outbox r
  JOIN public.notifications n ON n.id=r.notification_id WHERE n.occurrence_key='beta:rollback'), 0::bigint,
  'rolled-back emit leaves outbox zero');

-- Isolation: authenticated recipient B cannot see A rows via RLS.
SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='e3760000-0000-4000-8000-000000000010';
SET LOCAL request.jwt.claims='{"sub":"e3760000-0000-4000-8000-000000000010","role":"authenticated","session_id":"e3760000-0000-4000-8000-000000000011"}';
SELECT is((SELECT count(*) FROM public.notifications WHERE occurrence_key='beta:off:a'), 0::bigint,
  'recipient isolation hides foreign in-app rows');
SELECT is((SELECT count(*) FROM public.notifications WHERE occurrence_key='beta:off:b'), 1::bigint,
  'recipient isolation shows own in-app row');

SELECT throws_ok($$SELECT public.open_notification_device_context('e3760000-0000-4000-8000-000000000002')$$,
  'P0001', 'PUSH_DISABLED', 'open context fail-closed');
SELECT throws_ok($$SELECT public.register_notification_device('e3760000-0000-4000-8000-000000000002',1,0,'ANDROID','beta-disabled-token-xx')$$,
  'P0001', 'PUSH_DISABLED', 'register fail-closed');
SELECT throws_ok($$SELECT public.select_secure_notification_device_context('e3760000-0000-4000-8000-000000000002',0,0)$$,
  'P0001', 'PUSH_DISABLED', 'secure select fail-closed');
SELECT lives_ok($$SELECT public.close_notification_device_session()$$, 'close session preserved');
RESET ROLE;

SELECT ok(sct_push_private.worker_acquire() IS NULL, 'worker acquire denied while circuit open');
SELECT throws_ok($$SELECT sct_fid_private.enabled_guard()$$, '42501', 'FID_PROOF_DENIED',
  'FID enabled_guard denied while control off');

SELECT * FROM finish();
ROLLBACK;
