-- =====================================================================
-- ETAPA F — Auditoria final SECURITY DEFINER / search_path / EXECUTE
-- NÃO aplicar remotamente sem autorização expressa.
--
-- Riscos comprovados tratados:
-- 1) Schema public gravável por papéis de cliente → shadowing com
--    search_path=public. Mitigação: REVOKE CREATE ON SCHEMA public.
-- 2) search_path contendo pg_temp em funções privilegiadas.
-- 3) Funções internas (_active_*, _hash_*) potencialmente executáveis.
-- 4) Helpers sensíveis ainda com search_path=public sem path vazio.
--
-- Preferência: SET search_path = '' + referências public./auth. qualificadas.
-- Marcador DELETE físico (160000) permanece intacto (sem GUC).
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Schema public: não confiável para CREATE por clientes
-- ---------------------------------------------------------------------
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM anon;
REVOKE CREATE ON SCHEMA public FROM authenticated;

-- ---------------------------------------------------------------------
-- 2. Helpers críticos com search_path vazio
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_environment_admin(p_congregation_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF auth.uid() IS NULL THEN
        RETURN false;
    END IF;
    RETURN EXISTS (
        SELECT 1
        FROM public.congregation_members AS cm
        WHERE cm.congregation_id = p_congregation_id
          AND cm.user_id = auth.uid()
          AND cm.role = 'ADMIN'
          AND cm.status = 'ACTIVE'
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.is_congregation_member(p_congregation_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF auth.uid() IS NULL THEN
        RETURN false;
    END IF;
    RETURN EXISTS (
        SELECT 1
        FROM public.congregation_members AS cm
        WHERE cm.congregation_id = p_congregation_id
          AND cm.user_id = auth.uid()
          AND cm.status = 'ACTIVE'
    );
END;
$$;

-- digest/pgcrypto: schema pode ser public (migrations locais) ou extensions
-- (Supabase hospedado). Resolve na aplicação da migration.
DO $migrate$
DECLARE
    digest_schema TEXT;
BEGIN
    SELECT n.nspname INTO digest_schema
    FROM pg_catalog.pg_proc AS p
    JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
    WHERE p.proname = 'digest'
      AND pg_catalog.pg_get_function_identity_arguments(p.oid)
          IN ('text, text', 'bytea, text')
    ORDER BY CASE n.nspname
        WHEN 'extensions' THEN 0
        WHEN 'public' THEN 1
        ELSE 2
    END
    LIMIT 1;

    IF digest_schema IS NULL THEN
        RAISE EXCEPTION
            'pgcrypto digest() não encontrado (extensions/public). '
            'Aplique CREATE EXTENSION pgcrypto antes desta migration.';
    END IF;

    EXECUTE format(
        $f$
CREATE OR REPLACE FUNCTION public._hash_invitation_token(p_token TEXT)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
STRICT
SET search_path = ''
AS $fn$
BEGIN
    IF p_token IS NULL
       OR pg_catalog.length(pg_catalog.btrim(p_token)) < 32 THEN
        RETURN NULL;
    END IF;
    RETURN pg_catalog.encode(
        %I.digest(pg_catalog.btrim(p_token), 'sha256'),
        'hex'
    );
END;
$fn$;
$f$,
        digest_schema
    );
END;
$migrate$;

CREATE OR REPLACE FUNCTION public.assignment_covers_event(
    p_assignment_id UUID,
    p_event_id UUID
) RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_scope TEXT;
    v_cong UUID;
    v_event_cong UUID;
    v_revoked TIMESTAMPTZ;
BEGIN
    SELECT a.scope_kind, a.congregation_id, a.revoked_at
      INTO v_scope, v_cong, v_revoked
    FROM public.access_assignments AS a
    WHERE a.id = p_assignment_id;

    IF v_scope IS NULL OR v_revoked IS NOT NULL THEN
        RETURN false;
    END IF;

    SELECT e.congregation_id INTO v_event_cong
    FROM public.events AS e
    WHERE e.id = p_event_id;

    IF v_event_cong IS NULL OR v_event_cong <> v_cong THEN
        RETURN false;
    END IF;

    IF v_scope = 'ALL_EVENTS' THEN
        RETURN true;
    END IF;

    RETURN EXISTS (
        SELECT 1
        FROM public.access_assignment_events AS aae
        WHERE aae.assignment_id = p_assignment_id
          AND aae.event_id = p_event_id
    );
END;
$$;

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
      AND public.assignment_covers_event(a.id, p_event_id);
END;
$$;

CREATE OR REPLACE FUNCTION public.has_entered_access_assignment_model(
    p_congregation_id UUID
) RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF auth.uid() IS NULL OR p_congregation_id IS NULL THEN
        RETURN false;
    END IF;
    RETURN EXISTS (
        SELECT 1
        FROM public.access_assignments AS a
        WHERE a.congregation_id = p_congregation_id
          AND a.user_id = auth.uid()
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.has_active_access_assignments(
    p_congregation_id UUID
) RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF auth.uid() IS NULL OR p_congregation_id IS NULL THEN
        RETURN false;
    END IF;
    RETURN EXISTS (
        SELECT 1
        FROM public.access_assignments AS a
        WHERE a.congregation_id = p_congregation_id
          AND a.user_id = auth.uid()
          AND a.revoked_at IS NULL
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.trg_preserve_access_assignment_history()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    RAISE EXCEPTION
        'ACCESS_ASSIGNMENT_HARD_DELETE_FORBIDDEN: use public.revoke_event_access (revoked_at). '
        'Exclusão física permanente está desabilitada; histórico do marcador '
        'has_entered_access_assignment_model deve ser preservado.';
END;
$$;

CREATE OR REPLACE FUNCTION public.prevent_membership_privilege_escalation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF auth.uid() IS NULL THEN
        RETURN NEW;
    END IF;
    IF NEW.user_id = auth.uid() THEN
        IF NEW.role IS DISTINCT FROM OLD.role
           OR NEW.status IS DISTINCT FROM OLD.status THEN
            -- Ninguém (nem ADMIN) altera a própria membership via cliente.
            RAISE EXCEPTION 'CANNOT_MODIFY_OWN_MEMBERSHIP';
        END IF;
    END IF;
    RETURN NEW;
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
    IF v_cong IS NULL THEN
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
        SELECT 1
        FROM public.event_staff AS es
        WHERE es.event_id = p_event_id
          AND es.user_id = auth.uid()
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.create_invitation(
    p_email TEXT,
    p_congregation_id UUID,
    p_event_id UUID DEFAULT NULL,
    p_role public.invitation_role DEFAULT 'BUS_CAPTAIN',
    p_assigned_vehicle_id UUID DEFAULT NULL,
    p_expires_in_days INTEGER DEFAULT 7
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    RAISE EXCEPTION 'LEGACY_INVITATION_DISABLED';
END;
$$;

CREATE OR REPLACE FUNCTION public.accept_invitation(
    p_invitation_id UUID
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    RAISE EXCEPTION 'LEGACY_INVITATION_DISABLED';
END;
$$;

-- ---------------------------------------------------------------------
-- 3. Remover pg_temp do search_path (funções grandes já majoritariamente
--    public.*; schema public deixa de ser CREATE-ável por clientes).
-- ---------------------------------------------------------------------
ALTER FUNCTION public.assign_vehicle_staff(UUID, UUID, UUID, UUID, UUID, UUID)
    SET search_path = public;

ALTER FUNCTION public.can_operate_vehicle_check(UUID, UUID, TEXT)
    SET search_path = public;

ALTER FUNCTION public.set_access_assignment_vehicles(UUID, UUID[])
    SET search_path = public;

ALTER FUNCTION public.set_captain_helper_check_flags(UUID, BOOLEAN, BOOLEAN)
    SET search_path = public;

ALTER FUNCTION public.assign_event_access(
    UUID, UUID, public.invitation_role, TEXT, UUID[], JSONB, UUID[], BOOLEAN, BOOLEAN
) SET search_path = public;

ALTER FUNCTION public.revoke_event_access(UUID)
    SET search_path = public;

ALTER FUNCTION public.set_access_assignment_permission(UUID, TEXT, BOOLEAN)
    SET search_path = public;

ALTER FUNCTION public.perform_checkin(UUID, public.trip_direction, BOOLEAN)
    SET search_path = public;

ALTER FUNCTION public.revert_checkin(UUID, public.trip_direction)
    SET search_path = public;

ALTER FUNCTION public.create_sct_environment(TEXT, TEXT, TEXT, TEXT, TEXT)
    SET search_path = public;

ALTER FUNCTION public.create_environment_invitation(TEXT, UUID, INTEGER, UUID)
    SET search_path = public;

ALTER FUNCTION public.accept_environment_invitation(UUID, TEXT)
    SET search_path = public;

ALTER FUNCTION public.revoke_environment_invitation(UUID)
    SET search_path = public;

ALTER FUNCTION public.list_environment_invitations(UUID)
    SET search_path = public;

ALTER FUNCTION public.peek_environment_invitation(UUID, TEXT)
    SET search_path = public;

ALTER FUNCTION public.rotate_environment_invitation_token(UUID)
    SET search_path = public;

ALTER FUNCTION public.list_environment_members(UUID)
    SET search_path = public;

ALTER FUNCTION public.list_environment_event_summaries(UUID)
    SET search_path = public;

ALTER FUNCTION public.list_environment_vehicle_summaries(UUID, UUID)
    SET search_path = public;

ALTER FUNCTION public.list_environment_access_assignments(UUID)
    SET search_path = public;

ALTER FUNCTION public.has_event_permission(UUID, TEXT)
    SET search_path = public;

ALTER FUNCTION public.is_assigned_captain(UUID, UUID)
    SET search_path = public;

-- Operacionais legados (stops) ainda com pg_temp em versões anteriores.
ALTER FUNCTION public.create_transport_event(
    TEXT, public.event_type, DATE, DATE, INTEGER, INTEGER, TIMESTAMPTZ, TIMESTAMPTZ, TIMESTAMPTZ, UUID
) SET search_path = public;

ALTER FUNCTION public.update_transport_event(
    UUID, TEXT, public.event_type, DATE, DATE, INTEGER, INTEGER,
    TIMESTAMPTZ, TIMESTAMPTZ, TIMESTAMPTZ, BOOLEAN, BOOLEAN, public.event_status
) SET search_path = public;

ALTER FUNCTION public.archive_transport_event(UUID)
    SET search_path = public;

ALTER FUNCTION public.upsert_vehicle_with_stops(
    UUID, UUID, TEXT, public.vehicle_type, INTEGER, INTEGER, JSONB, JSONB
) SET search_path = public;

ALTER FUNCTION public.replace_passenger_days(UUID, UUID[])
    SET search_path = public;

ALTER FUNCTION public.create_passage_group(
    UUID, TEXT, INTEGER, public.payment_method, JSONB, TEXT, BOOLEAN
) SET search_path = public;

ALTER FUNCTION public.update_passage_group(
    UUID, UUID, TEXT, public.payment_method, JSONB
) SET search_path = public;

ALTER FUNCTION public.allocate_passenger(UUID, UUID, UUID)
    SET search_path = public;

ALTER FUNCTION public.relocate_passenger(UUID, UUID, UUID)
    SET search_path = public;

ALTER FUNCTION public.get_event_team_details(UUID)
    SET search_path = public;

ALTER FUNCTION public.update_staff_permissions(UUID, UUID, JSONB)
    SET search_path = public;

ALTER FUNCTION public.remove_event_staff(UUID, UUID)
    SET search_path = public;

ALTER FUNCTION public.mark_passenger_desisted(UUID, TEXT)
    SET search_path = public;

ALTER FUNCTION public.record_payment(UUID, INTEGER, public.payment_method, TEXT)
    SET search_path = public;

ALTER FUNCTION public.handle_new_user()
    SET search_path = public;

ALTER FUNCTION public.ensure_profile_exists()
    SET search_path = public;

ALTER FUNCTION public.get_my_congregations()
    SET search_path = public;

ALTER FUNCTION public.get_my_pending_invitations()
    SET search_path = public;

-- revoke_invitation legado: manter desabilitado ao app (se ainda existir).
DO $legacy$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public' AND p.proname = 'revoke_invitation'
          AND pg_catalog.pg_get_function_identity_arguments(p.oid) = 'uuid'
    ) THEN
        EXECUTE 'ALTER FUNCTION public.revoke_invitation(UUID) SET search_path = public';
        EXECUTE 'REVOKE ALL ON FUNCTION public.revoke_invitation(UUID) FROM PUBLIC, anon, authenticated';
    END IF;
END;
$legacy$;

-- ---------------------------------------------------------------------
-- 4. EXECUTE mínimo — internos sem EXECUTE para clientes
-- ---------------------------------------------------------------------
REVOKE ALL ON FUNCTION public._hash_invitation_token(TEXT)
    FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._active_access_roles_for_event(UUID)
    FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.trg_preserve_access_assignment_history()
    FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.prevent_membership_privilege_escalation()
    FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.create_invitation(
    TEXT, UUID, UUID, public.invitation_role, UUID, INTEGER
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.accept_invitation(UUID)
    FROM PUBLIC, anon, authenticated;
-- service_role mantém EXECUTE (stubs ainda levantam LEGACY_INVITATION_DISABLED).
GRANT EXECUTE ON FUNCTION public.create_invitation(
    TEXT, UUID, UUID, public.invitation_role, UUID, INTEGER
) TO service_role;
GRANT EXECUTE ON FUNCTION public.accept_invitation(UUID)
    TO service_role;

REVOKE ALL ON FUNCTION public.is_environment_admin(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.is_congregation_member(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.has_entered_access_assignment_model(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.has_active_access_assignments(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.assignment_covers_event(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.is_event_coordinator(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.is_event_member(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.has_event_permission(UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.can_operate_vehicle_check(UUID, UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.is_assigned_captain(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.assign_event_access(
    UUID, UUID, public.invitation_role, TEXT, UUID[], JSONB, UUID[], BOOLEAN, BOOLEAN
) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.revoke_event_access(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_access_assignment_permission(UUID, TEXT, BOOLEAN)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_access_assignment_vehicles(UUID, UUID[])
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_captain_helper_check_flags(UUID, BOOLEAN, BOOLEAN)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.perform_checkin(UUID, public.trip_direction, BOOLEAN)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.revert_checkin(UUID, public.trip_direction)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_sct_environment(TEXT, TEXT, TEXT, TEXT, TEXT)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_environment_invitation(TEXT, UUID, INTEGER, UUID)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.accept_environment_invitation(UUID, TEXT)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.revoke_environment_invitation(UUID)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_environment_invitations(UUID)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rotate_environment_invitation_token(UUID)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_environment_members(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_environment_event_summaries(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_environment_vehicle_summaries(UUID, UUID)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_environment_access_assignments(UUID)
    FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.peek_environment_invitation(UUID, TEXT)
    FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.peek_environment_invitation(UUID, TEXT)
    TO anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.is_environment_admin(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_congregation_member(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.has_entered_access_assignment_model(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.has_active_access_assignments(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.assignment_covers_event(UUID, UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_event_coordinator(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_event_member(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.has_event_permission(UUID, TEXT)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_operate_vehicle_check(UUID, UUID, TEXT)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_assigned_captain(UUID, UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.assign_event_access(
    UUID, UUID, public.invitation_role, TEXT, UUID[], JSONB, UUID[], BOOLEAN, BOOLEAN
) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.revoke_event_access(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_access_assignment_permission(UUID, TEXT, BOOLEAN)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_access_assignment_vehicles(UUID, UUID[])
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_captain_helper_check_flags(UUID, BOOLEAN, BOOLEAN)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.perform_checkin(UUID, public.trip_direction, BOOLEAN)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.revert_checkin(UUID, public.trip_direction)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_sct_environment(TEXT, TEXT, TEXT, TEXT, TEXT)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_environment_invitation(TEXT, UUID, INTEGER, UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accept_environment_invitation(UUID, TEXT)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.revoke_environment_invitation(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_environment_invitations(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.rotate_environment_invitation_token(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_environment_members(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_environment_event_summaries(UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_environment_vehicle_summaries(UUID, UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_environment_access_assignments(UUID)
    TO authenticated, service_role;

COMMENT ON FUNCTION public.has_entered_access_assignment_model(UUID) IS
'Etapa F audit 170000: search_path=''''; marcador inclusive revoked; DELETE bloqueado.';
COMMENT ON FUNCTION public.trg_preserve_access_assignment_history() IS
'Etapa F audit 170000: search_path=''''; bloqueio permanente de DELETE físico (sem GUC).';
COMMENT ON FUNCTION public._hash_invitation_token(TEXT) IS
'Etapa F audit 170000: search_path=''''; digest qualificado (extensions|public).';
