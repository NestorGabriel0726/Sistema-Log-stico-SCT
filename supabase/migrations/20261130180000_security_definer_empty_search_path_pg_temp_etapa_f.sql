-- =====================================================================
-- ETAPA F — Complemento: search_path='' contra shadowing por pg_temp
-- NÃO aplicar remotamente sem autorização expressa.
--
-- Contexto PostgreSQL:
-- O schema temporário da sessão é pesquisado PRIMEIRO para relações
-- (tabelas/views), mesmo quando pg_temp NÃO está em search_path.
-- Mitigação efetiva: referências a relações SEMPRE schema-qualificadas
-- (public.*) + SET search_path = '' nas funções SECURITY DEFINER.
--
-- Auditoria dos corpos vigentes (A–F + stops/initial):
-- - Relações DML já usam public.* / auth.*
-- - Helpers já usam public.<fn>(...)
-- - Built-ins (now, jsonb_*, lower, trim, …) resolvem via pg_catalog
-- - Exceção: gen_random_bytes (pgcrypto) em create/rotate invitation
--   → reescritas abaixo com schema explícito (extensions|public)
--
-- Tipos/enums em DECLARE foram resolvidos no CREATE original (OID fixo);
-- ALTER SET search_path = '' não reabre resolução de tipos.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Preservar endurecimento do schema public
-- ---------------------------------------------------------------------
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM anon;
REVOKE CREATE ON SCHEMA public FROM authenticated;

-- ---------------------------------------------------------------------
-- 2. Funções que usam pgcrypto: reescrever com search_path='' + quals
-- ---------------------------------------------------------------------
DO $crypto$
DECLARE
    crypto_schema TEXT;
BEGIN
    SELECT n.nspname INTO crypto_schema
    FROM pg_catalog.pg_proc AS p
    JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
    WHERE p.proname = 'gen_random_bytes'
      AND pg_catalog.pg_get_function_identity_arguments(p.oid) = 'integer'
    ORDER BY CASE n.nspname
        WHEN 'extensions' THEN 0
        WHEN 'public' THEN 1
        ELSE 2
    END
    LIMIT 1;

    IF crypto_schema IS NULL THEN
        RAISE EXCEPTION
            'pgcrypto gen_random_bytes(integer) não encontrado. '
            'Aplique CREATE EXTENSION pgcrypto antes desta migration.';
    END IF;

    EXECUTE format(
        $f$
CREATE OR REPLACE FUNCTION public.create_environment_invitation(
    p_email TEXT,
    p_congregation_id UUID,
    p_expires_in_days INTEGER DEFAULT 7,
    p_event_id UUID DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $fn$
DECLARE
    v_uid UUID := auth.uid();
    v_clean_email TEXT;
    v_invitation_id UUID;
    v_expires_at TIMESTAMPTZ;
    v_token TEXT;
    v_token_hash TEXT;
    v_event_congregation_id UUID;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF NOT public.is_environment_admin(p_congregation_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    v_clean_email := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_email, '')));
    IF v_clean_email = ''
       OR pg_catalog.position('@' IN v_clean_email) = 0 THEN
        RAISE EXCEPTION 'INVALID_EMAIL';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.congregations AS c WHERE c.id = p_congregation_id
    ) THEN
        RAISE EXCEPTION 'CONGREGATION_NOT_FOUND';
    END IF;

    IF p_event_id IS NOT NULL THEN
        SELECT e.congregation_id INTO v_event_congregation_id
        FROM public.events AS e
        WHERE e.id = p_event_id;
        IF v_event_congregation_id IS NULL
           OR v_event_congregation_id <> p_congregation_id THEN
            RAISE EXCEPTION 'EVENT_NOT_FOUND';
        END IF;
    END IF;

    UPDATE public.invitations AS i
    SET status = 'REVOKED'
    WHERE pg_catalog.lower(pg_catalog.btrim(i.email)) = v_clean_email
      AND i.congregation_id = p_congregation_id
      AND i.invite_kind = 'ENVIRONMENT_MEMBERSHIP'
      AND i.status = 'PENDING'
      AND (
          (p_event_id IS NULL AND i.event_id IS NULL)
          OR (p_event_id IS NOT NULL AND i.event_id = p_event_id)
      );

    v_expires_at := pg_catalog.now()
        + ((pg_catalog.GREATEST(1, pg_catalog.LEAST(COALESCE(p_expires_in_days, 7), 30))
            || ' days')::INTERVAL);

    v_token := pg_catalog.encode(%I.gen_random_bytes(32), 'hex');
    v_token_hash := public._hash_invitation_token(v_token);

    INSERT INTO public.invitations (
        email,
        congregation_id,
        event_id,
        role,
        assigned_vehicle_id,
        status,
        expires_at,
        invited_by,
        invite_kind,
        token_hash
    ) VALUES (
        v_clean_email,
        p_congregation_id,
        p_event_id,
        'CAPTAIN_HELPER',
        NULL,
        'PENDING',
        v_expires_at,
        v_uid,
        'ENVIRONMENT_MEMBERSHIP',
        v_token_hash
    ) RETURNING id INTO v_invitation_id;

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
        p_congregation_id,
        p_event_id,
        v_uid,
        'ADMIN',
        'CREATE_ENVIRONMENT_INVITATION',
        'invitations',
        v_invitation_id,
        pg_catalog.jsonb_build_object(
            'email', v_clean_email,
            'invite_kind', 'ENVIRONMENT_MEMBERSHIP',
            'expires_at', v_expires_at,
            'initial_access', 'VIEW_ONLY_MEMBER'
        ),
        pg_catalog.jsonb_build_object('token_returned_once', true)
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'invitation_id', v_invitation_id,
        'email', v_clean_email,
        'congregation_id', p_congregation_id,
        'event_id', p_event_id,
        'expires_at', v_expires_at,
        'invite_kind', 'ENVIRONMENT_MEMBERSHIP',
        'token', v_token,
        'member_role_on_accept', 'MEMBER'
    );
END;
$fn$;
$f$,
        crypto_schema
    );

    EXECUTE format(
        $f$
CREATE OR REPLACE FUNCTION public.rotate_environment_invitation_token(
    p_invitation_id UUID
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $fn$
DECLARE
    v_inv public.invitations;
    v_token TEXT;
    v_hash TEXT;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_inv
    FROM public.invitations AS i
    WHERE i.id = p_invitation_id
    FOR UPDATE;

    IF v_inv.id IS NULL OR v_inv.invite_kind <> 'ENVIRONMENT_MEMBERSHIP' THEN
        RAISE EXCEPTION 'INVITATION_NOT_FOUND';
    END IF;

    IF NOT public.is_environment_admin(v_inv.congregation_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF v_inv.status <> 'PENDING' THEN
        RAISE EXCEPTION 'INVITATION_NOT_PENDING';
    END IF;

    IF v_inv.expires_at < pg_catalog.now() THEN
        UPDATE public.invitations AS i
        SET status = 'EXPIRED'
        WHERE i.id = p_invitation_id;
        RAISE EXCEPTION 'INVITATION_EXPIRED';
    END IF;

    v_token := pg_catalog.encode(%I.gen_random_bytes(32), 'hex');
    v_hash := public._hash_invitation_token(v_token);

    UPDATE public.invitations AS i
    SET token_hash = v_hash
    WHERE i.id = p_invitation_id;

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'invitation_id', p_invitation_id,
        'token', v_token,
        'expires_at', v_inv.expires_at
    );
END;
$fn$;
$f$,
        crypto_schema
    );
END;
$crypto$;

-- ---------------------------------------------------------------------
-- 3. Demais SECURITY DEFINER: search_path='' (corpos já public.*)
-- ---------------------------------------------------------------------
ALTER FUNCTION public.assign_vehicle_staff(UUID, UUID, UUID, UUID, UUID, UUID)
    SET search_path = '';

ALTER FUNCTION public.can_operate_vehicle_check(UUID, UUID, TEXT)
    SET search_path = '';

ALTER FUNCTION public.set_access_assignment_vehicles(UUID, UUID[])
    SET search_path = '';

ALTER FUNCTION public.set_captain_helper_check_flags(UUID, BOOLEAN, BOOLEAN)
    SET search_path = '';

ALTER FUNCTION public.assign_event_access(
    UUID, UUID, public.invitation_role, TEXT, UUID[], JSONB, UUID[], BOOLEAN, BOOLEAN
) SET search_path = '';

ALTER FUNCTION public.revoke_event_access(UUID)
    SET search_path = '';

ALTER FUNCTION public.set_access_assignment_permission(UUID, TEXT, BOOLEAN)
    SET search_path = '';

ALTER FUNCTION public.perform_checkin(UUID, public.trip_direction, BOOLEAN)
    SET search_path = '';

ALTER FUNCTION public.revert_checkin(UUID, public.trip_direction)
    SET search_path = '';

ALTER FUNCTION public.create_sct_environment(TEXT, TEXT, TEXT, TEXT, TEXT)
    SET search_path = '';

ALTER FUNCTION public.accept_environment_invitation(UUID, TEXT)
    SET search_path = '';

ALTER FUNCTION public.revoke_environment_invitation(UUID)
    SET search_path = '';

ALTER FUNCTION public.list_environment_invitations(UUID)
    SET search_path = '';

ALTER FUNCTION public.peek_environment_invitation(UUID, TEXT)
    SET search_path = '';

ALTER FUNCTION public.list_environment_members(UUID)
    SET search_path = '';

ALTER FUNCTION public.list_environment_event_summaries(UUID)
    SET search_path = '';

ALTER FUNCTION public.list_environment_vehicle_summaries(UUID, UUID)
    SET search_path = '';

ALTER FUNCTION public.list_environment_access_assignments(UUID)
    SET search_path = '';

ALTER FUNCTION public.has_event_permission(UUID, TEXT)
    SET search_path = '';

ALTER FUNCTION public.is_assigned_captain(UUID, UUID)
    SET search_path = '';

ALTER FUNCTION public.create_transport_event(
    TEXT, public.event_type, DATE, DATE, INTEGER, INTEGER, TIMESTAMPTZ, TIMESTAMPTZ, TIMESTAMPTZ, UUID
) SET search_path = '';

ALTER FUNCTION public.update_transport_event(
    UUID, TEXT, public.event_type, DATE, DATE, INTEGER, INTEGER,
    TIMESTAMPTZ, TIMESTAMPTZ, TIMESTAMPTZ, BOOLEAN, BOOLEAN, public.event_status
) SET search_path = '';

ALTER FUNCTION public.archive_transport_event(UUID)
    SET search_path = '';

ALTER FUNCTION public.upsert_vehicle_with_stops(
    UUID, UUID, TEXT, public.vehicle_type, INTEGER, INTEGER, JSONB, JSONB
) SET search_path = '';

ALTER FUNCTION public.replace_passenger_days(UUID, UUID[])
    SET search_path = '';

ALTER FUNCTION public.create_passage_group(
    UUID, TEXT, INTEGER, public.payment_method, JSONB, TEXT, BOOLEAN
) SET search_path = '';

ALTER FUNCTION public.update_passage_group(
    UUID, UUID, TEXT, public.payment_method, JSONB
) SET search_path = '';

ALTER FUNCTION public.allocate_passenger(UUID, UUID, UUID)
    SET search_path = '';

ALTER FUNCTION public.relocate_passenger(UUID, UUID, UUID)
    SET search_path = '';

ALTER FUNCTION public.get_event_team_details(UUID)
    SET search_path = '';

ALTER FUNCTION public.update_staff_permissions(UUID, UUID, JSONB)
    SET search_path = '';

ALTER FUNCTION public.remove_event_staff(UUID, UUID)
    SET search_path = '';

ALTER FUNCTION public.mark_passenger_desisted(UUID, TEXT)
    SET search_path = '';

ALTER FUNCTION public.record_payment(UUID, INTEGER, public.payment_method, TEXT)
    SET search_path = '';

ALTER FUNCTION public.handle_new_user()
    SET search_path = '';

ALTER FUNCTION public.ensure_profile_exists()
    SET search_path = '';

ALTER FUNCTION public.get_my_congregations()
    SET search_path = '';

ALTER FUNCTION public.get_my_pending_invitations()
    SET search_path = '';

DO $legacy$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc AS p
        JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'revoke_invitation'
          AND pg_catalog.pg_get_function_identity_arguments(p.oid) = 'uuid'
    ) THEN
        EXECUTE 'ALTER FUNCTION public.revoke_invitation(UUID) SET search_path = ''''';
        EXECUTE 'REVOKE ALL ON FUNCTION public.revoke_invitation(UUID) FROM PUBLIC, anon, authenticated';
    END IF;
END;
$legacy$;

-- ---------------------------------------------------------------------
-- 4. Reafirmar EXECUTE mínimo (não ampliar superfície)
-- ---------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.create_environment_invitation(TEXT, UUID, INTEGER, UUID)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rotate_environment_invitation_token(UUID)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_environment_invitation(TEXT, UUID, INTEGER, UUID)
    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.rotate_environment_invitation_token(UUID)
    TO authenticated, service_role;

COMMENT ON FUNCTION public.create_environment_invitation(TEXT, UUID, INTEGER, UUID) IS
'Etapa F 180000: search_path=''''; gen_random_bytes schema-qualificado; anti pg_temp.';
COMMENT ON FUNCTION public.rotate_environment_invitation_token(UUID) IS
'Etapa F 180000: search_path=''''; gen_random_bytes schema-qualificado; anti pg_temp.';
