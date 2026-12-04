-- E.2.2 / E.2.3: client-facing atomic travel-group operations.
-- Raw single-row allocation/relocation functions stay restricted. All group
-- members belong to the same passage; serialize it before locking the event
-- and vehicles. No financial records are copied, reassigned or deleted.

CREATE FUNCTION public._require_operational_allocation_permission(p_event uuid)
RETURNS void LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
    IF auth.uid() IS NULL OR NOT EXISTS (
        SELECT 1 FROM public.events e WHERE e.id=p_event AND (
            public.is_environment_admin(e.congregation_id)
            OR public.is_event_coordinator(e.id)
            OR public.has_event_permission(e.id,'allocate_passengers')
        )
    ) THEN RAISE EXCEPTION 'PERMISSION_DENIED'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION public._require_operational_allocation_permission(uuid) FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION public.allocate_passenger_for_day(
    p_passenger_id uuid,p_event_day_id uuid,p_vehicle_id uuid,p_stop_id uuid DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    v_passage uuid;
    v_event uuid;
    v_pd uuid;
    v_passenger public.event_passengers%ROWTYPE;
BEGIN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'PERMISSION_DENIED'; END IF;
    SELECT p.id,p.event_id INTO v_passage,v_event FROM public.passages p
    JOIN public.passage_passengers pp ON pp.passage_id=p.id
    WHERE pp.event_passenger_id=p_passenger_id FOR UPDATE OF p;
    IF NOT FOUND THEN RAISE EXCEPTION 'ALLOCATION_FINANCIAL_CONTEXT_INVALID'; END IF;
    PERFORM public._require_operational_allocation_permission(v_event);
    PERFORM 1 FROM public.events WHERE id=v_event FOR SHARE;
    PERFORM 1 FROM public.vehicles WHERE id=p_vehicle_id AND event_id=v_event FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'VEHICLE_NOT_FOUND'; END IF;

    SELECT * INTO v_passenger FROM public.event_passengers
     WHERE id=p_passenger_id AND event_id=v_event FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'PASSENGER_NOT_FOUND'; END IF;
    SELECT pd.id INTO v_pd FROM public.passenger_days pd
    JOIN public.event_days ed ON ed.id=pd.event_day_id
    WHERE pd.event_passenger_id=p_passenger_id AND pd.event_day_id=p_event_day_id
      AND ed.event_id=v_event FOR UPDATE OF pd;
    IF NOT FOUND THEN RAISE EXCEPTION 'PASSENGER_NOT_FOUND'; END IF;

    IF v_passenger.category='COLO' AND NOT EXISTS (
        SELECT 1 FROM public.event_passengers r
        JOIN public.passage_passengers pp ON pp.event_passenger_id=r.id
        JOIN public.passenger_days pd ON pd.event_passenger_id=r.id
        JOIN public.passenger_allocations a ON a.passenger_day_id=pd.id
        WHERE r.id=v_passenger.responsible_passenger_id AND r.event_id=v_event
          AND pp.passage_id=v_passage AND r.status='ACTIVE' AND r.category<>'COLO'
          AND pd.event_day_id=p_event_day_id AND a.status='ACTIVE'
          AND a.vehicle_id=p_vehicle_id
    ) THEN RAISE EXCEPTION 'COLO_REQUIRES_RESPONSIBLE_ALLOCATION'; END IF;

    -- Do not allocate a responsible person into another vehicle while
    -- historical dependent allocations still exist there.
    IF EXISTS (
        SELECT 1 FROM public.event_passengers c
        JOIN public.passenger_days pd ON pd.event_passenger_id=c.id
        JOIN public.passenger_allocations a ON a.passenger_day_id=pd.id
        WHERE c.responsible_passenger_id=p_passenger_id AND c.category='COLO'
          AND pd.event_day_id=p_event_day_id AND a.status='ACTIVE'
          AND a.vehicle_id<>p_vehicle_id
    ) THEN RAISE EXCEPTION 'TRAVEL_GROUP_VEHICLE_MISMATCH'; END IF;

    IF p_stop_id IS NULL AND EXISTS (
        SELECT 1 FROM public.vehicle_stops WHERE vehicle_id=p_vehicle_id
    ) THEN RAISE EXCEPTION 'STOP_REQUIRED_FOR_VEHICLE'; END IF;
    RETURN public.allocate_passenger(v_pd,p_vehicle_id,p_stop_id);
END;
$$;
REVOKE ALL ON FUNCTION public.allocate_passenger_for_day(uuid,uuid,uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.allocate_passenger_for_day(uuid,uuid,uuid,uuid) TO authenticated,service_role;

-- Discover a complete family from one active allocation, re-read it after
-- passage and vehicle locks, and reject mismatched/stale membership.
CREATE FUNCTION public._lock_complete_travel_group(p_ids uuid[],p_target uuid DEFAULT NULL)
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
    IF NOT FOUND OR v_responsible IS NULL THEN RAISE EXCEPTION 'INVALID_TRAVEL_GROUP'; END IF;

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

CREATE FUNCTION public.relocate_travel_group(p_allocation_ids uuid[],p_target_vehicle_id uuid,p_stop_id uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    v_ids uuid[];
    v_id uuid;
    v_result jsonb;
    v_new_ids uuid[]:=ARRAY[]::uuid[];
BEGIN
    IF p_target_vehicle_id IS NULL THEN RAISE EXCEPTION 'TARGET_VEHICLE_NOT_FOUND'; END IF;
    v_ids:=public._lock_complete_travel_group(p_allocation_ids,p_target_vehicle_id);
    IF p_stop_id IS NULL AND EXISTS(SELECT 1 FROM public.vehicle_stops WHERE vehicle_id=p_target_vehicle_id)
    THEN RAISE EXCEPTION 'STOP_REQUIRED_FOR_VEHICLE'; END IF;
    FOREACH v_id IN ARRAY v_ids LOOP
        v_result:=public.relocate_passenger(v_id,p_target_vehicle_id,p_stop_id);
        v_new_ids:=array_append(v_new_ids,(v_result->>'new_allocation_id')::uuid);
    END LOOP;
    RETURN jsonb_build_object('success',true,'allocation_ids',v_new_ids,'count',cardinality(v_new_ids));
END;
$$;
REVOKE ALL ON FUNCTION public.relocate_travel_group(uuid[],uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.relocate_travel_group(uuid[],uuid,uuid) TO authenticated,service_role;

-- Preserve the already-tested, vehicle-scoped authorization of the single
-- desist operation. Only the wrappers may call the raw implementation.
ALTER FUNCTION public.mark_passenger_desisted(uuid,text) RENAME TO _mark_passenger_desisted_row;
REVOKE ALL ON FUNCTION public._mark_passenger_desisted_row(uuid,text) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.mark_passenger_desisted(p_allocation_id uuid,p_reason text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_result jsonb;
BEGIN
    v_result:=public._mark_passenger_desisted_row(p_allocation_id,p_reason);
    -- Any rejection rolls the row update and its audit entry back.
    IF EXISTS (
        SELECT 1 FROM public.passenger_allocations a
        JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
        JOIN public.event_passengers c ON c.responsible_passenger_id=pd.event_passenger_id AND c.category='COLO'
        JOIN public.passenger_days cd ON cd.event_passenger_id=c.id AND cd.event_day_id=pd.event_day_id
        JOIN public.passenger_allocations ca ON ca.passenger_day_id=cd.id AND ca.status='ACTIVE'
        WHERE a.id=p_allocation_id
    ) THEN RAISE EXCEPTION 'TRAVEL_GROUP_CONFIRMATION_REQUIRED'; END IF;
    RETURN v_result;
END;
$$;
REVOKE ALL ON FUNCTION public.mark_passenger_desisted(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.mark_passenger_desisted(uuid,text) TO authenticated,service_role;

CREATE FUNCTION public.mark_travel_group_desisted(p_allocation_ids uuid[],p_reason text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_ids uuid[]; v_id uuid;
BEGIN
    v_ids:=public._lock_complete_travel_group(p_allocation_ids,NULL);
    -- Each member is independently authorized by the original RPC. A
    -- failed member rolls back all others, including audit rows.
    FOREACH v_id IN ARRAY v_ids LOOP
        PERFORM public._mark_passenger_desisted_row(v_id,p_reason);
    END LOOP;
    RETURN jsonb_build_object('success',true,'count',cardinality(v_ids));
END;
$$;
REVOKE ALL ON FUNCTION public.mark_travel_group_desisted(uuid[],text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.mark_travel_group_desisted(uuid[],text) TO authenticated,service_role;

-- A substitute is identified by a registered passenger ID, never by a
-- potentially ambiguous name. They need their own day and financial coverage.
-- Register/fund new passengers separately; do not copy the outgoing fare.
CREATE FUNCTION public.substitute_allocated_passenger(
    p_allocation_id uuid,p_substitute_passenger_id uuid,p_stop_id uuid DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    v_event uuid; v_day uuid; v_vehicle uuid; v_old_passenger uuid;
    v_old_passage uuid; v_new_passage uuid; v_result jsonb;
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
    IF EXISTS (SELECT 1 FROM public.passenger_allocations a
       JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
       WHERE pd.event_passenger_id=p_substitute_passenger_id AND pd.event_day_id=v_day AND a.status='ACTIVE')
    THEN RAISE EXCEPTION 'SUBSTITUTE_ALREADY_ALLOCATED'; END IF;
    PERFORM public.mark_passenger_desisted(p_allocation_id,'Substituição operacional');
    v_result:=public.allocate_passenger_for_day(p_substitute_passenger_id,v_day,v_vehicle,p_stop_id);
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

-- Do not let a later passenger edit separate an active COLO from the
-- responsible passenger. Existing invalid history is not changed.
CREATE FUNCTION public.trg_guard_active_travel_group()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    IF (NEW.category,NEW.status,NEW.responsible_passenger_id)
      IS NOT DISTINCT FROM (OLD.category,OLD.status,OLD.responsible_passenger_id) THEN RETURN NEW; END IF;
    IF EXISTS (
        SELECT 1 FROM public.event_passengers c
        JOIN public.passenger_days cd ON cd.event_passenger_id=c.id
        JOIN public.passenger_allocations ca ON ca.passenger_day_id=cd.id AND ca.status='ACTIVE'
        WHERE c.category='COLO' AND (c.id=NEW.id OR c.responsible_passenger_id=NEW.id)
          AND NOT EXISTS (
              SELECT 1 FROM public.event_passengers r
              JOIN public.passenger_days rd ON rd.event_passenger_id=r.id AND rd.event_day_id=cd.event_day_id
              JOIN public.passenger_allocations ra ON ra.passenger_day_id=rd.id AND ra.status='ACTIVE'
              JOIN public.passage_passengers rp ON rp.event_passenger_id=r.id
              JOIN public.passage_passengers cp ON cp.event_passenger_id=c.id AND cp.passage_id=rp.passage_id
              WHERE r.id=c.responsible_passenger_id AND r.event_id=c.event_id AND r.category<>'COLO'
                AND r.status='ACTIVE' AND ra.vehicle_id=ca.vehicle_id
          )
    ) THEN RAISE EXCEPTION 'COLO_REQUIRES_RESPONSIBLE_ALLOCATION'; END IF;
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.trg_guard_active_travel_group() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER trg_active_travel_group
AFTER UPDATE OF category,status,responsible_passenger_id ON public.event_passengers
FOR EACH ROW EXECUTE FUNCTION public.trg_guard_active_travel_group();
