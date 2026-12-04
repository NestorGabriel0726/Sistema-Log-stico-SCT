-- R1.4: a captain assignment must not veto another active assignment's
-- financial read or delegated check permission. Preserve the active-member
-- guard, per-role allowlists, legacy fallback, signatures and existing ACL.
CREATE OR REPLACE FUNCTION public.has_event_permission(
    p_event_id UUID,
    p_permission TEXT
) RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_cong UUID;
    v_role public.invitation_role;
    v_perm TEXT := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_permission, '')));
    v_assignment_id UUID;
BEGIN
    IF v_uid IS NULL OR p_event_id IS NULL OR v_perm = '' THEN
        RETURN false;
    END IF;

    SELECT congregation_id INTO v_cong FROM public.events WHERE id = p_event_id;
    IF v_cong IS NULL OR NOT public.is_congregation_member(v_cong) THEN
        RETURN false;
    END IF;

    IF public.is_environment_admin(v_cong) THEN
        RETURN true;
    END IF;

    IF public.is_event_coordinator(p_event_id) THEN
        RETURN true;
    END IF;

    FOR v_role, v_assignment_id IN
        SELECT r.role, r.assignment_id
        FROM public._active_access_roles_for_event(p_event_id) r
    LOOP
        IF v_role = 'COORDINATOR_HELPER'::public.invitation_role THEN
            -- Leitura financeira e de comprovantes/passagens: SEMPRE true (Seção 17)
            IF v_perm IN (
                'view_financial_data',
                'view_receipts',
                'view_passages',
                'view_passenger_lists',
                'view_event'
            ) THEN
                RETURN true;
            END IF;

            -- Escrita financeira NUNCA é concedida ao Ajudante do Coordenador
            IF v_perm IN ('manage_payments', 'manage_event', 'manage_event_staff') THEN
                RETURN false;
            END IF;

            IF EXISTS (
                SELECT 1 FROM public.access_assignment_permissions ap
                WHERE ap.assignment_id = v_assignment_id
                  AND ap.is_granted = true
                  AND (
                      ap.permission = v_perm
                      OR (v_perm = 'manage_passages' AND ap.permission IN (
                          'register_passages', 'edit_passages', 'delete_passages'
                      ))
                      OR (v_perm = 'manage_vehicles' AND ap.permission = 'create_vehicles')
                      OR (v_perm = 'edit_passenger_list' AND ap.permission = 'allocate_passengers')
                      OR (v_perm = 'export_lists' AND ap.permission = 'export_data')
                  )
            ) THEN
                RETURN true;
            END IF;
        ELSIF v_role IN (
            'BUS_CAPTAIN'::public.invitation_role,
            'CAPTAIN_HELPER'::public.invitation_role
        ) THEN
            IF v_perm IN (
                'view_financial_data',
                'view_receipts',
                'manage_payments',
                'perform_checkin',
                'perform_checkout'
            ) THEN
                -- This assignment does not grant the permission; another may.
                CONTINUE;
            END IF;
            IF v_perm IN (
                'view_event',
                'view_passages',
                'view_passenger_lists',
                'export_data',
                'export_lists'
            ) THEN
                RETURN true;
            END IF;
        END IF;
    END LOOP;

    -- Sem fallback para event_staff quando o usuário já ingressou no modelo access_assignments
    IF public.has_entered_access_assignment_model(v_cong) THEN
        RETURN false;
    END IF;

    SELECT es.role INTO v_role
    FROM public.event_staff es
    WHERE es.event_id = p_event_id AND es.user_id = v_uid
    LIMIT 1;

    IF v_role IS NULL THEN
        RETURN false;
    END IF;

    IF v_role = 'COORDINATOR_HELPER'::public.invitation_role THEN
        IF v_perm IN (
            'view_financial_data',
            'view_receipts',
            'view_passages',
            'view_passenger_lists',
            'view_event'
        ) THEN
            RETURN true;
        END IF;
        -- Mesmo no legado: não conceder manage_payments ao Ajudante do Coordenador
        IF v_perm IN ('manage_payments', 'manage_event', 'manage_event_staff') THEN
            RETURN false;
        END IF;
    END IF;

    IF v_role IN (
        'BUS_CAPTAIN'::public.invitation_role,
        'CAPTAIN_HELPER'::public.invitation_role
    ) THEN
        IF v_perm IN (
            'view_financial_data',
            'view_receipts',
            'manage_payments',
            'perform_checkin',
            'perform_checkout'
        ) THEN
            RETURN false;
        END IF;
        IF v_perm IN (
            'view_event',
            'view_passages',
            'view_passenger_lists',
            'export_data',
            'export_lists'
        ) THEN
            RETURN true;
        END IF;
        RETURN false;
    END IF;

    RETURN EXISTS (
        SELECT 1
        FROM public.event_staff es
        JOIN public.event_staff_permissions esp ON esp.event_staff_id = es.id
        WHERE es.event_id = p_event_id
          AND es.user_id = v_uid
          AND esp.permission = v_perm
          AND esp.is_granted = true
    );
END;
$$;

