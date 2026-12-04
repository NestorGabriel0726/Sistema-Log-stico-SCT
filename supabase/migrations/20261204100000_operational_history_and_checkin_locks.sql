-- E.2: a stable, RLS-preserving API projection for history, and common
-- locking for check-in writers that can contend with operational changes.
CREATE VIEW public.operational_allocation_history
WITH (security_invoker=true) AS
SELECT a.*, pd.event_passenger_id, pd.event_day_id, ep.event_id,
       target.vehicle_id AS target_vehicle_id,
       previous_day.event_passenger_id AS replaced_passenger_id
FROM public.passenger_allocations a
JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
LEFT JOIN public.passenger_allocations target ON target.id=a.relocated_to_allocation_id
LEFT JOIN public.passenger_allocations previous ON previous.id=a.replacement_from_allocation_id
LEFT JOIN public.passenger_days previous_day ON previous_day.id=previous.passenger_day_id;
REVOKE ALL ON public.operational_allocation_history FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.operational_allocation_history TO authenticated,service_role;

-- Preserve the existing business rules/ACLs, changing only lock acquisition.
-- The foreign-key checks of check_ins may acquire vehicle/passenger locks;
-- obtaining allocation first was the inverse of the allocation writer order.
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
    v_has_higher_or_captain_role BOOLEAN;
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
    IF v_event_date > v_today_event THEN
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

    SELECT EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(v_event_id) r
        WHERE r.role IN (
            'BUS_CAPTAIN'::public.invitation_role,
            'COORDINATOR'::public.invitation_role,
            'COORDINATOR_HELPER'::public.invitation_role
        )
    ) INTO v_has_higher_or_captain_role;

    -- Capitão bloqueado quando flag do evento está desativada
    IF v_has_captain_role AND NOT COALESCE(v_captain_enabled, true)
       AND NOT public.is_event_coordinator(v_event_id)
       AND NOT public.is_environment_admin(v_congregation_id) THEN
        RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_CAPTAIN';
    END IF;

    -- Correção Fase 1 (Seção 11): substituir no-op (NULL) por bloqueio efetivo
    -- quando o ajudante do capitão tem o toggle do evento desativado.
    IF v_has_helper_role AND NOT COALESCE(v_helper_enabled, false)
       AND NOT public.is_event_coordinator(v_event_id)
       AND NOT public.is_environment_admin(v_congregation_id)
       AND NOT v_has_higher_or_captain_role THEN
        RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_HELPER';
    END IF;

    -- Autorização por veículo + operação (direção IDA/VOLTA não define operação)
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
    v_has_higher_or_captain_role BOOLEAN;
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

    SELECT EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(v_event_id) r
        WHERE r.role IN (
            'BUS_CAPTAIN'::public.invitation_role,
            'COORDINATOR'::public.invitation_role,
            'COORDINATOR_HELPER'::public.invitation_role
        )
    ) INTO v_has_higher_or_captain_role;

    IF v_has_captain_role AND NOT COALESCE(v_captain_enabled, true)
       AND NOT public.is_event_coordinator(v_event_id)
       AND NOT public.is_environment_admin(v_congregation_id) THEN
        RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_CAPTAIN';
    END IF;

    IF v_has_helper_role AND NOT COALESCE(v_helper_enabled, false)
       AND NOT public.is_event_coordinator(v_event_id)
       AND NOT public.is_environment_admin(v_congregation_id)
       AND NOT v_has_higher_or_captain_role THEN
        RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_HELPER';
    END IF;

    -- Reverter registro (check-out / desfazer) usa perform_checkout independente da direção.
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

REVOKE ALL ON FUNCTION public.set_checkin_outcome(uuid,public.trip_direction,public.check_in_outcome,boolean) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.revert_checkin(uuid,public.trip_direction) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.set_checkin_outcome(uuid,public.trip_direction,public.check_in_outcome,boolean) TO authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.revert_checkin(uuid,public.trip_direction) TO authenticated,service_role;
