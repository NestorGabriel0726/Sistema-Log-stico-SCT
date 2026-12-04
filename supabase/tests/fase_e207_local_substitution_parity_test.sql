BEGIN;
SELECT no_plan();
\ir concurrency/e207_fixture.inc
CREATE FUNCTION pg_temp.key(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
 SELECT ('e2070000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid;
$$;
SELECT set_config('request.jwt.claim.sub',pg_temp.key(1)::text,true);
INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
 VALUES(pg_temp.key(9),pg_temp.key(4),'Other bus','BUS',40,40,'ACTIVE');
INSERT INTO public.vehicle_stops(id,vehicle_id,name,sequence) VALUES
 (pg_temp.key(10),pg_temp.key(7),'First',1),(pg_temp.key(11),pg_temp.key(7),'Second',2),
 (pg_temp.key(12),pg_temp.key(9),'Other',1);
CREATE TEMP TABLE family AS SELECT (public.create_passage_group(pg_temp.key(4),'Local parity',30000,'PIX',
 (SELECT jsonb_agg(jsonb_build_object('name',n,'category','ADULT','day_ids',jsonb_build_array(pg_temp.key(5)),
 'allocations',jsonb_build_array(jsonb_build_object('event_day_id',pg_temp.key(5),'amount_cents',10000))))
 FROM unnest(ARRAY['Outgoing','Already present','Third']) n)))->>'passage_id')::uuid AS id;
CREATE TEMP VIEW pax AS SELECT ep.id,ep.full_name_snapshot AS name,pd.id AS day FROM public.event_passengers ep
 JOIN public.passenger_days pd ON pd.event_passenger_id=ep.id WHERE ep.event_id=pg_temp.key(4);
CREATE TEMP VIEW current_alloc AS SELECT a.*,p.name FROM public.passenger_allocations a
 JOIN pg_temp.pax p ON p.day=a.passenger_day_id WHERE a.status='ACTIVE';
CREATE FUNCTION pg_temp.put(n text,v uuid,s uuid) RETURNS jsonb LANGUAGE sql AS $$
 SELECT public.allocate_passenger_for_day((SELECT id FROM pg_temp.pax WHERE name=n),pg_temp.key(5),v,s);
$$;
CREATE TEMP TABLE original AS SELECT name,(pg_temp.put(name,pg_temp.key(7),pg_temp.key(10))->>'allocation_id')::uuid AS id
 FROM pax WHERE name IN ('Outgoing','Already present','Third');
GRANT SELECT ON pax,current_alloc,original,family TO authenticated;
SET LOCAL ROLE authenticated;
SELECT throws_ok($q$SELECT public.substitute_allocated_passenger((SELECT id FROM original WHERE name='Outgoing'),(SELECT id FROM pax WHERE name='Already present'),pg_temp.key(12))$q$,
 'P0001','STOP_NOT_FOUND_FOR_VEHICLE','invalid pickup rolls back the outgoing desist');
SELECT is((SELECT count(*) FROM current_alloc),3::bigint,'three original records remain active');
SELECT lives_ok($q$SELECT public.substitute_allocated_passenger((SELECT id FROM original WHERE name='Outgoing'),(SELECT id FROM pax WHERE name='Already present'),NULL)$q$,
 'same vehicle replacement does not require another allocation');
SELECT is((SELECT id FROM current_alloc WHERE name='Already present'),(SELECT id FROM original WHERE name='Already present'),'existing ID preserved');
SELECT is((SELECT stop_id FROM current_alloc WHERE name='Already present'),pg_temp.key(10),'null preserves current pickup');
SELECT is((SELECT count(*) FROM current_alloc),2::bigint,'one freed seat, no duplicate');
SELECT is((SELECT replacement_passenger_id FROM public.passenger_allocations WHERE id=(SELECT id FROM original WHERE name='Outgoing')),(SELECT id FROM pax WHERE name='Already present'),'outgoing historical link');
SELECT throws_ok($q$SELECT public.substitute_new_passenger((SELECT id FROM original WHERE name='Third'),'New unpaid adult','ADULT',NULL,NULL,NULL,NULL,pg_temp.key(10))$q$,
 'P0001','FINANCIAL_COVERAGE_PENDING','new paying draft cannot inherit outgoing payment');
SELECT is((SELECT count(*) FROM current_alloc WHERE name='Third'),1::bigint,'unpaid draft rollback preserves outgoing seat');
SELECT is((SELECT count(*) FROM pax WHERE name='New unpaid adult'),0::bigint,'no partial new passenger');
SELECT throws_ok($q$SELECT public.substitute_new_passenger((SELECT id FROM original WHERE name='Third'),'New paying colo','COLO','CPF','20701','2018-01-01',(SELECT id FROM pax WHERE name='Already present'),pg_temp.key(10))$q$,
 'P0001','FINANCIAL_COVERAGE_PENDING','age-paying COLO has same financial gate');
SELECT lives_ok($q$SELECT public.substitute_new_passenger((SELECT id FROM original WHERE name='Third'),'New exempt colo','COLO','CPF','20702','2026-01-01',(SELECT id FROM pax WHERE name='Already present'),pg_temp.key(11))$q$,
 'new exempt COLO created and allocated atomically in same passage');
SELECT is((SELECT count(*) FROM current_alloc WHERE name='New exempt colo'),1::bigint,'new exempt child active');
SELECT is((SELECT count(*) FROM public.passage_passengers pp JOIN pax ON pax.id=pp.event_passenger_id WHERE pp.passage_id=(SELECT id FROM family) AND pax.name='New exempt colo'),1::bigint,'new substitute belongs to original passage');
SELECT is((SELECT position FROM current_alloc WHERE name='New exempt colo'),(SELECT position FROM public.passenger_allocations WHERE id=(SELECT id FROM original WHERE name='Third')),'new substitute inherits original position');
SELECT is((SELECT count(*) FROM public.payments WHERE passage_id=(SELECT id FROM family)),1::bigint,'no extra payment');
SELECT is((SELECT total_paid_cents::int FROM public.passage_financial_summary WHERE passage_id=(SELECT id FROM family)),30000,'revenue unchanged');
SELECT lives_ok($q$SELECT pg_temp.put('Outgoing',pg_temp.key(9),pg_temp.key(12))$q$,'old passenger can allocate in another bus');
SELECT throws_ok($q$SELECT public.substitute_with_relocation((SELECT id FROM current_alloc WHERE name='Outgoing'),(SELECT id FROM pax WHERE name='New exempt colo'),ARRAY(SELECT id FROM current_alloc WHERE name IN ('Already present','New exempt colo')),pg_temp.key(12))$q$,
 'P0001','COLO_REQUIRES_RESPONSIBLE_ALLOCATION','local substitution cannot select child from another bus');
SELECT is((SELECT count(*) FROM current_alloc WHERE name='Outgoing'),1::bigint,'outgoing remains active');
SELECT set_config('request.jwt.claim.sub',pg_temp.key(2)::text,true);
SELECT throws_ok($q$SELECT public.substitute_new_passenger((SELECT id FROM current_alloc WHERE name='Outgoing'),'Unauthorized','ADULT',NULL,NULL,NULL,NULL,pg_temp.key(12))$q$,
 'P0001','PERMISSION_DENIED','register-only helper cannot substitute');
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',pg_temp.key(1)::text,true);
-- Zero fare is the other case permitted by the local draft gate.
INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,status,created_by)
 VALUES(pg_temp.key(13),pg_temp.key(3),'Free','REGIONAL_CONVENTION','2027-07-10','2027-07-10',0,'OPEN',pg_temp.key(1));
INSERT INTO public.event_days(id,event_id,event_date,label,sequence_order)
 VALUES(pg_temp.key(14),pg_temp.key(13),'2027-07-10','D1',1);
INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
 VALUES(pg_temp.key(15),pg_temp.key(13),'Free bus','BUS',40,1,'ACTIVE');
CREATE TEMP TABLE free_passage AS SELECT (public.create_passage_group(pg_temp.key(13),'Free family',0,'PIX',
 jsonb_build_array(jsonb_build_object('name','Free original','category','ADULT','day_ids',jsonb_build_array(pg_temp.key(14)))))->>'passage_id')::uuid AS id;
CREATE TEMP TABLE free_old AS SELECT (public.allocate_passenger_for_day((SELECT event_passenger_id FROM public.passage_passengers WHERE passage_id=(SELECT id FROM free_passage)),pg_temp.key(14),pg_temp.key(15),NULL)->>'allocation_id')::uuid AS id;
GRANT SELECT ON free_old,free_passage TO authenticated;
SET LOCAL ROLE authenticated;
SELECT lives_ok($q$SELECT public.substitute_new_passenger((SELECT id FROM free_old),'Free student','STUDENT',NULL,NULL,NULL,NULL,NULL)$q$,'zero-fare student draft may replace an adult');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.event_passengers WHERE event_id=pg_temp.key(13) AND full_name_snapshot='Free student' AND category='STUDENT'),1::bigint,'category preserved');
SELECT is((SELECT count(*) FROM public.payments WHERE passage_id=(SELECT id FROM free_passage)),0::bigint,'free event does not invent a payment');
SELECT * FROM finish();
ROLLBACK;
