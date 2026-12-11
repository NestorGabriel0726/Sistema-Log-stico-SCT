BEGIN;
SELECT plan(17);

-- Fail-closed required.
SELECT ok(EXISTS(SELECT 1 FROM sct_push_private.beta_policy WHERE singleton
  AND push_enqueue_enabled IS FALSE AND device_register_enabled IS FALSE),
  'beta fail-closed before backfill proof');

INSERT INTO auth.users(id,email) VALUES ('e3762000-0000-4000-8000-000000000001','beta-backfill@example.test');
INSERT INTO public.profiles(id,email,full_name) SELECT id,email,email FROM auth.users
 WHERE id='e3762000-0000-4000-8000-000000000001' ON CONFLICT(id) DO NOTHING;
INSERT INTO public.congregations(id,name,city,state)
 VALUES ('e3762000-0000-4000-8000-000000000002','Beta Backfill','Salvador','BA');
INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES
 ('e3762000-0000-4000-8000-000000000002','e3762000-0000-4000-8000-000000000001','ADMIN','ACTIVE');
INSERT INTO auth.sessions(id,user_id,created_at,updated_at) VALUES
 ('e3762000-0000-4000-8000-000000000003','e3762000-0000-4000-8000-000000000001',now(),now());

-- Disposable positive control: open policy, create proven binding + two pending roots.
UPDATE sct_push_private.beta_policy
 SET push_enqueue_enabled = true, device_register_enabled = true WHERE singleton;
UPDATE sct_push_private.worker_control SET circuit_open = false, opened_at = NULL WHERE singleton;

SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='e3762000-0000-4000-8000-000000000001';
SET LOCAL request.jwt.claims='{"sub":"e3762000-0000-4000-8000-000000000001","role":"authenticated","session_id":"e3762000-0000-4000-8000-000000000003"}';
SELECT public.select_secure_notification_device_context('e3762000-0000-4000-8000-000000000002',0,0);
SELECT public.set_notification_device_consent('e3762000-0000-4000-8000-000000000002',1,0,true);
SELECT set_config('beta.proof', public.begin_notification_device_proof(
  'e3762000-0000-4000-8000-000000000002',1,1,'ANDROID','beta-backfill-endpoint-xx')::text, true);
RESET ROLE;
SELECT set_config('beta.nonce', sct_device_private.simulate_proof_delivery(
  current_setting('beta.proof')::uuid,'beta-backfill-endpoint-xx'), true);
SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='e3762000-0000-4000-8000-000000000001';
SET LOCAL request.jwt.claims='{"sub":"e3762000-0000-4000-8000-000000000001","role":"authenticated","session_id":"e3762000-0000-4000-8000-000000000003"}';
SELECT public.complete_notification_device_proof(
  'e3762000-0000-4000-8000-000000000002',1,1,current_setting('beta.proof')::uuid,current_setting('beta.nonce'));
RESET ROLE;

DO $$ BEGIN
  PERFORM sct_notification_private.emit('e3762000-0000-4000-8000-000000000002',NULL,'ACCESS_CHANGED','ACCESS','{}',
    'beta:backfill:positive','e3762000-0000-4000-8000-000000000001');
  PERFORM sct_notification_private.emit('e3762000-0000-4000-8000-000000000002',NULL,'ACCESS_CHANGED','ACCESS','{}',
    'beta:backfill:held','e3762000-0000-4000-8000-000000000001');
END $$;

SELECT is((SELECT count(*) FROM sct_push_private.outbox r
  JOIN public.notifications n ON n.id=r.notification_id
  WHERE n.occurrence_key IN ('beta:backfill:positive','beta:backfill:held') AND r.state='pending'), 2::bigint,
  'positive control: two pending outbox roots under enabled policy');
SELECT is(sct_push_private.expand_one((SELECT id FROM public.notifications WHERE occurrence_key='beta:backfill:positive')), 1,
  'positive control: expand_one creates exactly one job when enabled');
SELECT is((SELECT count(*) FROM sct_push_private.jobs j
  JOIN public.notifications n ON n.id=j.notification_id WHERE n.occurrence_key='beta:backfill:positive'), 1::bigint,
  'positive control: one job exists for expanded root');
SELECT is((SELECT state FROM sct_push_private.outbox r
  JOIN public.notifications n ON n.id=r.notification_id WHERE n.occurrence_key='beta:backfill:held'), 'pending',
  'held root remains pending before fail-closed');

-- Restore Beta fail-closed BEFORE expanding the held root.
UPDATE sct_push_private.beta_policy
 SET push_enqueue_enabled = false, device_register_enabled = false WHERE singleton;
UPDATE sct_push_private.worker_control
 SET circuit_open = true, opened_at = clock_timestamp(), run_id = NULL, run_until = NULL WHERE singleton;
DELETE FROM sct_fid_private.allowlist;
UPDATE sct_fid_private.control SET enabled = false WHERE singleton;

SELECT ok(EXISTS(SELECT 1 FROM sct_push_private.beta_policy WHERE singleton
  AND push_enqueue_enabled IS FALSE AND device_register_enabled IS FALSE),
  'fail-closed restored before held expand');
SELECT is((SELECT state FROM sct_push_private.outbox r
  JOIN public.notifications n ON n.id=r.notification_id WHERE n.occurrence_key='beta:backfill:held'), 'pending',
  'historical pending outbox preserved under fail-closed');
SELECT is(sct_push_private.expand_one((SELECT id FROM public.notifications WHERE occurrence_key='beta:backfill:held')), 0,
  'expand_one denied for pre-existing outbox while suspended');
SELECT is(sct_push_private.expand_batch(50), 0,
  'expand_batch denied while suspended even with pending roots');
SELECT is((SELECT count(*) FROM sct_push_private.jobs j
  JOIN public.notifications n ON n.id=j.notification_id WHERE n.occurrence_key='beta:backfill:held'), 0::bigint,
  'zero new jobs for held root under fail-closed');
SELECT is((SELECT state FROM sct_push_private.outbox r
  JOIN public.notifications n ON n.id=r.notification_id WHERE n.occurrence_key='beta:backfill:held'), 'pending',
  'held outbox state unchanged after denied expand');
SELECT ok(sct_push_private.worker_acquire() IS NULL, 'worker acquire denied with circuit open');
SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='e3762000-0000-4000-8000-000000000001';
SET LOCAL request.jwt.claims='{"sub":"e3762000-0000-4000-8000-000000000001","role":"authenticated","session_id":"e3762000-0000-4000-8000-000000000003"}';
SELECT throws_ok($$SELECT public.open_notification_device_context('e3762000-0000-4000-8000-000000000002')$$,
  'P0001', 'PUSH_DISABLED', 'open denied after fail-closed restore');
SELECT throws_ok($$SELECT public.register_notification_device('e3762000-0000-4000-8000-000000000002',1,0,'ANDROID','beta-backfill-token-yy')$$,
  'P0001', 'PUSH_DISABLED', 'register denied after fail-closed restore');
RESET ROLE;
SELECT is((SELECT count(*) FROM sct_device_private.active_bindings), 0::bigint, 'zero real destinations');
SELECT ok(NOT (SELECT enabled FROM sct_fid_private.control WHERE singleton), 'FID remains disabled');
SELECT is((SELECT count(*) FROM sct_fid_private.allowlist), 0::bigint, 'FID allowlist empty after restore');

SELECT * FROM finish();
ROLLBACK;
