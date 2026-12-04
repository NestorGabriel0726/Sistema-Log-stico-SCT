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
    IF EXISTS (SELECT 1 FROM public.event_passengers c
        WHERE c.id=p_substitute_passenger_id AND c.category='COLO'
          AND NOT EXISTS (
            SELECT 1 FROM public.event_passengers r
            JOIN public.passage_passengers pp ON pp.event_passenger_id=r.id
            JOIN public.passenger_days rd ON rd.event_passenger_id=r.id
            JOIN public.passenger_allocations ra ON ra.passenger_day_id=rd.id
            WHERE r.id=c.responsible_passenger_id AND r.status='ACTIVE'
              AND r.category<>'COLO' AND r.event_id=v_event AND pp.passage_id=v_new_passage
              AND rd.event_day_id=v_day AND ra.vehicle_id=v_vehicle AND ra.status='ACTIVE'
          )) THEN RAISE EXCEPTION 'COLO_REQUIRES_RESPONSIBLE_ALLOCATION'; END IF;
    IF NOT EXISTS(SELECT 1 FROM public.vehicles WHERE id=v_vehicle AND status='ACTIVE')
      THEN RAISE EXCEPTION 'VEHICLE_INACTIVE'; END IF;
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

