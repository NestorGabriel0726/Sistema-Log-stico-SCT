-- E.2: distinguish stale allocation from malformed family membership.
CREATE OR REPLACE FUNCTION public._lock_complete_travel_group(p_ids uuid[],p_target uuid DEFAULT NULL)
RETURNS uuid[] LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE
    v_passage uuid;
    v_event uuid;
    v_passenger uuid;
    v_day uuid;
    v_source uuid;
    v_responsible uuid;
    v_group uuid[];
    v_members integer;
BEGIN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'PERMISSION_DENIED'; END IF;
    IF p_ids IS NULL OR cardinality(p_ids)=0 OR array_position(p_ids,NULL::uuid) IS NOT NULL
       OR cardinality(p_ids)<>(SELECT count(DISTINCT x) FROM unnest(p_ids) x)
    THEN RAISE EXCEPTION 'INVALID_TRAVEL_GROUP'; END IF;

    SELECT p.id,p.event_id,ep.id,pd.event_day_id,a.vehicle_id
      INTO v_passage,v_event,v_passenger,v_day,v_source
      FROM public.passenger_allocations a
      JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
      JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
      JOIN public.passage_passengers pp ON pp.event_passenger_id=ep.id
      JOIN public.passages p ON p.id=pp.passage_id AND p.event_id=ep.event_id
      WHERE a.id=p_ids[1] AND a.status='ACTIVE' FOR UPDATE OF p;
    IF NOT FOUND THEN RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE'; END IF;
    IF p_target IS NOT NULL THEN
        PERFORM public._require_operational_allocation_permission(v_event);
        IF p_target=v_source THEN RAISE EXCEPTION 'CANNOT_RELOCATE_TO_SAME_VEHICLE'; END IF;
    END IF;
    PERFORM 1 FROM public.events WHERE id=v_event FOR SHARE;
    PERFORM id FROM public.vehicles WHERE id=v_source OR id=p_target ORDER BY id FOR UPDATE;
    IF NOT EXISTS(SELECT 1 FROM public.vehicles WHERE id=v_source AND event_id=v_event)
       OR (p_target IS NOT NULL AND NOT EXISTS(
           SELECT 1 FROM public.vehicles WHERE id=p_target AND event_id=v_event AND status='ACTIVE'
       )) THEN RAISE EXCEPTION 'TARGET_VEHICLE_NOT_FOUND'; END IF;

    SELECT CASE WHEN ep.category='COLO' THEN ep.responsible_passenger_id ELSE ep.id END
      INTO v_responsible
      FROM public.passenger_allocations a JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
      JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
      WHERE a.id=p_ids[1] AND a.status='ACTIVE' AND a.vehicle_id=v_source
        AND pd.event_day_id=v_day AND ep.id=v_passenger AND ep.event_id=v_event;
    -- An initial MVCC read can see an ACTIVE row while a concurrent
    -- desist/relocation holds the root passage lock. Re-read after that lock.
    IF NOT FOUND THEN RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE'; END IF;
    IF v_responsible IS NULL THEN RAISE EXCEPTION 'INVALID_TRAVEL_GROUP'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.event_passengers r
        JOIN public.passage_passengers pp ON pp.event_passenger_id=r.id
        JOIN public.passenger_days pd ON pd.event_passenger_id=r.id
        JOIN public.passenger_allocations a ON a.passenger_day_id=pd.id
        WHERE r.id=v_responsible AND r.event_id=v_event AND r.category<>'COLO' AND r.status='ACTIVE'
          AND pp.passage_id=v_passage AND pd.event_day_id=v_day
          AND a.status='ACTIVE' AND a.vehicle_id=v_source
    ) THEN RAISE EXCEPTION 'COLO_REQUIRES_RESPONSIBLE_ALLOCATION'; END IF;

    IF EXISTS (
        SELECT 1 FROM public.event_passengers ep
        JOIN public.passenger_days pd ON pd.event_passenger_id=ep.id
        JOIN public.passenger_allocations a ON a.passenger_day_id=pd.id
        WHERE (ep.id=v_responsible OR (ep.category='COLO' AND ep.responsible_passenger_id=v_responsible))
          AND pd.event_day_id=v_day AND a.status='ACTIVE'
          AND (ep.event_id<>v_event OR ep.status<>'ACTIVE' OR a.vehicle_id<>v_source
            OR NOT EXISTS (SELECT 1 FROM public.passage_passengers pp
                         WHERE pp.event_passenger_id=ep.id AND pp.passage_id=v_passage))
    ) THEN RAISE EXCEPTION 'TRAVEL_GROUP_VEHICLE_MISMATCH'; END IF;

    SELECT array_agg(a.id ORDER BY (ep.id=v_responsible) DESC,a.id)
      INTO v_group
      FROM public.event_passengers ep
      JOIN public.passenger_days pd ON pd.event_passenger_id=ep.id
      JOIN public.passenger_allocations a ON a.passenger_day_id=pd.id
      WHERE (ep.id=v_responsible OR (ep.category='COLO' AND ep.responsible_passenger_id=v_responsible))
        AND pd.event_day_id=v_day AND a.status='ACTIVE';
    v_members:=coalesce(cardinality(v_group),0);
    IF v_members<>cardinality(p_ids) OR NOT (v_group @> p_ids) THEN
        RAISE EXCEPTION 'TRAVEL_GROUP_CONFIRMATION_REQUIRED';
    END IF;
    RETURN v_group;
END;
$$;
REVOKE ALL ON FUNCTION public._lock_complete_travel_group(uuid[],uuid) FROM PUBLIC,anon,authenticated,service_role;
