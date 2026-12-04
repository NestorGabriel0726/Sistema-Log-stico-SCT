-- E.1B.4: require explicit financial coverage for every new allocation/relocation.
-- The root passage lock is held by both calling RPCs before event/vehicle/day locks.
-- Existing legacy coverage rules in compound operations are not a license to allocate.
CREATE FUNCTION public._assert_allocation_financial_gate(p_passage uuid, p_day uuid)
RETURNS void LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE
    v_fare integer;
    v_paying boolean;
    v_explicit bigint;
BEGIN
    SELECT e.daily_fare_cents,
           public.is_paying_passenger(ep.category, ep.birth_date_snapshot, e.start_date, e.minimum_paying_age)
      INTO v_fare, v_paying
      FROM public.passages p
      JOIN public.passage_passengers pp ON pp.passage_id = p.id
      JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id AND ep.event_id = p.event_id
      JOIN public.events e ON e.id = p.event_id
      JOIN public.passenger_days pd ON pd.event_passenger_id = ep.id
      JOIN public.event_days ed ON ed.id = pd.event_day_id AND ed.event_id = e.id
     WHERE p.id = p_passage AND pd.id = p_day
       AND p.status = 'ACTIVE' AND ep.status = 'ACTIVE';

    IF NOT FOUND OR v_fare IS NULL OR v_fare < 0 OR v_paying IS NULL THEN
        RAISE EXCEPTION 'ALLOCATION_FINANCIAL_CONTEXT_INVALID';
    END IF;
    IF NOT v_paying OR v_fare = 0 THEN
        RETURN;
    END IF;

    SELECT coalesce(sum(a.amount_cents), 0) INTO v_explicit
      FROM public.payment_allocations a
      JOIN public.payments py ON py.id = a.payment_id
     WHERE a.passenger_day_id = p_day AND py.passage_id = p_passage
       AND py.status = 'ACTIVE' AND py.allocations_known;
    IF v_explicit >= v_fare THEN
        RETURN;
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.payments py
        WHERE py.passage_id = p_passage AND py.status = 'ACTIVE'
          AND (NOT py.allocations_known OR py.amount_cents > coalesce((
              SELECT sum(a.amount_cents) FROM public.payment_allocations a WHERE a.payment_id = py.id
          ), 0))
    ) THEN
        RAISE EXCEPTION 'FINANCIAL_COVERAGE_AMBIGUOUS';
    END IF;
    RAISE EXCEPTION 'FINANCIAL_COVERAGE_PENDING';
END;
$$;
REVOKE ALL ON FUNCTION public._assert_allocation_financial_gate(uuid,uuid) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public._check_passage_finance(p_passage uuid)
RETURNS void LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE
    v_shortfall bigint;
    v_legacy bigint;
BEGIN
    IF EXISTS (SELECT 1 FROM public.passage_financial_summary
                WHERE passage_id = p_passage AND total_paid_cents > total_expected_cents) THEN
        RAISE EXCEPTION 'EXPECTED_AMOUNT_BELOW_RECEIVED';
    END IF;
    -- COLO has an operational allocation but consumes no seat. Billing is age-based.
    SELECT coalesce(sum(greatest(e.daily_fare_cents - coalesce((
        SELECT sum(a.amount_cents) FROM public.payment_allocations a
        JOIN public.payments py ON py.id = a.payment_id AND py.status = 'ACTIVE'
        WHERE a.passenger_day_id = pd.id), 0), 0)), 0)
    INTO v_shortfall
    FROM public.passage_passengers pp
    JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id
    JOIN public.events e ON e.id = ep.event_id
    JOIN public.passenger_days pd ON pd.event_passenger_id = ep.id
    WHERE pp.passage_id = p_passage AND ep.status = 'ACTIVE'
      AND public.is_paying_passenger(ep.category, ep.birth_date_snapshot, e.start_date, e.minimum_paying_age)
      AND EXISTS (SELECT 1 FROM public.passenger_allocations seat
                  WHERE seat.passenger_day_id = pd.id AND seat.status = 'ACTIVE');
    SELECT coalesce(sum(amount_cents), 0) INTO v_legacy FROM public.payments
    WHERE passage_id = p_passage AND status = 'ACTIVE' AND NOT allocations_known;
    IF v_shortfall > v_legacy THEN
        RAISE EXCEPTION 'ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE';
    END IF;
END;
$$;
REVOKE ALL ON FUNCTION public._check_passage_finance(uuid) FROM PUBLIC, anon, authenticated;


CREATE OR REPLACE FUNCTION public.allocate_passenger(
    p_passenger_day_id UUID,
    p_vehicle_id UUID,
    p_stop_id UUID DEFAULT NULL::UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_gate_passage_id UUID;
    v_passenger_id UUID;
    v_event_id UUID;
    v_day_event_id UUID;
    v_congregation_id UUID;
    v_event_day_id UUID;
    v_vehicle_event_id UUID;
    v_event_status public.event_status;
    v_vehicle_status public.vehicle_status;
    v_passenger_status public.passenger_status;
    v_local_capacity INTEGER;
    v_current_seat_count INTEGER;
    v_next_position INTEGER;
    v_allocation_id UUID;
    v_passenger_name TEXT;
    v_passenger_category public.passenger_category;
    v_vehicle_name TEXT;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_passenger_day_id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_NOT_FOUND';
    END IF;

    IF p_vehicle_id IS NULL THEN
        RAISE EXCEPTION 'VEHICLE_NOT_FOUND';
    END IF;

    -- Resolução inicial de identificadores para aquisição determinística de locks
    SELECT pd.event_passenger_id, pd.event_day_id, ep.event_id, ed.event_id
      INTO v_passenger_id, v_event_day_id, v_event_id, v_day_event_id
      FROM public.passenger_days AS pd
      JOIN public.event_passengers AS ep ON ep.id = pd.event_passenger_id
      JOIN public.event_days AS ed ON ed.id = pd.event_day_id
     WHERE pd.id = p_passenger_day_id;

    IF v_event_id IS NULL OR v_passenger_id IS NULL OR v_event_day_id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_NOT_FOUND';
    END IF;

    IF v_day_event_id IS DISTINCT FROM v_event_id THEN
        RAISE EXCEPTION 'PASSENGER_DAY_EVENT_MISMATCH';
    END IF;

    -- Root lock: serialize financial and operational writers on the same passage.
    -- A missing link is rejected by the gate after the existing operational checks.
    SELECT p.id INTO v_gate_passage_id
      FROM public.passages p
      JOIN public.passage_passengers pp ON pp.passage_id = p.id
     WHERE pp.event_passenger_id = v_passenger_id AND p.event_id = v_event_id
     FOR UPDATE OF p;

    -- Lock 1: evento (FOR SHARE — compatível com upsert_vehicle_with_stops)
    SELECT e.congregation_id, e.status
      INTO v_congregation_id, v_event_status
      FROM public.events AS e
     WHERE e.id = v_event_id
     FOR SHARE;

    IF NOT FOUND OR v_congregation_id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_NOT_FOUND';
    END IF;

    IF v_event_status IN ('ARCHIVED'::public.event_status, 'COMPLETED'::public.event_status) THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
    END IF;

    -- Autorização fail-closed
    IF NOT public.is_environment_admin(v_congregation_id)
       AND NOT public.is_event_coordinator(v_event_id)
       AND NOT public.has_event_permission(v_event_id, 'allocate_passengers')
       AND NOT public.has_event_permission(v_event_id, 'edit_passenger_list') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Lock 2: veículo (FOR UPDATE — serializa cálculo de capacidade por veículo)
    SELECT v.event_id, v.local_capacity, v.name, v.status
      INTO v_vehicle_event_id, v_local_capacity, v_vehicle_name, v_vehicle_status
      FROM public.vehicles AS v
     WHERE v.id = p_vehicle_id
     FOR UPDATE;

    IF NOT FOUND
       OR v_vehicle_event_id IS DISTINCT FROM v_event_id
       OR v_vehicle_event_id IS DISTINCT FROM v_day_event_id THEN
        RAISE EXCEPTION 'VEHICLE_NOT_FOUND';
    END IF;

    IF v_vehicle_status <> 'ACTIVE'::public.vehicle_status THEN
        RAISE EXCEPTION 'VEHICLE_INACTIVE';
    END IF;

    -- Lock 3: passageiro (FOR UPDATE — serializa com cancelamento e replace_passenger_days)
    SELECT ep.full_name_snapshot, ep.category, ep.status
      INTO v_passenger_name, v_passenger_category, v_passenger_status
      FROM public.event_passengers AS ep
     WHERE ep.id = v_passenger_id
       AND ep.event_id = v_event_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'PASSENGER_NOT_FOUND';
    END IF;

    IF v_passenger_status = 'CANCELLED'::public.passenger_status THEN
        RAISE EXCEPTION 'PASSENGER_INACTIVE';
    END IF;

    -- Lock 4: passenger_days (FOR UPDATE — revalida existência e dia do evento após lock)
    SELECT pd.event_day_id
      INTO v_event_day_id
      FROM public.passenger_days AS pd
     WHERE pd.id = p_passenger_day_id
       AND pd.event_passenger_id = v_passenger_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'PASSENGER_NOT_FOUND';
    END IF;

    SELECT ed.event_id
      INTO v_day_event_id
      FROM public.event_days AS ed
     WHERE ed.id = v_event_day_id;

    IF NOT FOUND
       OR v_day_event_id IS DISTINCT FROM v_event_id
       OR v_day_event_id IS DISTINCT FROM v_vehicle_event_id THEN
        RAISE EXCEPTION 'PASSENGER_DAY_EVENT_MISMATCH';
    END IF;

    IF p_stop_id IS NOT NULL AND NOT EXISTS (
        SELECT 1
          FROM public.vehicle_stops AS vs
         WHERE vs.id = p_stop_id
           AND vs.vehicle_id = p_vehicle_id
    ) THEN
        RAISE EXCEPTION 'STOP_NOT_FOUND_FOR_VEHICLE';
    END IF;

    -- Contar apenas alocações ativas que ocupam assento (COLO não ocupa assento)
    IF public.passenger_occupies_seat(v_passenger_category) THEN
        SELECT pg_catalog.count(*)
          INTO v_current_seat_count
          FROM public.passenger_allocations AS pa
          JOIN public.passenger_days AS pd ON pd.id = pa.passenger_day_id
          JOIN public.event_passengers AS ep ON ep.id = pd.event_passenger_id
         WHERE pa.vehicle_id = p_vehicle_id
           AND pa.status = 'ACTIVE'::public.allocation_status
           AND pd.event_day_id = v_event_day_id
           AND public.passenger_occupies_seat(ep.category);

        IF v_current_seat_count >= v_local_capacity THEN
            RAISE EXCEPTION 'VEHICLE_FULL';
        END IF;
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.passenger_allocations AS pa
         WHERE pa.passenger_day_id = p_passenger_day_id
           AND pa.status = 'ACTIVE'::public.allocation_status
    ) THEN
        RAISE EXCEPTION 'PASSENGER_ALREADY_ALLOCATED';
    END IF;

    PERFORM public._assert_allocation_financial_gate(v_gate_passage_id, p_passenger_day_id);

    SELECT COALESCE(pg_catalog.max(pa.position), 0) + 1
      INTO v_next_position
      FROM public.passenger_allocations AS pa
      JOIN public.passenger_days AS pd ON pd.id = pa.passenger_day_id
     WHERE pa.vehicle_id = p_vehicle_id
       AND pd.event_day_id = v_event_day_id;

    INSERT INTO public.passenger_allocations (
        passenger_day_id,
        vehicle_id,
        position,
        status,
        stop_id,
        assigned_by
    ) VALUES (
        p_passenger_day_id,
        p_vehicle_id,
        v_next_position,
        'ACTIVE'::public.allocation_status,
        p_stop_id,
        v_uid
    ) RETURNING id INTO v_allocation_id;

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
        'ALLOCATE_PASSENGER',
        'passenger_allocations',
        v_allocation_id,
        pg_catalog.jsonb_build_object(
            'vehicle_id', p_vehicle_id,
            'position', v_next_position,
            'stop_id', p_stop_id,
            'category', v_passenger_category
        ),
        pg_catalog.jsonb_build_object(
            'passenger_name', v_passenger_name,
            'vehicle_name', v_vehicle_name
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'allocation_id', v_allocation_id,
        'position', v_next_position
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.relocate_passenger(
    p_current_allocation_id UUID,
    p_target_vehicle_id UUID,
    p_stop_id UUID DEFAULT NULL::UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_gate_passage_id UUID;
    v_old_alloc public.passenger_allocations%ROWTYPE;
    v_passenger_day_id UUID;
    v_passenger_id UUID;
    v_event_day_id UUID;
    v_event_id UUID;
    v_day_event_id UUID;
    v_source_vehicle_event_id UUID;
    v_target_vehicle_event_id UUID;
    v_congregation_id UUID;
    v_event_status public.event_status;
    v_passenger_status public.passenger_status;
    v_source_vehicle_id UUID;
    v_target_capacity INTEGER;
    v_target_status public.vehicle_status;
    v_target_seat_count INTEGER;
    v_next_position INTEGER;
    v_new_allocation_id UUID;
    v_passenger_name TEXT;
    v_passenger_category public.passenger_category;
    v_source_vehicle_name TEXT;
    v_target_vehicle_name TEXT;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_current_allocation_id IS NULL THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    IF p_target_vehicle_id IS NULL THEN
        RAISE EXCEPTION 'TARGET_VEHICLE_NOT_FOUND';
    END IF;

    -- Leitura inicial sem lock para descoberta determinística de IDs
    SELECT pa.vehicle_id, pa.passenger_day_id,
           pd.event_passenger_id, pd.event_day_id,
           ep.event_id, ed.event_id
      INTO v_source_vehicle_id, v_passenger_day_id,
           v_passenger_id, v_event_day_id,
           v_event_id, v_day_event_id
      FROM public.passenger_allocations AS pa
      JOIN public.passenger_days AS pd ON pd.id = pa.passenger_day_id
      JOIN public.event_passengers AS ep ON ep.id = pd.event_passenger_id
      JOIN public.event_days AS ed ON ed.id = pd.event_day_id
     WHERE pa.id = p_current_allocation_id
       AND pa.status = 'ACTIVE'::public.allocation_status;

    IF NOT FOUND
       OR v_source_vehicle_id IS NULL
       OR v_passenger_day_id IS NULL
       OR v_passenger_id IS NULL
       OR v_event_id IS NULL THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    IF v_source_vehicle_id = p_target_vehicle_id THEN
        RAISE EXCEPTION 'CANNOT_RELOCATE_TO_SAME_VEHICLE';
    END IF;

    IF v_day_event_id IS DISTINCT FROM v_event_id THEN
        RAISE EXCEPTION 'ALLOCATION_EVENT_MISMATCH';
    END IF;

    -- Root lock: serialize financial and operational writers on the same passage.
    -- A missing link is rejected by the gate after the existing operational checks.
    SELECT p.id INTO v_gate_passage_id
      FROM public.passages p
      JOIN public.passage_passengers pp ON pp.passage_id = p.id
     WHERE pp.event_passenger_id = v_passenger_id AND p.event_id = v_event_id
     FOR UPDATE OF p;

    -- Lock 1: evento (FOR SHARE — impede arquivamento/conclusão concorrente)
    SELECT e.congregation_id, e.status
      INTO v_congregation_id, v_event_status
      FROM public.events AS e
     WHERE e.id = v_event_id
     FOR SHARE;

    IF NOT FOUND OR v_congregation_id IS NULL THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    IF v_event_status IN ('ARCHIVED'::public.event_status, 'COMPLETED'::public.event_status) THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
    END IF;

    -- Autorização fail-closed
    IF NOT public.is_environment_admin(v_congregation_id)
       AND NOT public.is_event_coordinator(v_event_id)
       AND NOT public.has_event_permission(v_event_id, 'allocate_passengers')
       AND NOT public.has_event_permission(v_event_id, 'edit_passenger_list') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Lock 2: veículos em ordem determinística de UUID para evitar deadlocks
    IF v_source_vehicle_id < p_target_vehicle_id THEN
        PERFORM 1 FROM public.vehicles WHERE id = v_source_vehicle_id FOR UPDATE;
        PERFORM 1 FROM public.vehicles WHERE id = p_target_vehicle_id FOR UPDATE;
    ELSE
        PERFORM 1 FROM public.vehicles WHERE id = p_target_vehicle_id FOR UPDATE;
        PERFORM 1 FROM public.vehicles WHERE id = v_source_vehicle_id FOR UPDATE;
    END IF;

    SELECT v.name, v.event_id
      INTO v_source_vehicle_name, v_source_vehicle_event_id
      FROM public.vehicles AS v
     WHERE v.id = v_source_vehicle_id;

    IF NOT FOUND OR v_source_vehicle_event_id IS DISTINCT FROM v_event_id THEN
        RAISE EXCEPTION 'ALLOCATION_EVENT_MISMATCH';
    END IF;

    SELECT v.local_capacity, v.name, v.status, v.event_id
      INTO v_target_capacity, v_target_vehicle_name, v_target_status, v_target_vehicle_event_id
      FROM public.vehicles AS v
     WHERE v.id = p_target_vehicle_id;

    IF NOT FOUND
       OR v_target_capacity IS NULL
       OR v_target_vehicle_event_id IS DISTINCT FROM v_event_id
       OR v_target_vehicle_event_id IS DISTINCT FROM v_day_event_id THEN
        RAISE EXCEPTION 'TARGET_VEHICLE_NOT_FOUND';
    END IF;

    IF v_target_status <> 'ACTIVE'::public.vehicle_status THEN
        RAISE EXCEPTION 'TARGET_VEHICLE_INACTIVE';
    END IF;

    -- Lock 3: passageiro (FOR UPDATE — bloqueia CANCELLED e concorrente)
    SELECT ep.full_name_snapshot, ep.category, ep.status
      INTO v_passenger_name, v_passenger_category, v_passenger_status
      FROM public.event_passengers AS ep
     WHERE ep.id = v_passenger_id
       AND ep.event_id = v_event_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    IF v_passenger_status = 'CANCELLED'::public.passenger_status THEN
        RAISE EXCEPTION 'PASSENGER_INACTIVE';
    END IF;

    -- Lock 4: passenger_days (FOR UPDATE)
    SELECT pd.event_day_id
      INTO v_event_day_id
      FROM public.passenger_days AS pd
     WHERE pd.id = v_passenger_day_id
       AND pd.event_passenger_id = v_passenger_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    SELECT ed.event_id
      INTO v_day_event_id
      FROM public.event_days AS ed
     WHERE ed.id = v_event_day_id;

    IF NOT FOUND OR v_day_event_id IS DISTINCT FROM v_event_id THEN
        RAISE EXCEPTION 'ALLOCATION_EVENT_MISMATCH';
    END IF;

    -- Lock 5: passenger_allocations (FOR UPDATE — revalidação pós-lock)
    SELECT *
      INTO v_old_alloc
      FROM public.passenger_allocations AS pa
     WHERE pa.id = p_current_allocation_id
     FOR UPDATE;

    IF v_old_alloc.id IS NULL
       OR v_old_alloc.status <> 'ACTIVE'::public.allocation_status
       OR v_old_alloc.vehicle_id IS DISTINCT FROM v_source_vehicle_id
       OR v_old_alloc.passenger_day_id IS DISTINCT FROM v_passenger_day_id THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    IF p_stop_id IS NOT NULL AND NOT EXISTS (
        SELECT 1
          FROM public.vehicle_stops AS vs
         WHERE vs.id = p_stop_id
           AND vs.vehicle_id = p_target_vehicle_id
    ) THEN
        RAISE EXCEPTION 'STOP_NOT_FOUND_FOR_VEHICLE';
    END IF;

    -- Contar apenas assentos ocupados no destino (COLO não ocupa assento)
    IF public.passenger_occupies_seat(v_passenger_category) THEN
        SELECT pg_catalog.count(*)
          INTO v_target_seat_count
          FROM public.passenger_allocations AS pa
          JOIN public.passenger_days AS pd ON pd.id = pa.passenger_day_id
          JOIN public.event_passengers AS ep ON ep.id = pd.event_passenger_id
         WHERE pa.vehicle_id = p_target_vehicle_id
           AND pa.status = 'ACTIVE'::public.allocation_status
           AND pd.event_day_id = v_event_day_id
           AND public.passenger_occupies_seat(ep.category);

        IF v_target_seat_count >= v_target_capacity THEN
            RAISE EXCEPTION 'VEHICLE_FULL';
        END IF;
    END IF;

    PERFORM public._assert_allocation_financial_gate(v_gate_passage_id, v_passenger_day_id);

    UPDATE public.passenger_allocations
       SET status = 'RELOCATED'::public.allocation_status,
           relocated_at = pg_catalog.now(),
           relocated_by = v_uid
     WHERE id = v_old_alloc.id;

    SELECT COALESCE(pg_catalog.max(pa.position), 0) + 1
      INTO v_next_position
      FROM public.passenger_allocations AS pa
      JOIN public.passenger_days AS pd ON pd.id = pa.passenger_day_id
     WHERE pa.vehicle_id = p_target_vehicle_id
       AND pd.event_day_id = v_event_day_id;

    INSERT INTO public.passenger_allocations (
        passenger_day_id,
        vehicle_id,
        position,
        status,
        stop_id,
        assigned_by,
        relocated_from_allocation_id
    ) VALUES (
        v_passenger_day_id,
        p_target_vehicle_id,
        v_next_position,
        'ACTIVE'::public.allocation_status,
        p_stop_id,
        v_uid,
        v_old_alloc.id
    ) RETURNING id INTO v_new_allocation_id;

    UPDATE public.passenger_allocations
       SET relocated_to_allocation_id = v_new_allocation_id
     WHERE id = v_old_alloc.id;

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
        'RELOCATE_PASSENGER',
        'passenger_allocations',
        v_new_allocation_id,
        pg_catalog.jsonb_build_object(
            'allocation_id', v_old_alloc.id,
            'vehicle_id', v_source_vehicle_id
        ),
        pg_catalog.jsonb_build_object(
            'allocation_id', v_new_allocation_id,
            'vehicle_id', p_target_vehicle_id,
            'position', v_next_position,
            'stop_id', p_stop_id
        ),
        pg_catalog.jsonb_build_object(
            'passenger_name', v_passenger_name,
            'source_vehicle_name', v_source_vehicle_name,
            'target_vehicle_name', v_target_vehicle_name
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'new_allocation_id', v_new_allocation_id,
        'position', v_next_position
    );
END;
$$;

-- Keep E.1A ACLs until the operational hardening and client integration are validated.
REVOKE ALL ON FUNCTION public.allocate_passenger(uuid,uuid,uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.relocate_passenger(uuid,uuid,uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.allocate_passenger(uuid,uuid,uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.relocate_passenger(uuid,uuid,uuid) TO service_role;
