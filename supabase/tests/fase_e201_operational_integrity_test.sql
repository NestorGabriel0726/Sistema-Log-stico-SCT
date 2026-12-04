BEGIN;
SELECT no_plan();
\ir concurrency/e201_fixture.inc
CREATE FUNCTION pg_temp.key(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
 SELECT ('e2010000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid;
$$;
SELECT set_config('request.jwt.claim.sub',pg_temp.key(1)::text,true);
INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,minimum_paying_age,status,created_by)
 VALUES (pg_temp.key(10),pg_temp.key(3),'Other event','REGIONAL_CONVENTION','2027-07-10','2027-07-10',10000,6,'OPEN',pg_temp.key(1));
INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
 VALUES (pg_temp.key(9),pg_temp.key(4),'Second bus','BUS',40,40,'ACTIVE');
INSERT INTO public.vehicle_stops(id,vehicle_id,name,sequence)
 VALUES (pg_temp.key(11),pg_temp.key(7),'Stop 1',1),(pg_temp.key(12),pg_temp.key(7),'Stop 2',2),
        (pg_temp.key(13),pg_temp.key(9),'Other stop',1);
CREATE TEMP TABLE passage AS SELECT (public.create_passage_group(pg_temp.key(4),'Two seats',20000,'PIX',
 jsonb_build_array(
 jsonb_build_object('name','Seat A','category','ADULT','day_ids',jsonb_build_array(pg_temp.key(5)),
 'allocations',jsonb_build_array(jsonb_build_object('event_day_id',pg_temp.key(5),'amount_cents',10000))),
 jsonb_build_object('name','Seat B','category','MINOR','day_ids',jsonb_build_array(pg_temp.key(5)),
 'allocations',jsonb_build_array(jsonb_build_object('event_day_id',pg_temp.key(5),'amount_cents',10000)))
 ))->>'passage_id')::uuid AS id;
CREATE TEMP TABLE members AS SELECT ep.id AS passenger, ep.full_name_snapshot AS name,pd.id AS day
 FROM public.event_passengers ep JOIN public.passenger_days pd ON pd.event_passenger_id=ep.id
 JOIN public.passage_passengers pp ON pp.event_passenger_id=ep.id WHERE pp.passage_id=(SELECT id FROM passage);
CREATE TEMP TABLE seats AS SELECT name,(public.allocate_passenger(day,pg_temp.key(7),pg_temp.key(11))->>'allocation_id')::uuid AS id FROM members;
GRANT SELECT ON seats TO authenticated;
SELECT ok(NOT has_table_privilege('authenticated','public.vehicles','UPDATE'),'vehicle update must go through RPC');
SELECT ok(NOT has_function_privilege('authenticated','public._lock_active_allocation_context(uuid)','EXECUTE'),'private lock helper unavailable to client');
SELECT ok(NOT has_function_privilege('authenticated','public.allocate_passenger(uuid,uuid,uuid)','EXECUTE') AND NOT has_function_privilege('authenticated','public.relocate_passenger(uuid,uuid,uuid)','EXECUTE'),'allocation write release remains blocked');
SELECT throws_ok($q$UPDATE public.vehicles SET event_id=pg_temp.key(10) WHERE id=pg_temp.key(7)$q$,'P0001','VEHICLE_EVENT_IMMUTABLE','privileged reparent cannot invalidate historic allocation context');
SELECT throws_ok($q$UPDATE public.vehicles SET local_capacity=1 WHERE id=pg_temp.key(7)$q$,'P0001','CAPACITY_LESS_THAN_OCCUPANCY','direct capacity reduction below occupied seats fails');
SELECT lives_ok($q$UPDATE public.vehicles SET local_capacity=2 WHERE id=pg_temp.key(7)$q$,'capacity equal to occupancy is valid');
SELECT throws_ok($q$UPDATE public.vehicle_stops SET vehicle_id=pg_temp.key(9) WHERE id=pg_temp.key(11)$q$,'P0001','STOP_VEHICLE_IMMUTABLE','stop cannot move to another vehicle');
SET LOCAL ROLE authenticated;
SELECT throws_ok($q$UPDATE public.vehicles SET local_capacity=1 WHERE id=pg_temp.key(7)$q$,'42501','permission denied for table vehicles','admin direct vehicle write is denied');
SELECT throws_ok($q$UPDATE public.vehicle_stops SET vehicle_id=pg_temp.key(9) WHERE id=pg_temp.key(11)$q$,'P0001','STOP_VEHICLE_IMMUTABLE','authenticated stop reparent is denied');
SELECT lives_ok($q$UPDATE public.vehicle_stops SET name='Renamed stop' WHERE id=pg_temp.key(11)$q$,'authorized stop rename remains valid');
SELECT throws_ok($q$SELECT public.update_allocation_stop((SELECT id FROM seats WHERE name='Seat A'),pg_temp.key(13))$q$,'P0001','STOP_NOT_FOUND_FOR_VEHICLE','cross-vehicle pickup rejected');
SELECT lives_ok($q$SELECT public.update_allocation_stop((SELECT id FROM seats WHERE name='Seat A'),pg_temp.key(12))$q$,'authorized stop update');
SELECT is((SELECT stop_id FROM public.passenger_allocations WHERE id=(SELECT id FROM seats WHERE name='Seat A')),pg_temp.key(12),'new pickup persisted');
SELECT set_config('request.jwt.claim.sub',pg_temp.key(2)::text,true);
SELECT throws_ok($q$SELECT public.update_allocation_stop((SELECT id FROM seats WHERE name='Seat A'),NULL)$q$,'P0001','PERMISSION_DENIED','register-only helper cannot edit pickup');
SELECT set_config('request.jwt.claim.sub',pg_temp.key(1)::text,true);
SELECT lives_ok($q$SELECT public.update_allocation_stop((SELECT id FROM seats WHERE name='Seat A'),NULL)$q$,'authorized clear pickup');
RESET ROLE;
UPDATE public.vehicles SET status='INACTIVE' WHERE id=pg_temp.key(7);
SELECT throws_ok($q$SELECT public.update_allocation_stop((SELECT id FROM seats WHERE name='Seat A'),pg_temp.key(12))$q$,'P0001','VEHICLE_INACTIVE','inactive vehicle pickup cannot change');
UPDATE public.vehicles SET status='ACTIVE' WHERE id=pg_temp.key(7);
SET LOCAL ROLE authenticated;
SELECT lives_ok($q$SELECT public.mark_passenger_desisted((SELECT id FROM seats WHERE name='Seat A'),'Test desist')$q$,'desist succeeds with canonical locks');
SELECT throws_ok($q$SELECT public.update_allocation_stop((SELECT id FROM seats WHERE name='Seat A'),pg_temp.key(12))$q$,'P0001','ALLOCATION_NOT_FOUND_OR_INACTIVE','historical pickup remains immutable through RPC');
RESET ROLE;
SELECT is((SELECT total_paid_cents::int FROM public.passage_financial_summary WHERE passage_id=(SELECT id FROM passage)),20000,'desist preserves active revenue');
SELECT is((SELECT status::text FROM public.passenger_allocations WHERE id=(SELECT id FROM seats WHERE name='Seat A')),'DESISTED','desist persisted');
SELECT is((SELECT count(*) FROM public.payment_allocations a JOIN public.payments p ON p.id=a.payment_id WHERE p.passage_id=(SELECT id FROM passage)),2::bigint,'financial destinations preserved');
SELECT * FROM finish();
ROLLBACK;
