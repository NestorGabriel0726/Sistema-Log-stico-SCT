-- =====================================================================
-- SISTEMA DE GESTÃO LOGÍSTICA DE TRANSPORTE PARA ASSEMBLEIAS E CONGRESSOS
-- MIGRATION 20261203130000_align_passenger_days_and_desist_rpcs.sql
-- FASE B.2.5: Alinhamento de permissões e integridade operacional
--
-- Escopo estrito (sem alterar migrations anteriores nem outras RPCs):
-- 1. public.replace_passenger_days(UUID, UUID[]):
--    - Substituir permissão legada 'manage_passengers' por 'edit_passages',
--      preservando privilégios administrativos e de coordenação;
--    - Preservar pertencimento do passageiro e de todos os dias ao evento;
--    - Impedir remoção total dos dias do passageiro;
--    - Bloquear remoção de dias com alocações ou check-ins;
--    - Validar integridade de COLO (próprio e dependentes quando o
--      responsável tem seus dias alterados) com erros explícitos;
--    - Não alterar cálculos financeiros, idade ou valor esperado.
-- 2. public.mark_passenger_desisted(UUID, TEXT):
--    - Substituir permissão legada 'edit_passenger_list' pela permissão
--      canônica 'allocate_passengers' para Ajudante do Coordenador,
--      preservando acesso administrativo e de coordenação;
--    - Validar escopo de veículo fail-closed para BUS_CAPTAIN e
--      CAPTAIN_HELPER via access_assignment_vehicles +
--      public.can_operate_vehicle_check;
--    - Validar integridade entre alocação, passageiro, dia, veículo e evento;
--    - Preservar integralmente dias, passagem, pagamentos, valor esperado
--      e independência entre check-ins de ida e volta.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. public.replace_passenger_days(UUID, UUID[])
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.replace_passenger_days(
    p_event_passenger_id UUID,
    p_day_ids UUID[]
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_passenger public.event_passengers%ROWTYPE;
    v_congregation_id UUID;
    v_event_status public.event_status;
    v_event_start_date DATE;
    v_min_paying_age INTEGER;
    v_passage_id UUID;
    v_unique_day_ids UUID[];
    v_valid_days_count INTEGER;
    v_blocked_count INTEGER;
    v_day_id UUID;
    v_resp public.event_passengers%ROWTYPE;
    v_dep_colo RECORD;
    v_caller_role TEXT;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_event_passenger_id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_NOT_FOUND';
    END IF;

    IF p_day_ids IS NULL
       OR pg_catalog.array_length(p_day_ids, 1) IS NULL
       OR pg_catalog.array_length(p_day_ids, 1) = 0 THEN
        RAISE EXCEPTION 'DAY_IDS_EMPTY';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_catalog.unnest(p_day_ids) AS d(day_id)
        WHERE d.day_id IS NULL
    ) THEN
        RAISE EXCEPTION 'INVALID_EVENT_DAYS';
    END IF;

    SELECT ep.*
    INTO v_passenger
    FROM public.event_passengers ep
    WHERE ep.id = p_event_passenger_id
    FOR UPDATE;

    IF v_passenger.id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_NOT_FOUND';
    END IF;

    SELECT e.congregation_id, e.status, e.start_date, e.minimum_paying_age
    INTO v_congregation_id, v_event_status, v_event_start_date, v_min_paying_age
    FROM public.events e
    WHERE e.id = v_passenger.event_id;

    IF v_congregation_id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_NOT_FOUND';
    END IF;

    -- Autorização canônica: Admin, Coordenador ou permissão 'edit_passages'
    IF NOT public.is_environment_admin(v_congregation_id)
       AND NOT public.is_event_coordinator(v_passenger.event_id)
       AND NOT public.has_event_permission(v_passenger.event_id, 'edit_passages') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF v_passenger.status = 'CANCELLED'::public.passenger_status THEN
        RAISE EXCEPTION 'PASSENGER_INACTIVE';
    END IF;

    IF v_event_status IN ('ARCHIVED'::public.event_status, 'COMPLETED'::public.event_status) THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
    END IF;

    -- Passageiro deve pertencer a uma passagem ativa do mesmo evento
    SELECT pp.passage_id
    INTO v_passage_id
    FROM public.passage_passengers pp
    JOIN public.passages p ON p.id = pp.passage_id
    WHERE pp.event_passenger_id = p_event_passenger_id
      AND p.event_id = v_passenger.event_id
      AND p.status <> 'CANCELLED'::public.passage_status
    LIMIT 1;

    IF v_passage_id IS NULL THEN
        RAISE EXCEPTION 'PASSAGE_NOT_FOUND';
    END IF;

    -- Deduplicar dias preservando validação estrita de pertencimento ao evento
    SELECT pg_catalog.array_agg(DISTINCT d.day_id)
    INTO v_unique_day_ids
    FROM pg_catalog.unnest(p_day_ids) AS d(day_id);

    IF v_unique_day_ids IS NULL
       OR pg_catalog.array_length(v_unique_day_ids, 1) IS NULL
       OR pg_catalog.array_length(v_unique_day_ids, 1) = 0 THEN
        RAISE EXCEPTION 'DAY_IDS_EMPTY';
    END IF;

    SELECT pg_catalog.count(*)
    INTO v_valid_days_count
    FROM public.event_days ed
    WHERE ed.event_id = v_passenger.event_id
      AND ed.id = ANY(v_unique_day_ids);

    IF v_valid_days_count <> pg_catalog.array_length(v_unique_day_ids, 1) THEN
        RAISE EXCEPTION 'INVALID_EVENT_DAYS';
    END IF;

    -- Bloquear remoção de dias com alocações ou check-ins existentes
    SELECT pg_catalog.count(*)
    INTO v_blocked_count
    FROM public.passenger_days pd
    LEFT JOIN public.passenger_allocations pa ON pa.passenger_day_id = pd.id
    LEFT JOIN public.check_ins ci ON ci.passenger_allocation_id = pa.id
    WHERE pd.event_passenger_id = p_event_passenger_id
      AND NOT (pd.event_day_id = ANY(v_unique_day_ids))
      AND (pa.id IS NOT NULL OR ci.id IS NOT NULL);

    IF v_blocked_count > 0 THEN
        RAISE EXCEPTION 'PASSENGER_HAS_OPERATIONAL_HISTORY_ON_REMOVED_DAY';
    END IF;

    -- Integridade de COLO: se o passageiro for COLO, validar responsável e cobertura de dias
    IF v_passenger.category = 'COLO'::public.passenger_category THEN
        IF v_passenger.responsible_passenger_id IS NULL THEN
            RAISE EXCEPTION 'COLO_REQUIRES_RESPONSIBLE';
        END IF;

        IF v_passenger.responsible_passenger_id = v_passenger.id THEN
            RAISE EXCEPTION 'COLO_CANNOT_BE_SELF_RESPONSIBLE';
        END IF;

        SELECT ep.*
        INTO v_resp
        FROM public.event_passengers ep
        WHERE ep.id = v_passenger.responsible_passenger_id
        FOR UPDATE;

        IF v_resp.id IS NULL
           OR v_resp.event_id <> v_passenger.event_id
           OR v_resp.status = 'CANCELLED'::public.passenger_status THEN
            RAISE EXCEPTION 'RESPONSIBLE_NOT_IN_SAME_PASSAGE';
        END IF;

        IF NOT EXISTS (
            SELECT 1
            FROM public.passage_passengers pp
            WHERE pp.passage_id = v_passage_id
              AND pp.event_passenger_id = v_resp.id
        ) THEN
            RAISE EXCEPTION 'RESPONSIBLE_NOT_IN_SAME_PASSAGE';
        END IF;

        IF v_resp.category = 'COLO'::public.passenger_category
           OR NOT public.is_paying_passenger(
               v_resp.category,
               v_resp.birth_date_snapshot,
               v_event_start_date,
               v_min_paying_age
           ) THEN
            RAISE EXCEPTION 'RESPONSIBLE_MUST_BE_PAYING_NON_COLO';
        END IF;

        IF EXISTS (
            SELECT 1
            FROM pg_catalog.unnest(v_unique_day_ids) AS d(day_id)
            WHERE NOT EXISTS (
                SELECT 1
                FROM public.passenger_days rpd
                WHERE rpd.event_passenger_id = v_resp.id
                  AND rpd.event_day_id = d.day_id
            )
        ) THEN
            RAISE EXCEPTION 'RESPONSIBLE_MISSING_COLO_DAYS';
        END IF;
    END IF;

    -- Revalidar todos os COLOs dependentes caso este passageiro seja responsável
    FOR v_dep_colo IN
        SELECT c.id, c.event_id, c.category
        FROM public.event_passengers c
        WHERE c.responsible_passenger_id = p_event_passenger_id
          AND c.status <> 'CANCELLED'::public.passenger_status
        FOR UPDATE
    LOOP
        IF v_dep_colo.event_id <> v_passenger.event_id
           OR NOT EXISTS (
               SELECT 1
               FROM public.passage_passengers pp
               WHERE pp.passage_id = v_passage_id
                 AND pp.event_passenger_id = v_dep_colo.id
           ) THEN
            RAISE EXCEPTION 'RESPONSIBLE_NOT_IN_SAME_PASSAGE';
        END IF;

        IF v_passenger.category = 'COLO'::public.passenger_category
           OR NOT public.is_paying_passenger(
               v_passenger.category,
               v_passenger.birth_date_snapshot,
               v_event_start_date,
               v_min_paying_age
           ) THEN
            RAISE EXCEPTION 'RESPONSIBLE_MUST_BE_PAYING_NON_COLO';
        END IF;

        IF EXISTS (
            SELECT 1
            FROM public.passenger_days cpd
            WHERE cpd.event_passenger_id = v_dep_colo.id
              AND NOT (cpd.event_day_id = ANY(v_unique_day_ids))
        ) THEN
            RAISE EXCEPTION 'RESPONSIBLE_MISSING_COLO_DAYS';
        END IF;
    END LOOP;

    -- Aplicar substituição de dias sem alterar valores financeiros, idade ou passagem
    DELETE FROM public.passenger_days
    WHERE event_passenger_id = p_event_passenger_id
      AND NOT (event_day_id = ANY(v_unique_day_ids));

    FOREACH v_day_id IN ARRAY v_unique_day_ids LOOP
        INSERT INTO public.passenger_days (
            event_passenger_id,
            event_day_id
        ) VALUES (
            p_event_passenger_id,
            v_day_id
        ) ON CONFLICT (event_passenger_id, event_day_id) DO NOTHING;
    END LOOP;

    SELECT r.role::TEXT
    INTO v_caller_role
    FROM public._active_access_roles_for_event(v_passenger.event_id) r
    LIMIT 1;

    IF v_caller_role IS NULL THEN
        IF public.is_environment_admin(v_congregation_id) THEN
            v_caller_role := 'ADMIN';
        ELSE
            SELECT es.role::TEXT
            INTO v_caller_role
            FROM public.event_staff es
            WHERE es.event_id = v_passenger.event_id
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
        after_data
    ) VALUES (
        v_congregation_id,
        v_passenger.event_id,
        v_uid,
        v_caller_role,
        'REPLACE_PASSENGER_DAYS',
        'event_passengers',
        p_event_passenger_id,
        pg_catalog.jsonb_build_object(
            'day_ids', v_unique_day_ids
        )
    );

    RETURN pg_catalog.jsonb_build_object('success', true);
END;
$$;

COMMENT ON FUNCTION public.replace_passenger_days(UUID, UUID[]) IS
    'Fase B.2.5: substitui dias de um passageiro exigindo permissão canônica edit_passages '
    '(ou Admin/Coordenador), bloqueando remoção com alocações/check-ins e preservando '
    'integralmente a consistência de COLO próprio e COLOs dependentes.';

-- ---------------------------------------------------------------------
-- 2. public.mark_passenger_desisted(UUID, TEXT)
-- ---------------------------------------------------------------------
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

    SELECT *
    INTO v_alloc
    FROM public.passenger_allocations
    WHERE id = p_allocation_id
    FOR UPDATE;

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

COMMENT ON FUNCTION public.mark_passenger_desisted(UUID, TEXT) IS
    'Fase B.2.5: registra desistência operacional exigindo Admin/Coordenador, '
    'Ajudante do Coordenador com permissão canônica allocate_passengers, ou '
    'Capitão/Ajudante de Capitão com vínculo ativo ao veículo validado por '
    'can_operate_vehicle_check. Preserva dias, passagem, pagamentos e check-ins.';

-- ---------------------------------------------------------------------
-- 3. Privilégios mínimos explícitos (PUBLIC/anon revogados)
-- ---------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.replace_passenger_days(UUID, UUID[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.mark_passenger_desisted(UUID, TEXT) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.replace_passenger_days(UUID, UUID[]) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.mark_passenger_desisted(UUID, TEXT) TO authenticated, service_role;
