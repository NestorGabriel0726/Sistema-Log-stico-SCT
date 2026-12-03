-- =====================================================================
-- Etapa D.3 — Hardening da RPC `public.assign_vehicle_staff` e
-- integridade da designação operacional de Capitão e Ajudante
--
-- Objetivos:
-- 1. Corrigir e blindar o contrato baseado em `public.people.id`,
--    exigindo que a pessoa exista, pertença à congregação do evento e
--    esteja vinculada e ATIVA em `public.event_passengers` no evento.
-- 2. Bloquear designações em eventos ARCHIVED/COMPLETED e em veículos
--    inexistentes, inativos ou de outro evento.
-- 3. Aplicar autorização estrita (Admin, Coordenador, `manage_event_staff`
--    ou permissão granular específica `designate_captain`/`designate_helper`
--    conforme a função alterada), sem conceder permissões administrativas
--    e sem alterar `event_staff` ou `access_assignments`.
-- 4. Garantir atomicidade com locks transacionais ordenados (`FOR UPDATE`),
--    índices únicos parciais por evento e registro de auditoria completo.
-- =====================================================================

-- 1. Garantias estruturais contra duplicidade e conflito no mesmo veículo/evento
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint
        WHERE conname = 'chk_vehicles_captain_not_same_as_helper'
          AND conrelid = 'public.vehicles'::regclass
    ) THEN
        ALTER TABLE public.vehicles
            ADD CONSTRAINT chk_vehicles_captain_not_same_as_helper
            CHECK (
                operational_captain_person_id IS NULL
                OR operational_helper_person_id IS NULL
                OR operational_captain_person_id <> operational_helper_person_id
            );
    END IF;
END;
$$;

CREATE UNIQUE INDEX IF NOT EXISTS uq_vehicles_event_operational_captain
    ON public.vehicles (event_id, operational_captain_person_id)
    WHERE operational_captain_person_id IS NOT NULL
      AND status = 'ACTIVE'::public.vehicle_status;

CREATE UNIQUE INDEX IF NOT EXISTS uq_vehicles_event_operational_helper
    ON public.vehicles (event_id, operational_helper_person_id)
    WHERE operational_helper_person_id IS NOT NULL
      AND status = 'ACTIVE'::public.vehicle_status;

-- 2. RPC endurecida preservando assinatura canônica de 6 UUIDs
CREATE OR REPLACE FUNCTION public.assign_vehicle_staff(
    p_event_id UUID,
    p_vehicle_id UUID,
    p_captain_user_id UUID DEFAULT NULL,
    p_helper_user_id UUID DEFAULT NULL,
    p_captain_person_id UUID DEFAULT NULL,
    p_helper_person_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_event public.events%ROWTYPE;
    v_veh public.vehicles%ROWTYPE;
    v_is_admin BOOLEAN := false;
    v_is_coord BOOLEAN := false;
    v_can_manage_staff BOOLEAN := false;
    v_can_designate_captain BOOLEAN := false;
    v_can_designate_helper BOOLEAN := false;
    v_actor_role TEXT;
    v_person RECORD;
    v_ep RECORD;
    v_cap_name TEXT;
    v_help_name TEXT;
    v_now TIMESTAMPTZ := pg_catalog.now();
BEGIN
    -- 1. Autenticação obrigatória
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- 2. Bloquear evento para serialização e validar existência/status
    SELECT *
    INTO v_event
    FROM public.events
    WHERE id = p_event_id
    FOR UPDATE;

    IF v_event.id IS NULL THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    IF v_event.status IN (
        'ARCHIVED'::public.event_status,
        'COMPLETED'::public.event_status
    ) THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
    END IF;

    -- 3. Autorização (Admin, Coordenador ou permissão operacional explícita)
    v_is_admin := public.is_environment_admin(v_event.congregation_id);
    v_is_coord := public.is_event_coordinator(p_event_id);
    v_can_manage_staff := public.has_event_permission(p_event_id, 'manage_event_staff');
    v_can_designate_captain := public.has_event_permission(p_event_id, 'designate_captain');
    v_can_designate_helper := public.has_event_permission(p_event_id, 'designate_helper');

    IF NOT (
        v_is_admin
        OR v_is_coord
        OR v_can_manage_staff
        OR v_can_designate_captain
        OR v_can_designate_helper
    ) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- 4. Lock ordenado de todos os veículos do evento para evitar concorrência/duplicidade
    PERFORM 1
    FROM public.vehicles
    WHERE event_id = p_event_id
    ORDER BY id
    FOR UPDATE;

    SELECT *
    INTO v_veh
    FROM public.vehicles
    WHERE id = p_vehicle_id;

    IF v_veh.id IS NULL THEN
        RAISE EXCEPTION 'VEHICLE_NOT_FOUND';
    END IF;

    IF v_veh.event_id <> p_event_id THEN
        RAISE EXCEPTION 'VEHICLE_DOES_NOT_BELONG_TO_EVENT';
    END IF;

    IF v_veh.status <> 'ACTIVE'::public.vehicle_status THEN
        RAISE EXCEPTION 'VEHICLE_INACTIVE';
    END IF;

    -- Permissão granular por função efetivamente alterada
    IF NOT (v_is_admin OR v_is_coord OR v_can_manage_staff) THEN
        IF p_captain_person_id IS DISTINCT FROM v_veh.operational_captain_person_id
           AND NOT v_can_designate_captain THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;

        IF p_helper_person_id IS DISTINCT FROM v_veh.operational_helper_person_id
           AND NOT v_can_designate_helper THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
    END IF;

    -- 5. Contrato estrito: exige people.id explícito; user_id não concede autorização
    IF p_captain_user_id IS NOT NULL AND p_captain_person_id IS NULL THEN
        RAISE EXCEPTION 'OPERATIONAL_DESIGNATION_REQUIRES_PERSON';
    END IF;

    IF p_helper_user_id IS NOT NULL AND p_helper_person_id IS NULL THEN
        RAISE EXCEPTION 'OPERATIONAL_DESIGNATION_REQUIRES_PERSON';
    END IF;

    IF p_captain_person_id IS NOT NULL
       AND p_helper_person_id IS NOT NULL
       AND p_captain_person_id = p_helper_person_id THEN
        RAISE EXCEPTION 'SAME_USER_CANNOT_BE_CAPTAIN_AND_HELPER';
    END IF;

    -- 6. Validar Capitão via public.people + congregação + event_passengers ATIVO no evento
    IF p_captain_person_id IS NOT NULL THEN
        SELECT p.id, p.congregation_id, p.full_name
        INTO v_person
        FROM public.people AS p
        WHERE p.id = p_captain_person_id;

        IF v_person.id IS NULL THEN
            RAISE EXCEPTION 'PERSON_NOT_FOUND';
        END IF;

        IF v_person.congregation_id <> v_event.congregation_id THEN
            RAISE EXCEPTION 'PERSON_DOES_NOT_BELONG_TO_CONGREGATION';
        END IF;

        SELECT ep.id, ep.status, ep.full_name_snapshot
        INTO v_ep
        FROM public.event_passengers AS ep
        WHERE ep.event_id = p_event_id
          AND ep.person_id = p_captain_person_id;

        IF v_ep.id IS NULL THEN
            RAISE EXCEPTION 'PERSON_NOT_IN_EVENT';
        END IF;

        IF v_ep.status <> 'ACTIVE'::public.passenger_status THEN
            RAISE EXCEPTION 'PERSON_INACTIVE_IN_EVENT';
        END IF;

        v_cap_name := COALESCE(
            NULLIF(pg_catalog.btrim(v_ep.full_name_snapshot), ''),
            v_person.full_name
        );
    END IF;

    -- 7. Validar Ajudante via public.people + congregação + event_passengers ATIVO no evento
    IF p_helper_person_id IS NOT NULL THEN
        SELECT p.id, p.congregation_id, p.full_name
        INTO v_person
        FROM public.people AS p
        WHERE p.id = p_helper_person_id;

        IF v_person.id IS NULL THEN
            RAISE EXCEPTION 'PERSON_NOT_FOUND';
        END IF;

        IF v_person.congregation_id <> v_event.congregation_id THEN
            RAISE EXCEPTION 'PERSON_DOES_NOT_BELONG_TO_CONGREGATION';
        END IF;

        SELECT ep.id, ep.status, ep.full_name_snapshot
        INTO v_ep
        FROM public.event_passengers AS ep
        WHERE ep.event_id = p_event_id
          AND ep.person_id = p_helper_person_id;

        IF v_ep.id IS NULL THEN
            RAISE EXCEPTION 'PERSON_NOT_IN_EVENT';
        END IF;

        IF v_ep.status <> 'ACTIVE'::public.passenger_status THEN
            RAISE EXCEPTION 'PERSON_INACTIVE_IN_EVENT';
        END IF;

        v_help_name := COALESCE(
            NULLIF(pg_catalog.btrim(v_ep.full_name_snapshot), ''),
            v_person.full_name
        );
    END IF;

    -- 8. Remover designações anteriores conflitantes da(s) mesma(s) pessoa(s) em outros veículos do evento
    IF p_captain_person_id IS NOT NULL THEN
        UPDATE public.vehicles
        SET operational_captain_person_id = NULL,
            operational_captain_name = NULL,
            updated_at = v_now
        WHERE event_id = p_event_id
          AND id <> p_vehicle_id
          AND operational_captain_person_id = p_captain_person_id;

        UPDATE public.vehicles
        SET operational_helper_person_id = NULL,
            operational_helper_name = NULL,
            updated_at = v_now
        WHERE event_id = p_event_id
          AND id <> p_vehicle_id
          AND operational_helper_person_id = p_captain_person_id;
    END IF;

    IF p_helper_person_id IS NOT NULL THEN
        UPDATE public.vehicles
        SET operational_helper_person_id = NULL,
            operational_helper_name = NULL,
            updated_at = v_now
        WHERE event_id = p_event_id
          AND id <> p_vehicle_id
          AND operational_helper_person_id = p_helper_person_id;

        UPDATE public.vehicles
        SET operational_captain_person_id = NULL,
            operational_captain_name = NULL,
            updated_at = v_now
        WHERE event_id = p_event_id
          AND id <> p_vehicle_id
          AND operational_captain_person_id = p_helper_person_id;
    END IF;

    -- 9. Atualizar designação operacional no veículo alvo (NÃO cria event_staff nem altera access_assignments)
    UPDATE public.vehicles
    SET operational_captain_person_id = p_captain_person_id,
        operational_captain_name = v_cap_name,
        operational_helper_person_id = p_helper_person_id,
        operational_helper_name = v_help_name,
        updated_at = v_now
    WHERE id = p_vehicle_id;

    -- 10. Auditoria completa
    v_actor_role := CASE
        WHEN v_is_admin THEN 'ADMIN'
        WHEN v_is_coord THEN 'COORDINATOR'
        ELSE 'COORDINATOR_HELPER'
    END;

    INSERT INTO public.audit_logs (
        event_id,
        actor_user_id,
        actor_role,
        action,
        entity_type,
        entity_id,
        before_data,
        after_data
    ) VALUES (
        p_event_id,
        v_uid,
        v_actor_role,
        'ASSIGN_VEHICLE_OPERATIONAL_STAFF',
        'vehicles',
        p_vehicle_id,
        pg_catalog.jsonb_build_object(
            'operational_captain_person_id', v_veh.operational_captain_person_id,
            'operational_captain_name', v_veh.operational_captain_name,
            'operational_helper_person_id', v_veh.operational_helper_person_id,
            'operational_helper_name', v_veh.operational_helper_name
        ),
        pg_catalog.jsonb_build_object(
            'operational_captain_person_id', p_captain_person_id,
            'operational_captain_name', v_cap_name,
            'operational_helper_person_id', p_helper_person_id,
            'operational_helper_name', v_help_name,
            'access_granted', false,
            'event_staff_created', false
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'vehicle_id', p_vehicle_id,
        'operational_captain_person_id', p_captain_person_id,
        'operational_helper_person_id', p_helper_person_id,
        'access_granted', false,
        'event_staff_created', false
    );
END;
$$;

REVOKE ALL ON FUNCTION public.assign_vehicle_staff(UUID, UUID, UUID, UUID, UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.assign_vehicle_staff(UUID, UUID, UUID, UUID, UUID, UUID) TO authenticated;
