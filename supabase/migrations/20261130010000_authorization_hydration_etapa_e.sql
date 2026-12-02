-- =====================================================================
-- ETAPA E: RPCs de hidratação e listagem para o painel global
-- NÃO aplicar remotamente sem autorização expressa.
-- Fonte de verdade de escrita: access_assignments (+ relações).
-- event_staff permanece legado de leitura nas funções SQL existentes.
-- =====================================================================

CREATE OR REPLACE FUNCTION public.list_environment_members(
    p_congregation_id UUID
) RETURNS TABLE (
    user_id UUID,
    full_name TEXT,
    email TEXT,
    role member_role,
    status TEXT
) AS $$
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF NOT public.is_congregation_member(p_congregation_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Admin: todos. Coordenador (via access_assignments): membros ativos.
    -- Membro comum: apenas si mesmo.
    IF public.is_environment_admin(p_congregation_id)
       OR EXISTS (
           SELECT 1 FROM public.access_assignments a
           WHERE a.congregation_id = p_congregation_id
             AND a.user_id = auth.uid()
             AND a.revoked_at IS NULL
             AND a.role = 'COORDINATOR'
       ) THEN
        RETURN QUERY
        SELECT cm.user_id, p.full_name, p.email, cm.role, cm.status
        FROM public.congregation_members cm
        JOIN public.profiles p ON p.id = cm.user_id
        WHERE cm.congregation_id = p_congregation_id
        ORDER BY p.full_name ASC;
    ELSE
        RETURN QUERY
        SELECT cm.user_id, p.full_name, p.email, cm.role, cm.status
        FROM public.congregation_members cm
        JOIN public.profiles p ON p.id = cm.user_id
        WHERE cm.congregation_id = p_congregation_id
          AND cm.user_id = auth.uid();
    END IF;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public.list_environment_event_summaries(
    p_congregation_id UUID
) RETURNS TABLE (
    event_id UUID,
    title TEXT
) AS $$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_congregation_member(p_congregation_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    RETURN QUERY
    SELECT e.id,
           COALESCE(NULLIF(e.theme, ''), 'Evento')::TEXT
    FROM public.events e
    WHERE e.congregation_id = p_congregation_id
    ORDER BY e.start_date DESC NULLS LAST, e.created_at DESC;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public.list_environment_vehicle_summaries(
    p_congregation_id UUID,
    p_event_id UUID DEFAULT NULL
) RETURNS TABLE (
    vehicle_id UUID,
    name TEXT,
    event_id UUID
) AS $$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_congregation_member(p_congregation_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    RETURN QUERY
    SELECT v.id, v.name, v.event_id
    FROM public.vehicles v
    JOIN public.events e ON e.id = v.event_id
    WHERE e.congregation_id = p_congregation_id
      AND (p_event_id IS NULL OR v.event_id = p_event_id)
    ORDER BY v.name ASC;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public.list_environment_access_assignments(
    p_congregation_id UUID
) RETURNS TABLE (
    id UUID,
    congregation_id UUID,
    user_id UUID,
    role invitation_role,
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
    IF auth.uid() IS NULL THEN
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
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

-- Bloqueia concessão de permissões de visualização financeira no helper.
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

    IF v_perm IN (
        'view_financial_data', 'view_receipts', 'view_passages', 'view_passenger_lists'
    ) THEN
        RAISE EXCEPTION 'VIEW_FINANCIAL_NOT_CONFIGURABLE';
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
       AND NOT EXISTS (
           SELECT 1 FROM public.access_assignment_events aae
           WHERE aae.assignment_id = p_assignment_id
             AND public.is_event_coordinator(aae.event_id)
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

REVOKE ALL ON FUNCTION public.list_environment_members(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_environment_event_summaries(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_environment_vehicle_summaries(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_environment_access_assignments(UUID) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.list_environment_members(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_environment_event_summaries(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_environment_vehicle_summaries(UUID, UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_environment_access_assignments(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_access_assignment_permission(UUID, TEXT, BOOLEAN)
    TO authenticated, service_role;
