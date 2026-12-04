BEGIN;
SELECT no_plan();
\ir concurrency/e1b32_fixture.inc

CREATE FUNCTION pg_temp.key(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
 SELECT ('e1320000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid;
$$;
CREATE FUNCTION pg_temp.draft(person text, cents int DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
 SELECT jsonb_build_object('name',person,'category','MINOR','day_ids',jsonb_build_array(pg_temp.key(5)))
 || CASE WHEN cents IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('allocations',
 jsonb_build_array(jsonb_build_object('event_day_id',pg_temp.key(5),'amount_cents',cents))) END;
$$;
CREATE FUNCTION pg_temp.make_group(buyer text, paid int, payload jsonb) RETURNS uuid LANGUAGE sql AS $$
 SELECT (public.create_passage_group(pg_temp.key(4),buyer,paid,'PIX',payload)->>'passage_id')::uuid;
$$;
CREATE FUNCTION pg_temp.change_event(fare int, start_day date, age int) RETURNS jsonb LANGUAGE sql AS $$
 SELECT public.update_transport_event(pg_temp.key(4),'E132','REGIONAL_CONVENTION',start_day,'2027-07-11',
 fare,age,NULL,NULL,NULL,false,false,'OPEN');
$$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',pg_temp.key(2)::text,true);
SELECT lives_ok($q$SELECT pg_temp.make_group('helper unpaid',0,jsonb_build_array(pg_temp.draft('H')))$q$,
 'registration-only helper can create an unpaid group');
SELECT throws_ok($q$SELECT pg_temp.make_group('helper paid',100,jsonb_build_array(pg_temp.draft('H2',100)))$q$,
 'P0001','PERMISSION_DENIED','registration permission does not authorize payment');
SELECT set_config('request.jwt.claim.sub',pg_temp.key(1)::text,true);
SELECT throws_ok($q$SELECT pg_temp.make_group('invalid group',100,jsonb_build_array(pg_temp.draft('rollback person',101)))$q$,
 'P0001','PAYMENT_ALLOCATION_EXCEEDS_PAYMENT_AMOUNT','invalid initial allocation aborts the RPC');
RESET ROLE;
SELECT ok(NOT EXISTS(SELECT FROM public.people WHERE full_name='rollback person')
 AND NOT EXISTS(SELECT FROM public.passages WHERE buyer_name_snapshot IN ('helper paid','invalid group'))
 AND NOT EXISTS(SELECT FROM public.payments p JOIN public.passages g ON g.id=p.passage_id WHERE g.event_id=pg_temp.key(4)),
 'failed creation left no payment, buyer passage or passenger person');

CREATE TEMP TABLE target AS SELECT pg_temp.make_group('shared',10000,jsonb_build_array(
 pg_temp.draft('A',5000), pg_temp.draft('B',5000),pg_temp.draft('C'))) AS passage;
CREATE TEMP VIEW members AS SELECT ep.id, ep.full_name_snapshot AS name, pd.id AS day
 FROM target t JOIN public.passage_passengers pp ON pp.passage_id=t.passage
 JOIN public.event_passengers ep ON ep.id=pp.event_passenger_id
 JOIN public.passenger_days pd ON pd.event_passenger_id=ep.id;
CREATE TEMP VIEW payment AS SELECT p.* FROM public.payments p JOIN target t ON t.passage=p.passage_id;
SELECT is((SELECT total_paid_cents::int FROM public.passage_financial_summary WHERE passage_id=(SELECT passage FROM target)),
 10000,'shared initial payment counted once');
SELECT is((SELECT count(*) FROM public.payment_allocations WHERE payment_id=(SELECT id FROM payment)),2::bigint,
 'initial payment has two destinations');
SELECT throws_ok($q$SELECT public.remove_passenger_from_passage((SELECT passage FROM target),(SELECT id FROM members WHERE name='A'))$q$,
 'P0001','PASSENGER_HAS_FINANCIAL_HISTORY','shared destination prevents passenger removal');
SELECT lives_ok($q$SELECT public.remove_passenger_from_passage((SELECT passage FROM target),(SELECT id FROM members WHERE name='C'))$q$,
 'fully distributed payments allow removal of an unrelated passenger');
SELECT lives_ok($q$SELECT public.replace_passenger_days((SELECT id FROM members WHERE name='A'),ARRAY[pg_temp.key(5),pg_temp.key(6)])$q$,
 'add a day without moving money');
SELECT throws_ok($q$SELECT public.replace_passenger_days((SELECT DISTINCT id FROM members WHERE name='A'),ARRAY[pg_temp.key(6)])$q$,
 'P0001','PASSENGER_DAY_HAS_FINANCIAL_HISTORY','retained financial day cannot be removed');
INSERT INTO public.payment_receipts(id,payment_id,storage_path,file_name,mime_type,uploaded_by)
 SELECT gen_random_uuid(),id,'e132/proof.pdf','proof.pdf','application/pdf',pg_temp.key(1) FROM payment;
SELECT lives_ok($q$SELECT public.void_payment((SELECT id FROM payment),'fixture void')$q$,'void payment');
SELECT throws_ok($q$SELECT public.replace_passenger_days((SELECT DISTINCT id FROM members WHERE name='A'),ARRAY[pg_temp.key(6)])$q$,
 'P0001','PASSENGER_DAY_HAS_FINANCIAL_HISTORY','voided payment still protects its historical day');
SELECT is((SELECT count(*) FROM public.payment_receipts WHERE payment_id=(SELECT id FROM payment)),1::bigint,'receipt preserved');
SELECT lives_ok($q$SELECT pg_temp.change_event(0,'2027-07-09',7)$q$,'voided revenue permits lower fare and earlier event start');
SELECT is((SELECT total_paid_cents::int FROM public.passage_financial_summary WHERE passage_id=(SELECT passage FROM target)),0,'voided revenue excluded');
SELECT lives_ok($q$SELECT pg_temp.change_event(10000,'2027-07-10',6)$q$,'restore event billing rules');
-- Two occupied-day checks: increased fare and conversion to COLO.
CREATE TEMP TABLE funded AS SELECT pg_temp.make_group('exclusive',10000,jsonb_build_array(
 pg_temp.draft('Seat',10000),pg_temp.draft('Guardian'))) AS passage;
CREATE TEMP VIEW seat_member AS SELECT ep.id,pd.id AS day FROM funded f
 JOIN public.passage_passengers pp ON pp.passage_id=f.passage
 JOIN public.event_passengers ep ON ep.id=pp.event_passenger_id
 JOIN public.passenger_days pd ON pd.event_passenger_id=ep.id WHERE ep.full_name_snapshot='Seat';
SELECT throws_ok($q$SELECT public.remove_passenger_from_passage((SELECT passage FROM funded),(SELECT id FROM seat_member))$q$,
 'P0001','PASSENGER_HAS_FINANCIAL_HISTORY','exclusive destination survives passenger removal attempt');
INSERT INTO public.passenger_allocations(id,passenger_day_id,vehicle_id,position,status,assigned_by)
 SELECT gen_random_uuid(),day,pg_temp.key(7),1,'ACTIVE',pg_temp.key(1) FROM seat_member;
SELECT throws_ok($q$SELECT pg_temp.change_event(11000,'2027-07-10',6)$q$,
 'P0001','ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE','raising fare cannot uncover occupied seat');
SELECT throws_ok($q$SELECT public.update_passage_group((SELECT passage FROM funded),pg_temp.key(4),'exclusive','PIX',
 (SELECT jsonb_agg(pg_temp.draft(ep.full_name_snapshot) || jsonb_build_object('id',ep.id) ||
   CASE WHEN ep.full_name_snapshot='Seat' THEN jsonb_build_object('category','COLO','birth_date','2027-01-01',
   'document_type','CPF','document_number','123','responsible_passenger_id',
   (SELECT id FROM public.event_passengers WHERE full_name_snapshot='Guardian' AND event_id=pg_temp.key(4))) ELSE '{}'::jsonb END)
 FROM public.event_passengers ep JOIN public.passage_passengers pp ON pp.event_passenger_id=ep.id
 WHERE pp.passage_id=(SELECT passage FROM funded)))$q$,
 'P0001','PASSENGER_WITH_ACTIVE_ALLOCATIONS_MUST_REMAIN_PAYING','new age and category cannot invalidate a funded day');
CREATE TEMP TABLE legacy AS SELECT pg_temp.make_group('legacy',100,jsonb_build_array(pg_temp.draft('L1'),pg_temp.draft('L2'))) AS passage;
SELECT throws_ok($q$SELECT public.remove_passenger_from_passage((SELECT passage FROM legacy),
 (SELECT id FROM public.event_passengers WHERE event_id=pg_temp.key(4) AND full_name_snapshot='L1'))$q$,
 'P0001','CANNOT_REMOVE_PASSENGER_WITH_SHARED_OR_UNALLOCATED_PAYMENTS','legacy payment blocks ambiguous removal');
SELECT * FROM finish();
ROLLBACK;
