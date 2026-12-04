-- R1: a valid access token and a historical assignment cannot replace an
-- active membership. Re-evaluate the membership for each authorized request.
-- Preserve existing role/scope rules, legacy fallback rules for active members,
-- signatures and ACLs (CREATE OR REPLACE retains ownership and privileges).
CREATE OR REPLACE FUNCTION public._active_access_roles_for_event(p_event_id UUID)
RETURNS TABLE (role public.invitation_role, assignment_id UUID)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF auth.uid() IS NULL THEN
        RETURN;
    END IF;

    RETURN QUERY
    SELECT a.role, a.id
    FROM public.access_assignments AS a
    WHERE a.user_id = auth.uid()
      AND a.revoked_at IS NULL
      AND public.is_congregation_member(a.congregation_id)
      AND public.assignment_covers_event(a.id, p_event_id);
END;
$$;

CREATE OR REPLACE FUNCTION public.is_event_coordinator(p_event_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_cong UUID;
BEGIN
    IF auth.uid() IS NULL THEN
        RETURN false;
    END IF;

    SELECT e.congregation_id INTO v_cong
    FROM public.events AS e
    WHERE e.id = p_event_id;
    IF v_cong IS NULL OR NOT public.is_congregation_member(v_cong) THEN
        RETURN false;
    END IF;

    IF public.is_environment_admin(v_cong) THEN
        RETURN true;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public._active_access_roles_for_event(p_event_id) AS r
        WHERE r.role = 'COORDINATOR'
    ) THEN
        RETURN true;
    END IF;

    IF public.has_entered_access_assignment_model(v_cong) THEN
        RETURN false;
    END IF;

    RETURN EXISTS (
        SELECT 1
        FROM public.event_staff AS es
        WHERE es.event_id = p_event_id
          AND es.user_id = auth.uid()
          AND es.role = 'COORDINATOR'
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.is_event_member(p_event_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_cong UUID;
BEGIN
    IF auth.uid() IS NULL THEN
        RETURN false;
    END IF;

    SELECT e.congregation_id INTO v_cong
    FROM public.events AS e
    WHERE e.id = p_event_id;
    IF v_cong IS NULL OR NOT public.is_congregation_member(v_cong) THEN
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
        SELECT 1
        FROM public.event_staff AS es
        WHERE es.event_id = p_event_id
          AND es.user_id = auth.uid()
    );
END;
$$;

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

CREATE OR REPLACE FUNCTION public.list_environment_access_assignments(
    p_congregation_id UUID
) RETURNS TABLE (
    id UUID,
    congregation_id UUID,
    user_id UUID,
    role public.invitation_role,
    scope_kind TEXT,
    check_in_authorized BOOLEAN,
    check_out_authorized BOOLEAN,
    revoked_at TIMESTAMPTZ,
    event_ids UUID[],
    vehicle_ids UUID[],
    permissions JSONB
) AS $$
DECLARE
    v_is_admin BOOLEAN;
    v_is_coord BOOLEAN;
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_congregation_member(p_congregation_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    v_is_admin := public.is_environment_admin(p_congregation_id);
    v_is_coord := EXISTS (
        SELECT 1 FROM public.access_assignments a
        WHERE a.congregation_id = p_congregation_id
          AND a.user_id = auth.uid()
          AND a.revoked_at IS NULL
          AND a.role = 'COORDINATOR'
    );

    IF NOT v_is_admin AND NOT v_is_coord
       AND NOT public.is_congregation_member(p_congregation_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    RETURN QUERY
    SELECT
        a.id,
        a.congregation_id,
        a.user_id,
        a.role,
        a.scope_kind,
        a.check_in_authorized,
        a.check_out_authorized,
        a.revoked_at,
        COALESCE((
            SELECT array_agg(aae.event_id)
            FROM public.access_assignment_events aae
            WHERE aae.assignment_id = a.id
        ), ARRAY[]::UUID[]),
        COALESCE((
            SELECT array_agg(aav.vehicle_id)
            FROM public.access_assignment_vehicles aav
            WHERE aav.assignment_id = a.id
        ), ARRAY[]::UUID[]),
        COALESCE((
            SELECT jsonb_object_agg(ap.permission, ap.is_granted)
            FROM public.access_assignment_permissions ap
            WHERE ap.assignment_id = a.id
        ), '{}'::JSONB)
    FROM public.access_assignments a
    WHERE a.congregation_id = p_congregation_id
      AND (
          v_is_admin
          OR a.user_id = auth.uid()
          OR (
              v_is_coord
              AND a.role <> 'COORDINATOR'
              AND a.scope_kind <> 'ALL_EVENTS'
              AND EXISTS (
                  SELECT 1
                  FROM public.access_assignment_events aae
                  JOIN public.access_assignments mine
                    ON mine.user_id = auth.uid()
                   AND mine.congregation_id = p_congregation_id
                   AND mine.revoked_at IS NULL
                   AND mine.role = 'COORDINATOR'
                  WHERE aae.assignment_id = a.id
                    AND public.assignment_covers_event(mine.id, aae.event_id)
              )
          )
      )
    ORDER BY a.created_at DESC;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '';
