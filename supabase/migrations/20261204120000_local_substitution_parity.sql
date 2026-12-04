-- E.2.7: restore local substitution rules without moving money.
CREATE OR REPLACE FUNCTION public.substitute_allocated_passenger(
    p_allocation_id uuid,p_substitute_passenger_id uuid,p_stop_id uuid DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    v_event uuid; v_day uuid; v_vehicle uuid; v_old_passenger uuid;
    v_old_passage uuid; v_new_passage uuid; v_result jsonb;
    v_existing public.passenger_allocations%ROWTYPE; v_pd uuid;
BEGIN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'PERMISSION_DENIED'; END IF;
    SELECT ep.event_id,pd.event_day_id,a.vehicle_id,ep.id,pp.passage_id
      INTO v_event,v_day,v_vehicle,v_old_passenger,v_old_passage
      FROM public.passenger_allocations a
      JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
      JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
      JOIN public.passage_passengers pp ON pp.event_passenger_id=ep.id
      WHERE a.id=p_allocation_id AND a.status='ACTIVE';
    IF NOT FOUND THEN RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE'; END IF;
    PERFORM public._require_operational_allocation_permission(v_event);
    SELECT pp.passage_id INTO v_new_passage FROM public.passage_passengers pp
    JOIN public.event_passengers ep ON ep.id=pp.event_passenger_id
    WHERE ep.id=p_substitute_passenger_id AND ep.event_id=v_event AND ep.status='ACTIVE';
    IF NOT FOUND OR p_substitute_passenger_id=v_old_passenger
       THEN RAISE EXCEPTION 'INVALID_SUBSTITUTE_PASSENGER'; END IF;
    PERFORM id FROM public.passages WHERE id IN(v_old_passage,v_new_passage) ORDER BY id FOR UPDATE;
    PERFORM 1 FROM public.events WHERE id=v_event FOR SHARE;
    PERFORM 1 FROM public.vehicles WHERE id=v_vehicle AND event_id=v_event FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'VEHICLE_NOT_FOUND'; END IF;
    SELECT pd.id INTO v_pd FROM public.passenger_days pd
    JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
    WHERE ep.id=p_substitute_passenger_id AND ep.event_id=v_event AND ep.status='ACTIVE'
      AND pd.event_day_id=v_day;
    IF NOT FOUND THEN RAISE EXCEPTION 'INVALID_SUBSTITUTE_PASSENGER'; END IF;
    SELECT a.* INTO v_existing FROM public.passenger_allocations a
      WHERE a.passenger_day_id=v_pd AND a.status='ACTIVE';
    IF v_existing.id IS NOT NULL AND v_existing.vehicle_id<>v_vehicle
      THEN RAISE EXCEPTION 'SUBSTITUTE_ALREADY_ALLOCATED'; END IF;
    PERFORM public._assert_allocation_financial_gate(v_new_passage,v_pd);
    PERFORM public.mark_passenger_desisted(p_allocation_id,'Substituição operacional');
    IF v_existing.id IS NULL THEN
        v_result:=public.allocate_passenger_for_day(p_substitute_passenger_id,v_day,v_vehicle,p_stop_id);
        UPDATE public.passenger_allocations SET replacement_from_allocation_id=p_allocation_id
          WHERE id=(v_result->>'allocation_id')::uuid;
    ELSE
        -- Local parity: a substitute on the same vehicle keeps their existing
        -- allocation, position, check-ins and history. Null leaves pickup unchanged.
        -- Do not overwrite an earlier reverse substitution link.
        IF p_stop_id IS NOT NULL THEN
            PERFORM public.update_allocation_stop(v_existing.id,p_stop_id);
        END IF;
        v_result:=jsonb_build_object('allocation_id',v_existing.id);
    END IF;
    UPDATE public.passenger_allocations SET replacement_passenger_id=p_substitute_passenger_id
      WHERE id=p_allocation_id;
    INSERT INTO public.audit_logs(congregation_id,event_id,actor_user_id,action,entity_type,entity_id,after_data)
      SELECT congregation_id,id,auth.uid(),'SUBSTITUTE_PASSENGER','passenger_allocations',p_allocation_id,
             jsonb_build_object('replacement_passenger_id',p_substitute_passenger_id,'new_allocation_id',v_result->>'allocation_id')
      FROM public.events WHERE id=v_event;
    RETURN jsonb_build_object('success',true,'allocation_id',v_result->>'allocation_id','replaced_allocation_id',p_allocation_id);
END;
$$;
REVOKE ALL ON FUNCTION public.substitute_allocated_passenger(uuid,uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.substitute_allocated_passenger(uuid,uuid,uuid) TO authenticated,service_role;

-- E.2: transfer an already allocated substitute as one transaction with
-- the outgoing desist. The caller must confirm the exact source family.
CREATE OR REPLACE FUNCTION public.substitute_with_relocation(
    p_allocation_id uuid,p_substitute_passenger_id uuid,
    p_substitute_allocation_ids uuid[],p_stop_id uuid DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    v_event uuid; v_day uuid; v_vehicle uuid; v_old_passenger uuid;
    v_old_passage uuid; v_new_passage uuid; v_source uuid; v_sub_allocation uuid;
    v_new_allocation uuid; v_ids uuid[];
BEGIN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'PERMISSION_DENIED'; END IF;
    SELECT ep.event_id,pd.event_day_id,a.vehicle_id,ep.id,pp.passage_id
      INTO v_event,v_day,v_vehicle,v_old_passenger,v_old_passage
      FROM public.passenger_allocations a
      JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
      JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
      JOIN public.passage_passengers pp ON pp.event_passenger_id=ep.id
      WHERE a.id=p_allocation_id AND a.status='ACTIVE';
    IF NOT FOUND THEN RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE'; END IF;
    PERFORM public._require_operational_allocation_permission(v_event);
    SELECT pp.passage_id,a.vehicle_id,a.id INTO v_new_passage,v_source,v_sub_allocation
      FROM public.event_passengers ep
      JOIN public.passage_passengers pp ON pp.event_passenger_id=ep.id
      JOIN public.passenger_days pd ON pd.event_passenger_id=ep.id AND pd.event_day_id=v_day
      JOIN public.passenger_allocations a ON a.passenger_day_id=pd.id AND a.status='ACTIVE'
      WHERE ep.id=p_substitute_passenger_id AND ep.event_id=v_event AND ep.status='ACTIVE';
    IF NOT FOUND OR p_substitute_passenger_id=v_old_passenger
       THEN RAISE EXCEPTION 'INVALID_SUBSTITUTE_PASSENGER'; END IF;
    IF v_source=v_vehicle THEN RAISE EXCEPTION 'SUBSTITUTE_ALREADY_ALLOCATED'; END IF;
    IF p_substitute_allocation_ids IS NULL
       OR NOT (v_sub_allocation=ANY(p_substitute_allocation_ids))
       THEN RAISE EXCEPTION 'TRAVEL_GROUP_CONFIRMATION_REQUIRED'; END IF;

    -- Acquire both roots before the event and either vehicle. All nested
    -- calls reuse these locks. No outgoing desist survives a failed transfer.
    PERFORM id FROM public.passages WHERE id IN(v_old_passage,v_new_passage) ORDER BY id FOR UPDATE;
    PERFORM 1 FROM public.events WHERE id=v_event FOR SHARE;
    PERFORM id FROM public.vehicles WHERE id IN(v_vehicle,v_source) ORDER BY id FOR UPDATE;
    IF EXISTS (SELECT 1 FROM public.event_passengers WHERE id=p_substitute_passenger_id AND category='COLO')
    THEN RAISE EXCEPTION 'COLO_REQUIRES_RESPONSIBLE_ALLOCATION'; END IF;
    v_ids:=public._lock_complete_travel_group(p_substitute_allocation_ids,v_vehicle);
    IF NOT EXISTS (
        SELECT 1 FROM public.passenger_allocations WHERE id=v_sub_allocation
          AND status='ACTIVE' AND vehicle_id=v_source
    ) THEN RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE'; END IF;

    PERFORM public.mark_passenger_desisted(p_allocation_id,'Substituição operacional com transferência');
    PERFORM public.relocate_travel_group(v_ids,v_vehicle,p_stop_id);
    SELECT relocated_to_allocation_id INTO v_new_allocation FROM public.passenger_allocations
      WHERE id=v_sub_allocation;
    IF v_new_allocation IS NULL THEN RAISE EXCEPTION 'SUBSTITUTION_NOT_CONFIRMED'; END IF;
    UPDATE public.passenger_allocations SET replacement_passenger_id=p_substitute_passenger_id
      WHERE id=p_allocation_id;
    UPDATE public.passenger_allocations SET replacement_from_allocation_id=p_allocation_id
      WHERE id=v_new_allocation;
    INSERT INTO public.audit_logs(congregation_id,event_id,actor_user_id,action,entity_type,entity_id,after_data)
      SELECT congregation_id,id,auth.uid(),'SUBSTITUTE_PASSENGER','passenger_allocations',p_allocation_id,
        jsonb_build_object('replacement_passenger_id',p_substitute_passenger_id,
                           'new_allocation_id',v_new_allocation,'transferred_count',cardinality(v_ids))
      FROM public.events WHERE id=v_event;
    RETURN jsonb_build_object('success',true,'allocation_id',v_new_allocation,
      'replaced_allocation_id',p_allocation_id,'count',cardinality(v_ids));
END;
$$;
REVOKE ALL ON FUNCTION public.substitute_with_relocation(uuid,uuid,uuid[],uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.substitute_with_relocation(uuid,uuid,uuid[],uuid) TO authenticated,service_role;

-- Atomic creation of a substitute in the outgoing passenger's passage.
-- The local financial gate evaluates a new draft with no individual funding.
-- Consequently only zero-fare drafts (including age-exempt COLO) can proceed.
-- Never move or reuse the outgoing passenger's payment.
CREATE FUNCTION public.substitute_new_passenger(
    p_allocation_id uuid,p_name text,p_category public.passenger_category,
    p_document_type text,p_document_number text,p_birth_date date,
    p_responsible_passenger_id uuid,p_stop_id uuid DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    v_event public.events%ROWTYPE; v_passage uuid; v_day uuid; v_vehicle uuid;
    v_old public.passenger_allocations%ROWTYPE; v_person uuid; v_new uuid;
    v_result jsonb; v_name text; v_doc text; v_number text;
BEGIN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'PERMISSION_DENIED'; END IF;
    SELECT p.id,pd.event_day_id,a.vehicle_id
      INTO v_passage,v_day,v_vehicle
      FROM public.passenger_allocations a
      JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
      JOIN public.passage_passengers pp ON pp.event_passenger_id=pd.event_passenger_id
      JOIN public.passages p ON p.id=pp.passage_id
      WHERE a.id=p_allocation_id AND a.status='ACTIVE' FOR UPDATE OF p;
    IF NOT FOUND THEN RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE'; END IF;
    SELECT e.* INTO v_event FROM public.events e JOIN public.passages p ON p.event_id=e.id
      WHERE p.id=v_passage FOR SHARE OF e;
    PERFORM public._require_operational_allocation_permission(v_event.id);
    IF NOT public.is_event_coordinator(v_event.id)
       AND NOT public.has_event_permission(v_event.id,'edit_passages')
       AND NOT public.has_event_permission(v_event.id,'manage_passages')
    THEN RAISE EXCEPTION 'PERMISSION_DENIED'; END IF;
    PERFORM 1 FROM public.vehicles WHERE id=v_vehicle AND event_id=v_event.id FOR UPDATE;
    SELECT * INTO v_old FROM public._lock_active_allocation_context(p_allocation_id);
    v_name:=btrim(coalesce(p_name,''));
    IF v_name='' OR p_category IS NULL THEN RAISE EXCEPTION 'PASSENGER_NAME_REQUIRED'; END IF;
    IF p_category='COLO' AND p_birth_date IS NULL THEN RAISE EXCEPTION 'COLO_REQUIRES_BIRTH_DATE'; END IF;
    IF v_event.daily_fare_cents>0 AND public.is_paying_passenger(
        p_category,p_birth_date,v_event.start_date,v_event.minimum_paying_age)
    THEN RAISE EXCEPTION 'FINANCIAL_COVERAGE_PENDING'; END IF;
    -- The name-based local UX is replaced by explicit existing-ID selection;
    -- do not silently create a duplicate or attach a homonym's identity.
    PERFORM pg_advisory_xact_lock(hashtextextended(v_event.id::text||'|substitute|'||public.normalize_text(v_name),0));
    IF EXISTS (SELECT 1 FROM public.event_passengers
       WHERE event_id=v_event.id AND status<>'CANCELLED'
         AND public.normalize_text(full_name_snapshot)=public.normalize_text(v_name))
    THEN RAISE EXCEPTION 'PASSENGER_ALREADY_IN_EVENT'; END IF;
    IF p_category='COLO' THEN
        v_result:=public.add_colo_passenger(v_passage,v_name,p_document_type,p_document_number,
          p_birth_date,p_responsible_passenger_id,ARRAY[v_day]);
        v_new:=(v_result->>'event_passenger_id')::uuid;
    ELSE
        -- At a zero-fare event adults/minors have no outstanding amount.
        -- Preserve identity fields and use a distinct person, never a name-only match.
        IF p_responsible_passenger_id IS NOT NULL THEN RAISE EXCEPTION 'INVALID_SUBSTITUTE_PASSENGER'; END IF;
        v_doc:=nullif(upper(btrim(coalesce(p_document_type,''))),'');
        v_number:=nullif(btrim(coalesce(p_document_number,'')),'');
        IF v_doc IS NOT NULL AND v_doc NOT IN ('RG','CPF','CERTIDAO','OTHER')
        THEN RAISE EXCEPTION 'INVALID_DOCUMENT_TYPE'; END IF;
        IF NOT EXISTS(SELECT 1 FROM public.passages WHERE id=v_passage AND status='ACTIVE')
          OR v_event.status IN ('ARCHIVED','COMPLETED')
        THEN RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS'; END IF;
        INSERT INTO public.people(congregation_id,full_name,normalized_name,document_type,document_number,birth_date)
        VALUES(v_event.congregation_id,v_name,public.normalize_text(v_name),v_doc,v_number,p_birth_date)
        RETURNING id INTO v_person;
        INSERT INTO public.event_passengers(event_id,person_id,full_name_snapshot,document_type_snapshot,
          document_number_snapshot,birth_date_snapshot,category,status)
        VALUES(v_event.id,v_person,v_name,v_doc,v_number,p_birth_date,p_category,'ACTIVE') RETURNING id INTO v_new;
        INSERT INTO public.passenger_days(event_passenger_id,event_day_id) VALUES(v_new,v_day);
        INSERT INTO public.passage_passengers(passage_id,event_passenger_id) VALUES(v_passage,v_new);
    END IF;
    -- Reuse the protected replacement path, including family, capacity, day,
    -- pickup and financial checks. Every insert above rolls back on rejection.
    v_result:=public.substitute_allocated_passenger(p_allocation_id,v_new,p_stop_id);
    UPDATE public.passenger_allocations SET position=v_old.position
      WHERE id=(v_result->>'allocation_id')::uuid;
    RETURN v_result||jsonb_build_object('event_passenger_id',v_new);
END;
$$;
REVOKE ALL ON FUNCTION public.substitute_new_passenger(uuid,text,public.passenger_category,text,text,date,uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.substitute_new_passenger(uuid,text,public.passenger_category,text,text,date,uuid,uuid) TO authenticated,service_role;
