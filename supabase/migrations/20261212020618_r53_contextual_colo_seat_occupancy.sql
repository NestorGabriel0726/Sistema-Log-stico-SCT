-- R5.3-C2: proposed M79, tested transactionally on the exact M78 catalog.
-- No automatic data repair, no new data-access grants or financial changes.
-- One atomic statement: both the compatibility check and catalog changes
-- roll back on any error. Promotion to migrations/ requires C3 and C4-C6.
DO $r53$
DECLARE
    v_oid regprocedure;
    v_body text;
    v_new text;
    v_definition text;
    v_properties jsonb;
    v_before_view jsonb;
    v_after_view jsonb;
    v_count integer;
    v_spec record;
    v_old text;
    v_replacement text;
BEGIN
    IF (SELECT count(*) FROM supabase_migrations.schema_migrations) <> 78
        OR NOT EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations
                       WHERE version='20261211023000') THEN
        RAISE EXCEPTION 'R53_M79_EXPECTED_M78';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM sct_push_private.beta_policy WHERE singleton
                   AND NOT push_enqueue_enabled AND NOT device_register_enabled) THEN
        RAISE EXCEPTION 'R53_M79_EXPECTED_PUSH_OFF';
    END IF;

    -- Installation requires a quiescent local database. No blocking wait on
    -- a live writer: NOWAIT causes a complete failure/rollback instead.
    LOCK TABLE public.events, public.event_days, public.passages,
        public.event_passengers, public.passenger_days, public.vehicles,
        public.passenger_allocations IN ACCESS EXCLUSIVE MODE NOWAIT;

    -- Check exact approved legacy function and view before DDL. No guesswork
    -- about older migrations or functions replaced later in the chain.
    IF (SELECT encode(sha256(convert_to(prosrc,'UTF8')),'hex') FROM pg_proc
        WHERE oid='public.passenger_occupies_seat(public.passenger_category)'::regprocedure)
        IS DISTINCT FROM '2167a75b1d4a1165602794e107825dd7cf27cfc795d598776f1a652827cb4d6f' THEN
        RAISE EXCEPTION 'R53_M79_SEAT_BASELINE_CHANGED';
    END IF;
    IF encode(sha256(convert_to(pg_get_viewdef(
        'public.vehicle_daily_capacity_summary'::regclass,true),'UTF8')),'hex')
        IS DISTINCT FROM '40e1865b14116473b4f2aacdb72a1cfcd7f664767a050dba9321402df43ce195' THEN
        RAISE EXCEPTION 'R53_M79_VIEW_BASELINE_CHANGED';
    END IF;
    SELECT jsonb_build_object('oid',c.oid,'owner',c.relowner,'acl',c.relacl,
        'options',c.reloptions,'columns',(SELECT jsonb_agg(to_jsonb(a) ORDER BY a.attnum)
          FROM pg_attribute a WHERE a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped))
    INTO v_before_view FROM pg_class c WHERE c.oid='public.vehicle_daily_capacity_summary'::regclass;

    -- Invalid legacy dates must not be silently reclassified or change
    -- cents. Valid existing rows retain the existing age/fare predicate.
    IF EXISTS (
      SELECT 1 FROM public.event_passengers ep JOIN public.events e ON e.id=ep.event_id
      WHERE ep.category='COLO' AND (ep.birth_date_snapshot IS NULL
           OR ep.birth_date_snapshot>e.start_date OR e.minimum_paying_age IS NULL
           OR e.minimum_paying_age<0)
    ) THEN RAISE EXCEPTION 'R53_M79_INVALID_EXISTING_COLO_CONTEXT'; END IF;

    EXECUTE $newfn$
      CREATE FUNCTION public.passenger_occupies_seat(
          p_category public.passenger_category, p_birth_date date,
          p_event_start_date date, p_minimum_paying_age integer
      ) RETURNS boolean LANGUAGE sql IMMUTABLE SECURITY INVOKER
      SET search_path='' AS $seat$
          SELECT CASE
              WHEN p_category IS DISTINCT FROM 'COLO'::public.passenger_category THEN true
              WHEN p_birth_date IS NULL OR p_event_start_date IS NULL
                   OR p_birth_date>p_event_start_date
                   OR p_minimum_paying_age IS NULL OR p_minimum_paying_age<0 THEN true
              ELSE NOT public.is_colo_fare_exempt(
                   p_birth_date,p_event_start_date,p_minimum_paying_age)
          END
      $seat$
    $newfn$;
    REVOKE ALL ON FUNCTION public.passenger_occupies_seat(public.passenger_category,date,date,integer)
      FROM PUBLIC,anon,authenticated,service_role;
    GRANT EXECUTE ON FUNCTION public.passenger_occupies_seat(public.passenger_category,date,date,integer)
      TO authenticated,service_role;
    COMMENT ON FUNCTION public.passenger_occupies_seat(public.passenger_category,date,date,integer)
      IS 'R5.3: contextual occupancy at civil event start; invalid context occupies conservatively; no financial data access.';
    -- Retain the unary compatibility function for the historical M78
    -- baseline; no installed production capacity consumer may call it.
    COMMENT ON FUNCTION public.passenger_occupies_seat(public.passenger_category)
      IS 'Legacy M78 category-only predicate; never use for contextual capacity.';


    -- Reject invalid new Colo civil context even when there is no allocation
    -- or payment. On UPDATE this trigger sorts after the existing financial
    -- guard, retaining passage -> event -> passenger lock order. On INSERT
    -- the existing compound RPC holds event FOR SHARE; this also protects
    -- any other authorized insert. The event edit guard below holds the
    -- incompatible event lock and checks all linked Colo rows.
    EXECUTE $newguard$
      CREATE FUNCTION public.trg_r53_validate_colo_context()
      RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $guard$
      DECLARE
          v_start date;
          v_minimum integer;
      BEGIN
          IF NEW.category IS DISTINCT FROM 'COLO'::public.passenger_category THEN
              RETURN NEW;
          END IF;
          IF TG_OP='UPDATE' THEN
              IF (NEW.category,NEW.birth_date_snapshot,NEW.event_id)
                 IS NOT DISTINCT FROM (OLD.category,OLD.birth_date_snapshot,OLD.event_id) THEN
                  RETURN NEW;
              END IF;
          END IF;
          SELECT e.start_date,e.minimum_paying_age INTO v_start,v_minimum
          FROM public.events e WHERE e.id=NEW.event_id FOR SHARE;
          IF NOT FOUND OR NEW.birth_date_snapshot IS NULL OR v_start IS NULL
             OR NEW.birth_date_snapshot>v_start OR v_minimum IS NULL OR v_minimum<0 THEN
              RAISE EXCEPTION 'R53_INVALID_COLO_CONTEXT';
          END IF;
          RETURN NEW;
      END;
      $guard$
    $newguard$;
    REVOKE ALL ON FUNCTION public.trg_r53_validate_colo_context()
      FROM PUBLIC,anon,authenticated,service_role;
    CREATE TRIGGER trg_zz_r53_validate_colo_context
      BEFORE INSERT OR UPDATE OF category,birth_date_snapshot,event_id ON public.event_passengers
      FOR EACH ROW EXECUTE FUNCTION public.trg_r53_validate_colo_context();

    -- Existing paid Colo may make a vehicle overfull. Refuse installation,
    -- never delete an allocation or adjust a vehicle or payment.
    IF EXISTS (
        SELECT 1 FROM public.passenger_allocations va
        JOIN public.passenger_days pd ON pd.id=va.passenger_day_id
        JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
        JOIN public.events e ON e.id=ep.event_id
        JOIN public.vehicles v ON v.id=va.vehicle_id
        WHERE va.status='ACTIVE' AND public.passenger_occupies_seat(
            ep.category,ep.birth_date_snapshot,e.start_date,e.minimum_paying_age)
        GROUP BY v.id,pd.event_day_id,v.local_capacity
        HAVING count(*)>v.local_capacity
    ) THEN RAISE EXCEPTION 'R53_M79_EXISTING_CAPACITY_EXCEEDED'; END IF;

    -- Modify only the bodies of the six installed routines identified by
    -- C1, preserving their identities, grants, owner, settings and locks.
    FOR v_spec IN SELECT * FROM (VALUES
        ('public.allocate_passenger(uuid,uuid,uuid)','020a3942e3d83be60387b420405dae388443177ee37405923c92b9d857454a72','allocation'),
        ('public.relocate_passenger(uuid,uuid,uuid)','1cc7f775dceae77caa55873c8f1cc14d9f6c505cd431fd1a70fe7342cd99f9b7','allocation'),
        ('public.upsert_vehicle_with_stops(uuid,uuid,text,public.vehicle_type,integer,integer,jsonb,jsonb)','7a0580e7cade77b39a37c01f7d50f670c12b3368244be5fe42b652dde5a81817','upsert'),
        ('public.trg_guard_vehicle_identity_and_capacity()','bedab41177f277d2d65309efce9f3a63346aed14499c209ec3d91f44317b5932','vehicle_guard'),
        ('public.trg_preserve_passenger_allocation_coverage()','df278a7ae1145ef1165d12366c971e9a17b481946944eecf2e2efe479f57ae35','passenger_guard'),
        ('public.trg_preserve_event_allocation_coverage()','3ec192f93a986568cac48782a767a49e2f1bca67ad3cd3abfc1304ec7f605d73','event_guard')
    ) AS spec(signature,body_hash,kind)
    LOOP
        v_oid := v_spec.signature::regprocedure;
        SELECT p.prosrc,to_jsonb(p)-'prosrc',pg_get_functiondef(p.oid)
        INTO v_body,v_properties,v_definition FROM pg_proc p WHERE p.oid=v_oid;
        IF encode(sha256(convert_to(v_body,'UTF8')),'hex') IS DISTINCT FROM v_spec.body_hash
           OR v_body IS NULL THEN
            RAISE EXCEPTION 'R53_M79_ROUTINE_BASELINE_CHANGED: %',v_spec.signature;
        END IF;
        v_new := v_body;
        IF v_spec.kind='allocation' THEN
            FOR v_old,v_replacement IN SELECT * FROM (VALUES
                ('v_passenger_category public.passenger_category;',
                 E'v_passenger_category public.passenger_category;\n    v_r53_birth_date date;\n    v_r53_event_start date;\n    v_r53_minimum_age integer;'),
                (E'SELECT e.congregation_id, e.status\n      INTO v_congregation_id, v_event_status',
                 E'SELECT e.congregation_id, e.status, e.start_date, e.minimum_paying_age\n      INTO v_congregation_id, v_event_status, v_r53_event_start, v_r53_minimum_age'),
                (E'SELECT ep.full_name_snapshot, ep.category, ep.status\n      INTO v_passenger_name, v_passenger_category, v_passenger_status',
                 E'SELECT ep.full_name_snapshot, ep.category, ep.status, ep.birth_date_snapshot\n      INTO v_passenger_name, v_passenger_category, v_passenger_status, v_r53_birth_date'),
                ('public.passenger_occupies_seat(v_passenger_category)',
                 'public.passenger_occupies_seat(v_passenger_category,v_r53_birth_date,v_r53_event_start,v_r53_minimum_age)'),
                ('public.passenger_occupies_seat(ep.category)',
                 'public.passenger_occupies_seat(ep.category,ep.birth_date_snapshot,v_r53_event_start,v_r53_minimum_age)')
            ) AS patches(old_text,new_text)
            LOOP
                IF (length(v_new)-length(replace(v_new,v_old,'')))/length(v_old)<>1 THEN
                    RAISE EXCEPTION 'R53_M79_ALLOCATION_ANCHOR_MISMATCH: %',v_spec.signature;
                END IF;
                v_new:=replace(v_new,v_old,v_replacement);
            END LOOP;
        ELSIF v_spec.kind='upsert' THEN
            v_old:='public.passenger_occupies_seat(ep.category)';
            IF (length(v_new)-length(replace(v_new,v_old,'')))/length(v_old)<>1 THEN
                RAISE EXCEPTION 'R53_M79_UPSERT_ANCHOR_MISMATCH';
            END IF;
            v_new:=replace(v_new,v_old,'public.passenger_occupies_seat(ep.category,ep.birth_date_snapshot,v_event.start_date,v_event.minimum_paying_age)');
        ELSIF v_spec.kind='vehicle_guard' THEN
            v_old:='public.passenger_occupies_seat(ep.category)';
            IF (length(v_new)-length(replace(v_new,v_old,'')))/length(v_old)<>1 THEN
                RAISE EXCEPTION 'R53_M79_VEHICLE_ANCHOR_MISMATCH';
            END IF;
            v_new:=replace(v_new,v_old,
                'public.passenger_occupies_seat(ep.category,ep.birth_date_snapshot,(SELECT e.start_date FROM public.events e WHERE e.id=ep.event_id),(SELECT e.minimum_paying_age FROM public.events e WHERE e.id=ep.event_id))');
        ELSIF v_spec.kind='passenger_guard' THEN
            v_old:=$old_passenger$    IF NOT public.passenger_occupies_seat(OLD.category)
       AND public.passenger_occupies_seat(NEW.category) THEN
        RAISE EXCEPTION 'ACTIVE_ALLOCATION_SEAT_CATEGORY_CHANGE';
    END IF;

    SELECT * INTO v_event FROM public.events WHERE id = NEW.event_id;$old_passenger$;
            v_replacement:=$new_passenger$    SELECT * INTO v_event FROM public.events WHERE id = NEW.event_id;
    IF NOT public.passenger_occupies_seat(OLD.category,OLD.birth_date_snapshot,v_event.start_date,v_event.minimum_paying_age)
       AND public.passenger_occupies_seat(NEW.category,NEW.birth_date_snapshot,v_event.start_date,v_event.minimum_paying_age) THEN
        RAISE EXCEPTION 'ACTIVE_ALLOCATION_SEAT_CATEGORY_CHANGE';
    END IF;$new_passenger$;
            IF (length(v_new)-length(replace(v_new,v_old,'')))/length(v_old)<>1 THEN
                RAISE EXCEPTION 'R53_M79_PASSENGER_ANCHOR_MISMATCH';
            END IF;
            v_new:=replace(v_new,v_old,v_replacement);
        ELSE
            v_old:=$old_event$    PERFORM public._check_passage_finance(p.id)
    FROM public.passages p WHERE p.event_id = NEW.id AND p.status = 'ACTIVE';

    RETURN NEW;$old_event$;
            v_replacement:=$new_event$    PERFORM public._check_passage_finance(p.id)
    FROM public.passages p WHERE p.event_id = NEW.id AND p.status = 'ACTIVE';

    -- A change of event start must not create an invalid civil context,
    -- including unallocated, unpaid and historical Colo rows.
    IF (NEW.start_date,NEW.minimum_paying_age)
       IS DISTINCT FROM (OLD.start_date,OLD.minimum_paying_age) AND EXISTS (
        SELECT 1 FROM public.event_passengers ep WHERE ep.event_id=NEW.id
          AND ep.category='COLO'::public.passenger_category
          AND (ep.birth_date_snapshot IS NULL OR NEW.start_date IS NULL
               OR ep.birth_date_snapshot>NEW.start_date
               OR NEW.minimum_paying_age IS NULL OR NEW.minimum_paying_age<0)
    ) THEN
        RAISE EXCEPTION 'R53_INVALID_COLO_CONTEXT';
    END IF;

    -- The event row update excludes allocate/relocate/vehicle writers
    -- holding the existing FOR SHARE lock. Preserve financial errors first.
    IF (NEW.start_date,NEW.minimum_paying_age)
       IS DISTINCT FROM (OLD.start_date,OLD.minimum_paying_age) AND EXISTS (
        SELECT 1 FROM public.passenger_allocations va
        JOIN public.passenger_days pd ON pd.id=va.passenger_day_id
        JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
        JOIN public.vehicles v ON v.id=va.vehicle_id
        WHERE ep.event_id=NEW.id AND va.status='ACTIVE'
          AND public.passenger_occupies_seat(ep.category,ep.birth_date_snapshot,NEW.start_date,NEW.minimum_paying_age)
        GROUP BY v.id,pd.event_day_id,v.local_capacity
        HAVING count(*)>v.local_capacity
    ) THEN
        RAISE EXCEPTION 'CAPACITY_LESS_THAN_OCCUPANCY';
    END IF;
    RETURN NEW;$new_event$;
            IF (length(v_new)-length(replace(v_new,v_old,'')))/length(v_old)<>1 THEN
                RAISE EXCEPTION 'R53_M79_EVENT_ANCHOR_MISMATCH';
            END IF;
            v_new:=replace(v_new,v_old,v_replacement);
        END IF;

        -- Rewrite only one exact body in pg_get_functiondef.
        IF v_new=v_body OR (length(v_definition)-length(replace(v_definition,v_body,'')))/length(v_body)<>1 THEN
            RAISE EXCEPTION 'R53_M79_BODY_REPLACEMENT_MISMATCH: %',v_spec.signature;
        END IF;
        EXECUTE replace(v_definition,v_body,v_new);
        IF (SELECT to_jsonb(p)-'prosrc' FROM pg_proc p WHERE p.oid=v_oid) IS DISTINCT FROM v_properties
           OR (SELECT prosrc FROM pg_proc WHERE oid=v_oid) IS DISTINCT FROM v_new THEN
            RAISE EXCEPTION 'R53_M79_ROUTINE_PROPERTIES_CHANGED: %',v_spec.signature;
        END IF;
    END LOOP;

    EXECUTE $newview$
CREATE OR REPLACE VIEW public.vehicle_daily_capacity_summary
WITH (security_invoker = true) AS
SELECT
    v.id AS vehicle_id,
    v.event_id,
    v.name AS vehicle_name,
    v.type AS vehicle_type,
    v.physical_capacity,
    v.local_capacity,
    ed.id AS event_day_id,
    ed.event_date,
    ed.label AS day_label,
    pg_catalog.count(pa.id) FILTER (
        WHERE pa.status = 'ACTIVE' AND public.passenger_occupies_seat(ep.category, ep.birth_date_snapshot, e.start_date, e.minimum_paying_age)
    )::INTEGER AS active_allocations_count,
    GREATEST(
        0,
        v.local_capacity - pg_catalog.count(pa.id) FILTER (
            WHERE pa.status = 'ACTIVE' AND public.passenger_occupies_seat(ep.category, ep.birth_date_snapshot, e.start_date, e.minimum_paying_age)
        )
    )::INTEGER AS available_seats,
    CASE
        WHEN pg_catalog.count(pa.id) FILTER (
            WHERE pa.status = 'ACTIVE' AND public.passenger_occupies_seat(ep.category, ep.birth_date_snapshot, e.start_date, e.minimum_paying_age)
        ) >= v.local_capacity THEN true
        ELSE false
    END AS is_full,
    pg_catalog.count(pa.id) FILTER (WHERE pa.status = 'ACTIVE')::INTEGER AS total_people_count,
    pg_catalog.count(pa.id) FILTER (
        WHERE pa.status = 'ACTIVE' AND ep.category = 'COLO'::public.passenger_category
    )::INTEGER AS colo_allocations_count
FROM public.vehicles v
JOIN public.events e ON e.id = v.event_id
JOIN public.event_days ed ON ed.event_id = v.event_id
LEFT JOIN public.passenger_days pd ON pd.event_day_id = ed.id
LEFT JOIN public.passenger_allocations pa
    ON pa.vehicle_id = v.id
   AND pa.passenger_day_id = pd.id
LEFT JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
GROUP BY v.id, ed.id;
    $newview$;
    SELECT jsonb_build_object('oid',c.oid,'owner',c.relowner,'acl',c.relacl,
        'options',c.reloptions,'columns',(SELECT jsonb_agg(to_jsonb(a) ORDER BY a.attnum)
          FROM pg_attribute a WHERE a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped))
    INTO v_after_view FROM pg_class c WHERE c.oid='public.vehicle_daily_capacity_summary'::regclass;
    IF v_before_view IS DISTINCT FROM v_after_view THEN
        RAISE EXCEPTION 'R53_M79_VIEW_PROPERTIES_CHANGED';
    END IF;

    -- All installed executable bodies must no longer call the unary helper.
    -- pg_depend also proves the old view dependency has been removed.
    SELECT count(*) INTO v_count FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE (n.nspname='public' OR n.nspname LIKE 'sct\_%' ESCAPE '\')
      AND p.prokind IN ('f','p')
      AND p.prosrc ~* 'passenger_occupies_seat\s*\([^,()]*\)';
    IF v_count<>0 OR EXISTS (
        SELECT 1 FROM pg_depend WHERE refclassid='pg_proc'::regclass
        AND refobjid='public.passenger_occupies_seat(public.passenger_category)'::regprocedure
        AND deptype='n'
    ) THEN RAISE EXCEPTION 'R53_M79_LEGACY_SEAT_CONSUMER_REMAINS'; END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_depend WHERE refclassid='pg_proc'::regclass
        AND refobjid='public.passenger_occupies_seat(public.passenger_category,date,date,integer)'::regprocedure
        AND deptype='n'
    ) THEN RAISE EXCEPTION 'R53_M79_CONTEXTUAL_VIEW_DEPENDENCY_MISSING'; END IF;

    RAISE NOTICE 'PASS: R53 candidate contextual SQL installed six routines and invoker view';
END
$r53$;
