BEGIN;
SELECT no_plan();
\ir concurrency/e1b4_fixture.inc
CREATE FUNCTION pg_temp.key(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
 SELECT ('e1340000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid;
$$;
SELECT set_config('request.jwt.claim.sub',pg_temp.key(1)::text,true);
UPDATE public.vehicles SET local_capacity=1 WHERE id=pg_temp.key(7);
INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
VALUES (pg_temp.key(9),pg_temp.key(4),'Other bus','BUS',40,40,'ACTIVE');
CREATE TEMP TABLE target AS SELECT (public.create_passage_group(
 pg_temp.key(4),'Gate family',0,'PIX',jsonb_build_array(
 jsonb_build_object('id','guardian','name','Guardian gate','category','ADULT','day_ids',jsonb_build_array(pg_temp.key(5),pg_temp.key(6))),
 jsonb_build_object('name','Exempt gate','category','COLO','birth_date','2026-01-01','document_type','CPF','document_number','1001','responsible_passenger_id','guardian','day_ids',jsonb_build_array(pg_temp.key(5))),
 jsonb_build_object('name','Paying colo gate','category','COLO','birth_date','2018-01-01','document_type','CPF','document_number','1002','responsible_passenger_id','guardian','day_ids',jsonb_build_array(pg_temp.key(5))),
 jsonb_build_object('name','Unpaid gate','category','ADULT','day_ids',jsonb_build_array(pg_temp.key(5)))
 ))->>'passage_id')::uuid AS passage;
CREATE TEMP VIEW members AS SELECT ep.full_name_snapshot AS name, pd.id AS day, pd.event_day_id
 FROM target t JOIN public.passage_passengers pp ON pp.passage_id=t.passage
 JOIN public.event_passengers ep ON ep.id=pp.event_passenger_id JOIN public.passenger_days pd ON pd.event_passenger_id=ep.id;
CREATE FUNCTION pg_temp.allocate_named(n text,d uuid,v uuid) RETURNS jsonb LANGUAGE sql AS $$
 SELECT public.allocate_passenger((SELECT day FROM pg_temp.members WHERE name=n AND event_day_id=d),v,NULL);
$$;
CREATE FUNCTION pg_temp.pay_named(n text,d uuid,c int) RETURNS jsonb LANGUAGE sql AS $$
 SELECT public.record_payment((SELECT passage FROM pg_temp.target),c,'PIX',NULL,NULL,NULL,NULL,true,
 jsonb_build_array(jsonb_build_object('passenger_day_id',(SELECT day FROM pg_temp.members WHERE name=n AND event_day_id=d),'amount_cents',c)));
$$;
SELECT ok(NOT has_function_privilege('authenticated','public.allocate_passenger(uuid,uuid,uuid)','EXECUTE')
 AND NOT has_function_privilege('authenticated','public.relocate_passenger(uuid,uuid,uuid)','EXECUTE')
 AND NOT has_function_privilege('authenticated','public._assert_allocation_financial_gate(uuid,uuid)','EXECUTE')
 AND NOT has_function_privilege('service_role','public._assert_allocation_financial_gate(uuid,uuid)','EXECUTE'),'RPCs and internal helper remain closed to the client');
SELECT ok(NOT has_table_privilege('authenticated','public.passenger_allocations','INSERT')
 AND NOT has_table_privilege('authenticated','public.passenger_allocations','UPDATE')
 AND NOT has_table_privilege('authenticated','public.passenger_allocations','DELETE'),'no client DML bypass');
SELECT throws_ok($q$SELECT pg_temp.allocate_named('Guardian gate',pg_temp.key(5),pg_temp.key(7))$q$,'P0001','FINANCIAL_COVERAGE_PENDING','unpaid day rejected');
SELECT public.record_payment((SELECT passage FROM target),10000,'PIX');
SELECT throws_ok($q$SELECT pg_temp.allocate_named('Guardian gate',pg_temp.key(5),pg_temp.key(7))$q$,'P0001','FINANCIAL_COVERAGE_AMBIGUOUS','legacy money does not prove individual coverage');
SELECT pg_temp.pay_named('Guardian gate',pg_temp.key(5),5000);
SELECT throws_ok($q$SELECT pg_temp.allocate_named('Guardian gate',pg_temp.key(5),pg_temp.key(7))$q$,'P0001','FINANCIAL_COVERAGE_AMBIGUOUS','partial explicit coverage plus legacy still fails');
CREATE TEMP TABLE funding AS SELECT (pg_temp.pay_named('Guardian gate',pg_temp.key(5),5000)->>'payment_id')::uuid AS id;
SELECT lives_ok($q$SELECT pg_temp.allocate_named('Guardian gate',pg_temp.key(5),pg_temp.key(7))$q$,'two active explicit payments cover a day');
SELECT throws_ok($q$SELECT pg_temp.allocate_named('Guardian gate',pg_temp.key(6),pg_temp.key(9))$q$,'P0001','FINANCIAL_COVERAGE_AMBIGUOUS','payment for one day does not cover another');
SELECT lives_ok($q$SELECT pg_temp.allocate_named('Exempt gate',pg_temp.key(5),pg_temp.key(7))$q$,'exempt COLO can travel in a full bus without payment');
SELECT throws_ok($q$SELECT pg_temp.allocate_named('Paying colo gate',pg_temp.key(5),pg_temp.key(7))$q$,'P0001','FINANCIAL_COVERAGE_AMBIGUOUS','older COLO needs coverage even though it consumes no seat');
SELECT pg_temp.pay_named('Paying colo gate',pg_temp.key(5),10000);
SELECT lives_ok($q$SELECT pg_temp.allocate_named('Paying colo gate',pg_temp.key(5),pg_temp.key(7))$q$,'paid COLO can travel in a full bus');
SELECT is((SELECT count(*) FROM public.passenger_allocations WHERE vehicle_id=pg_temp.key(7) AND status='ACTIVE'),3::bigint,'one seat plus two COLO operational records');
SELECT throws_ok($q$SELECT public.void_payment((SELECT id FROM funding),'test')$q$,'P0001','ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE','allocated day cannot lose payment coverage');
SELECT lives_ok($q$SELECT public.update_transport_event(pg_temp.key(4),'E134','REGIONAL_CONVENTION','2027-07-10','2027-07-11',10000,5,NULL,NULL,NULL,false,false,'OPEN')$q$,'event billing edit preserves valid COLO allocations');
-- Legacy funds must never mask a newly created deficit on an occupied day.
SET LOCAL ROLE authenticated;
SELECT throws_ok($q$UPDATE public.events SET daily_fare_cents=11000 WHERE id=pg_temp.key(4)$q$,
 'P0001','ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE','direct fare increase cannot substitute legacy funds for explicit coverage');
SELECT throws_ok($q$SELECT public.update_transport_event(pg_temp.key(4),'E134','REGIONAL_CONVENTION','2027-07-10','2027-07-11',11000,5,NULL,NULL,NULL,false,false,'OPEN')$q$,
 'P0001','ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE','RPC fare increase also fails even with legacy funds');
SELECT throws_ok($q$UPDATE public.events SET minimum_paying_age=1 WHERE id=pg_temp.key(4)$q$,
 'P0001','ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE','age rule cannot turn an allocated exempt COLO into an unfunded payer');
RESET ROLE;
SELECT is((SELECT daily_fare_cents FROM public.events WHERE id=pg_temp.key(4)),10000,'failed fare changes leave old fare');
SELECT is((SELECT minimum_paying_age FROM public.events WHERE id=pg_temp.key(4)),5,'failed age change leaves old rule');
SELECT throws_ok($q$UPDATE public.event_passengers SET birth_date_snapshot='2018-01-01' WHERE event_id=pg_temp.key(4) AND full_name_snapshot='Exempt gate'$q$,
 'P0001','ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE','birth date edit cannot create a new deficit with legacy money');
SELECT throws_ok($q$UPDATE public.event_passengers SET category='ADULT' WHERE event_id=pg_temp.key(4) AND full_name_snapshot='Paying colo gate'$q$,
 'P0001','ACTIVE_ALLOCATION_SEAT_CATEGORY_CHANGE','paid COLO cannot become a seat occupant in a full bus');
SELECT is((SELECT category::text FROM public.event_passengers WHERE event_id=pg_temp.key(4) AND full_name_snapshot='Paying colo gate'),'COLO','failed category edit preserves COLO');
-- Direct event writes must also preserve received-vs-expected without a vehicle.
INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,minimum_paying_age,status,created_by)
 VALUES (pg_temp.key(10),pg_temp.key(3),'Direct fare','REGIONAL_CONVENTION','2027-07-10','2027-07-10',10000,6,'OPEN',pg_temp.key(1));
INSERT INTO public.event_days(id,event_id,event_date,label,sequence_order)
 VALUES (pg_temp.key(11),pg_temp.key(10),'2027-07-10','D1',1);
SELECT public.create_passage_group(pg_temp.key(10),'Legacy direct',10000,'PIX',
 jsonb_build_array(jsonb_build_object('name','Legacy direct','category','ADULT','day_ids',jsonb_build_array(pg_temp.key(11)))));
SET LOCAL ROLE authenticated;
SELECT throws_ok($q$UPDATE public.events SET daily_fare_cents=9000 WHERE id=pg_temp.key(10)$q$,
 'P0001','EXPECTED_AMOUNT_BELOW_RECEIVED','direct fare change cannot reduce expected below active revenue');
SELECT lives_ok($q$UPDATE public.events SET captain_checkin_enabled=true WHERE id=pg_temp.key(10)$q$,'unrelated check-in flag update stays available');
RESET ROLE;
SELECT is((SELECT daily_fare_cents FROM public.events WHERE id=pg_temp.key(10)),10000,'direct fare rollback confirmed');
CREATE TEMP TABLE source_alloc AS SELECT a.id FROM public.passenger_allocations a JOIN members m ON a.passenger_day_id=m.day WHERE m.name='Guardian gate' AND a.status='ACTIVE';
SELECT lives_ok($q$SELECT public.relocate_passenger((SELECT id FROM source_alloc),pg_temp.key(9),NULL)$q$,'covered day can relocate');
SELECT is((SELECT status::text FROM public.passenger_allocations WHERE id=(SELECT id FROM source_alloc)),'RELOCATED','source retained');
INSERT INTO public.passenger_allocations(id,passenger_day_id,vehicle_id,position,status,assigned_by)
 SELECT gen_random_uuid(),day,pg_temp.key(9),99,'ACTIVE',pg_temp.key(1) FROM members WHERE name='Unpaid gate';
SELECT throws_ok($q$SELECT public.relocate_passenger((SELECT a.id FROM public.passenger_allocations a JOIN members m ON m.day=a.passenger_day_id WHERE m.name='Unpaid gate'),pg_temp.key(7),NULL)$q$,'P0001','FINANCIAL_COVERAGE_AMBIGUOUS','historical unfunded allocation cannot relocate');
SELECT is((SELECT a.status::text FROM public.passenger_allocations a JOIN members m ON m.day=a.passenger_day_id WHERE m.name='Unpaid gate'),'ACTIVE','failed relocation keeps original active');
CREATE TEMP TABLE other AS SELECT (public.create_passage_group(pg_temp.key(4),'Empty destinations',0,'PIX',
 jsonb_build_array(jsonb_build_object('name','Empty gate','category','MINOR','day_ids',jsonb_build_array(pg_temp.key(5)))))->>'passage_id')::uuid AS passage;
CREATE TEMP TABLE other_day AS SELECT pd.id FROM public.passage_passengers pp JOIN public.passenger_days pd ON pd.event_passenger_id=pp.event_passenger_id WHERE pp.passage_id=(SELECT passage FROM other);
CREATE TEMP TABLE empty_payment AS SELECT (public.record_payment((SELECT passage FROM other),10000,'PIX',NULL,NULL,NULL,NULL,true,'[]')->>'payment_id')::uuid AS id;
SELECT throws_ok($q$SELECT public.allocate_passenger((SELECT id FROM other_day),pg_temp.key(9),NULL)$q$,'P0001','FINANCIAL_COVERAGE_AMBIGUOUS','known empty destinations are ambiguous for individual coverage');
SELECT public.void_payment((SELECT id FROM empty_payment),'test');
CREATE TEMP TABLE voided AS SELECT (public.record_payment((SELECT passage FROM other),10000,'PIX',NULL,NULL,NULL,NULL,true,
 jsonb_build_array(jsonb_build_object('passenger_day_id',(SELECT id FROM other_day),'amount_cents',10000)))->>'payment_id')::uuid AS id;
SELECT public.void_payment((SELECT id FROM voided),'test');
SELECT throws_ok($q$SELECT public.allocate_passenger((SELECT id FROM other_day),pg_temp.key(9),NULL)$q$,'P0001','FINANCIAL_COVERAGE_PENDING','voided explicit destinations do not cover a day');
SELECT is((SELECT count(*) FROM public.payment_allocations WHERE payment_id=(SELECT id FROM voided)),1::bigint,'voided allocation history preserved');
SELECT * FROM finish();
ROLLBACK;
