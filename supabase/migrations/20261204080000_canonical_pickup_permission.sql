-- E.2.6: align the remaining pickup RPC with the canonical permission.
CREATE OR REPLACE FUNCTION public.update_allocation_stop(
    p_allocation_id UUID,
    p_stop_id UUID DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_alloc public.passenger_allocations%ROWTYPE;
    v_event_id UUID;
    v_congregation_id UUID;
    v_event_status public.event_status;
    v_passenger_name TEXT;
    v_stop_vehicle_id UUID;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_alloc FROM public._lock_active_allocation_context(p_allocation_id);

    IF v_alloc.id IS NULL OR v_alloc.status <> 'ACTIVE'::public.allocation_status THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    SELECT ep.event_id, e.congregation_id, e.status, ep.full_name_snapshot
    INTO v_event_id, v_congregation_id, v_event_status, v_passenger_name
    FROM public.passenger_days pd
    JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
    JOIN public.events e ON e.id = ep.event_id
    WHERE pd.id = v_alloc.passenger_day_id;

    IF v_event_id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_NOT_FOUND';
    END IF;

    IF v_event_status IN ('ARCHIVED'::public.event_status, 'COMPLETED'::public.event_status) THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
    END IF;

    -- Use the same canonical operational permission as the new wrappers.
    PERFORM public._require_operational_allocation_permission(v_event_id);

    -- Validar que o veículo pertence ao evento da alocação
    IF NOT EXISTS (
        SELECT 1 FROM public.vehicles v
        WHERE v.id = v_alloc.vehicle_id
          AND v.event_id = v_event_id
    ) THEN
        RAISE EXCEPTION 'VEHICLE_NOT_FOUND';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.vehicles WHERE id = v_alloc.vehicle_id AND status = 'ACTIVE'
    ) THEN
        RAISE EXCEPTION 'VEHICLE_INACTIVE';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.passenger_days pd JOIN public.event_passengers ep
          ON ep.id = pd.event_passenger_id
        WHERE pd.id = v_alloc.passenger_day_id AND ep.status = 'ACTIVE'
    ) THEN
        RAISE EXCEPTION 'PASSENGER_INACTIVE';
    END IF;

    -- Quando stop_id não é nulo, validar pertencimento estrito ao veículo/evento
    IF p_stop_id IS NOT NULL THEN
        SELECT vs.vehicle_id INTO v_stop_vehicle_id
        FROM public.vehicle_stops vs
        WHERE vs.id = p_stop_id;

        IF v_stop_vehicle_id IS NULL OR v_stop_vehicle_id <> v_alloc.vehicle_id THEN
            RAISE EXCEPTION 'STOP_NOT_FOUND_FOR_VEHICLE';
        END IF;
    END IF;

    UPDATE public.passenger_allocations
    SET stop_id = p_stop_id
    WHERE id = p_allocation_id;

    INSERT INTO public.audit_logs (
        congregation_id,
        event_id,
        actor_user_id,
        action,
        entity_type,
        entity_id,
        before_data,
        after_data,
        metadata
    ) VALUES (
        v_congregation_id,
        v_event_id,
        v_uid,
        'UPDATE_ALLOCATION_STOP',
        'passenger_allocations',
        p_allocation_id,
        pg_catalog.jsonb_build_object('stop_id', v_alloc.stop_id),
        pg_catalog.jsonb_build_object('stop_id', p_stop_id),
        pg_catalog.jsonb_build_object(
            'vehicle_id', v_alloc.vehicle_id,
            'passenger_name', v_passenger_name
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'allocation_id', p_allocation_id,
        'stop_id', p_stop_id
    );
END;
$$;
REVOKE ALL ON FUNCTION public.update_allocation_stop(uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.update_allocation_stop(uuid,uuid) TO authenticated,service_role;
