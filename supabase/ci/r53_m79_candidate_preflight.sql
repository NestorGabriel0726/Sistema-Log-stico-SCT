\set ON_ERROR_STOP on
\set VERBOSITY terse
BEGIN;
-- Existing disposable fixture; all rows and catalog changes are rolled back.
\ir ../tests/concurrency/e1b4_fixture.inc

CREATE FUNCTION pg_temp.r53_key(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
 SELECT ('e1340000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid;
$$;
CREATE FUNCTION pg_temp.r53_assert(p_ok boolean,p_label text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
 IF p_ok IS DISTINCT FROM true THEN
   RAISE EXCEPTION 'R53_ASSERTION_FAILED: %',p_label;
 END IF;
END
$$;
CREATE FUNCTION pg_temp.r53_expect_error(p_sql text,p_state text,p_message text) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE actual_state text; actual_message text;
BEGIN
 BEGIN
   EXECUTE p_sql;
 EXCEPTION WHEN OTHERS THEN
   GET STACKED DIAGNOSTICS actual_state=RETURNED_SQLSTATE,actual_message=MESSAGE_TEXT;
 END;
 IF actual_state IS DISTINCT FROM p_state OR actual_message IS DISTINCT FROM p_message THEN
   RAISE EXCEPTION 'R53_EXPECTED_ERROR_MISMATCH expected=% actual_state=%',p_message,coalesce(actual_state,'no_error');
 END IF;
END
$$;
-- Full business data snapshots (never printed).
CREATE FUNCTION pg_temp.r53_data() RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE result jsonb:='{}'; tbl text; rows jsonb;
BEGIN
 FOREACH tbl IN ARRAY ARRAY[
  'public.events','public.event_days','public.vehicles','public.vehicle_stops',
  'public.people','public.event_passengers','public.passenger_days',
  'public.passages','public.passage_passengers','public.passenger_allocations',
  'public.payments','public.payment_allocations','public.check_ins','public.audit_logs',
  'sct_push_private.beta_policy','sct_push_private.outbox','sct_push_private.jobs',
  'supabase_migrations.schema_migrations'
 ] LOOP
   EXECUTE format('SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text),''[]''::jsonb) FROM %s t',tbl)
     INTO rows;
   result:=result||jsonb_build_object(tbl,rows);
 END LOOP;
 RETURN result;
END
$$;
CREATE FUNCTION pg_temp.r53_catalog() RETURNS jsonb LANGUAGE sql AS $$
 WITH routines AS (
   SELECT p.oid,p.proname,p.pronamespace,to_jsonb(p) AS data
   FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.proname IN (
    'passenger_occupies_seat','is_colo_fare_exempt','is_paying_passenger',
    'allocate_passenger','relocate_passenger','upsert_vehicle_with_stops',
    'trg_guard_vehicle_identity_and_capacity','trg_preserve_passenger_allocation_coverage',
    'trg_preserve_event_allocation_coverage','trg_r53_validate_colo_context','_assert_allocation_financial_gate',
    '_check_passage_finance','_lock_complete_travel_group','relocate_travel_group',
    'allocate_passenger_for_day','substitute_allocated_passenger',
    'substitute_with_relocation','substitute_new_passenger'
   )
 ), v AS (SELECT * FROM pg_class WHERE oid='public.vehicle_daily_capacity_summary'::regclass)
 SELECT jsonb_build_object(
  'routines',(SELECT jsonb_agg(data ORDER BY oid) FROM routines),
  'view',(SELECT to_jsonb(v) FROM v),
  'view_def',pg_get_viewdef('public.vehicle_daily_capacity_summary'::regclass,true),
  'view_columns',(SELECT jsonb_agg(to_jsonb(a) ORDER BY attnum) FROM pg_attribute a WHERE attrelid=(SELECT oid FROM v)),
  'rewrite',(SELECT jsonb_agg(to_jsonb(r) ORDER BY oid) FROM pg_rewrite r WHERE ev_class=(SELECT oid FROM v)),
  'comments',(SELECT jsonb_agg(to_jsonb(d) ORDER BY classoid,objoid,objsubid)
      FROM pg_description d WHERE (classoid='pg_proc'::regclass AND objoid IN (SELECT oid FROM routines))
        OR (classoid='pg_class'::regclass AND objoid=(SELECT oid FROM v))),
  'deps',(SELECT jsonb_agg(to_jsonb(d) ORDER BY to_jsonb(d)::text) FROM pg_depend d
       WHERE (refclassid='pg_proc'::regclass AND refobjid IN (SELECT oid FROM routines))
         OR (classid='pg_rewrite'::regclass AND objid IN (SELECT oid FROM pg_rewrite WHERE ev_class=(SELECT oid FROM v)))),
  'triggers',(SELECT jsonb_agg(to_jsonb(t) ORDER BY t.oid) FROM pg_trigger t WHERE NOT t.tgisinternal AND tgfoid IN (SELECT oid FROM routines))
 );
$$;

SELECT set_config('request.jwt.claim.sub',pg_temp.r53_key(1)::text,true);
UPDATE public.vehicles SET local_capacity=1 WHERE id=pg_temp.r53_key(7);
INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
VALUES (pg_temp.r53_key(9),pg_temp.r53_key(4),'R53 target','BUS',40,1,'ACTIVE');

CREATE TEMP TABLE r53_passage AS SELECT (public.create_passage_group(
 pg_temp.r53_key(4),'R53 family',0,'PIX',jsonb_build_array(
 jsonb_build_object('id','guardian','name','R53 guardian','category','ADULT','day_ids',jsonb_build_array(pg_temp.r53_key(5))),
 jsonb_build_object('name','R53 below','category','COLO','birth_date','2021-07-11','document_type','CPF','document_number','R5301','responsible_passenger_id','guardian','day_ids',jsonb_build_array(pg_temp.r53_key(5))),
 jsonb_build_object('name','R53 equal','category','COLO','birth_date','2021-07-10','document_type','CPF','document_number','R5302','responsible_passenger_id','guardian','day_ids',jsonb_build_array(pg_temp.r53_key(5))),
 jsonb_build_object('name','R53 above','category','COLO','birth_date','2020-07-09','document_type','CPF','document_number','R5303','responsible_passenger_id','guardian','day_ids',jsonb_build_array(pg_temp.r53_key(5))),
 jsonb_build_object('name','R53 below2','category','COLO','birth_date','2024-07-10','document_type','CPF','document_number','R5304','responsible_passenger_id','guardian','day_ids',jsonb_build_array(pg_temp.r53_key(5)))
 ))->>'passage_id')::uuid AS id;
CREATE TEMP VIEW r53_members AS
 SELECT ep.id AS passenger_id,ep.full_name_snapshot AS name,pd.id AS day
 FROM r53_passage t JOIN public.passage_passengers pp ON pp.passage_id=t.id
 JOIN public.event_passengers ep ON ep.id=pp.event_passenger_id
 JOIN public.passenger_days pd ON pd.event_passenger_id=ep.id;
CREATE FUNCTION pg_temp.r53_pay(n text) RETURNS jsonb LANGUAGE sql AS $$
 SELECT public.record_payment((SELECT id FROM pg_temp.r53_passage),10000,'PIX',NULL,NULL,NULL,NULL,true,
 jsonb_build_array(jsonb_build_object('passenger_day_id',(SELECT day FROM pg_temp.r53_members WHERE name=n),'amount_cents',10000)));
$$;
CREATE FUNCTION pg_temp.r53_allocate(n text,v uuid) RETURNS jsonb LANGUAGE sql AS $$
 SELECT public.allocate_passenger_for_day((SELECT passenger_id FROM pg_temp.r53_members WHERE name=n),pg_temp.r53_key(5),v,NULL);
$$;
SELECT pg_temp.r53_assert((SELECT count(*)=5 FROM r53_members),'five correlated fixture passengers');
SELECT pg_temp.r53_pay('R53 guardian')->>'success';
SELECT pg_temp.r53_pay('R53 equal')->>'success';
SELECT pg_temp.r53_pay('R53 above')->>'success';
SELECT pg_temp.r53_allocate('R53 guardian',pg_temp.r53_key(7))->>'success';
SELECT pg_temp.r53_allocate('R53 equal',pg_temp.r53_key(7))->>'success';
SELECT pg_temp.r53_allocate('R53 below',pg_temp.r53_key(7))->>'success';
SELECT pg_temp.r53_assert((SELECT active_allocations_count=1 AND total_people_count=3 AND colo_allocations_count=2
 FROM public.vehicle_daily_capacity_summary WHERE vehicle_id=pg_temp.r53_key(7) AND event_day_id=pg_temp.r53_key(5)),
 'M78 existing legacy full bus with paid Colo');
SELECT pg_temp.r53_assert((SELECT total_expected_cents=30000 AND total_paid_cents=30000
 FROM public.passage_financial_summary WHERE passage_id=(SELECT id FROM r53_passage)),'M78 exact financial baseline');

CREATE TEMP TABLE r53_snapshot AS SELECT pg_temp.r53_catalog() AS catalog, pg_temp.r53_data() AS data;
SAVEPOINT r53_overfull;
\set ON_ERROR_STOP off
\ir r53_contextual_colo_seat_occupancy_candidate.sql
\set overfull_state :SQLSTATE
\set ON_ERROR_STOP on
ROLLBACK TO SAVEPOINT r53_overfull;
SELECT pg_temp.r53_assert(:'overfull_state'='P0001','M79 rejects existing overload');
SELECT pg_temp.r53_assert((SELECT catalog=pg_temp.r53_catalog() AND data=pg_temp.r53_data() FROM r53_snapshot),
 'M79 incompatible installation rollback exact catalog and business data');
\echo PASS: R53 incompatible M78 fixture rejected and rollback exact

-- The fixture can be made compatible by the operator in a controlled test.
-- No automatic changes are part of the candidate migration.
UPDATE public.vehicles SET local_capacity=2 WHERE id=pg_temp.r53_key(7);
UPDATE r53_snapshot SET catalog=pg_temp.r53_catalog(),data=pg_temp.r53_data();
SAVEPOINT r53_install;
\ir r53_contextual_colo_seat_occupancy_candidate.sql
SELECT pg_temp.r53_assert((SELECT data=pg_temp.r53_data() FROM r53_snapshot),'candidate DDL preserves all business rows');
SELECT pg_temp.r53_assert((SELECT active_allocations_count=2 AND total_people_count=3 AND colo_allocations_count=2
 AND available_seats=0 AND is_full FROM public.vehicle_daily_capacity_summary
 WHERE vehicle_id=pg_temp.r53_key(7) AND event_day_id=pg_temp.r53_key(5)),
 'contextual view counts paid Colo and independent family counter');
SELECT pg_temp.r53_assert(NOT has_function_privilege('anon',
 'public.passenger_occupies_seat(public.passenger_category,date,date,integer)','EXECUTE')
 AND has_function_privilege('authenticated','public.passenger_occupies_seat(public.passenger_category,date,date,integer)','EXECUTE'),
 'contextual pure helper least privilege');
SELECT pg_temp.r53_assert(NOT has_function_privilege('authenticated','public.allocate_passenger(uuid,uuid,uuid)','EXECUTE')
 AND NOT has_function_privilege('authenticated','public.relocate_passenger(uuid,uuid,uuid)','EXECUTE')
 AND NOT has_table_privilege('authenticated','public.passenger_allocations','INSERT')
 AND NOT has_table_privilege('authenticated','public.passenger_allocations','UPDATE'),
 'historical internal RPC and DML restrictions preserved');

SELECT pg_temp.r53_assert(NOT public.passenger_occupies_seat('COLO','2021-07-11','2027-07-10',6)
 AND public.passenger_occupies_seat('COLO','2021-07-10','2027-07-10',6)
 AND public.passenger_occupies_seat('COLO','2020-07-09','2027-07-10',6)
 AND public.passenger_occupies_seat('COLO','2027-07-10','2027-07-10',0)
 AND public.passenger_occupies_seat('COLO',NULL,'2027-07-10',6)
 AND public.passenger_occupies_seat('COLO','2028-01-01','2027-07-10',6)
 AND public.passenger_occupies_seat('COLO','2021-07-10',NULL,6)
 AND public.passenger_occupies_seat('COLO','2021-07-10','2027-07-10',-1)
 AND public.passenger_occupies_seat('ADULT',NULL,NULL,NULL)
 AND public.passenger_occupies_seat('MINOR',NULL,NULL,NULL)
 AND public.passenger_occupies_seat('STUDENT',NULL,NULL,NULL)
 AND public.passenger_occupies_seat('EXEMPT',NULL,NULL,NULL),
 'boundary and conservative invalid context matrix');

CREATE TEMP TABLE r53_before_denial AS SELECT pg_temp.r53_data() AS data;
SELECT pg_temp.r53_expect_error(
 $q$SELECT pg_temp.r53_allocate('R53 above',pg_temp.r53_key(7))$q$,'P0001','VEHICLE_FULL');
SELECT pg_temp.r53_assert((SELECT data=pg_temp.r53_data() FROM r53_before_denial),'paid Colo full-bus denial atomic');
SELECT pg_temp.r53_assert((pg_temp.r53_allocate('R53 below2',pg_temp.r53_key(7))->>'success')::boolean,
 'exempt Colo can still join responsible in full bus');
SELECT pg_temp.r53_assert((SELECT active_allocations_count=2 AND total_people_count=4 AND colo_allocations_count=3
 FROM public.vehicle_daily_capacity_summary WHERE vehicle_id=pg_temp.r53_key(7) AND event_day_id=pg_temp.r53_key(5)),
 'four people and two occupied seats');

UPDATE r53_before_denial SET data=pg_temp.r53_data();
SELECT pg_temp.r53_expect_error(
 $q$UPDATE public.vehicles SET local_capacity=1 WHERE id=pg_temp.r53_key(7)$q$,
 'P0001','CAPACITY_LESS_THAN_OCCUPANCY');
SELECT pg_temp.r53_expect_error(
 $q$SELECT public.upsert_vehicle_with_stops(pg_temp.r53_key(7),pg_temp.r53_key(4),'R53 source','BUS',40,1,'[]','{}')$q$,
 'P0001','CAPACITY_LESS_THAN_OCCUPANCY');
SELECT pg_temp.r53_expect_error(
 $q$SELECT public.relocate_travel_group(ARRAY(SELECT a.id FROM public.passenger_allocations a WHERE a.vehicle_id=pg_temp.r53_key(7) AND a.status='ACTIVE'),pg_temp.r53_key(9),NULL)$q$,
 'P0001','VEHICLE_FULL');
SELECT pg_temp.r53_assert((SELECT data=pg_temp.r53_data() FROM r53_before_denial),
 'capacity reduction and complete family relocation denials atomic');
SELECT pg_temp.r53_assert((SELECT total_expected_cents=30000 AND total_paid_cents=30000
 FROM public.passage_financial_summary WHERE passage_id=(SELECT id FROM r53_passage)),
 'exact cents preserved after contextual allocation and denials');

-- A separate zero-fare event demonstrates the capacity invariant independent
-- of explicit payment coverage. Fee zero does not imply a free seat.
INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,minimum_paying_age,status,created_by)
 VALUES (pg_temp.r53_key(20),pg_temp.r53_key(3),'R53 zero fare','REGIONAL_CONVENTION','2027-07-10','2027-07-10',0,6,'OPEN',pg_temp.r53_key(1));
INSERT INTO public.event_days(id,event_id,event_date,label,sequence_order)
 VALUES (pg_temp.r53_key(21),pg_temp.r53_key(20),'2027-07-10','D1',1);
INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
 VALUES (pg_temp.r53_key(22),pg_temp.r53_key(20),'R53 zero bus','BUS',1,1,'ACTIVE');
CREATE TEMP TABLE r53_zero_passage AS SELECT (public.create_passage_group(
 pg_temp.r53_key(20),'R53 zero family',0,'PIX',jsonb_build_array(
 jsonb_build_object('id','guardian','name','R53 zero guardian','category','ADULT','day_ids',jsonb_build_array(pg_temp.r53_key(21))),
 jsonb_build_object('name','R53 zero below','category','COLO','birth_date','2021-07-11','document_type','CPF','document_number','R5321','responsible_passenger_id','guardian','day_ids',jsonb_build_array(pg_temp.r53_key(21))),
 jsonb_build_object('name','R53 zero equal','category','COLO','birth_date','2021-07-10','document_type','CPF','document_number','R5322','responsible_passenger_id','guardian','day_ids',jsonb_build_array(pg_temp.r53_key(21)))
 ))->>'passage_id')::uuid AS id;
CREATE TEMP VIEW r53_zero_members AS SELECT ep.id AS passenger_id,ep.full_name_snapshot AS name
 FROM r53_zero_passage p JOIN public.passage_passengers pp ON pp.passage_id=p.id
 JOIN public.event_passengers ep ON ep.id=pp.event_passenger_id;
SELECT public.allocate_passenger_for_day((SELECT passenger_id FROM r53_zero_members WHERE name='R53 zero guardian'),
 pg_temp.r53_key(21),pg_temp.r53_key(22),NULL)->>'success';
SELECT public.allocate_passenger_for_day((SELECT passenger_id FROM r53_zero_members WHERE name='R53 zero below'),
 pg_temp.r53_key(21),pg_temp.r53_key(22),NULL)->>'success';
UPDATE r53_before_denial SET data=pg_temp.r53_data();
SELECT pg_temp.r53_expect_error(
 $q$SELECT public.allocate_passenger_for_day((SELECT passenger_id FROM r53_zero_members WHERE name='R53 zero equal'),pg_temp.r53_key(21),pg_temp.r53_key(22),NULL)$q$,
 'P0001','VEHICLE_FULL');
SELECT pg_temp.r53_expect_error(
 $q$UPDATE public.events SET minimum_paying_age=5 WHERE id=pg_temp.r53_key(20)$q$,
 'P0001','CAPACITY_LESS_THAN_OCCUPANCY');
SELECT pg_temp.r53_expect_error(
 $q$UPDATE public.event_passengers SET birth_date_snapshot='2021-07-10' WHERE id=(SELECT passenger_id FROM r53_zero_members WHERE name='R53 zero below')$q$,
 'P0001','ACTIVE_ALLOCATION_SEAT_CATEGORY_CHANGE');
SELECT pg_temp.r53_assert((SELECT data=pg_temp.r53_data() FROM r53_before_denial),
 'event minimum, passenger birth date and zero-fare capacity denials atomic');
\echo PASS: R53 contextual SQL boundary capacity family relocation zero-fare and exact cents

-- Invalid future birth dates are rejected even without a financial deficit or
-- active allocation. Exercise the compound RPC, direct fixture UPDATE, and
-- the event-side edit under the same transaction; nothing is silently fixed.
UPDATE r53_before_denial SET data=pg_temp.r53_data();
SELECT pg_temp.r53_expect_error(
 $q$SELECT public.create_passage_group(
 pg_temp.r53_key(20),'R53 invalid family',0,'PIX',jsonb_build_array(
 jsonb_build_object('id','guardian','name','R53 invalid guardian','category','ADULT','day_ids',jsonb_build_array(pg_temp.r53_key(21))),
 jsonb_build_object('name','R53 invalid future','category','COLO','birth_date','2027-07-11','document_type','CPF','document_number','R5399','responsible_passenger_id','guardian','day_ids',jsonb_build_array(pg_temp.r53_key(21)))
 ))$q$,'P0001','R53_INVALID_COLO_CONTEXT');
SELECT pg_temp.r53_expect_error(
 $q$UPDATE public.event_passengers SET birth_date_snapshot='2027-07-11' WHERE id=(SELECT passenger_id FROM r53_zero_members WHERE name='R53 zero equal')$q$,
 'P0001','R53_INVALID_COLO_CONTEXT');
SELECT pg_temp.r53_expect_error(
 $q$UPDATE public.events SET start_date='2021-07-09' WHERE id=pg_temp.r53_key(20)$q$,
 'P0001','R53_INVALID_COLO_CONTEXT');
SELECT pg_temp.r53_assert((SELECT data=pg_temp.r53_data() FROM r53_before_denial),
 'invalid context registration edit event change atomic');
SELECT pg_temp.r53_assert(NOT has_function_privilege('anon','public.trg_r53_validate_colo_context()','EXECUTE')
 AND NOT has_function_privilege('authenticated','public.trg_r53_validate_colo_context()','EXECUTE')
 AND NOT has_function_privilege('service_role','public.trg_r53_validate_colo_context()','EXECUTE'),
 'context guard is not a callable API');
\echo PASS: R53 invalid civil context rejected on registration passenger and event edits


-- Force an error after successful DDL and several successful writes; verify
-- exact rollback to the nontrivial M78 snapshot (not just function existence).
\set ON_ERROR_STOP off
DO $$ BEGIN RAISE EXCEPTION 'R53_M79_FORCED_ROLLBACK'; END $$;
\set forced_state :SQLSTATE
\set ON_ERROR_STOP on
ROLLBACK TO SAVEPOINT r53_install;
SELECT pg_temp.r53_assert(:'forced_state'='P0001','forced rollback observed');
SELECT pg_temp.r53_assert((SELECT catalog=pg_temp.r53_catalog() AND data=pg_temp.r53_data() FROM r53_snapshot),
 'candidate post-install P0001 restores catalog and nontrivial rows exactly');
SELECT pg_temp.r53_assert(to_regprocedure('public.passenger_occupies_seat(public.passenger_category,date,date,integer)') IS NULL,
 'no candidate helper remains');
\echo PASS: R53 successful candidate forced P0001 rollback restored exact M78 catalog and rows
ROLLBACK;
\echo PASS: R53 C2 candidate preflight transaction fully rolled back
