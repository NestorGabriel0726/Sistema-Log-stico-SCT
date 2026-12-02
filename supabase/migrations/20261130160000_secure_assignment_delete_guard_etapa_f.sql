-- =====================================================================
-- ETAPA F: proteção segura contra exclusão física de access_assignments
-- NÃO aplicar remotamente sem autorização expressa.
--
-- Problema da 150000: current_setting('sct.allow_assignment_hard_delete')
-- NÃO é autorização. Em PostgreSQL, opções customizadas (prefixo.*)
-- podem ser definidas por qualquer papel via SET / set_config.
-- Combinado a SECURITY DEFINER (bypassa RLS), um GUC de sessão seria
-- prova insuficiente.
--
-- Correção:
-- 1) Bloquear DELETE físico de forma permanente (sem GUC).
-- 2) Sem RPC de purge para authenticated/anon (não há necessidade atual).
-- 3) Revogação normal permanece via revoked_at.
-- 4) search_path restrito (sem pg_temp) nas funções F do marcador/guard.
-- =====================================================================

CREATE OR REPLACE FUNCTION public.trg_preserve_access_assignment_history()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    -- Bloqueio permanente: não confiar em GUC de sessão.
    -- Purge administrativo futuro exigirá migration/RPC dedicada com
    -- EXECUTE apenas para papel confiável (ex.: service_role), nunca
    -- concedida ao app Flutter.
    RAISE EXCEPTION
        'ACCESS_ASSIGNMENT_HARD_DELETE_FORBIDDEN: use public.revoke_event_access (revoked_at). '
        'Exclusão física permanente está desabilitada; histórico do marcador '
        'has_entered_access_assignment_model deve ser preservado.';
END;
$$;

DROP TRIGGER IF EXISTS trg_preserve_access_assignment_history
    ON public.access_assignments;

CREATE TRIGGER trg_preserve_access_assignment_history
    BEFORE DELETE ON public.access_assignments
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_preserve_access_assignment_history();

COMMENT ON FUNCTION public.trg_preserve_access_assignment_history() IS
'Etapa F (160000): bloqueia TODO DELETE físico em access_assignments. '
'Não usa GUC de sessão. RLS DELETE USING(false) continua para clientes. '
'CASCADE de congregations/profiles também é interrompida (fail-closed).';

-- Marcador: referências qualificadas + search_path sem pg_temp.
CREATE OR REPLACE FUNCTION public.has_entered_access_assignment_model(
    p_congregation_id UUID
) RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF auth.uid() IS NULL OR p_congregation_id IS NULL THEN
        RETURN false;
    END IF;
    RETURN EXISTS (
        SELECT 1
        FROM public.access_assignments AS a
        WHERE a.congregation_id = p_congregation_id
          AND a.user_id = auth.uid()
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.has_active_access_assignments(
    p_congregation_id UUID
) RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF auth.uid() IS NULL OR p_congregation_id IS NULL THEN
        RETURN false;
    END IF;
    RETURN EXISTS (
        SELECT 1
        FROM public.access_assignments AS a
        WHERE a.congregation_id = p_congregation_id
          AND a.user_id = auth.uid()
          AND a.revoked_at IS NULL
    );
END;
$$;

COMMENT ON FUNCTION public.has_entered_access_assignment_model(UUID) IS
'Marcador de ingresso (auth.uid + congregation_id), inclusive revoked. '
'DELETE físico bloqueado pelo trigger 160000; search_path=public.';

COMMENT ON FUNCTION public.has_active_access_assignments(UUID) IS
'Atribuições ativas (revoked_at IS NULL). search_path=public; sem pg_temp.';

-- perform_checkin / revert_checkin (Etapa F) usavam search_path = public, pg_temp.
-- Restringe para public somente (reduz shadowing via objetos temporários).
CREATE OR REPLACE FUNCTION public.perform_checkin(
    p_allocation_id UUID,
    p_trip_direction public.trip_direction,
    p_confirm_early BOOLEAN DEFAULT false
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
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
$$;

CREATE OR REPLACE FUNCTION public.revert_checkin(
    p_allocation_id UUID,
    p_trip_direction public.trip_direction
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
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
$$;

REVOKE ALL ON FUNCTION public.trg_preserve_access_assignment_history() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.has_entered_access_assignment_model(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.has_active_access_assignments(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.has_entered_access_assignment_model(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.has_active_access_assignments(UUID) TO authenticated, service_role;

-- Sem GRANT de purge: exclusão física permanece impossível para o app.
