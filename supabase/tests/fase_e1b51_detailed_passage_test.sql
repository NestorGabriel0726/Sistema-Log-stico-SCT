BEGIN;
SELECT no_plan();
\ir concurrency/e1b4_fixture.inc
CREATE FUNCTION pg_temp.key(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
 SELECT ('e1340000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid;
$$;
CREATE FUNCTION pg_temp.make_group(n text, cents integer, dest integer, reg date, paid date, payer text) RETURNS jsonb LANGUAGE sql AS $$
 SELECT public.create_passage_group_detailed(pg_temp.key(4),n,cents,'PIX',
 jsonb_build_array(jsonb_build_object('name',n,'category','ADULT','day_ids',jsonb_build_array(pg_temp.key(5))) ||
 CASE WHEN dest IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('allocations',jsonb_build_array(jsonb_build_object('event_day_id',pg_temp.key(5),'amount_cents',dest))) END),
 NULL,false,reg,paid,NULL,payer);
$$;
SELECT ok(NOT has_function_privilege('anon','public.create_passage_group_detailed(uuid,text,integer,public.payment_method,jsonb,text,boolean,date,date,uuid,text)','EXECUTE'),'anonymous RPC denied');
SELECT set_config('request.jwt.claim.sub',pg_temp.key(1)::text,true);
SET LOCAL ROLE authenticated;
SELECT lives_ok($q$SELECT pg_temp.make_group('Detailed',10000,10000,'2026-12-03','2026-12-04','Different payer')$q$,'detailed initial payment is atomic');
SELECT throws_ok($q$SELECT pg_temp.make_group('Invalid',9000,10000,'2026-12-03','2026-12-04','Payer')$q$,'P0001','PAYMENT_ALLOCATION_EXCEEDS_PAYMENT_AMOUNT','invalid destination aborts creation');
SELECT throws_ok($q$SELECT pg_temp.make_group('Daily cap',10000,10001,'2026-12-03','2026-12-04','Payer')$q$,
 'P0001','PASSENGER_DAY_ALLOCATION_EXCEEDS_DAILY_FARE','daily cap independently rejects invalid destination');
SELECT throws_ok($q$SELECT pg_temp.make_group('No payment metadata',0,NULL,'2026-12-03','2026-12-04','Payer')$q$,'P0001','PAYMENT_METADATA_WITHOUT_PAYMENT','cannot store payment metadata without payment');
SELECT set_config('request.jwt.claim.sub',pg_temp.key(2)::text,true);
SELECT lives_ok($q$SELECT pg_temp.make_group('Helper unpaid',0,NULL,'2026-12-03',NULL,NULL)$q$,'registration permission can create unpaid passage with date');
SELECT throws_ok($q$SELECT pg_temp.make_group('Helper paid',10000,10000,'2026-12-03','2026-12-04','Payer')$q$,'P0001','PERMISSION_DENIED','registration permission cannot register payment');
RESET ROLE;
SELECT is((SELECT registration_date FROM public.passages WHERE buyer_name_snapshot='Detailed'),DATE '2026-12-03','civil registration date preserved');
SELECT is((SELECT payment_date FROM public.payments p JOIN public.passages g ON g.id=p.passage_id WHERE g.buyer_name_snapshot='Detailed'),DATE '2026-12-04','civil payment date preserved');
SELECT is((SELECT payer_name_snapshot FROM public.payments p JOIN public.passages g ON g.id=p.passage_id WHERE g.buyer_name_snapshot='Detailed'),'Different payer','payer snapshot preserved');
SELECT is((SELECT total_paid_cents::int FROM public.passage_financial_summary WHERE buyer_name_snapshot='Detailed'),10000,'one receipt counted once');
SELECT is((SELECT count(*) FROM public.payment_allocations a JOIN public.payments p ON p.id=a.payment_id JOIN public.passages g ON g.id=p.passage_id WHERE g.buyer_name_snapshot='Detailed'),1::bigint,'one explicit destination');
SELECT ok(NOT EXISTS(SELECT FROM public.passages WHERE buyer_name_snapshot IN ('Invalid','Daily cap','Helper paid','No payment metadata')) AND NOT EXISTS(SELECT FROM public.people WHERE full_name='Invalid'),'rejected RPCs leave no partial records');
SELECT is((SELECT registration_date FROM public.passages WHERE buyer_name_snapshot='Helper unpaid'),DATE '2026-12-03','unpaid registration date preserved');
SELECT * FROM finish();
ROLLBACK;
