-- R1.4: event-wide switches gate each contributing check-in/out assignment,
-- rather than globally vetoing unrelated roles or bypassing a disabled role.
-- Keep the original scope-only predicate (also used by operational desist).
-- This new helper is invoked inside the existing SECURITY DEFINER RPCs and
-- is not exposed to clients. Preserve early-attendance and transaction locks.

CREATE FUNCTION public._can_operate_enabled_vehicle_check(
    p_event_id UUID,
    p_vehicle_id UUID,
    p_operation TEXT
) RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
    v_cong UUID;
    v_op TEXT := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_operation, '')));
    v_veh_event UUID;
    v_role public.invitation_role;
    v_assignment_id UUID;
    v_check_in BOOLEAN;
    v_check_out BOOLEAN;
    v_captain_enabled BOOLEAN;
    v_helper_enabled BOOLEAN;
BEGIN
    IF auth.uid() IS NULL OR p_event_id IS NULL OR p_vehicle_id IS NULL THEN
        RETURN false;
    END IF;

    IF v_op NOT IN ('perform_checkin', 'perform_checkout') THEN
        RETURN false;
    END IF;

    SELECT congregation_id, captain_checkin_enabled, helper_checkin_enabled
      INTO v_cong, v_captain_enabled, v_helper_enabled
      FROM public.events WHERE id = p_event_id;
    IF v_cong IS NULL THEN
        RETURN false;
    END IF;

    -- Veículo deve pertencer ao evento indicado (anti-manipulação de IDs).
    SELECT event_id INTO v_veh_event
    FROM public.vehicles
    WHERE id = p_vehicle_id;

    IF v_veh_event IS NULL OR v_veh_event <> p_event_id THEN
        RETURN false;
    END IF;

    -- Admin / Coordenador: operação ampla no evento.
    IF public.is_environment_admin(v_cong) OR public.is_event_coordinator(p_event_id) THEN
        RETURN true;
    END IF;

    -- Ajudante do Coordenador com permissão operacional (sem restrição de veículo).
    IF EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(p_event_id) r
        WHERE r.role = 'COORDINATOR_HELPER'
    ) AND public.has_event_permission(p_event_id, v_op) THEN
        RETURN true;
    END IF;

    FOR v_role, v_assignment_id IN
        SELECT r.role, r.assignment_id
        FROM public._active_access_roles_for_event(p_event_id) r
        WHERE r.role IN ('BUS_CAPTAIN', 'CAPTAIN_HELPER')
    LOOP
        -- Vínculo explícito conta↔veículo.
        IF NOT EXISTS (
            SELECT 1
            FROM public.access_assignment_vehicles av
            JOIN public.access_assignments a ON a.id = av.assignment_id
            WHERE av.assignment_id = v_assignment_id
              AND av.vehicle_id = p_vehicle_id
              AND a.revoked_at IS NULL
              AND a.user_id = auth.uid()
        ) THEN
            CONTINUE;
        END IF;

        IF v_role = 'BUS_CAPTAIN' THEN
            IF COALESCE(v_captain_enabled, true) THEN RETURN true; END IF;
            CONTINUE;
        END IF;
        IF NOT COALESCE(v_helper_enabled, false) THEN CONTINUE; END IF;

        -- CAPTAIN_HELPER: flags independentes (default false).
        SELECT check_in_authorized, check_out_authorized
          INTO v_check_in, v_check_out
        FROM public.access_assignments
        WHERE id = v_assignment_id
          AND revoked_at IS NULL;

        IF v_op = 'perform_checkin' THEN
            IF COALESCE(v_check_in, false)
               OR EXISTS (
                   SELECT 1 FROM public.access_assignment_permissions ap
                   WHERE ap.assignment_id = v_assignment_id
                     AND ap.permission = 'perform_checkin'
                     AND ap.is_granted = true
               ) THEN
                RETURN true;
            END IF;
        ELSIF v_op = 'perform_checkout' THEN
            IF COALESCE(v_check_out, false)
               OR EXISTS (
                   SELECT 1 FROM public.access_assignment_permissions ap
                   WHERE ap.assignment_id = v_assignment_id
                     AND ap.permission = 'perform_checkout'
                     AND ap.is_granted = true
               ) THEN
                RETURN true;
            END IF;
        END IF;
    END LOOP;

    RETURN false;
END;
$$;

REVOKE ALL ON FUNCTION public._can_operate_enabled_vehicle_check(uuid,uuid,text)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._can_operate_enabled_vehicle_check(uuid,uuid,text) TO service_role;

CREATE OR REPLACE FUNCTION public.set_checkin_outcome(
    p_allocation_id UUID,
    p_trip_direction public.trip_direction,
    p_outcome public.check_in_outcome,
    p_confirm_early BOOLEAN DEFAULT false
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
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_outcome IS NULL THEN
        RAISE EXCEPTION 'INVALID_CHECKIN_OUTCOME';
    END IF;

    SELECT * INTO v_alloc FROM public._lock_active_allocation_context(p_allocation_id);

    IF v_alloc.id IS NULL OR v_alloc.status <> 'ACTIVE'::public.allocation_status THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    SELECT pd.event_day_id, ep.event_id, ep.id, ep.full_name_snapshot
    INTO v_event_day_id, v_event_id, v_passenger_id, v_passenger_name
    FROM public.passenger_days pd
    JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
    WHERE pd.id = v_alloc.passenger_day_id;

    SELECT ed.event_date, e.timezone, e.congregation_id,
           e.captain_checkin_enabled, e.helper_checkin_enabled
    INTO v_event_date, v_timezone, v_congregation_id,
         v_captain_enabled, v_helper_enabled
    FROM public.event_days ed
    JOIN public.events e ON e.id = ed.event_id
    WHERE ed.id = v_event_day_id;

    v_today_event := (pg_catalog.now() AT TIME ZONE COALESCE(v_timezone, 'America/Bahia'))::DATE;
    IF p_outcome = 'ATTENDED' AND v_event_date > v_today_event THEN
        IF NOT COALESCE(p_confirm_early, false) THEN
            RAISE EXCEPTION 'EARLY_CHECKIN_BLOCKED';
        END IF;
        IF NOT public.is_event_coordinator(v_event_id) THEN
            RAISE EXCEPTION 'EARLY_CHECKIN_REQUIRES_COORDINATOR';
        END IF;
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(v_event_id) r
        WHERE r.role = 'BUS_CAPTAIN'::public.invitation_role
    ) INTO v_has_captain_role;

    SELECT EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(v_event_id) r
        WHERE r.role = 'CAPTAIN_HELPER'::public.invitation_role
    ) INTO v_has_helper_role;

    -- Evaluate the event switch for the assignment that actually grants
    -- this operation on this vehicle. Another role cannot bypass a switch.
    IF NOT (
        public.can_operate_vehicle_check(v_event_id, v_alloc.vehicle_id, 'perform_checkin')
        AND public._can_operate_enabled_vehicle_check(v_event_id, v_alloc.vehicle_id, 'perform_checkin')
    ) THEN
        IF v_has_captain_role AND NOT COALESCE(v_captain_enabled, true) THEN
            RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_CAPTAIN';
        END IF;
        IF v_has_helper_role AND NOT COALESCE(v_helper_enabled, false) THEN
            RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_HELPER';
        END IF;
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    INSERT INTO public.check_ins (
        event_day_id,
        passenger_allocation_id,
        passenger_id,
        vehicle_id,
        trip_direction,
        outcome,
        performed_by,
        checked_in_at
    ) VALUES (
        v_event_day_id,
        v_alloc.id,
        v_passenger_id,
        v_alloc.vehicle_id,
        p_trip_direction,
        p_outcome,
        v_uid,
        pg_catalog.now()
    )
    ON CONFLICT (passenger_allocation_id, trip_direction) DO UPDATE SET
        outcome = EXCLUDED.outcome,
        checked_in_at = pg_catalog.now(),
        performed_by = v_uid
    RETURNING id INTO v_checkin_id;

    INSERT INTO public.audit_logs (
        congregation_id,
        event_id,
        actor_user_id,
        action,
        entity_type,
        entity_id,
        after_data,
        metadata
    ) VALUES (
        v_congregation_id,
        v_event_id,
        v_uid,
        CASE
            WHEN p_outcome = 'ABSENT'::public.check_in_outcome THEN 'MARK_CHECKIN_ABSENT'
            ELSE 'PERFORM_CHECKIN'
        END,
        'check_ins',
        v_checkin_id,
        pg_catalog.jsonb_build_object(
            'passenger_id', v_passenger_id,
            'direction', p_trip_direction,
            'outcome', p_outcome,
            'vehicle_id', v_alloc.vehicle_id,
            'operation', 'perform_checkin',
            'auth_source', 'access_assignment_vehicles'
        ),
        pg_catalog.jsonb_build_object(
            'passenger_name', v_passenger_name,
            'early_checkin', (v_event_date > v_today_event)
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'checkin_id', v_checkin_id,
        'outcome', p_outcome
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.revert_checkin(
    p_allocation_id UUID,
    p_trip_direction public.trip_direction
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
    v_passenger_name TEXT;
    v_captain_enabled BOOLEAN;
    v_helper_enabled BOOLEAN;
    v_has_captain_role BOOLEAN;
    v_has_helper_role BOOLEAN;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_alloc FROM public._lock_active_allocation_context(p_allocation_id);

    IF v_alloc.id IS NULL OR v_alloc.status <> 'ACTIVE'::public.allocation_status THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    SELECT ep.event_id, e.congregation_id, ep.full_name_snapshot,
           e.captain_checkin_enabled, e.helper_checkin_enabled
    INTO v_event_id, v_congregation_id, v_passenger_name,
         v_captain_enabled, v_helper_enabled
    FROM public.passenger_days pd
    JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
    JOIN public.events e ON e.id = ep.event_id
    WHERE pd.id = v_alloc.passenger_day_id;

    SELECT EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(v_event_id) r
        WHERE r.role = 'BUS_CAPTAIN'::public.invitation_role
    ) INTO v_has_captain_role;

    SELECT EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(v_event_id) r
        WHERE r.role = 'CAPTAIN_HELPER'::public.invitation_role
    ) INTO v_has_helper_role;

    -- Evaluate the event switch for the assignment that actually grants
    -- this operation on this vehicle. Another role cannot bypass a switch.
    IF NOT (
        public.can_operate_vehicle_check(v_event_id, v_alloc.vehicle_id, 'perform_checkout')
        AND public._can_operate_enabled_vehicle_check(v_event_id, v_alloc.vehicle_id, 'perform_checkout')
    ) THEN
        IF v_has_captain_role AND NOT COALESCE(v_captain_enabled, true) THEN
            RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_CAPTAIN';
        END IF;
        IF v_has_helper_role AND NOT COALESCE(v_helper_enabled, false) THEN
            RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_HELPER';
        END IF;
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    DELETE FROM public.check_ins
    WHERE passenger_allocation_id = p_allocation_id
      AND trip_direction = p_trip_direction;

    INSERT INTO public.audit_logs (
        congregation_id,
        event_id,
        actor_user_id,
        action,
        entity_type,
        entity_id,
        metadata
    ) VALUES (
        v_congregation_id,
        v_event_id,
        v_uid,
        'REVERT_CHECKIN',
        'check_ins',
        p_allocation_id,
        pg_catalog.jsonb_build_object(
            'passenger_name', v_passenger_name,
            'direction', p_trip_direction,
            'operation', 'perform_checkout',
            'auth_source', 'access_assignment_vehicles'
        )
    );

    RETURN pg_catalog.jsonb_build_object('success', true);
END;
$$;
