BEGIN;
SELECT no_plan();
\ir concurrency/e203_fixture.inc
CREATE FUNCTION pg_temp.key(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
 SELECT ('e2030000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid;
$$;
SELECT set_config('request.jwt.claim.sub',pg_temp.key(1)::text,true);
INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
 VALUES (pg_temp.key(9),pg_temp.key(4),'Second bus','BUS',40,1,'ACTIVE');
UPDATE public.vehicles SET local_capacity=1 WHERE id=pg_temp.key(7);
INSERT INTO public.vehicle_stops(id,vehicle_id,name,sequence) VALUES (pg_temp.key(10),pg_temp.key(9),'Destination',1);
CREATE TEMP TABLE family AS SELECT (public.create_passage_group(pg_temp.key(4),'Family',10000,'PIX',
 jsonb_build_array(jsonb_build_object('id','guardian','name','Guardian','category','ADULT','day_ids',jsonb_build_array(pg_temp.key(5)),
 'allocations',jsonb_build_array(jsonb_build_object('event_day_id',pg_temp.key(5),'amount_cents',10000))),
 jsonb_build_object('name','Child one','category','COLO','birth_date','2026-01-01','document_type','CPF','document_number','1001','responsible_passenger_id','guardian','day_ids',jsonb_build_array(pg_temp.key(5))),
 jsonb_build_object('name','Child two','category','COLO','birth_date','2026-01-01','document_type','CPF','document_number','1002','responsible_passenger_id','guardian','day_ids',jsonb_build_array(pg_temp.key(5)))
 ))->>'passage_id')::uuid AS id;
CREATE TEMP TABLE substitutes AS SELECT (public.create_passage_group(pg_temp.key(4),'Substitutes',10000,'PIX',
 jsonb_build_array(jsonb_build_object('name','Paid sub','category','ADULT','day_ids',jsonb_build_array(pg_temp.key(5)),
 'allocations',jsonb_build_array(jsonb_build_object('event_day_id',pg_temp.key(5),'amount_cents',10000))),
 jsonb_build_object('name','Unpaid sub','category','ADULT','day_ids',jsonb_build_array(pg_temp.key(5)))
 ))->>'passage_id')::uuid AS id;
CREATE TEMP VIEW pax AS SELECT ep.id,ep.full_name_snapshot AS name,pd.id AS day
 FROM public.event_passengers ep JOIN public.passenger_days pd ON pd.event_passenger_id=ep.id
 WHERE ep.event_id=pg_temp.key(4);
CREATE TEMP VIEW active_alloc AS SELECT a.id,a.vehicle_id,p.name FROM public.passenger_allocations a
 JOIN pg_temp.pax p ON p.day=a.passenger_day_id WHERE a.status='ACTIVE';
CREATE FUNCTION pg_temp.put(n text,v uuid,s uuid DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
 SELECT public.allocate_passenger_for_day((SELECT id FROM pg_temp.pax WHERE name=n),pg_temp.key(5),v,s);
$$;
GRANT SELECT ON pax,active_alloc TO authenticated;
SELECT ok(NOT has_function_privilege('anon','public.relocate_travel_group(uuid[],uuid,uuid)','EXECUTE')
 AND NOT has_function_privilege('authenticated','public._mark_passenger_desisted_row(uuid,text)','EXECUTE')
 AND NOT has_function_privilege('authenticated','public.relocate_passenger(uuid,uuid,uuid)','EXECUTE'),'raw and anonymous operations remain inaccessible');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',pg_temp.key(2)::text,true);
SELECT throws_ok($q$SELECT pg_temp.put('Guardian',pg_temp.key(7))$q$,'P0001','PERMISSION_DENIED','register-only helper cannot allocate');
SELECT set_config('request.jwt.claim.sub',pg_temp.key(1)::text,true);
SELECT throws_ok($q$SELECT pg_temp.put('Child one',pg_temp.key(7))$q$,'P0001','COLO_REQUIRES_RESPONSIBLE_ALLOCATION','child cannot travel before guardian');
SELECT lives_ok($q$SELECT pg_temp.put('Guardian',pg_temp.key(7))$q$,'paid guardian allocated via authenticated RPC');
SELECT throws_ok($q$SELECT pg_temp.put('Child one',pg_temp.key(9),pg_temp.key(10))$q$,'P0001','COLO_REQUIRES_RESPONSIBLE_ALLOCATION','different vehicle rejected');
SELECT lives_ok($q$SELECT pg_temp.put('Child one',pg_temp.key(7))$q$,'exempt child can travel in full bus');
SELECT lives_ok($q$SELECT pg_temp.put('Child two',pg_temp.key(7))$q$,'multiple children can travel without seats');
SELECT throws_ok($q$SELECT public.relocate_travel_group(ARRAY[(SELECT id FROM active_alloc WHERE name='Guardian')],pg_temp.key(9),pg_temp.key(10))$q$,'P0001','TRAVEL_GROUP_CONFIRMATION_REQUIRED','partial relocation rejected');
SELECT throws_ok($q$SELECT public.mark_passenger_desisted((SELECT id FROM active_alloc WHERE name='Guardian'),'test')$q$,'P0001','TRAVEL_GROUP_CONFIRMATION_REQUIRED','guardian cannot desist alone');
SELECT throws_ok($q$SELECT public.relocate_travel_group(ARRAY(SELECT id FROM active_alloc),pg_temp.key(9),NULL)$q$,'P0001','STOP_REQUIRED_FOR_VEHICLE','destination requires pickup point');
SELECT lives_ok($q$SELECT public.relocate_travel_group(ARRAY(SELECT id FROM active_alloc ORDER BY name),pg_temp.key(9),pg_temp.key(10))$q$,'complete family relocates atomically');
SELECT is((SELECT count(*) FROM active_alloc WHERE vehicle_id=pg_temp.key(9)),3::bigint,'one seat and two children in target');
SELECT is((SELECT count(*) FROM public.passenger_allocations WHERE vehicle_id=pg_temp.key(7) AND status='RELOCATED'),3::bigint,'all source history retained');
SELECT throws_ok($q$SELECT public.substitute_allocated_passenger((SELECT id FROM active_alloc WHERE name='Guardian'),(SELECT id FROM pax WHERE name='Paid sub'),pg_temp.key(10))$q$,'P0001','TRAVEL_GROUP_CONFIRMATION_REQUIRED','substitution cannot orphan children');
SELECT lives_ok($q$SELECT public.mark_passenger_desisted((SELECT id FROM active_alloc WHERE name='Child one'),'child alone')$q$,'child may desist individually');
SELECT lives_ok($q$SELECT public.mark_travel_group_desisted(ARRAY(SELECT id FROM active_alloc),'family desist')$q$,'remaining group can desist atomically');
SELECT is((SELECT count(*) FROM active_alloc),0::bigint,'family inactive');
SELECT lives_ok($q$SELECT pg_temp.put('Guardian',pg_temp.key(7))$q$,'guardian may allocate again after desist');
SELECT throws_ok($q$SELECT public.substitute_allocated_passenger((SELECT id FROM active_alloc WHERE name='Guardian'),(SELECT id FROM pax WHERE name='Unpaid sub'),NULL)$q$,'P0001','FINANCIAL_COVERAGE_PENDING','unpaid substitute rolls back original desist');
SELECT is((SELECT count(*) FROM active_alloc WHERE name='Guardian'),1::bigint,'original seat preserved on failure');
SELECT lives_ok($q$SELECT public.substitute_allocated_passenger((SELECT id FROM active_alloc WHERE name='Guardian'),(SELECT id FROM pax WHERE name='Paid sub'),NULL)$q$,'paid substitute takes seat atomically');
SELECT is((SELECT count(*) FROM active_alloc WHERE name='Paid sub'),1::bigint,'substitute active');
SELECT is((SELECT count(*) FROM active_alloc WHERE name='Guardian'),0::bigint,'outgoing passenger inactive');
RESET ROLE;
SELECT is((SELECT sum(total_paid_cents)::int FROM public.passage_financial_summary WHERE passage_id IN ((SELECT id FROM family),(SELECT id FROM substitutes))),20000,'substitution/desist/relocation do not modify revenue');
SELECT is((SELECT count(*) FROM public.passenger_allocations WHERE replacement_passenger_id=(SELECT id FROM pax WHERE name='Paid sub')),1::bigint,'substitution linkage preserved');
SELECT is((SELECT count(*) FROM public.passenger_allocations a JOIN public.passenger_allocations old ON old.id=a.replacement_from_allocation_id WHERE old.replacement_passenger_id=(SELECT id FROM pax WHERE name='Paid sub')),1::bigint,'replacement source relation is explicit');
-- A pre-existing active paying COLO without explicit funding is a legitimate
-- historical repair case. A group move must roll back even when the guardian
-- was successfully moved earlier in the same RPC.
UPDATE public.vehicles SET local_capacity=2 WHERE id=pg_temp.key(7);
CREATE TEMP TABLE legacy_family AS SELECT (public.create_passage_group(pg_temp.key(4),'Legacy family',10000,'PIX',
 jsonb_build_array(jsonb_build_object('id','guardian2','name','Legacy guardian','category','ADULT','day_ids',jsonb_build_array(pg_temp.key(5)),
 'allocations',jsonb_build_array(jsonb_build_object('event_day_id',pg_temp.key(5),'amount_cents',10000))),
 jsonb_build_object('name','Legacy paying child','category','COLO','birth_date','2018-01-01','document_type','CPF','document_number','1003','responsible_passenger_id','guardian2','day_ids',jsonb_build_array(pg_temp.key(5)))
 ))->>'passage_id')::uuid AS id;
SELECT pg_temp.put('Legacy guardian',pg_temp.key(9),pg_temp.key(10));
INSERT INTO public.passenger_allocations(passenger_day_id,vehicle_id,position,status,stop_id,assigned_by)
VALUES ((SELECT day FROM pax WHERE name='Legacy paying child'),pg_temp.key(9),99,'ACTIVE',pg_temp.key(10),pg_temp.key(1));
CREATE TEMP TABLE legacy_ids AS SELECT id FROM active_alloc WHERE name IN ('Legacy guardian','Legacy paying child');
GRANT SELECT ON legacy_ids TO authenticated;
SET LOCAL ROLE authenticated;
SELECT throws_ok($q$SELECT public.relocate_travel_group(ARRAY(SELECT id FROM legacy_ids),pg_temp.key(7),NULL)$q$,'P0001','FINANCIAL_COVERAGE_PENDING','second member gate rejects whole family move');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.passenger_allocations WHERE id IN(SELECT id FROM legacy_ids) AND status='ACTIVE' AND vehicle_id=pg_temp.key(9)),2::bigint,'rollback keeps both original records active');
SELECT is((SELECT count(*) FROM public.passenger_allocations WHERE passenger_day_id IN(SELECT day FROM pax WHERE name IN ('Legacy guardian','Legacy paying child')) AND status='RELOCATED'),0::bigint,'no partial relocation history');
SELECT ok(NOT has_table_privilege('anon','public.operational_allocation_history','SELECT')
 AND has_table_privilege('authenticated','public.operational_allocation_history','SELECT')
 AND NOT has_table_privilege('authenticated','public.operational_allocation_history','UPDATE'),'history projection read-only and private');
SELECT is((SELECT count(*) FROM public.operational_allocation_history WHERE replacement_from_allocation_id IS NOT NULL AND replaced_passenger_id IS NOT NULL AND event_id=pg_temp.key(4)),1::bigint,'replacement history projected with actual passenger ID');
-- Use two independent vehicles to exercise atomic replacement of an
-- occupied seat by a registered family from another vehicle.
INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
 VALUES (pg_temp.key(11),pg_temp.key(4),'Transfer source','BUS',40,1,'ACTIVE'),
        (pg_temp.key(12),pg_temp.key(4),'Transfer destination','BUS',40,1,'ACTIVE');
-- Paid sub currently occupies the first vehicle. Move to the new destination.
SELECT public.relocate_travel_group(ARRAY[(SELECT id FROM active_alloc WHERE name='Paid sub')],pg_temp.key(12),NULL);
SELECT pg_temp.put('Guardian',pg_temp.key(11));
SELECT pg_temp.put('Child one',pg_temp.key(11));
CREATE TEMP TABLE transfer_ids AS SELECT id FROM active_alloc WHERE name IN ('Guardian','Child one');
GRANT SELECT ON transfer_ids TO authenticated;
SET LOCAL ROLE authenticated;
SELECT throws_ok($q$SELECT public.substitute_with_relocation((SELECT id FROM active_alloc WHERE name='Paid sub'),(SELECT id FROM pax WHERE name='Guardian'),ARRAY[(SELECT id FROM active_alloc WHERE name='Guardian')],NULL)$q$,'P0001','TRAVEL_GROUP_CONFIRMATION_REQUIRED','incomplete substitute group is rejected');
SELECT is((SELECT count(*) FROM active_alloc WHERE name='Paid sub'),1::bigint,'failed transfer retains outgoing seat');
SELECT lives_ok($q$SELECT public.substitute_with_relocation((SELECT id FROM active_alloc WHERE name='Paid sub'),(SELECT id FROM pax WHERE name='Guardian'),ARRAY(SELECT id FROM transfer_ids),NULL)$q$,'substitute and child transfer atomically to occupied destination');
SELECT is((SELECT count(*) FROM active_alloc WHERE vehicle_id=pg_temp.key(12)),2::bigint,'substitute family occupies one seat and two passenger records');
SELECT is((SELECT count(*) FROM active_alloc WHERE vehicle_id=pg_temp.key(11)),0::bigint,'source family moved');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.operational_allocation_history WHERE replacement_from_allocation_id IS NOT NULL AND replaced_passenger_id=(SELECT id FROM pax WHERE name='Paid sub')),1::bigint,'transfer replacement linked to outgoing passenger');
SELECT * FROM finish();
ROLLBACK;
