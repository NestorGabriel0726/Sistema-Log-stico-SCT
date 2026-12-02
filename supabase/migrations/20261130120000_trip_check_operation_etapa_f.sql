-- =====================================================================
-- ETAPA F: Direção (OUTBOUND/RETURN) ≠ operação (check-in/check-out)
-- NÃO aplicar remotamente sem autorização expressa.
-- Corrige perform_checkin / revert_checkin para não mapear volta→checkout.
-- =====================================================================

COMMENT ON FUNCTION public.can_operate_vehicle_check(UUID, UUID, TEXT) IS
'Etapa F: autoriza perform_checkin/perform_checkout com vínculo access_assignment_vehicles. '
'Direção da viagem é validada pelo caller; NÃO derivar operação a partir de OUTBOUND/RETURN.';

CREATE OR REPLACE FUNCTION public.perform_checkin(
    p_allocation_id UUID,
    p_trip_direction trip_direction,
    p_confirm_early BOOLEAN DEFAULT false
) RETURNS JSONB AS $$
DECLARE
    v_alloc public.passenger_allocations%ROWTYPE;
    v_event_id UUID;
    v_event_day_id UUID;
    v_passenger_id UUID;
    v_passenger_name TEXT;
    v_timezone TEXT;
    v_event_date DATE;
    v_today_event DATE;
    v_checkin_id UUID;
    v_captain_enabled BOOLEAN;
    v_helper_enabled BOOLEAN;
    v_has_captain_role BOOLEAN;
    v_has_helper_role BOOLEAN;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_alloc
    FROM public.passenger_allocations
    WHERE id = p_allocation_id
    FOR UPDATE;

    IF v_alloc.id IS NULL OR v_alloc.status <> 'ACTIVE' THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    SELECT pd.event_day_id, ep.event_id, ep.id, ep.full_name_snapshot
    INTO v_event_day_id, v_event_id, v_passenger_id, v_passenger_name
    FROM public.passenger_days pd
    JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
    WHERE pd.id = v_alloc.passenger_day_id;

    SELECT ed.event_date, e.timezone
    INTO v_event_date, v_timezone
    FROM public.event_days ed
    JOIN public.events e ON e.id = ed.event_id
    WHERE ed.id = v_event_day_id;

    v_today_event := (now() AT TIME ZONE COALESCE(v_timezone, 'America/Bahia'))::DATE;
    IF v_event_date > v_today_event THEN
        IF NOT p_confirm_early THEN
            RAISE EXCEPTION 'EARLY_CHECKIN_BLOCKED';
        END IF;
        IF NOT public.is_event_coordinator(v_event_id) THEN
            RAISE EXCEPTION 'EARLY_CHECKIN_REQUIRES_COORDINATOR';
        END IF;
    END IF;

    SELECT captain_checkin_enabled, helper_checkin_enabled
    INTO v_captain_enabled, v_helper_enabled
    FROM public.events
    WHERE id = v_event_id;

    SELECT EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(v_event_id) r
        WHERE r.role = 'BUS_CAPTAIN'
    ) INTO v_has_captain_role;

    SELECT EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(v_event_id) r
        WHERE r.role = 'CAPTAIN_HELPER'
    ) INTO v_has_helper_role;

    IF v_has_captain_role AND NOT COALESCE(v_captain_enabled, true)
       AND NOT public.is_event_coordinator(v_event_id)
       AND NOT public.is_environment_admin(
           (SELECT congregation_id FROM public.events WHERE id = v_event_id)
       ) THEN
        RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_CAPTAIN';
    END IF;

    IF v_has_helper_role AND NOT COALESCE(v_helper_enabled, false)
       AND NOT public.is_event_coordinator(v_event_id)
       AND NOT public.is_environment_admin(
           (SELECT congregation_id FROM public.events WHERE id = v_event_id)
       )
       AND NOT EXISTS (
           SELECT 1 FROM public._active_access_roles_for_event(v_event_id) r
           WHERE r.role IN ('BUS_CAPTAIN', 'COORDINATOR', 'COORDINATOR_HELPER')
       ) THEN
        NULL;
    END IF;

    -- Etapa F: registrar comparecimento = perform_checkin em QUALQUER direção.
    IF NOT public.can_operate_vehicle_check(
        v_event_id,
        v_alloc.vehicle_id,
        'perform_checkin'
    ) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    INSERT INTO public.check_ins (
        event_day_id,
        passenger_allocation_id,
        passenger_id,
        vehicle_id,
        trip_direction,
        performed_by,
        checked_in_at
    ) VALUES (
        v_event_day_id,
        v_alloc.id,
        v_passenger_id,
        v_alloc.vehicle_id,
        p_trip_direction,
        auth.uid(),
        now()
    )
    ON CONFLICT (passenger_allocation_id, trip_direction) DO UPDATE SET
        checked_in_at = now(),
        performed_by = auth.uid()
    RETURNING id INTO v_checkin_id;

    INSERT INTO public.audit_logs (
        event_id,
        actor_user_id,
        action,
        entity_type,
        entity_id,
        after_data,
        metadata
    ) VALUES (
        v_event_id,
        auth.uid(),
        'PERFORM_CHECKIN',
        'check_ins',
        v_checkin_id,
        jsonb_build_object(
            'passenger_id', v_passenger_id,
            'direction', p_trip_direction,
            'vehicle_id', v_alloc.vehicle_id,
            'operation', 'perform_checkin',
            'auth_source', 'access_assignment_vehicles'
        ),
        jsonb_build_object(
            'passenger_name', v_passenger_name,
            'early_checkin', (v_event_date > v_today_event)
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'checkin_id', v_checkin_id
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

CREATE OR REPLACE FUNCTION public.revert_checkin(
    p_allocation_id UUID,
    p_trip_direction trip_direction
) RETURNS JSONB AS $$
DECLARE
    v_alloc public.passenger_allocations%ROWTYPE;
    v_event_id UUID;
    v_passenger_name TEXT;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_alloc
    FROM public.passenger_allocations
    WHERE id = p_allocation_id
    FOR UPDATE;

    IF v_alloc.id IS NULL OR v_alloc.status <> 'ACTIVE' THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    SELECT ep.event_id, ep.full_name_snapshot
    INTO v_event_id, v_passenger_name
    FROM public.passenger_days pd
    JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
    WHERE pd.id = v_alloc.passenger_day_id;

    -- Etapa F: reverter registro = perform_checkout em QUALQUER direção.
    IF NOT public.can_operate_vehicle_check(
        v_event_id,
        v_alloc.vehicle_id,
        'perform_checkout'
    ) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    DELETE FROM public.check_ins
    WHERE passenger_allocation_id = p_allocation_id
      AND trip_direction = p_trip_direction;

    INSERT INTO public.audit_logs (
        event_id,
        actor_user_id,
        action,
        entity_type,
        entity_id,
        metadata
    ) VALUES (
        v_event_id,
        auth.uid(),
        'REVERT_CHECKIN',
        'check_ins',
        p_allocation_id,
        jsonb_build_object(
            'passenger_name', v_passenger_name,
            'direction', p_trip_direction,
            'operation', 'perform_checkout',
            'auth_source', 'access_assignment_vehicles'
        )
    );

    RETURN jsonb_build_object('success', true);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;
