-- =====================================================================
-- Etapa E.1A — Hardening SQL de alocações e realocações
--
-- Objetivo:
-- 1. Corrigir public.allocate_passenger:
--    - Rejeitar passageiros CANCELLED (PASSENGER_INACTIVE).
--    - Validar correspondência entre event_days.event_id,
--      event_passengers.event_id e vehicles.event_id.
--    - Preservar capacidade por dia excluindo COLO (passenger_occupies_seat).
--    - Adquirir locks em ordem determinística:
--      events (FOR SHARE) -> vehicles (FOR UPDATE) ->
--      event_passengers (FOR UPDATE) -> passenger_days (FOR UPDATE).
-- 2. Corrigir public.relocate_passenger:
--    - Bloquear eventos ARCHIVED e COMPLETED (EVENT_NOT_ACCEPTING_OPERATIONS).
--    - Bloquear passageiros CANCELLED (PASSENGER_INACTIVE).
--    - Validar correspondência cruzada entre evento, passageiro, dia e veículo.
--    - Adquirir locks em ordem determinística:
--      events (FOR SHARE) -> vehicles (FOR UPDATE em ordem de UUID) ->
--      event_passengers (FOR UPDATE) -> passenger_days (FOR UPDATE) ->
--      passenger_allocations (FOR UPDATE), com revalidação pós-lock.
--    - Preservar alocação original em caso de falha (atomicidade transacional).
--    - Autorização explícita fail-closed.
-- 3. Corrigir public.upsert_vehicle_with_stops:
--    - Contar apenas assentos ocupados (passenger_occupies_seat(ep.category))
--      na validação CAPACITY_LESS_THAN_OCCUPANCY (COLO não ocupa assento).
-- 4. Adicionar trigger BEFORE INSERT OR UPDATE em public.passenger_allocations
--    validando coerência de evento (passenger, day, vehicle) e de parada
--    (stop_id pertence a vehicle_id).
-- 5. Proteção financeira obrigatória (Etapa G):
--    - Revogar EXECUTE de PUBLIC, anon e authenticated em allocate_passenger
--      e relocate_passenger até a implementação do gate financeiro remoto,
--      preservando EXECUTE para postgres e service_role.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Trigger de integridade em public.passenger_allocations
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.trg_validate_passenger_allocation_integrity()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_passenger_id UUID;
    v_event_day_id UUID;
    v_passenger_event_id UUID;
    v_day_event_id UUID;
    v_vehicle_event_id UUID;
    v_stop_vehicle_id UUID;
BEGIN
    IF TG_OP = 'UPDATE'
       AND NEW.passenger_day_id IS NOT DISTINCT FROM OLD.passenger_day_id
       AND NEW.vehicle_id IS NOT DISTINCT FROM OLD.vehicle_id
       AND NEW.stop_id IS NOT DISTINCT FROM OLD.stop_id THEN
        RETURN NEW;
    END IF;

    IF NEW.passenger_day_id IS NULL THEN
        RAISE EXCEPTION USING
            ERRCODE = '23503',
            MESSAGE = 'PASSENGER_DAY_NOT_FOUND: Passenger day is required for allocation.';
    END IF;

    SELECT pd.event_passenger_id, pd.event_day_id
      INTO v_passenger_id, v_event_day_id
      FROM public.passenger_days AS pd
     WHERE pd.id = NEW.passenger_day_id;

    IF NOT FOUND OR v_passenger_id IS NULL OR v_event_day_id IS NULL THEN
        RAISE EXCEPTION USING
            ERRCODE = '23503',
            MESSAGE = 'PASSENGER_DAY_NOT_FOUND: Passenger day does not exist.';
    END IF;

    SELECT ep.event_id
      INTO v_passenger_event_id
      FROM public.event_passengers AS ep
     WHERE ep.id = v_passenger_id;

    IF NOT FOUND OR v_passenger_event_id IS NULL THEN
        RAISE EXCEPTION USING
            ERRCODE = '23503',
            MESSAGE = 'PASSENGER_NOT_FOUND: Event passenger does not exist.';
    END IF;

    SELECT ed.event_id
      INTO v_day_event_id
      FROM public.event_days AS ed
     WHERE ed.id = v_event_day_id;

    IF NOT FOUND OR v_day_event_id IS NULL THEN
        RAISE EXCEPTION USING
            ERRCODE = '23503',
            MESSAGE = 'EVENT_DAY_NOT_FOUND: Event day does not exist.';
    END IF;

    IF v_day_event_id IS DISTINCT FROM v_passenger_event_id THEN
        RAISE EXCEPTION USING
            ERRCODE = '23514',
            MESSAGE = 'ALLOCATION_DAY_EVENT_MISMATCH: Passenger day does not belong to passenger event.';
    END IF;

    IF NEW.vehicle_id IS NULL THEN
        RAISE EXCEPTION USING
            ERRCODE = '23503',
            MESSAGE = 'VEHICLE_NOT_FOUND: Vehicle is required for allocation.';
    END IF;

    SELECT v.event_id
      INTO v_vehicle_event_id
      FROM public.vehicles AS v
     WHERE v.id = NEW.vehicle_id;

    IF NOT FOUND OR v_vehicle_event_id IS NULL THEN
        RAISE EXCEPTION USING
            ERRCODE = '23503',
            MESSAGE = 'VEHICLE_NOT_FOUND: Vehicle does not exist.';
    END IF;

    IF v_vehicle_event_id IS DISTINCT FROM v_passenger_event_id
       OR v_vehicle_event_id IS DISTINCT FROM v_day_event_id THEN
        RAISE EXCEPTION USING
            ERRCODE = '23514',
            MESSAGE = 'ALLOCATION_VEHICLE_EVENT_MISMATCH: Vehicle does not belong to allocation event.';
    END IF;

    IF NEW.stop_id IS NOT NULL THEN
        SELECT vs.vehicle_id
          INTO v_stop_vehicle_id
          FROM public.vehicle_stops AS vs
         WHERE vs.id = NEW.stop_id;

        IF NOT FOUND OR v_stop_vehicle_id IS NULL THEN
            RAISE EXCEPTION USING
                ERRCODE = '23503',
                MESSAGE = 'STOP_NOT_FOUND: Stop does not exist.';
        END IF;

        IF v_stop_vehicle_id IS DISTINCT FROM NEW.vehicle_id THEN
            RAISE EXCEPTION USING
                ERRCODE = '23514',
                MESSAGE = 'STOP_NOT_FOUND_FOR_VEHICLE: Stop does not belong to allocation vehicle.';
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.trg_validate_passenger_allocation_integrity() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.trg_validate_passenger_allocation_integrity() FROM anon;
REVOKE ALL ON FUNCTION public.trg_validate_passenger_allocation_integrity() FROM authenticated;

DROP TRIGGER IF EXISTS trg_passenger_allocations_validate_integrity ON public.passenger_allocations;
CREATE TRIGGER trg_passenger_allocations_validate_integrity
    BEFORE INSERT OR UPDATE OF passenger_day_id, vehicle_id, stop_id
    ON public.passenger_allocations
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_validate_passenger_allocation_integrity();

COMMENT ON FUNCTION public.trg_validate_passenger_allocation_integrity() IS
    'Valida em INSERT/UPDATE que passenger_days, event_passengers, event_days e vehicles pertencem ao mesmo evento e que stop_id, quando preenchido, pertence ao veículo da alocação.';

-- ---------------------------------------------------------------------
-- 2. Corrigir public.allocate_passenger
-- ---------------------------------------------------------------------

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

-- ---------------------------------------------------------------------
-- 3. Corrigir public.relocate_passenger
-- ---------------------------------------------------------------------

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

-- ---------------------------------------------------------------------
-- 4. Corrigir contagem de assentos (excluindo COLO) em upsert_vehicle_with_stops
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.upsert_vehicle_with_stops(
    p_vehicle_id UUID,
    p_event_id UUID,
    p_name TEXT,
    p_type public.vehicle_type,
    p_physical_capacity INTEGER,
    p_local_capacity INTEGER,
    p_stops JSONB DEFAULT '[]'::JSONB,
    p_reassign_stops JSONB DEFAULT '{}'::JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_event public.events%ROWTYPE;
    v_existing_veh public.vehicles%ROWTYPE;
    v_vehicle_id UUID := p_vehicle_id;
    v_is_create BOOLEAN := (p_vehicle_id IS NULL);
    v_is_admin BOOLEAN := false;
    v_is_coordinator BOOLEAN := false;
    v_actor_role TEXT;
    v_trimmed_name TEXT;
    v_stops_json JSONB;
    v_reassign_json JSONB;
    v_stop JSONB;
    v_stop_name TEXT;
    v_stop_seq INTEGER;
    v_stop_id UUID;
    v_old_stop_key TEXT;
    v_old_stop_id UUID;
    v_new_stop_text TEXT;
    v_new_stop_id UUID;
    v_kept_stop_ids UUID[] := ARRAY[]::UUID[];
    v_max_occupancy INTEGER := 0;
    v_blocked_count INTEGER := 0;
    v_historical_stop_refs INTEGER := 0;
    v_before_stops JSONB;
    v_after_stops JSONB;
    v_before_data JSONB := NULL;
    v_after_data JSONB;
    v_now TIMESTAMPTZ := pg_catalog.now();
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_event_id IS NULL THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    SELECT *
      INTO v_event
      FROM public.events AS e
     WHERE e.id = p_event_id
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    v_is_admin := public.is_environment_admin(v_event.congregation_id);
    v_is_coordinator := public.is_event_coordinator(p_event_id);

    IF v_is_create THEN
        IF NOT (
            v_is_admin
            OR v_is_coordinator
            OR public.has_event_permission(p_event_id, 'create_vehicles')
        ) THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
    ELSE
        IF NOT (
            v_is_admin
            OR v_is_coordinator
            OR public.has_event_permission(p_event_id, 'manage_vehicles')
        ) THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
    END IF;

    IF v_event.status IN (
        'ARCHIVED'::public.event_status,
        'COMPLETED'::public.event_status
    ) THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
    END IF;

    v_trimmed_name := pg_catalog.btrim(COALESCE(p_name, ''));
    IF v_trimmed_name = '' THEN
        RAISE EXCEPTION 'INVALID_VEHICLE_NAME';
    END IF;

    IF p_type IS NULL THEN
        RAISE EXCEPTION 'INVALID_VEHICLE_TYPE';
    END IF;

    IF p_physical_capacity IS NULL
       OR p_local_capacity IS NULL
       OR p_local_capacity <= 0
       OR p_local_capacity > p_physical_capacity THEN
        RAISE EXCEPTION 'INVALID_CAPACITY';
    END IF;

    v_stops_json := COALESCE(p_stops, '[]'::JSONB);
    IF pg_catalog.jsonb_typeof(v_stops_json) <> 'array' THEN
        RAISE EXCEPTION 'INVALID_STOPS_PAYLOAD';
    END IF;

    v_reassign_json := COALESCE(p_reassign_stops, '{}'::JSONB);
    IF pg_catalog.jsonb_typeof(v_reassign_json) <> 'object' THEN
        RAISE EXCEPTION 'INVALID_REASSIGN_STOPS_PAYLOAD';
    END IF;

    FOR v_stop IN SELECT * FROM pg_catalog.jsonb_array_elements(v_stops_json) LOOP
        IF pg_catalog.jsonb_typeof(v_stop) <> 'object' THEN
            RAISE EXCEPTION 'INVALID_STOPS_PAYLOAD';
        END IF;

        v_stop_name := pg_catalog.btrim(COALESCE(v_stop->>'name', ''));
        IF v_stop_name = '' THEN
            RAISE EXCEPTION 'INVALID_STOP_NAME';
        END IF;

        BEGIN
            v_stop_seq := (v_stop->>'sequence')::INTEGER;
        EXCEPTION WHEN OTHERS THEN
            RAISE EXCEPTION 'INVALID_STOP_SEQUENCE';
        END;

        IF v_stop_seq IS NULL OR v_stop_seq <= 0 THEN
            RAISE EXCEPTION 'INVALID_STOP_SEQUENCE';
        END IF;
    END LOOP;

    IF NOT v_is_create THEN
        SELECT *
          INTO v_existing_veh
          FROM public.vehicles AS v
         WHERE v.id = v_vehicle_id
         FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'VEHICLE_NOT_FOUND';
        END IF;

        IF v_existing_veh.event_id <> p_event_id THEN
            RAISE EXCEPTION 'VEHICLE_DOES_NOT_BELONG_TO_EVENT';
        END IF;

        SELECT COALESCE(
            pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'id', s.id,
                    'name', s.name,
                    'reference', s.reference,
                    'sequence', s.sequence
                )
                ORDER BY s.sequence, s.id
            ),
            '[]'::JSONB
        )
          INTO v_before_stops
          FROM public.vehicle_stops AS s
         WHERE s.vehicle_id = v_vehicle_id;

        v_before_data := pg_catalog.jsonb_build_object(
            'id', v_existing_veh.id,
            'event_id', v_existing_veh.event_id,
            'name', v_existing_veh.name,
            'type', v_existing_veh.type::TEXT,
            'physical_capacity', v_existing_veh.physical_capacity,
            'local_capacity', v_existing_veh.local_capacity,
            'status', v_existing_veh.status::TEXT,
            'stops_count', pg_catalog.jsonb_array_length(v_before_stops),
            'stops', v_before_stops
        );

        -- Proteção: impedir reduzir a capacidade local abaixo dos assentos ocupados
        -- por dia (COLO não ocupa assento, conforme public.passenger_occupies_seat).
        SELECT COALESCE(pg_catalog.max(occ), 0)::INTEGER
          INTO v_max_occupancy
          FROM (
              SELECT pg_catalog.count(*)::INTEGER AS occ
                FROM public.passenger_allocations AS pa
                JOIN public.passenger_days AS pd ON pd.id = pa.passenger_day_id
                JOIN public.event_passengers AS ep ON ep.id = pd.event_passenger_id
               WHERE pa.vehicle_id = v_vehicle_id
                 AND pa.status = 'ACTIVE'::public.allocation_status
                 AND public.passenger_occupies_seat(ep.category)
               GROUP BY pd.event_day_id
          ) AS sub;

        IF p_local_capacity < v_max_occupancy THEN
            RAISE EXCEPTION 'CAPACITY_LESS_THAN_OCCUPANCY';
        END IF;

        UPDATE public.vehicles
           SET name = v_trimmed_name,
               type = p_type,
               physical_capacity = p_physical_capacity,
               local_capacity = p_local_capacity,
               updated_at = v_now
         WHERE id = v_vehicle_id;
    ELSE
        INSERT INTO public.vehicles (
            event_id,
            type,
            name,
            physical_capacity,
            local_capacity,
            status,
            created_by
        ) VALUES (
            p_event_id,
            p_type,
            v_trimmed_name,
            p_physical_capacity,
            p_local_capacity,
            'ACTIVE'::public.vehicle_status,
            v_uid
        ) RETURNING id INTO v_vehicle_id;
    END IF;

    FOR v_old_stop_key, v_new_stop_text IN
        SELECT * FROM pg_catalog.jsonb_each_text(v_reassign_json)
    LOOP
        BEGIN
            v_old_stop_id := v_old_stop_key::UUID;
        EXCEPTION WHEN OTHERS THEN
            RAISE EXCEPTION 'OLD_STOP_DOES_NOT_BELONG_TO_VEHICLE';
        END;

        BEGIN
            v_new_stop_id := v_new_stop_text::UUID;
        EXCEPTION WHEN OTHERS THEN
            RAISE EXCEPTION 'NEW_STOP_DOES_NOT_BELONG_TO_VEHICLE';
        END;

        IF NOT EXISTS (
            SELECT 1
              FROM public.vehicle_stops AS s
             WHERE s.id = v_old_stop_id
               AND s.vehicle_id = v_vehicle_id
        ) THEN
            RAISE EXCEPTION 'OLD_STOP_DOES_NOT_BELONG_TO_VEHICLE';
        END IF;

        IF NOT EXISTS (
            SELECT 1
              FROM public.vehicle_stops AS s
             WHERE s.id = v_new_stop_id
               AND s.vehicle_id = v_vehicle_id
        ) THEN
            RAISE EXCEPTION 'NEW_STOP_DOES_NOT_BELONG_TO_VEHICLE';
        END IF;

        UPDATE public.passenger_allocations
           SET stop_id = v_new_stop_id
         WHERE stop_id = v_old_stop_id
           AND vehicle_id = v_vehicle_id
           AND status = 'ACTIVE'::public.allocation_status;
    END LOOP;

    FOR v_stop IN SELECT * FROM pg_catalog.jsonb_array_elements(v_stops_json) LOOP
        v_stop_id := NULL;
        IF v_stop->>'id' IS NOT NULL AND v_stop->>'id' <> '' THEN
            BEGIN
                v_stop_id := (v_stop->>'id')::UUID;
            EXCEPTION WHEN OTHERS THEN
                v_stop_id := NULL;
            END;
        END IF;

        IF v_stop_id IS NOT NULL
           AND EXISTS (
               SELECT 1
                 FROM public.vehicle_stops AS s
                WHERE s.id = v_stop_id
                  AND s.vehicle_id = v_vehicle_id
           ) THEN
            UPDATE public.vehicle_stops
               SET name = pg_catalog.btrim(v_stop->>'name'),
                   reference = NULLIF(pg_catalog.btrim(COALESCE(v_stop->>'reference', '')), ''),
                   sequence = (v_stop->>'sequence')::INTEGER,
                   updated_at = v_now
             WHERE id = v_stop_id;

            v_kept_stop_ids := pg_catalog.array_append(v_kept_stop_ids, v_stop_id);
        ELSE
            INSERT INTO public.vehicle_stops (
                vehicle_id,
                name,
                reference,
                sequence
            ) VALUES (
                v_vehicle_id,
                pg_catalog.btrim(v_stop->>'name'),
                NULLIF(pg_catalog.btrim(COALESCE(v_stop->>'reference', '')), ''),
                (v_stop->>'sequence')::INTEGER
            ) RETURNING id INTO v_stop_id;

            v_kept_stop_ids := pg_catalog.array_append(v_kept_stop_ids, v_stop_id);
        END IF;
    END LOOP;

    SELECT pg_catalog.count(*)::INTEGER
      INTO v_blocked_count
      FROM public.passenger_allocations AS pa
     WHERE pa.vehicle_id = v_vehicle_id
       AND pa.status = 'ACTIVE'::public.allocation_status
       AND pa.stop_id IS NOT NULL
       AND NOT (pa.stop_id = ANY(v_kept_stop_ids));

    IF v_blocked_count > 0 THEN
        RAISE EXCEPTION 'STOP_HAS_PASSENGERS';
    END IF;

    SELECT pg_catalog.count(*)::INTEGER
      INTO v_historical_stop_refs
      FROM public.passenger_allocations AS pa
     WHERE pa.vehicle_id = v_vehicle_id
       AND pa.status <> 'ACTIVE'::public.allocation_status
       AND pa.stop_id IS NOT NULL
       AND NOT (pa.stop_id = ANY(v_kept_stop_ids));

    IF v_historical_stop_refs > 0 THEN
        RAISE EXCEPTION 'STOP_HAS_PASSENGERS';
    END IF;

    PERFORM pg_catalog.set_config('sct.allow_vehicle_stop_delete', 'true', true);
    DELETE FROM public.vehicle_stops
     WHERE vehicle_id = v_vehicle_id
       AND NOT (id = ANY(v_kept_stop_ids));
    PERFORM pg_catalog.set_config('sct.allow_vehicle_stop_delete', 'false', true);

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'id', s.id,
                'name', s.name,
                'reference', s.reference,
                'sequence', s.sequence
            )
            ORDER BY s.sequence, s.id
        ),
        '[]'::JSONB
    )
      INTO v_after_stops
      FROM public.vehicle_stops AS s
     WHERE s.vehicle_id = v_vehicle_id;

    v_after_data := pg_catalog.jsonb_build_object(
        'id', v_vehicle_id,
        'event_id', p_event_id,
        'name', v_trimmed_name,
        'type', p_type::TEXT,
        'physical_capacity', p_physical_capacity,
        'local_capacity', p_local_capacity,
        'status', COALESCE(v_existing_veh.status::TEXT, 'ACTIVE'),
        'stops_count', pg_catalog.jsonb_array_length(v_after_stops),
        'stops', v_after_stops
    );

    v_actor_role := CASE
        WHEN v_is_admin THEN 'ADMIN'
        WHEN v_is_coordinator THEN 'COORDINATOR'
        ELSE 'COORDINATOR_HELPER'
    END;

    INSERT INTO public.audit_logs (
        congregation_id,
        event_id,
        actor_user_id,
        actor_role,
        action,
        entity_type,
        entity_id,
        before_data,
        after_data,
        metadata
    ) VALUES (
        v_event.congregation_id,
        p_event_id,
        v_uid,
        v_actor_role,
        CASE WHEN v_is_create THEN 'CREATE_VEHICLE' ELSE 'UPDATE_VEHICLE' END,
        'vehicles',
        v_vehicle_id,
        v_before_data,
        v_after_data,
        pg_catalog.jsonb_build_object(
            'operation', CASE WHEN v_is_create THEN 'CREATE' ELSE 'UPDATE' END
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'vehicle_id', v_vehicle_id
    );
END;
$$;

-- ---------------------------------------------------------------------
-- 5. Proteção financeira obrigatória (Etapa G):
--    Impedir execução direta por PUBLIC, anon e authenticated em
--    allocate_passenger e relocate_passenger até a implementação do
--    gate financeiro remoto por passageiro/dia.
--    Preserva EXECUTE para postgres (owner) e service_role.
-- ---------------------------------------------------------------------

REVOKE ALL ON FUNCTION public.allocate_passenger(UUID, UUID, UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.allocate_passenger(UUID, UUID, UUID) FROM anon;
REVOKE ALL ON FUNCTION public.allocate_passenger(UUID, UUID, UUID) FROM authenticated;
GRANT EXECUTE ON FUNCTION public.allocate_passenger(UUID, UUID, UUID) TO service_role;

REVOKE ALL ON FUNCTION public.relocate_passenger(UUID, UUID, UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.relocate_passenger(UUID, UUID, UUID) FROM anon;
REVOKE ALL ON FUNCTION public.relocate_passenger(UUID, UUID, UUID) FROM authenticated;
GRANT EXECUTE ON FUNCTION public.relocate_passenger(UUID, UUID, UUID) TO service_role;
