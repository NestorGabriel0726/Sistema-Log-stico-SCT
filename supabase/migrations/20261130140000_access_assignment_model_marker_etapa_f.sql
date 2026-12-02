-- =====================================================================
-- ETAPA F: marcador de ingresso no modelo access_assignments
-- NÃO aplicar remotamente sem autorização expressa.
--
-- Problema: has_active_access_assignments (só revoked_at IS NULL) fazia
-- o fallback event_staff voltar após revogar a atribuição nova.
--
-- Correção: has_entered_access_assignment_model = EXISTS qualquer linha
-- de access_assignments para (auth.uid(), congregation), inclusive
-- revogada. Revogar NÃO reativa legado no mesmo ambiente.
-- =====================================================================

-- Conta já ingressou no modelo novo neste ambiente (histórico incluso).
CREATE OR REPLACE FUNCTION public.has_entered_access_assignment_model(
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
          -- Qualquer registro: ativo OU revogado. Sem filtro de revoked_at.
    );
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

COMMENT ON FUNCTION public.has_entered_access_assignment_model(UUID) IS
'Etapa F: true se a conta autenticada já teve (ou tem) access_assignments '
'no ambiente — inclusive revogados. Impede reativação do fallback event_staff '
'após revogação. Escopo: user_id=auth.uid() + congregation_id.';

-- Mantém helper de “ativos” para consultas operacionais (não é o marcador).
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
          AND a.revoked_at IS NULL
    );
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

COMMENT ON FUNCTION public.has_active_access_assignments(UUID) IS
'True somente com atribuições ativas (revoked_at IS NULL). '
'NÃO usar como gate anti-fallback — usar has_entered_access_assignment_model.';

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

    IF EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(p_event_id) r
        WHERE r.role = 'COORDINATOR'
    ) THEN
        RETURN true;
    END IF;

    -- Ingressou no modelo novo neste ambiente → sem COORDINATOR ativo = negar.
    IF public.has_entered_access_assignment_model(v_cong) THEN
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

    IF public.has_entered_access_assignment_model(v_cong) THEN
        RETURN false;
    END IF;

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
    v_entered_new_model BOOLEAN;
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

    v_entered_new_model := public.has_entered_access_assignment_model(v_cong);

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

    -- Conta já no modelo novo neste ambiente: nunca reativar event_staff.
    IF v_entered_new_model THEN
        RETURN false;
    END IF;

    -- Fallback legado: somente contas sem nenhum access_assignment no ambiente.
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
'Etapa F: se has_entered_access_assignment_model(ambiente), authority = access_assignments '
'(ativos via _active_access_roles_for_event). event_staff só para contas nunca migradas '
'naquele congregation_id. Revogação não reativa legado.';

COMMENT ON FUNCTION public.is_event_coordinator(UUID) IS
'COORDINATOR via access_assignments ativos ou, só se a conta nunca ingressou no modelo '
'novo no ambiente, via event_staff.';

COMMENT ON FUNCTION public.is_event_member(UUID) IS
'Membership operacional: access_assignments cobrindo o evento; legado event_staff '
'somente se a conta nunca ingressou no modelo novo no ambiente.';

REVOKE ALL ON FUNCTION public.has_entered_access_assignment_model(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.has_entered_access_assignment_model(UUID) TO authenticated;
REVOKE ALL ON FUNCTION public.has_active_access_assignments(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.has_active_access_assignments(UUID) TO authenticated;
