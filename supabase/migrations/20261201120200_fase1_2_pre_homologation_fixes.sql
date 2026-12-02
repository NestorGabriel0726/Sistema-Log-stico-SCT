-- =====================================================================
-- SISTEMA DE GESTÃO LOGÍSTICA DE TRANSPORTE PARA ASSEMBLEIAS E CONGRESSOS
-- MIGRATION 20261201120200_fase1_2_pre_homologation_fixes.sql
-- FASE 1.2: Correções pré-homologação PostgreSQL 17
--
-- Objetivo estritamente corretivo (sem alterar migrations anteriores):
-- 1. public.can_operate_vehicle_check(UUID, UUID, TEXT):
--    corrigir declaração v_role invitation_role -> public.invitation_role
--    sob SET search_path = '' (evita erro de compilação tardia PL/pgSQL
--    "type invitation_role does not exist" em runtime no PostgreSQL 17).
-- 2. public.remove_event_staff(UUID, UUID):
--    corrigir declaração v_role invitation_role -> public.invitation_role
--    sob SET search_path = ''.
-- 3. public.can_view_person(UUID, UUID):
--    corrigir referência divergente p.payer_person_id -> p.buyer_person_id
--    (coluna real da tabela public.passages definida em 20261009160000).
--
-- Preserva integralmente assinaturas, regras de autorização, segurança,
-- retornos e privilégios mínimos (REVOKE PUBLIC/anon; GRANT authenticated,
-- service_role).
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. public.can_operate_vehicle_check(UUID, UUID, TEXT)
--    Reprodução integral da regra da Etapa D (20261129230000) com
--    SET search_path = '' e qualificação completa de tipo/schema.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.can_operate_vehicle_check(
    p_event_id UUID,
    p_vehicle_id UUID,
    p_operation TEXT
) RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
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
$$;

COMMENT ON FUNCTION public.can_operate_vehicle_check(UUID, UUID, TEXT) IS
    'Fase 1.2 (preserva Etapa D): autoriza check-in/out somente com vínculo '
    'access_assignment_vehicles ativo; v_role qualificado como public.invitation_role '
    'sob search_path=''''. Designação operacional do veículo não conta.';

-- ---------------------------------------------------------------------
-- 2. public.remove_event_staff(UUID, UUID)
--    Reprodução integral da regra de 20261110000000 com SET search_path = ''
--    e qualificação explícita de public.invitation_role.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.remove_event_staff(
    p_event_id UUID,
    p_user_id UUID
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_role public.invitation_role;
    v_coord_count INTEGER;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF NOT public.is_event_coordinator(p_event_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT role INTO v_role
    FROM public.event_staff
    WHERE event_id = p_event_id AND user_id = p_user_id;

    IF v_role IS NULL THEN
        RAISE EXCEPTION 'STAFF_MEMBER_NOT_FOUND';
    END IF;

    -- Não permitir remover o único coordenador do evento
    IF v_role = 'COORDINATOR' THEN
        SELECT pg_catalog.count(*) INTO v_coord_count
        FROM public.event_staff
        WHERE event_id = p_event_id AND role = 'COORDINATOR';

        IF v_coord_count <= 1 THEN
            RAISE EXCEPTION 'CANNOT_REMOVE_LAST_COORDINATOR';
        END IF;
    END IF;

    DELETE FROM public.event_staff
    WHERE event_id = p_event_id AND user_id = p_user_id;

    INSERT INTO public.audit_logs (
        event_id,
        actor_user_id,
        action,
        entity_type,
        metadata
    ) VALUES (
        p_event_id,
        auth.uid(),
        'REMOVE_STAFF',
        'event_staff',
        pg_catalog.jsonb_build_object('removed_user_id', p_user_id, 'role', v_role)
    );

    RETURN pg_catalog.jsonb_build_object('success', true);
END;
$$;

COMMENT ON FUNCTION public.remove_event_staff(UUID, UUID) IS
    'Fase 1.2: remove membro legado de event_staff preservando trava de último coordenador '
    'com v_role qualificado como public.invitation_role sob search_path=''''.';

-- ---------------------------------------------------------------------
-- 3. public.can_view_person(UUID, UUID)
--    Corrige referência à coluna real public.passages.buyer_person_id
--    (substituindo referência inexistente payer_person_id).
--    Preserva integralmente a regra de leitura financeira do Ajudante do
--    Coordenador com 0/10 flags operacionais, sem escrita e sem vazar
--    outras congregações ou eventos não autorizados.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.can_view_person(
    p_person_id UUID,
    p_congregation_id UUID
) RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
BEGIN
    IF v_uid IS NULL OR p_person_id IS NULL OR p_congregation_id IS NULL THEN
        RETURN false;
    END IF;

    -- Autoridade de cadastro/edição já implica leitura no ambiente
    IF public.can_manage_congregation_people(p_congregation_id) THEN
        RETURN true;
    END IF;

    -- Leitura financeira obrigatória (ex.: Ajudante do Coordenador com 0/10 flags):
    -- estritamente restrita a pessoas vinculadas a passagens (pagador/comprador),
    -- passageiros ou responsáveis de eventos da mesma congregação nos quais o
    -- usuário possui view_financial_data.
    IF EXISTS (
        SELECT 1
        FROM public.passages p
        JOIN public.events e ON e.id = p.event_id
        WHERE e.congregation_id = p_congregation_id
          AND p.buyer_person_id = p_person_id
          AND public.has_event_permission(e.id, 'view_financial_data')
    ) THEN
        RETURN true;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.event_passengers ep
        JOIN public.events e ON e.id = ep.event_id
        WHERE e.congregation_id = p_congregation_id
          AND (ep.person_id = p_person_id OR ep.responsible_person_id = p_person_id)
          AND public.has_event_permission(e.id, 'view_financial_data')
    ) THEN
        RETURN true;
    END IF;

    RETURN false;
END;
$$;

COMMENT ON FUNCTION public.can_view_person(UUID, UUID) IS
    'Fase 1.2: leitura escopada de public.people usando public.passages.buyer_person_id '
    'para pagador/comprador, além de passageiros e responsáveis de eventos autorizados.';

-- ---------------------------------------------------------------------
-- 4. Reafirmação explícita de privilégios mínimos (PUBLIC/anon revogados)
-- ---------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.can_operate_vehicle_check(UUID, UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.remove_event_staff(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.can_view_person(UUID, UUID) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.can_operate_vehicle_check(UUID, UUID, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.remove_event_staff(UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_view_person(UUID, UUID) TO authenticated, service_role;
