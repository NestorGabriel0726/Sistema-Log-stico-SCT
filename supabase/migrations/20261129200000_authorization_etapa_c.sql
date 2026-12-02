-- =====================================================================
-- SISTEMA DE GESTÃO LOGÍSTICA DE TRANSPORTE PARA ASSEMBLEIAS E CONGRESSOS
-- MIGRATION 20261129200000_authorization_etapa_c.sql
-- ETAPA C: Perfis, permissões e autorização por evento/ambiente
--
-- NÃO aplicar automaticamente em projeto remoto sem autorização expressa.
--
-- Regras:
-- 1. ADMIN (congregation_members) tem controle global sem event_staff.
-- 2. Escopos ALL_EVENTS / SELECTED_EVENTS / SPECIFIC_EVENT (futuros inclusos).
-- 3. COORDINATOR_HELPER: leitura financeira/passagens sempre; 10 ops granulares.
-- 4. Designação operacional de veículo ≠ autorização de conta.
-- 5. Capitão/Ajudante: check-in/out fail-closed sem veículo autorizado.
-- 6. RPCs legadas de convite não elevam privilégios.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Designação operacional no veículo (sem conceder acesso)
-- ---------------------------------------------------------------------
ALTER TABLE public.vehicles
    ADD COLUMN IF NOT EXISTS operational_captain_person_id UUID
        REFERENCES public.people(id) ON DELETE SET NULL,
    ADD COLUMN IF NOT EXISTS operational_helper_person_id UUID
        REFERENCES public.people(id) ON DELETE SET NULL,
    ADD COLUMN IF NOT EXISTS operational_captain_name TEXT,
    ADD COLUMN IF NOT EXISTS operational_helper_name TEXT;

CREATE INDEX IF NOT EXISTS idx_vehicles_operational_captain
    ON public.vehicles (operational_captain_person_id)
    WHERE operational_captain_person_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_vehicles_operational_helper
    ON public.vehicles (operational_helper_person_id)
    WHERE operational_helper_person_id IS NOT NULL;

-- ---------------------------------------------------------------------
-- 2. Atribuições de acesso com escopo (complementa event_staff)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.access_assignments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    congregation_id UUID NOT NULL REFERENCES public.congregations(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    role invitation_role NOT NULL
        CHECK (role IN (
            'COORDINATOR',
            'COORDINATOR_HELPER',
            'BUS_CAPTAIN',
            'CAPTAIN_HELPER'
        )),
    scope_kind TEXT NOT NULL
        CHECK (scope_kind IN ('ALL_EVENTS', 'SELECTED_EVENTS', 'SPECIFIC_EVENT')),
    check_in_authorized BOOLEAN NOT NULL DEFAULT false,
    check_out_authorized BOOLEAN NOT NULL DEFAULT false,
    created_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    revoked_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_access_assignments_user
    ON public.access_assignments (user_id)
    WHERE revoked_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_access_assignments_congregation
    ON public.access_assignments (congregation_id)
    WHERE revoked_at IS NULL;

CREATE TABLE IF NOT EXISTS public.access_assignment_events (
    assignment_id UUID NOT NULL REFERENCES public.access_assignments(id) ON DELETE CASCADE,
    event_id UUID NOT NULL REFERENCES public.events(id) ON DELETE CASCADE,
    PRIMARY KEY (assignment_id, event_id)
);

CREATE INDEX IF NOT EXISTS idx_access_assignment_events_event
    ON public.access_assignment_events (event_id);

CREATE TABLE IF NOT EXISTS public.access_assignment_permissions (
    assignment_id UUID NOT NULL REFERENCES public.access_assignments(id) ON DELETE CASCADE,
    permission TEXT NOT NULL,
    is_granted BOOLEAN NOT NULL DEFAULT false,
    PRIMARY KEY (assignment_id, permission)
);

CREATE TABLE IF NOT EXISTS public.access_assignment_vehicles (
    assignment_id UUID NOT NULL REFERENCES public.access_assignments(id) ON DELETE CASCADE,
    vehicle_id UUID NOT NULL REFERENCES public.vehicles(id) ON DELETE CASCADE,
    PRIMARY KEY (assignment_id, vehicle_id)
);

ALTER TABLE public.access_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.access_assignment_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.access_assignment_permissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.access_assignment_vehicles ENABLE ROW LEVEL SECURITY;

-- ---------------------------------------------------------------------
-- 3. Helpers de cobertura de escopo
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.assignment_covers_event(
    p_assignment_id UUID,
    p_event_id UUID
) RETURNS BOOLEAN AS $$
DECLARE
    v_scope TEXT;
    v_cong UUID;
    v_event_cong UUID;
    v_revoked TIMESTAMPTZ;
BEGIN
    SELECT scope_kind, congregation_id, revoked_at
      INTO v_scope, v_cong, v_revoked
    FROM public.access_assignments
    WHERE id = p_assignment_id;

    IF v_scope IS NULL OR v_revoked IS NOT NULL THEN
        RETURN false;
    END IF;

    SELECT congregation_id INTO v_event_cong
    FROM public.events
    WHERE id = p_event_id;

    IF v_event_cong IS NULL OR v_event_cong <> v_cong THEN
        RETURN false;
    END IF;

    IF v_scope = 'ALL_EVENTS' THEN
        RETURN true;
    END IF;

    RETURN EXISTS (
        SELECT 1 FROM public.access_assignment_events
        WHERE assignment_id = p_assignment_id
          AND event_id = p_event_id
    );
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public._active_access_roles_for_event(p_event_id UUID)
RETURNS TABLE (role invitation_role, assignment_id UUID) AS $$
BEGIN
    IF auth.uid() IS NULL THEN
        RETURN;
    END IF;

    RETURN QUERY
    SELECT a.role, a.id
    FROM public.access_assignments a
    WHERE a.user_id = auth.uid()
      AND a.revoked_at IS NULL
      AND public.assignment_covers_event(a.id, p_event_id);
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

-- ---------------------------------------------------------------------
-- 4. is_event_coordinator / is_event_member / has_event_permission
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_event_coordinator(p_event_id UUID)
RETURNS BOOLEAN AS $$
DECLARE
    v_cong UUID;
BEGIN
    IF auth.uid() IS NULL THEN
        RETURN false;
    END IF;

    SELECT congregation_id INTO v_cong FROM public.events WHERE id = p_event_id;
    IF v_cong IS NULL THEN
        RETURN false;
    END IF;

    -- Admin do ambiente: autoridade global sem event_staff.
    IF public.is_environment_admin(v_cong) THEN
        RETURN true;
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.event_staff
        WHERE event_id = p_event_id
          AND user_id = auth.uid()
          AND role = 'COORDINATOR'
    ) THEN
        RETURN true;
    END IF;

    RETURN EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(p_event_id) r
        WHERE r.role = 'COORDINATOR'
    );
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public.is_event_member(p_event_id UUID)
RETURNS BOOLEAN AS $$
DECLARE
    v_cong UUID;
BEGIN
    IF auth.uid() IS NULL THEN
        RETURN false;
    END IF;

    SELECT congregation_id INTO v_cong FROM public.events WHERE id = p_event_id;
    IF v_cong IS NULL THEN
        RETURN false;
    END IF;

    IF public.is_environment_admin(v_cong) THEN
        RETURN true;
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.event_staff
        WHERE event_id = p_event_id
          AND user_id = auth.uid()
    ) THEN
        RETURN true;
    END IF;

    RETURN EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(p_event_id)
    );
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public.has_event_permission(
    p_event_id UUID,
    p_permission TEXT
) RETURNS BOOLEAN AS $$
DECLARE
    v_cong UUID;
    v_role invitation_role;
    v_perm TEXT := lower(trim(COALESCE(p_permission, '')));
    v_assignment_id UUID;
BEGIN
    IF auth.uid() IS NULL OR v_perm = '' THEN
        RETURN false;
    END IF;

    SELECT congregation_id INTO v_cong FROM public.events WHERE id = p_event_id;
    IF v_cong IS NULL THEN
        RETURN false;
    END IF;

    -- Administrador do ambiente: todas as permissões do evento.
    IF public.is_environment_admin(v_cong) THEN
        RETURN true;
    END IF;

    -- Coordenador (event_staff ou access_assignments).
    IF public.is_event_coordinator(p_event_id) THEN
        RETURN true;
    END IF;

    -- Papéis via access_assignments (prioridade para regras Etapa C).
    FOR v_role, v_assignment_id IN
        SELECT r.role, r.assignment_id
        FROM public._active_access_roles_for_event(p_event_id) r
    LOOP
        IF v_role = 'COORDINATOR_HELPER' THEN
            -- Leitura financeira / passagens / listas: sempre.
            IF v_perm IN (
                'view_financial_data',
                'view_receipts',
                'view_passages',
                'view_passenger_lists',
                'view_event'
            ) THEN
                RETURN true;
            END IF;

            -- Escrita financeira NÃO vem da leitura.
            IF v_perm IN ('manage_payments') THEN
                RETURN false;
            END IF;

            -- Dez permissões operacionais (e aliases legados).
            IF EXISTS (
                SELECT 1 FROM public.access_assignment_permissions ap
                WHERE ap.assignment_id = v_assignment_id
                  AND ap.is_granted = true
                  AND (
                      ap.permission = v_perm
                      OR (v_perm = 'manage_passages' AND ap.permission IN (
                          'register_passages', 'edit_passages', 'delete_passages', 'manage_passages'
                      ))
                      OR (v_perm = 'manage_vehicles' AND ap.permission IN (
                          'create_vehicles', 'manage_vehicles'
                      ))
                      OR (v_perm = 'edit_passenger_list' AND ap.permission IN (
                          'allocate_passengers', 'edit_passenger_list'
                      ))
                      OR (v_perm = 'export_data' AND ap.permission IN (
                          'export_data', 'export_lists'
                      ))
                  )
            ) THEN
                RETURN true;
            END IF;
        ELSIF v_role = 'BUS_CAPTAIN' THEN
            IF v_perm IN (
                'view_event',
                'view_passages',
                'view_passenger_lists',
                'export_data',
                'export_lists'
            ) THEN
                RETURN true;
            END IF;
            -- perform_checkin / perform_checkout: só via is_assigned_captain (veículo).
            IF v_perm IN ('perform_checkin', 'perform_checkout') THEN
                RETURN false;
            END IF;
        ELSIF v_role = 'CAPTAIN_HELPER' THEN
            IF v_perm IN (
                'view_event',
                'view_passages',
                'view_passenger_lists',
                'export_data',
                'export_lists'
            ) THEN
                RETURN true;
            END IF;
            IF v_perm IN ('perform_checkin', 'perform_checkout') THEN
                RETURN false;
            END IF;
        END IF;
    END LOOP;

    -- Fallback: event_staff_permissions legado.
    SELECT role INTO v_role
    FROM public.event_staff
    WHERE event_id = p_event_id AND user_id = auth.uid()
    LIMIT 1;

    IF v_role = 'COORDINATOR_HELPER' THEN
        IF v_perm IN (
            'view_financial_data',
            'view_receipts',
            'view_passages',
            'view_passenger_lists',
            'view_event'
        ) THEN
            RETURN true;
        END IF;
        -- Leitura financeira não depende de manage_payments.
        IF v_perm = 'manage_payments' THEN
            RETURN EXISTS (
                SELECT 1
                FROM public.event_staff es
                JOIN public.event_staff_permissions esp ON esp.event_staff_id = es.id
                WHERE es.event_id = p_event_id
                  AND es.user_id = auth.uid()
                  AND esp.permission = 'manage_payments'
                  AND esp.is_granted = true
            );
        END IF;
    END IF;

    IF v_role = 'BUS_CAPTAIN' OR v_role = 'CAPTAIN_HELPER' THEN
        IF v_perm IN (
            'view_event',
            'view_passages',
            'view_passenger_lists',
            'export_data',
            'export_lists'
        ) THEN
            RETURN true;
        END IF;
        IF v_perm IN ('perform_checkin', 'perform_checkout') THEN
            RETURN false;
        END IF;
        IF v_perm IN ('view_financial_data', 'view_receipts', 'manage_payments') THEN
            RETURN false;
        END IF;
    END IF;

    RETURN EXISTS (
        SELECT 1
        FROM public.event_staff es
        JOIN public.event_staff_permissions esp ON esp.event_staff_id = es.id
        WHERE es.event_id = p_event_id
          AND es.user_id = auth.uid()
          AND esp.permission = v_perm
          AND esp.is_granted = true
    );
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

-- Capitão autorizado por veículo: exige vínculo em access_assignment_vehicles.
-- Designação operacional do passageiro NÃO conta.
CREATE OR REPLACE FUNCTION public.is_assigned_captain(
    p_event_id UUID,
    p_vehicle_id UUID
) RETURNS BOOLEAN AS $$
DECLARE
    v_cong UUID;
    v_assignment_id UUID;
    v_role invitation_role;
    v_check_in BOOLEAN;
BEGIN
    IF auth.uid() IS NULL OR p_vehicle_id IS NULL THEN
        RETURN false;
    END IF;

    SELECT congregation_id INTO v_cong FROM public.events WHERE id = p_event_id;
    IF v_cong IS NULL THEN
        RETURN false;
    END IF;

    IF public.is_environment_admin(v_cong) OR public.is_event_coordinator(p_event_id) THEN
        RETURN true;
    END IF;

    -- Helper do coordenador com perform_checkin concedido (sem restrição de veículo).
    IF public.has_event_permission(p_event_id, 'perform_checkin')
       AND EXISTS (
           SELECT 1 FROM public._active_access_roles_for_event(p_event_id) r
           WHERE r.role = 'COORDINATOR_HELPER'
       ) THEN
        RETURN true;
    END IF;

    FOR v_role, v_assignment_id IN
        SELECT r.role, r.assignment_id
        FROM public._active_access_roles_for_event(p_event_id) r
        WHERE r.role IN ('BUS_CAPTAIN', 'CAPTAIN_HELPER')
    LOOP
        IF NOT EXISTS (
            SELECT 1 FROM public.access_assignment_vehicles av
            WHERE av.assignment_id = v_assignment_id
              AND av.vehicle_id = p_vehicle_id
        ) THEN
            CONTINUE;
        END IF;

        IF v_role = 'BUS_CAPTAIN' THEN
            RETURN true;
        END IF;

        -- CAPTAIN_HELPER: flags default false; sem flag não libera.
        SELECT check_in_authorized INTO v_check_in
        FROM public.access_assignments
        WHERE id = v_assignment_id;

        IF COALESCE(v_check_in, false)
           OR EXISTS (
               SELECT 1 FROM public.access_assignment_permissions ap
               WHERE ap.assignment_id = v_assignment_id
                 AND ap.permission IN ('perform_checkin')
                 AND ap.is_granted = true
           ) THEN
            RETURN true;
        END IF;
    END LOOP;

    RETURN false;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

-- ---------------------------------------------------------------------
-- 5. assign_vehicle_staff: só designação operacional
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.assign_vehicle_staff(
    p_event_id UUID,
    p_vehicle_id UUID,
    p_captain_user_id UUID DEFAULT NULL,
    p_helper_user_id UUID DEFAULT NULL,
    p_captain_person_id UUID DEFAULT NULL,
    p_helper_person_id UUID DEFAULT NULL
) RETURNS JSONB AS $$
DECLARE
    v_veh public.vehicles%ROWTYPE;
    v_cap_name TEXT;
    v_help_name TEXT;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Coordenador/Admin OU permissão designate_*.
    IF NOT (
        public.is_event_coordinator(p_event_id)
        OR public.has_event_permission(p_event_id, 'designate_captain')
        OR public.has_event_permission(p_event_id, 'designate_helper')
        OR public.has_event_permission(p_event_id, 'manage_event_staff')
    ) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_veh FROM public.vehicles WHERE id = p_vehicle_id AND event_id = p_event_id;
    IF v_veh.id IS NULL THEN
        RAISE EXCEPTION 'VEHICLE_NOT_FOUND_IN_EVENT';
    END IF;

    -- user_id informado NÃO concede autorização; apenas resolve nome/pessoa se houver.
    -- Etapa C: não cria event_staff a partir desta operação.
    IF p_captain_user_id IS NOT NULL AND p_captain_person_id IS NULL THEN
        RAISE EXCEPTION 'OPERATIONAL_DESIGNATION_REQUIRES_PERSON';
    END IF;
    IF p_helper_user_id IS NOT NULL AND p_helper_person_id IS NULL THEN
        RAISE EXCEPTION 'OPERATIONAL_DESIGNATION_REQUIRES_PERSON';
    END IF;

    IF p_captain_person_id IS NOT NULL AND p_helper_person_id IS NOT NULL
       AND p_captain_person_id = p_helper_person_id THEN
        RAISE EXCEPTION 'SAME_USER_CANNOT_BE_CAPTAIN_AND_HELPER';
    END IF;

    IF p_captain_person_id IS NOT NULL THEN
        SELECT full_name INTO v_cap_name FROM public.people WHERE id = p_captain_person_id;
        IF v_cap_name IS NULL THEN
            RAISE EXCEPTION 'PERSON_NOT_FOUND';
        END IF;
    END IF;
    IF p_helper_person_id IS NOT NULL THEN
        SELECT full_name INTO v_help_name FROM public.people WHERE id = p_helper_person_id;
        IF v_help_name IS NULL THEN
            RAISE EXCEPTION 'PERSON_NOT_FOUND';
        END IF;
    END IF;

    -- Limpar designação operacional do mesmo passageiro em outros veículos do evento.
    IF p_captain_person_id IS NOT NULL THEN
        UPDATE public.vehicles
        SET operational_captain_person_id = NULL,
            operational_captain_name = NULL,
            updated_at = now()
        WHERE event_id = p_event_id
          AND id <> p_vehicle_id
          AND operational_captain_person_id = p_captain_person_id;
    END IF;
    IF p_helper_person_id IS NOT NULL THEN
        UPDATE public.vehicles
        SET operational_helper_person_id = NULL,
            operational_helper_name = NULL,
            updated_at = now()
        WHERE event_id = p_event_id
          AND id <> p_vehicle_id
          AND operational_helper_person_id = p_helper_person_id;
    END IF;

    UPDATE public.vehicles
    SET operational_captain_person_id = p_captain_person_id,
        operational_captain_name = v_cap_name,
        operational_helper_person_id = p_helper_person_id,
        operational_helper_name = v_help_name,
        updated_at = now()
    WHERE id = p_vehicle_id;

    INSERT INTO public.audit_logs (
        event_id,
        actor_user_id,
        actor_role,
        action,
        entity_type,
        entity_id,
        after_data
    ) VALUES (
        p_event_id,
        auth.uid(),
        'COORDINATOR',
        'ASSIGN_VEHICLE_OPERATIONAL_STAFF',
        'vehicles',
        p_vehicle_id,
        jsonb_build_object(
            'operational_captain_person_id', p_captain_person_id,
            'operational_helper_person_id', p_helper_person_id,
            'access_granted', false
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'access_granted', false,
        'event_staff_created', false
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- ---------------------------------------------------------------------
-- 6. RPCs seguras de atribuição de perfil
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.assign_event_access(
    p_congregation_id UUID,
    p_user_id UUID,
    p_role invitation_role,
    p_scope_kind TEXT,
    p_event_ids UUID[] DEFAULT NULL,
    p_permissions JSONB DEFAULT '{}'::JSONB,
    p_vehicle_ids UUID[] DEFAULT NULL,
    p_check_in_authorized BOOLEAN DEFAULT false,
    p_check_out_authorized BOOLEAN DEFAULT false
) RETURNS JSONB AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_assignment_id UUID;
    v_scope TEXT := upper(trim(COALESCE(p_scope_kind, '')));
    v_event_id UUID;
    v_perm TEXT;
    v_granted BOOLEAN;
    v_is_admin BOOLEAN;
    v_can_coord BOOLEAN := false;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_user_id IS NULL OR p_user_id = v_uid THEN
        RAISE EXCEPTION 'CANNOT_ASSIGN_SELF';
    END IF;

    IF p_role NOT IN (
        'COORDINATOR', 'COORDINATOR_HELPER', 'BUS_CAPTAIN', 'CAPTAIN_HELPER'
    ) THEN
        RAISE EXCEPTION 'INVALID_ROLE';
    END IF;

    IF v_scope NOT IN ('ALL_EVENTS', 'SELECTED_EVENTS', 'SPECIFIC_EVENT') THEN
        RAISE EXCEPTION 'INVALID_SCOPE';
    END IF;

    v_is_admin := public.is_environment_admin(p_congregation_id);
    IF NOT v_is_admin THEN
        -- Coordenador só delega subordinados em eventos que coordena.
        IF p_role = 'COORDINATOR' OR v_scope = 'ALL_EVENTS' THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
        IF p_event_ids IS NULL OR array_length(p_event_ids, 1) IS NULL THEN
            RAISE EXCEPTION 'EVENT_SCOPE_REQUIRED';
        END IF;
        FOREACH v_event_id IN ARRAY p_event_ids LOOP
            IF NOT public.is_event_coordinator(v_event_id) THEN
                RAISE EXCEPTION 'PERMISSION_DENIED';
            END IF;
            IF (SELECT congregation_id FROM public.events WHERE id = v_event_id)
               <> p_congregation_id THEN
                RAISE EXCEPTION 'EVENT_NOT_FOUND';
            END IF;
        END LOOP;
        v_can_coord := true;
    END IF;

    IF NOT v_is_admin AND NOT v_can_coord THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.congregation_members
        WHERE congregation_id = p_congregation_id
          AND user_id = p_user_id
          AND status = 'ACTIVE'
    ) THEN
        RAISE EXCEPTION 'TARGET_NOT_MEMBER';
    END IF;

    IF v_scope IN ('SELECTED_EVENTS', 'SPECIFIC_EVENT') THEN
        IF p_event_ids IS NULL OR array_length(p_event_ids, 1) IS NULL THEN
            RAISE EXCEPTION 'EVENT_SCOPE_REQUIRED';
        END IF;
        IF v_scope = 'SPECIFIC_EVENT' AND array_length(p_event_ids, 1) <> 1 THEN
            RAISE EXCEPTION 'SPECIFIC_EVENT_REQUIRES_ONE';
        END IF;
        FOREACH v_event_id IN ARRAY p_event_ids LOOP
            IF (SELECT congregation_id FROM public.events WHERE id = v_event_id)
               IS DISTINCT FROM p_congregation_id THEN
                RAISE EXCEPTION 'EVENT_NOT_FOUND';
            END IF;
        END LOOP;
    END IF;

    INSERT INTO public.access_assignments (
        congregation_id,
        user_id,
        role,
        scope_kind,
        check_in_authorized,
        check_out_authorized,
        created_by
    ) VALUES (
        p_congregation_id,
        p_user_id,
        p_role,
        v_scope,
        COALESCE(p_check_in_authorized, false),
        COALESCE(p_check_out_authorized, false),
        v_uid
    ) RETURNING id INTO v_assignment_id;

    IF v_scope IN ('SELECTED_EVENTS', 'SPECIFIC_EVENT') THEN
        FOREACH v_event_id IN ARRAY p_event_ids LOOP
            INSERT INTO public.access_assignment_events (assignment_id, event_id)
            VALUES (v_assignment_id, v_event_id)
            ON CONFLICT DO NOTHING;
        END LOOP;
    END IF;

    IF p_permissions IS NOT NULL AND jsonb_typeof(p_permissions) = 'object' THEN
        FOR v_perm IN SELECT jsonb_object_keys(p_permissions)
        LOOP
            v_granted := COALESCE((p_permissions ->> v_perm)::BOOLEAN, false);
            INSERT INTO public.access_assignment_permissions (
                assignment_id, permission, is_granted
            ) VALUES (v_assignment_id, v_perm, v_granted)
            ON CONFLICT (assignment_id, permission) DO UPDATE
                SET is_granted = EXCLUDED.is_granted;
        END LOOP;
    END IF;

    IF p_vehicle_ids IS NOT NULL THEN
        FOREACH v_event_id IN ARRAY p_vehicle_ids LOOP
            -- reusa variável: aqui é vehicle_id
            INSERT INTO public.access_assignment_vehicles (assignment_id, vehicle_id)
            VALUES (v_assignment_id, v_event_id)
            ON CONFLICT DO NOTHING;
        END LOOP;
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'assignment_id', v_assignment_id
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public.revoke_event_access(
    p_assignment_id UUID
) RETURNS JSONB AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_row public.access_assignments%ROWTYPE;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_row FROM public.access_assignments WHERE id = p_assignment_id FOR UPDATE;
    IF v_row.id IS NULL THEN
        RAISE EXCEPTION 'ASSIGNMENT_NOT_FOUND';
    END IF;

    IF v_row.user_id = v_uid THEN
        RAISE EXCEPTION 'CANNOT_MODIFY_SELF';
    END IF;

    IF NOT public.is_environment_admin(v_row.congregation_id) THEN
        -- Coordenador só revoga atribuições subordinadas cobertas pelos seus eventos.
        IF v_row.role = 'COORDINATOR' THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
        IF v_row.scope_kind = 'ALL_EVENTS' THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
        IF NOT EXISTS (
            SELECT 1
            FROM public.access_assignment_events aae
            WHERE aae.assignment_id = p_assignment_id
              AND public.is_event_coordinator(aae.event_id)
        ) THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
    END IF;

    UPDATE public.access_assignments
    SET revoked_at = now(), updated_at = now()
    WHERE id = p_assignment_id;

    RETURN jsonb_build_object('success', true, 'assignment_id', p_assignment_id);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public.set_access_assignment_permission(
    p_assignment_id UUID,
    p_permission TEXT,
    p_is_granted BOOLEAN
) RETURNS JSONB AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_row public.access_assignments%ROWTYPE;
    v_perm TEXT := lower(trim(COALESCE(p_permission, '')));
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_row FROM public.access_assignments WHERE id = p_assignment_id FOR UPDATE;
    IF v_row.id IS NULL OR v_row.revoked_at IS NOT NULL THEN
        RAISE EXCEPTION 'ASSIGNMENT_NOT_FOUND';
    END IF;

    IF v_row.user_id = v_uid THEN
        RAISE EXCEPTION 'CANNOT_MODIFY_SELF';
    END IF;

    IF v_row.role <> 'COORDINATOR_HELPER' AND v_row.role <> 'CAPTAIN_HELPER' THEN
        RAISE EXCEPTION 'PERMISSIONS_NOT_APPLICABLE';
    END IF;

    IF NOT public.is_environment_admin(v_row.congregation_id)
       AND NOT (
           v_row.role <> 'COORDINATOR'
           AND EXISTS (
               SELECT 1 FROM public.access_assignment_events aae
               WHERE aae.assignment_id = p_assignment_id
                 AND public.is_event_coordinator(aae.event_id)
           )
       ) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    INSERT INTO public.access_assignment_permissions (
        assignment_id, permission, is_granted
    ) VALUES (p_assignment_id, v_perm, COALESCE(p_is_granted, false))
    ON CONFLICT (assignment_id, permission) DO UPDATE
        SET is_granted = EXCLUDED.is_granted;

    RETURN jsonb_build_object('success', true);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Impede auto-promoção via UPDATE direto em congregation_members (política reforçada).
DROP POLICY IF EXISTS "Members cannot self-promote to admin" ON public.congregation_members;
-- Política de UPDATE existente permanece; trigger de proteção:
CREATE OR REPLACE FUNCTION public.prevent_membership_privilege_escalation()
RETURNS TRIGGER AS $$
BEGIN
    IF auth.uid() IS NULL THEN
        RETURN NEW;
    END IF;
    IF NEW.user_id = auth.uid() THEN
        IF NEW.role IS DISTINCT FROM OLD.role
           OR NEW.status IS DISTINCT FROM OLD.status THEN
            IF NOT public.is_environment_admin(OLD.congregation_id) THEN
                RAISE EXCEPTION 'CANNOT_MODIFY_OWN_MEMBERSHIP';
            END IF;
            -- Admin também não pode auto-rebaixar/auto-alterar via cliente comum:
            IF NEW.user_id = auth.uid() THEN
                RAISE EXCEPTION 'CANNOT_MODIFY_OWN_MEMBERSHIP';
            END IF;
        END IF;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS trg_prevent_membership_escalation ON public.congregation_members;
CREATE TRIGGER trg_prevent_membership_escalation
    BEFORE UPDATE ON public.congregation_members
    FOR EACH ROW
    EXECUTE FUNCTION public.prevent_membership_privilege_escalation();

-- ---------------------------------------------------------------------
-- 7. RLS das novas tabelas
-- ---------------------------------------------------------------------
DROP POLICY IF EXISTS "Members can view own access assignments" ON public.access_assignments;
CREATE POLICY "Members can view own access assignments"
    ON public.access_assignments FOR SELECT
    USING (
        user_id = auth.uid()
        OR public.is_environment_admin(congregation_id)
        OR (
            scope_kind <> 'ALL_EVENTS'
            AND EXISTS (
                SELECT 1 FROM public.access_assignment_events aae
                WHERE aae.assignment_id = access_assignments.id
                  AND public.is_event_coordinator(aae.event_id)
            )
        )
    );

DROP POLICY IF EXISTS "No direct insert access assignments" ON public.access_assignments;
CREATE POLICY "No direct insert access assignments"
    ON public.access_assignments FOR INSERT
    WITH CHECK (false);

DROP POLICY IF EXISTS "No direct update access assignments" ON public.access_assignments;
CREATE POLICY "No direct update access assignments"
    ON public.access_assignments FOR UPDATE
    USING (false);

DROP POLICY IF EXISTS "No direct delete access assignments" ON public.access_assignments;
CREATE POLICY "No direct delete access assignments"
    ON public.access_assignments FOR DELETE
    USING (false);

DROP POLICY IF EXISTS "View access assignment events" ON public.access_assignment_events;
CREATE POLICY "View access assignment events"
    ON public.access_assignment_events FOR SELECT
    USING (
        EXISTS (
            SELECT 1 FROM public.access_assignments a
            WHERE a.id = access_assignment_events.assignment_id
              AND (
                  a.user_id = auth.uid()
                  OR public.is_environment_admin(a.congregation_id)
                  OR public.is_event_coordinator(access_assignment_events.event_id)
              )
        )
    );

DROP POLICY IF EXISTS "No direct mutate access assignment events" ON public.access_assignment_events;
CREATE POLICY "No direct mutate access assignment events"
    ON public.access_assignment_events FOR ALL
    USING (false);

DROP POLICY IF EXISTS "View access assignment permissions" ON public.access_assignment_permissions;
CREATE POLICY "View access assignment permissions"
    ON public.access_assignment_permissions FOR SELECT
    USING (
        EXISTS (
            SELECT 1 FROM public.access_assignments a
            WHERE a.id = access_assignment_permissions.assignment_id
              AND (
                  a.user_id = auth.uid()
                  OR public.is_environment_admin(a.congregation_id)
              )
        )
    );

DROP POLICY IF EXISTS "No direct mutate access assignment permissions"
    ON public.access_assignment_permissions;
CREATE POLICY "No direct mutate access assignment permissions"
    ON public.access_assignment_permissions FOR ALL
    USING (false);

DROP POLICY IF EXISTS "View access assignment vehicles" ON public.access_assignment_vehicles;
CREATE POLICY "View access assignment vehicles"
    ON public.access_assignment_vehicles FOR SELECT
    USING (
        EXISTS (
            SELECT 1 FROM public.access_assignments a
            WHERE a.id = access_assignment_vehicles.assignment_id
              AND (
                  a.user_id = auth.uid()
                  OR public.is_environment_admin(a.congregation_id)
              )
        )
    );

DROP POLICY IF EXISTS "No direct mutate access assignment vehicles"
    ON public.access_assignment_vehicles;
CREATE POLICY "No direct mutate access assignment vehicles"
    ON public.access_assignment_vehicles FOR ALL
    USING (false);

-- ---------------------------------------------------------------------
-- 8. Storage de comprovantes: leitura financeira do helper
--    (já usa has_event_permission view_financial_data — reescrito acima)
-- ---------------------------------------------------------------------

-- ---------------------------------------------------------------------
-- 9. Bloquear RPCs legadas de convite (escalada de privilégio)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.create_invitation(
    p_email TEXT,
    p_congregation_id UUID,
    p_event_id UUID DEFAULT NULL,
    p_role invitation_role DEFAULT 'BUS_CAPTAIN',
    p_assigned_vehicle_id UUID DEFAULT NULL,
    p_expires_in_days INTEGER DEFAULT 7
) RETURNS JSONB AS $$
BEGIN
    RAISE EXCEPTION 'LEGACY_INVITATION_DISABLED';
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public.accept_invitation(
    p_invitation_id UUID
) RETURNS JSONB AS $$
BEGIN
    RAISE EXCEPTION 'LEGACY_INVITATION_DISABLED';
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION public.create_invitation(TEXT, UUID, UUID, invitation_role, UUID, INTEGER)
    FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.accept_invitation(UUID)
    FROM PUBLIC, anon, authenticated;

-- Manter service_role para manutenção controlada, se necessário.
GRANT EXECUTE ON FUNCTION public.create_invitation(TEXT, UUID, UUID, invitation_role, UUID, INTEGER)
    TO service_role;
GRANT EXECUTE ON FUNCTION public.accept_invitation(UUID)
    TO service_role;

REVOKE ALL ON FUNCTION public.assign_event_access(UUID, UUID, invitation_role, TEXT, UUID[], JSONB, UUID[], BOOLEAN, BOOLEAN)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.revoke_event_access(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_access_assignment_permission(UUID, TEXT, BOOLEAN)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.assign_event_access(UUID, UUID, invitation_role, TEXT, UUID[], JSONB, UUID[], BOOLEAN, BOOLEAN)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.revoke_event_access(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_access_assignment_permission(UUID, TEXT, BOOLEAN)
    TO authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.assignment_covers_event(UUID, UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.has_event_permission(UUID, TEXT)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_event_coordinator(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_event_member(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_assigned_captain(UUID, UUID)
    TO authenticated, service_role;
