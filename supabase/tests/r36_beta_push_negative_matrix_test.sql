BEGIN;
SELECT plan(25);

SELECT ok(EXISTS(SELECT 1 FROM sct_push_private.beta_policy WHERE singleton
  AND NOT push_enqueue_enabled AND NOT device_register_enabled), 'beta fail-closed');

INSERT INTO auth.users(id,email) VALUES ('e3763000-0000-4000-8000-000000000001','beta-neg@example.test');
INSERT INTO public.profiles(id,email,full_name) SELECT id,email,email FROM auth.users
 WHERE id='e3763000-0000-4000-8000-000000000001' ON CONFLICT(id) DO NOTHING;
INSERT INTO public.congregations(id,name,city,state)
 VALUES ('e3763000-0000-4000-8000-000000000002','Beta Neg','Salvador','BA');
INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES
 ('e3763000-0000-4000-8000-000000000002','e3763000-0000-4000-8000-000000000001','ADMIN','ACTIVE');
INSERT INTO auth.sessions(id,user_id,created_at,updated_at) VALUES
 ('e3763000-0000-4000-8000-000000000003','e3763000-0000-4000-8000-000000000001',now(),now());

SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='e3763000-0000-4000-8000-000000000001';
SET LOCAL request.jwt.claims='{"sub":"e3763000-0000-4000-8000-000000000001","role":"authenticated","session_id":"e3763000-0000-4000-8000-000000000003"}';

-- P5-A public wrappers with valid auth/session.
SELECT throws_ok($$SELECT public.open_notification_device_context('e3763000-0000-4000-8000-000000000002')$$,
  'P0001','PUSH_DISABLED','open_notification_device_context');
SELECT throws_ok($$SELECT public.register_notification_device('e3763000-0000-4000-8000-000000000002',1,0,'ANDROID','beta-neg-token-xxxx')$$,
  'P0001','PUSH_DISABLED','register_notification_device');
SELECT throws_ok($$SELECT public.begin_notification_device_proof('e3763000-0000-4000-8000-000000000002',1,0,'ANDROID','beta-neg-token-xxxx')$$,
  'P0001','PUSH_DISABLED','begin_notification_device_proof');
SELECT throws_ok($$SELECT public.select_secure_notification_device_context('e3763000-0000-4000-8000-000000000002',0,0)$$,
  'P0001','PUSH_DISABLED','select_secure_notification_device_context');
SELECT throws_ok($$SELECT public.set_notification_device_consent('e3763000-0000-4000-8000-000000000002',0,0,true)$$,
  'P0001','PUSH_DISABLED','set_notification_device_consent grant');
SELECT throws_ok($$SELECT public.complete_notification_device_proof('e3763000-0000-4000-8000-000000000002',0,0,
  'e3763000-0000-4000-8000-000000000099','aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa')$$,
  'P0001','PUSH_DISABLED','complete_notification_device_proof');
SELECT lives_ok($$SELECT public.close_notification_device_session()$$, 'close_notification_device_session preserved');
RESET ROLE;

-- P5-B _impl ACLs for PUBLIC/anon/authenticated/service_role.
SELECT ok(NOT has_function_privilege('public','public.open_notification_device_context_impl(uuid)','EXECUTE'),
  'open _impl denied public');
SELECT ok(NOT has_function_privilege('anon','public.open_notification_device_context_impl(uuid)','EXECUTE'),
  'open _impl denied anon');
SELECT ok(NOT has_function_privilege('authenticated','public.open_notification_device_context_impl(uuid)','EXECUTE'),
  'open _impl denied authenticated');
SELECT ok(NOT has_function_privilege('service_role','public.open_notification_device_context_impl(uuid)','EXECUTE'),
  'open _impl denied service_role');
SELECT ok(NOT has_function_privilege('authenticated','public.register_notification_device_impl(uuid,bigint,bigint,text,text)','EXECUTE'),
  'register _impl denied authenticated');
SELECT ok(NOT has_function_privilege('service_role','public.register_notification_device_impl(uuid,bigint,bigint,text,text)','EXECUTE'),
  'register _impl denied service_role');
SELECT ok(NOT has_function_privilege('authenticated','public.begin_notification_device_proof_impl(uuid,bigint,bigint,text,text)','EXECUTE'),
  'begin_proof _impl denied authenticated');
SELECT ok(NOT has_function_privilege('authenticated','public.select_secure_notification_device_context_impl(uuid,bigint,bigint)','EXECUTE'),
  'select_secure _impl denied authenticated');
SELECT ok(NOT has_function_privilege('authenticated','public.set_notification_device_consent_impl(uuid,bigint,bigint,boolean)','EXECUTE'),
  'consent _impl denied authenticated');
SELECT ok(NOT has_function_privilege('authenticated','public.complete_notification_device_proof_impl(uuid,bigint,bigint,uuid,text)','EXECUTE'),
  'complete_proof _impl denied authenticated');

-- P5-C FID / enrollment / worker.
SELECT is((SELECT count(*) FROM sct_fid_private.allowlist), 0::bigint, 'FID allowlist empty');
SELECT ok(NOT (SELECT enabled FROM sct_fid_private.control WHERE singleton), 'FID control off');
SELECT throws_ok($$SELECT sct_fid_private.enabled_guard()$$, '42501', 'FID_PROOF_DENIED', 'FID enabled_guard');
SELECT ok(NOT has_function_privilege('authenticated','sct_fid_private.open_scope(uuid,bigint,bigint,text,text,uuid,text,boolean)','EXECUTE'),
  'FID open_scope denied authenticated');
SELECT ok(NOT has_function_privilege('authenticated','sct_enrollment_private.reserve(uuid,uuid,uuid,uuid,text,integer)','EXECUTE'),
  'enrollment reserve denied authenticated');
SELECT ok(sct_push_private.worker_acquire() IS NULL, 'worker acquire denied');
SELECT is((SELECT count(*) FROM sct_device_private.active_bindings), 0::bigint, 'zero real destinations');

SELECT * FROM finish();
ROLLBACK;
