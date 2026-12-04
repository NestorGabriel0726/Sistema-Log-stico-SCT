-- Store an explicit history link in both directions. Never infer a previous
-- passenger from a name, a vehicle ID or an unrelated allocation ID.
ALTER TABLE public.passenger_allocations
    ADD COLUMN replacement_from_allocation_id uuid
    REFERENCES public.passenger_allocations(id) ON DELETE RESTRICT;
CREATE UNIQUE INDEX idx_replacement_from_allocation
    ON public.passenger_allocations(replacement_from_allocation_id)
    WHERE replacement_from_allocation_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.substitute_allocated_passenger(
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
    UPDATE public.passenger_allocations SET replacement_from_allocation_id=p_allocation_id
      WHERE id=(v_result->>'allocation_id')::uuid;
    INSERT INTO public.audit_logs(congregation_id,event_id,actor_user_id,action,entity_type,entity_id,after_data)
      SELECT congregation_id,id,auth.uid(),'SUBSTITUTE_PASSENGER','passenger_allocations',p_allocation_id,
             jsonb_build_object('replacement_passenger_id',p_substitute_passenger_id,'new_allocation_id',v_result->>'allocation_id')
      FROM public.events WHERE id=v_event;
    RETURN jsonb_build_object('success',true,'allocation_id',v_result->>'allocation_id','replaced_allocation_id',p_allocation_id);
END;
$$;
REVOKE ALL ON FUNCTION public.substitute_allocated_passenger(uuid,uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.substitute_allocated_passenger(uuid,uuid,uuid) TO authenticated,service_role;
