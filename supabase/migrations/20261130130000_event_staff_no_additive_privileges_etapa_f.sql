-- =====================================================================
-- ETAPA F (follow-up): event_staff não concede privilégios ADICIONAIS
-- quando a conta já ingressou em access_assignments no ambiente
-- (qualquer linha, inclusive revogada — ver também 20261130140000).
-- NÃO aplicar remotamente sem autorização expressa.
-- Não remove tabelas legadas; não faz dual-write.
-- =====================================================================

-- Helper de ingresso no modelo novo (NÃO filtrar revoked_at).
-- Revogar atribuição NÃO pode reativar fallback event_staff.
-- Nota: 20261130140000 introduz o alias canônico
-- has_entered_access_assignment_model com a mesma semântica.
CREATE OR REPLACE FUNCTION public.has_active_access_assignments(
    p_congregation_id UUID
) RETURNS BOOLEAN AS $$
BEGIN
    IF auth.uid() IS NULL OR p_congregation_id IS NULL THEN
        RETURN false;
    END IF;
    RETURN EXISTS (
        SELECT 1
        FROM public.access_assignments a
        WHERE a.congregation_id = p_congregation_id
          AND a.user_id = auth.uid()
          -- Inclui revogados: marcador de “já migrado neste ambiente”.
    );
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

COMMENT ON FUNCTION public.has_active_access_assignments(UUID) IS
'Etapa F (130000): marcador de ingresso — EXISTS access_assignments '
'(auth.uid(), congregation), inclusive revoked_at NOT NULL. '
'Substituído semanticamente por has_entered_access_assignment_model na 140000.';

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

    IF public.is_environment_admin(v_cong) THEN
        RETURN true;
    END IF;

    -- Fonte de verdade: access_assignments.
    IF EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(p_event_id) r
        WHERE r.role = 'COORDINATOR'
    ) THEN
        RETURN true;
    END IF;

    -- Legado: event_staff só se a conta AINDA NÃO usa access_assignments no ambiente.
    IF public.has_active_access_assignments(v_cong) THEN
        RETURN false;
    END IF;

    RETURN EXISTS (
        SELECT 1 FROM public.event_staff
        WHERE event_id = p_event_id
          AND user_id = auth.uid()
          AND role = 'COORDINATOR'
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
        SELECT 1 FROM public._active_access_roles_for_event(p_event_id)
    ) THEN
        RETURN true;
    END IF;

    -- Conta já migrada para access_assignments: sem atribuição cobrindo o evento → negar.
    -- Não permitir que event_staff conceda membership operacional adicional.
    IF public.has_active_access_assignments(v_cong) THEN
        RETURN false;
    END IF;

    -- Legado puro: linha em event_staff.
    RETURN EXISTS (
        SELECT 1 FROM public.event_staff
        WHERE event_id = p_event_id
          AND user_id = auth.uid()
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
    v_has_new_auth BOOLEAN;
BEGIN
    IF auth.uid() IS NULL OR v_perm = '' THEN
        RETURN false;
    END IF;

    SELECT congregation_id INTO v_cong FROM public.events WHERE id = p_event_id;
    IF v_cong IS NULL THEN
        RETURN false;
    END IF;

    IF public.is_environment_admin(v_cong) THEN
        RETURN true;
    END IF;

    IF public.is_event_coordinator(p_event_id) THEN
        RETURN true;
    END IF;

    v_has_new_auth := public.has_active_access_assignments(v_cong);

    FOR v_role, v_assignment_id IN
        SELECT r.role, r.assignment_id
        FROM public._active_access_roles_for_event(p_event_id) r
    LOOP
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

            IF v_perm IN ('manage_payments') THEN
                RETURN false;
            END IF;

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

    -- Etapa F: já ingressou no modelo novo → NÃO conceder via event_staff
    -- (mesmo se todas as atribuições estiverem revogadas).
    IF v_has_new_auth THEN
        RETURN false;
    END IF;

    -- Fallback legado apenas para contas sem NENHUM access_assignment no ambiente.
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

COMMENT ON FUNCTION public.has_event_permission(UUID, TEXT) IS
'Etapa F: access_assignments é autoridade quando a conta já possui atribuições no ambiente; '
'event_staff_permissions só permanece como fallback para contas legado puras.';

REVOKE ALL ON FUNCTION public.has_active_access_assignments(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.has_active_access_assignments(UUID) TO authenticated;
