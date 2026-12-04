BEGIN;
SELECT no_plan();
\ir concurrency/e300_fixture.inc
CREATE FUNCTION pg_temp.key(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
 SELECT ('e3000000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid;
$$;
SELECT set_config('request.jwt.claim.sub',pg_temp.key(1)::text,true);
SET LOCAL ROLE authenticated;
SELECT ok(NOT has_table_privilege('authenticated','public.vehicle_day_schedules','INSERT'),'direct write denied');
SELECT ok(NOT has_function_privilege('anon','public.set_vehicle_day_departure(uuid,uuid,integer)','EXECUTE'),'anon cannot set departure');
SELECT lives_ok($q$SELECT public.set_vehicle_day_departure(pg_temp.key(7),pg_temp.key(5),0)$q$,'midnight valid');
SELECT lives_ok($q$SELECT public.set_vehicle_day_departure(pg_temp.key(7),pg_temp.key(6),1439)$q$,'last minute valid');
SELECT is((SELECT departure_minutes FROM public.vehicle_day_schedules WHERE event_day_id=pg_temp.key(5)),0,'first day independent');
SELECT is((SELECT departure_minutes FROM public.vehicle_day_schedules WHERE event_day_id=pg_temp.key(6)),1439,'second day independent');
SELECT throws_ok($q$SELECT public.set_vehicle_day_departure(pg_temp.key(7),pg_temp.key(5),1440)$q$,'P0001','INVALID_DEPARTURE_MINUTES','invalid minutes');
SELECT throws_ok($q$SELECT public.set_vehicle_day_departure(pg_temp.key(7),pg_temp.key(9),360)$q$,'P0001','DAY_DOES_NOT_BELONG_TO_EVENT','invalid day');
SELECT set_config('request.jwt.claim.sub',pg_temp.key(2)::text,true);
SELECT is((SELECT count(*) FROM public.vehicle_day_schedules),2::bigint,'helper can read');
SELECT throws_ok($q$SELECT public.set_vehicle_day_departure(pg_temp.key(7),pg_temp.key(5),420)$q$,'P0001','PERMISSION_DENIED','helper cannot edit');
SELECT set_config('request.jwt.claim.sub',pg_temp.key(1)::text,true);
SELECT lives_ok($q$SELECT public.set_vehicle_day_departure(pg_temp.key(7),pg_temp.key(5),360)$q$,'update');
SELECT lives_ok($q$SELECT public.set_vehicle_day_departure(pg_temp.key(7),pg_temp.key(5),NULL)$q$,'clear');
SELECT is((SELECT count(*) FROM public.vehicle_day_schedules),1::bigint,'clear leaves other day');
SELECT lives_ok($q$SELECT public.set_vehicle_day_departure(pg_temp.key(7),pg_temp.key(5),NULL)$q$,'idempotent clear');
RESET ROLE;
SELECT * FROM finish();
ROLLBACK;
