-- E.2.1: close reverse-integrity and lock-order gaps before enabling allocation writes.
-- Vehicle and stop identities are stable. Moving either entity would invalidate
-- historical allocations, check-ins, staff scopes and/or pickup points.
CREATE FUNCTION public.trg_guard_vehicle_identity_and_capacity()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    IF NEW.id IS DISTINCT FROM OLD.id OR NEW.event_id IS DISTINCT FROM OLD.event_id THEN
        RAISE EXCEPTION 'VEHICLE_EVENT_IMMUTABLE';
    END IF;
    IF NEW.local_capacity < OLD.local_capacity AND EXISTS (
        SELECT 1 FROM public.passenger_allocations va
        JOIN public.passenger_days pd ON pd.id = va.passenger_day_id
        JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
        WHERE va.vehicle_id = OLD.id AND va.status = 'ACTIVE'
          AND public.passenger_occupies_seat(ep.category)
        GROUP BY pd.event_day_id
        HAVING count(*) > NEW.local_capacity
    ) THEN
        RAISE EXCEPTION 'CAPACITY_LESS_THAN_OCCUPANCY';
    END IF;
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.trg_guard_vehicle_identity_and_capacity() FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER trg_vehicle_identity_and_capacity
BEFORE UPDATE ON public.vehicles
FOR EACH ROW EXECUTE FUNCTION public.trg_guard_vehicle_identity_and_capacity();

CREATE FUNCTION public.trg_guard_stop_identity()
RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
    IF NEW.id IS DISTINCT FROM OLD.id OR NEW.vehicle_id IS DISTINCT FROM OLD.vehicle_id THEN
        RAISE EXCEPTION 'STOP_VEHICLE_IMMUTABLE';
    END IF;
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.trg_guard_stop_identity() FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER trg_stop_identity
BEFORE UPDATE OF id, vehicle_id ON public.vehicle_stops
FOR EACH ROW EXECUTE FUNCTION public.trg_guard_stop_identity();

-- Flutter already writes vehicles via upsert_vehicle_with_stops and the
-- staff assignment RPC. Direct authenticated updates bypass those locks/audits.
REVOKE UPDATE ON public.vehicles FROM PUBLIC, anon, authenticated;

-- Same root order as allocate/relocate. Historical allocations without a
-- passage may still be marked desisted, but not newly allocated.
-- This private helper deliberately does not grant authorization; callers
-- enforce the operation-specific policy after obtaining a stable context.
CREATE FUNCTION public._lock_active_allocation_context(p_id uuid)
RETURNS public.passenger_allocations LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE
    v_alloc public.passenger_allocations%ROWTYPE;
    v_passenger uuid;
    v_day uuid;
    v_event uuid;
    v_vehicle uuid;
    v_pd uuid;
BEGIN
    SELECT pd.event_passenger_id, pd.event_day_id, ep.event_id, a.vehicle_id, a.passenger_day_id
      INTO v_passenger, v_day, v_event, v_vehicle, v_pd
      FROM public.passenger_allocations a
      JOIN public.passenger_days pd ON pd.id = a.passenger_day_id
      JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
     WHERE a.id = p_id AND a.status = 'ACTIVE';
    IF NOT FOUND THEN RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE'; END IF;

    PERFORM p.id FROM public.passages p
    JOIN public.passage_passengers pp ON pp.passage_id = p.id
    WHERE pp.event_passenger_id = v_passenger AND p.event_id = v_event
    ORDER BY p.id FOR UPDATE OF p;

    PERFORM 1 FROM public.events WHERE id = v_event FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE'; END IF;
    PERFORM 1 FROM public.vehicles WHERE id = v_vehicle AND event_id = v_event FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'ALLOCATION_EVENT_MISMATCH'; END IF;
    PERFORM 1 FROM public.event_passengers WHERE id = v_passenger AND event_id = v_event FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE'; END IF;
    PERFORM 1 FROM public.passenger_days pd JOIN public.event_days ed ON ed.id = pd.event_day_id
     WHERE pd.id = v_pd AND pd.event_passenger_id = v_passenger AND pd.event_day_id = v_day
       AND ed.event_id = v_event FOR UPDATE OF pd;
    IF NOT FOUND THEN RAISE EXCEPTION 'ALLOCATION_EVENT_MISMATCH'; END IF;
    SELECT * INTO v_alloc FROM public.passenger_allocations WHERE id = p_id FOR UPDATE;
    IF NOT FOUND OR v_alloc.status <> 'ACTIVE'
       OR v_alloc.vehicle_id IS DISTINCT FROM v_vehicle OR v_alloc.passenger_day_id IS DISTINCT FROM v_pd THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;
    RETURN v_alloc;
END;
$$;
REVOKE ALL ON FUNCTION public._lock_active_allocation_context(uuid) FROM PUBLIC, anon, authenticated, service_role;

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

    -- Permissão de alocação (Admin / Coordenador / allocate_passengers / edit_passenger_list)
    IF NOT public.is_event_coordinator(v_event_id)
       AND NOT public.has_event_permission(v_event_id, 'allocate_passengers')
       AND NOT public.has_event_permission(v_event_id, 'edit_passenger_list') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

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

CREATE OR REPLACE FUNCTION public.mark_passenger_desisted(
    p_allocation_id UUID,
    p_reason TEXT DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_alloc public.passenger_allocations%ROWTYPE;
    v_event_id UUID;
    v_day_event_id UUID;
    v_vehicle_event_id UUID;
    v_congregation_id UUID;
    v_event_status public.event_status;
    v_passenger_id UUID;
    v_passenger_status public.passenger_status;
    v_passenger_name TEXT;
    v_vehicle_name TEXT;
    v_authorized BOOLEAN := false;
    v_caller_role TEXT;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_allocation_id IS NULL THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    SELECT * INTO v_alloc FROM public._lock_active_allocation_context(p_allocation_id);

    IF v_alloc.id IS NULL OR v_alloc.status <> 'ACTIVE'::public.allocation_status THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    SELECT ep.id,
           ep.event_id,
           ep.status,
           ep.full_name_snapshot,
           ed.event_id,
           v.event_id,
           v.name,
           e.congregation_id,
           e.status
    INTO v_passenger_id,
         v_event_id,
         v_passenger_status,
         v_passenger_name,
         v_day_event_id,
         v_vehicle_event_id,
         v_vehicle_name,
         v_congregation_id,
         v_event_status
    FROM public.passenger_days pd
    JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
    JOIN public.event_days ed ON ed.id = pd.event_day_id
    JOIN public.vehicles v ON v.id = v_alloc.vehicle_id
    JOIN public.events e ON e.id = ep.event_id
    WHERE pd.id = v_alloc.passenger_day_id;

    IF v_passenger_id IS NULL OR v_event_id IS NULL OR v_congregation_id IS NULL THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    -- Integridade cruzada entre passageiro, dia, veículo e evento
    IF v_day_event_id IS DISTINCT FROM v_event_id
       OR v_vehicle_event_id IS DISTINCT FROM v_event_id THEN
        RAISE EXCEPTION 'ALLOCATION_EVENT_MISMATCH';
    END IF;

    IF v_passenger_status = 'CANCELLED'::public.passenger_status THEN
        RAISE EXCEPTION 'PASSENGER_INACTIVE';
    END IF;

    IF v_event_status IN ('ARCHIVED'::public.event_status, 'COMPLETED'::public.event_status) THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
    END IF;

    -- Autorização fail-closed:
    -- 1) Admin de ambiente ou Coordenador do evento
    IF public.is_environment_admin(v_congregation_id)
       OR public.is_event_coordinator(v_event_id) THEN
        v_authorized := true;
    END IF;

    -- 2) Ajudante do Coordenador com permissão canônica 'allocate_passengers'
    IF NOT v_authorized
       AND public.has_event_permission(v_event_id, 'allocate_passengers')
       AND (
           EXISTS (
               SELECT 1
               FROM public._active_access_roles_for_event(v_event_id) r
               WHERE r.role = 'COORDINATOR_HELPER'::public.invitation_role
           )
           OR (
               NOT public.has_entered_access_assignment_model(v_congregation_id)
               AND EXISTS (
                   SELECT 1
                   FROM public.event_staff es
                   WHERE es.event_id = v_event_id
                     AND es.user_id = v_uid
                     AND es.role = 'COORDINATOR_HELPER'::public.invitation_role
               )
           )
       ) THEN
        v_authorized := true;
    END IF;

    -- 3) Capitão e Ajudante de Capitão com escopo explícito de veículo:
    --    exige vínculo ativo da própria atribuição ao veículo em access_assignment_vehicles
    --    e aprovação canônica via public.can_operate_vehicle_check (sem globalizar frota).
    IF NOT v_authorized
       AND EXISTS (
           SELECT 1
           FROM public._active_access_roles_for_event(v_event_id) r
           JOIN public.access_assignments a ON a.id = r.assignment_id
           JOIN public.access_assignment_vehicles av ON av.assignment_id = a.id
           WHERE r.role IN (
               'BUS_CAPTAIN'::public.invitation_role,
               'CAPTAIN_HELPER'::public.invitation_role
           )
             AND a.user_id = v_uid
             AND a.revoked_at IS NULL
             AND av.vehicle_id = v_alloc.vehicle_id
             AND (
                 r.role = 'BUS_CAPTAIN'::public.invitation_role
                 OR COALESCE(a.check_in_authorized, false)
                 OR COALESCE(a.check_out_authorized, false)
                 OR EXISTS (
                     SELECT 1
                     FROM public.access_assignment_permissions ap
                     WHERE ap.assignment_id = a.id
                       AND ap.permission IN ('perform_checkin', 'perform_checkout')
                       AND ap.is_granted = true
                 )
             )
       )
       AND (
           public.can_operate_vehicle_check(v_event_id, v_alloc.vehicle_id, 'perform_checkin')
           OR public.can_operate_vehicle_check(v_event_id, v_alloc.vehicle_id, 'perform_checkout')
       ) THEN
        v_authorized := true;
    END IF;

    IF NOT v_authorized THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Semântica de desistência: alterar exclusivamente o estado operacional da alocação,
    -- preservando passageiro, dias, passagem, pagamentos, valor esperado e check-ins.
    UPDATE public.passenger_allocations
    SET status = 'DESISTED'::public.allocation_status,
        desisted_at = pg_catalog.now(),
        desisted_by = v_uid,
        desisted_reason = p_reason
    WHERE id = p_allocation_id;

    SELECT r.role::TEXT
    INTO v_caller_role
    FROM public._active_access_roles_for_event(v_event_id) r
    LIMIT 1;

    IF v_caller_role IS NULL THEN
        IF public.is_environment_admin(v_congregation_id) THEN
            v_caller_role := 'ADMIN';
        ELSE
            SELECT es.role::TEXT
            INTO v_caller_role
            FROM public.event_staff es
            WHERE es.event_id = v_event_id
              AND es.user_id = v_uid
            LIMIT 1;
        END IF;
    END IF;

    INSERT INTO public.audit_logs (
        congregation_id,
        event_id,
        actor_user_id,
        actor_role,
        action,
        entity_type,
        entity_id,
        after_data,
        metadata
    ) VALUES (
        v_congregation_id,
        v_event_id,
        v_uid,
        v_caller_role,
        'MARK_DESISTED',
        'passenger_allocations',
        p_allocation_id,
        pg_catalog.jsonb_build_object(
            'status', 'DESISTED',
            'reason', p_reason
        ),
        pg_catalog.jsonb_build_object(
            'passenger_name', v_passenger_name,
            'vehicle_name', v_vehicle_name,
            'vehicle_id', v_alloc.vehicle_id
        )
    );

    RETURN pg_catalog.jsonb_build_object('success', true);
END;
$$;

REVOKE ALL ON FUNCTION public.update_allocation_stop(uuid,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.mark_passenger_desisted(uuid,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_allocation_stop(uuid,uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.mark_passenger_desisted(uuid,text) TO authenticated, service_role;
-- Single-row allocate/relocate remain service-only pending atomic family movement.
