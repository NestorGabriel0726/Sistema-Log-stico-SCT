-- E.2: transfer an already allocated substitute as one transaction with
-- the outgoing desist. The caller must confirm the exact source family.
CREATE FUNCTION public.substitute_with_relocation(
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
