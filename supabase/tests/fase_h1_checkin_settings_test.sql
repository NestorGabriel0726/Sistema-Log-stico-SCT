BEGIN;
SELECT no_plan();
\ir concurrency/e300_fixture.inc
SELECT set_config('request.jwt.claim.sub','e3000000-0000-4000-8000-000000000001',true);
SET LOCAL ROLE authenticated;
SELECT lives_ok($q$SELECT public.patch_event_checkin_settings('e3000000-0000-4000-8000-000000000004',false,true)$q$,'admin sets flags');
SELECT lives_ok($q$SELECT public.patch_event_checkin_settings('e3000000-0000-4000-8000-000000000004',true,NULL)$q$,'only captain changes');
SELECT is((SELECT helper_checkin_enabled FROM public.events WHERE id='e3000000-0000-4000-8000-000000000004'),true,'helper unchanged');
SELECT lives_ok($q$SELECT public.patch_event_checkin_settings('e3000000-0000-4000-8000-000000000004',NULL,false)$q$,'only helper changes');
SELECT is((SELECT captain_checkin_enabled FROM public.events WHERE id='e3000000-0000-4000-8000-000000000004'),true,'captain unchanged');
-- R6.12: snapshot completo imediatamente antes da atualização vazia.
RESET ROLE;
CREATE TEMP TABLE _r612_h1_before AS
 SELECT to_jsonb(e) AS snapshot FROM public.events e
 WHERE e.id='e3000000-0000-4000-8000-000000000004';
SET LOCAL ROLE authenticated;
SELECT throws_ok($q$SELECT public.patch_event_checkin_settings('e3000000-0000-4000-8000-000000000004')$q$,'P0001','INVALID_CHECKIN_SETTINGS','empty update rejected');
RESET ROLE;
SELECT ok(
 (SELECT (b.snapshot->>'captain_checkin_enabled')::boolean IS TRUE
     AND (b.snapshot->>'helper_checkin_enabled')::boolean IS FALSE
     AND b.snapshot = to_jsonb(e)
  FROM _r612_h1_before b CROSS JOIN public.events e
  WHERE e.id='e3000000-0000-4000-8000-000000000004'),
 'R612_H1_ROLLBACK: empty update preserves exact event row and both check-in flags'
);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','e3000000-0000-4000-8000-000000000002',true);
SELECT throws_ok($q$SELECT public.patch_event_checkin_settings('e3000000-0000-4000-8000-000000000004',false,NULL)$q$,'P0001','PERMISSION_DENIED','helper denied');
SELECT ok(NOT has_function_privilege('anon','public.patch_event_checkin_settings(uuid,boolean,boolean)','EXECUTE'),'anon denied');
RESET ROLE;
SELECT * FROM finish();
ROLLBACK;
