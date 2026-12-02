-- =====================================================================
-- SISTEMA DE GESTÃO LOGÍSTICA DE TRANSPORTE PARA ASSEMBLEIAS E CONGRESSOS
-- MIGRATION 20261129230000_vehicle_check_authorization_etapa_d.sql
-- ETAPA D: Vínculo conta ↔ veículo para check-in / check-out
--
-- NÃO aplicar automaticamente em projeto remoto sem autorização expressa.
--
-- Regras:
-- 1. Reutiliza access_assignment_vehicles (sem segunda estrutura).
-- 2. Designação operacional (operational_*) NÃO autoriza.
-- 3. BUS_CAPTAIN: check-in/out somente com veículo vinculado e ativo.
-- 4. CAPTAIN_HELPER: flags check_in/check_out default false + veículo.
-- 5. OUTBOUND → perform_checkin; RETURN → perform_checkout.
-- 6. auth.uid() é a única identidade; cliente não escolhe account_id.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Autorização canônica por veículo + operação
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.can_operate_vehicle_check(
    p_event_id UUID,
    p_vehicle_id UUID,
    p_operation TEXT
) RETURNS BOOLEAN AS $$
DECLARE
    v_cong UUID;
    v_op TEXT := lower(trim(COALESCE(p_operation, '')));
    v_veh_event UUID;
    v_role invitation_role;
    v_assignment_id UUID;
    v_check_in BOOLEAN;
    v_check_out BOOLEAN;
BEGIN
    IF auth.uid() IS NULL OR p_event_id IS NULL OR p_vehicle_id IS NULL THEN
        RETURN false;
    END IF;

    IF v_op NOT IN ('perform_checkin', 'perform_checkout') THEN
        RETURN false;
    END IF;

    SELECT congregation_id INTO v_cong FROM public.events WHERE id = p_event_id;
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
            -- Capitão: ambas as operações no veículo vinculado.
            RETURN true;
        END IF;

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
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

COMMENT ON FUNCTION public.can_operate_vehicle_check(UUID, UUID, TEXT) IS
    'Etapa D: autoriza check-in/out somente com vínculo access_assignment_vehicles ativo. '
    'Designação operacional do veículo não conta.';

-- is_assigned_captain: alinha com can_operate_vehicle_check (check-in).
CREATE OR REPLACE FUNCTION public.is_assigned_captain(
    p_event_id UUID,
    p_vehicle_id UUID
) RETURNS BOOLEAN AS $$
BEGIN
    RETURN public.can_operate_vehicle_check(
        p_event_id,
        p_vehicle_id,
        'perform_checkin'
    );
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

-- ---------------------------------------------------------------------
-- 2. perform_checkin / revert_checkin — validação por vínculo de conta
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.perform_checkin(
    p_allocation_id UUID,
    p_trip_direction trip_direction,
    p_confirm_early BOOLEAN DEFAULT false
) RETURNS JSONB AS $$
DECLARE
    v_alloc public.passenger_allocations%ROWTYPE;
    v_event_id UUID;
    v_event_day_id UUID;
    v_event_date DATE;
    v_timezone TEXT;
    v_today_event DATE;
    v_passenger_id UUID;
    v_checkin_id UUID;
    v_passenger_name TEXT;
    v_operation TEXT;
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
        RAISE EXCEPTION 'CHECKIN_NOT_ALLOWED_INACTIVE_ALLOCATION';
    END IF;

    SELECT ep.event_id, ep.id, ep.full_name_snapshot, pd.event_day_id, ed.event_date, e.timezone
    INTO v_event_id, v_passenger_id, v_passenger_name, v_event_day_id, v_event_date, v_timezone
    FROM public.passenger_days pd
    JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
    JOIN public.event_days ed ON ed.id = pd.event_day_id
    JOIN public.events e ON e.id = ep.event_id
    WHERE pd.id = v_alloc.passenger_day_id;

    IF v_event_id IS NULL OR v_alloc.vehicle_id IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    v_today_event := (now() AT TIME ZONE COALESCE(v_timezone, 'America/Bahia'))::DATE;
    IF v_event_date > v_today_event THEN
        IF NOT p_confirm_early THEN
            RAISE EXCEPTION 'EARLY_CHECKIN_BLOCKED';
        END IF;
        IF NOT public.is_event_coordinator(v_event_id) THEN
            RAISE EXCEPTION 'EARLY_CHECKIN_REQUIRES_COORDINATOR';
        END IF;
    END IF;

    -- Ida → check-in; Volta → check-out (permissões independentes no helper).
    IF p_trip_direction = 'RETURN' THEN
        v_operation := 'perform_checkout';
    ELSE
        v_operation := 'perform_checkin';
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
        -- Toggle do evento ainda aplica a helpers sem outra autoridade.
        NULL;
    END IF;

    IF NOT public.can_operate_vehicle_check(
        v_event_id,
        v_alloc.vehicle_id,
        v_operation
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
            'operation', v_operation,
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
    v_operation TEXT;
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

    IF p_trip_direction = 'RETURN' THEN
        v_operation := 'perform_checkout';
    ELSE
        v_operation := 'perform_checkin';
    END IF;

    IF NOT public.can_operate_vehicle_check(
        v_event_id,
        v_alloc.vehicle_id,
        v_operation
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
            'operation', v_operation,
            'auth_source', 'access_assignment_vehicles'
        )
    );

    RETURN jsonb_build_object('success', true);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- ---------------------------------------------------------------------
-- 3. RPCs de manutenção do vínculo conta↔veículo
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.set_access_assignment_vehicles(
    p_assignment_id UUID,
    p_vehicle_ids UUID[]
) RETURNS JSONB AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_row public.access_assignments%ROWTYPE;
    v_vehicle_id UUID;
    v_veh_event UUID;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_row
    FROM public.access_assignments
    WHERE id = p_assignment_id
    FOR UPDATE;

    IF v_row.id IS NULL OR v_row.revoked_at IS NOT NULL THEN
        RAISE EXCEPTION 'ASSIGNMENT_NOT_FOUND';
    END IF;

    IF v_row.user_id = v_uid THEN
        RAISE EXCEPTION 'CANNOT_MODIFY_SELF';
    END IF;

    IF v_row.role NOT IN ('BUS_CAPTAIN', 'CAPTAIN_HELPER') THEN
        RAISE EXCEPTION 'VEHICLES_NOT_APPLICABLE';
    END IF;

    IF NOT public.is_environment_admin(v_row.congregation_id) THEN
        IF v_row.scope_kind = 'ALL_EVENTS' THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
        IF NOT EXISTS (
            SELECT 1 FROM public.access_assignment_events aae
            WHERE aae.assignment_id = p_assignment_id
              AND public.is_event_coordinator(aae.event_id)
        ) THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
    END IF;

    IF p_vehicle_ids IS NOT NULL THEN
        FOREACH v_vehicle_id IN ARRAY p_vehicle_ids LOOP
            SELECT event_id INTO v_veh_event
            FROM public.vehicles
            WHERE id = v_vehicle_id;

            IF v_veh_event IS NULL THEN
                RAISE EXCEPTION 'VEHICLE_NOT_FOUND';
            END IF;

            IF (SELECT congregation_id FROM public.events WHERE id = v_veh_event)
               IS DISTINCT FROM v_row.congregation_id THEN
                RAISE EXCEPTION 'VEHICLE_WRONG_ENVIRONMENT';
            END IF;

            IF v_row.scope_kind <> 'ALL_EVENTS'
               AND NOT EXISTS (
                   SELECT 1 FROM public.access_assignment_events aae
                   WHERE aae.assignment_id = p_assignment_id
                     AND aae.event_id = v_veh_event
               ) THEN
                RAISE EXCEPTION 'VEHICLE_NOT_IN_ASSIGNMENT_SCOPE';
            END IF;
        END LOOP;
    END IF;

    DELETE FROM public.access_assignment_vehicles
    WHERE assignment_id = p_assignment_id;

    IF p_vehicle_ids IS NOT NULL THEN
        FOREACH v_vehicle_id IN ARRAY p_vehicle_ids LOOP
            INSERT INTO public.access_assignment_vehicles (assignment_id, vehicle_id)
            VALUES (p_assignment_id, v_vehicle_id)
            ON CONFLICT DO NOTHING;
        END LOOP;
    END IF;

    RETURN jsonb_build_object('success', true, 'assignment_id', p_assignment_id);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public.set_captain_helper_check_flags(
    p_assignment_id UUID,
    p_check_in_authorized BOOLEAN,
    p_check_out_authorized BOOLEAN
) RETURNS JSONB AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_row public.access_assignments%ROWTYPE;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_row
    FROM public.access_assignments
    WHERE id = p_assignment_id
    FOR UPDATE;

    IF v_row.id IS NULL OR v_row.revoked_at IS NOT NULL THEN
        RAISE EXCEPTION 'ASSIGNMENT_NOT_FOUND';
    END IF;

    IF v_row.user_id = v_uid THEN
        RAISE EXCEPTION 'CANNOT_MODIFY_SELF';
    END IF;

    IF v_row.role <> 'CAPTAIN_HELPER' THEN
        RAISE EXCEPTION 'FLAGS_ONLY_FOR_CAPTAIN_HELPER';
    END IF;

    IF NOT public.is_environment_admin(v_row.congregation_id) THEN
        IF NOT EXISTS (
            SELECT 1 FROM public.access_assignment_events aae
            WHERE aae.assignment_id = p_assignment_id
              AND public.is_event_coordinator(aae.event_id)
        ) THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
    END IF;

    UPDATE public.access_assignments
    SET check_in_authorized = COALESCE(p_check_in_authorized, false),
        check_out_authorized = COALESCE(p_check_out_authorized, false),
        updated_at = now()
    WHERE id = p_assignment_id;

    RETURN jsonb_build_object(
        'success', true,
        'check_in_authorized', COALESCE(p_check_in_authorized, false),
        'check_out_authorized', COALESCE(p_check_out_authorized, false)
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION public.can_operate_vehicle_check(UUID, UUID, TEXT)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_access_assignment_vehicles(UUID, UUID[])
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_captain_helper_check_flags(UUID, BOOLEAN, BOOLEAN)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.can_operate_vehicle_check(UUID, UUID, TEXT)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_access_assignment_vehicles(UUID, UUID[])
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_captain_helper_check_flags(UUID, BOOLEAN, BOOLEAN)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_assigned_captain(UUID, UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.perform_checkin(UUID, trip_direction, BOOLEAN)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.revert_checkin(UUID, trip_direction)
    TO authenticated, service_role;
