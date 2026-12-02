-- =====================================================================
-- SISTEMA DE GESTÃO LOGÍSTICA DE TRANSPORTE PARA ASSEMBLEIAS E CONGRESSOS
-- MIGRATION 20261129120000_environment_invitations_etapa_b.sql
-- ETAPA B: Convites seguros de ambiente (token hash) + aceite view-only
--
-- NÃO aplicar automaticamente em projeto remoto sem autorização expressa.
--
-- Regras:
-- 1. Apenas ADMIN do ambiente cria/lista/revoga convites de ambiente.
-- 2. Token secreto de alta entropia; banco guarda somente SHA-256 (hex).
-- 3. Aceite associa congregation_members.role = MEMBER (nunca ADMIN).
-- 4. Aceite NÃO cria event_staff, event_staff_permissions nem designações
--    de capitão/ajudante em veículos.
-- 5. Cliente não envia role/permissions/user_id como prova de autorização.
-- 6. Expiração: default 7 dias, máx. 30 (mesmos limites da Phase 1).
-- =====================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- Classifica convites legados vs convites de ingresso no ambiente (Etapa B).
ALTER TABLE public.invitations
    ADD COLUMN IF NOT EXISTS invite_kind TEXT NOT NULL DEFAULT 'LEGACY'
        CHECK (invite_kind IN ('LEGACY', 'ENVIRONMENT_MEMBERSHIP'));

ALTER TABLE public.invitations
    ADD COLUMN IF NOT EXISTS token_hash TEXT;

CREATE INDEX IF NOT EXISTS idx_invitations_token_hash
    ON public.invitations (token_hash)
    WHERE token_hash IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_invitations_congregation_status
    ON public.invitations (congregation_id, status);

-- ---------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_environment_admin(p_congregation_id UUID)
RETURNS BOOLEAN AS $$
BEGIN
    IF auth.uid() IS NULL THEN
        RETURN false;
    END IF;
    RETURN EXISTS (
        SELECT 1 FROM public.congregation_members
        WHERE congregation_id = p_congregation_id
          AND user_id = auth.uid()
          AND role = 'ADMIN'
          AND status = 'ACTIVE'
    );
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public._hash_invitation_token(p_token TEXT)
RETURNS TEXT AS $$
BEGIN
    IF p_token IS NULL OR length(trim(p_token)) < 32 THEN
        RETURN NULL;
    END IF;
    RETURN encode(digest(trim(p_token), 'sha256'), 'hex');
END;
$$ LANGUAGE plpgsql IMMUTABLE STRICT SET search_path = public;

-- ---------------------------------------------------------------------
-- Criar convite de ambiente (somente ADMIN)
-- Não aceita role/permissions do cliente. event_id opcional = escopo futuro
-- (metadado); NÃO concede event_staff no aceite.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.create_environment_invitation(
    p_email TEXT,
    p_congregation_id UUID,
    p_expires_in_days INTEGER DEFAULT 7,
    p_event_id UUID DEFAULT NULL
) RETURNS JSONB AS $$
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

    v_clean_email := lower(trim(COALESCE(p_email, '')));
    IF v_clean_email = '' OR position('@' in v_clean_email) = 0 THEN
        RAISE EXCEPTION 'INVALID_EMAIL';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.congregations WHERE id = p_congregation_id) THEN
        RAISE EXCEPTION 'CONGREGATION_NOT_FOUND';
    END IF;

    IF p_event_id IS NOT NULL THEN
        SELECT congregation_id INTO v_event_congregation_id
        FROM public.events
        WHERE id = p_event_id;
        IF v_event_congregation_id IS NULL OR v_event_congregation_id <> p_congregation_id THEN
            RAISE EXCEPTION 'EVENT_NOT_FOUND';
        END IF;
    END IF;

    -- Revoga pendentes anteriores do mesmo e-mail no mesmo ambiente (escopo Etapa B)
    UPDATE public.invitations
    SET status = 'REVOKED'
    WHERE lower(trim(email)) = v_clean_email
      AND congregation_id = p_congregation_id
      AND invite_kind = 'ENVIRONMENT_MEMBERSHIP'
      AND status = 'PENDING'
      AND (
          (p_event_id IS NULL AND event_id IS NULL)
          OR (p_event_id IS NOT NULL AND event_id = p_event_id)
      );

    v_expires_at := now() + (GREATEST(1, LEAST(COALESCE(p_expires_in_days, 7), 30)) || ' days')::INTERVAL;

    -- Token de 32 bytes (64 hex chars); somente o hash é persistido.
    v_token := encode(gen_random_bytes(32), 'hex');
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
        -- Coluna NOT NULL legada: valor ignorado no aceite ENVIRONMENT_MEMBERSHIP.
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
        jsonb_build_object(
            'email', v_clean_email,
            'invite_kind', 'ENVIRONMENT_MEMBERSHIP',
            'expires_at', v_expires_at,
            'initial_access', 'VIEW_ONLY_MEMBER'
        ),
        jsonb_build_object('token_returned_once', true)
    );

    -- Token em claro retornado UMA vez para montagem do link; nunca reconsultável.
    RETURN jsonb_build_object(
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
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- ---------------------------------------------------------------------
-- Aceitar convite de ambiente (token + e-mail + sessão)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.accept_environment_invitation(
    p_invitation_id UUID,
    p_token TEXT
) RETURNS JSONB AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_inv public.invitations;
    v_user_email TEXT;
    v_hash TEXT;
    v_already BOOLEAN := false;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    v_hash := public._hash_invitation_token(p_token);
    IF v_hash IS NULL THEN
        RAISE EXCEPTION 'INVALID_INVITATION_TOKEN';
    END IF;

    SELECT * INTO v_inv
    FROM public.invitations
    WHERE id = p_invitation_id
    FOR UPDATE;

    IF v_inv.id IS NULL THEN
        RAISE EXCEPTION 'INVITATION_NOT_FOUND';
    END IF;

    IF v_inv.invite_kind <> 'ENVIRONMENT_MEMBERSHIP' THEN
        RAISE EXCEPTION 'INVITATION_KIND_UNSUPPORTED';
    END IF;

    IF v_inv.token_hash IS NULL OR v_inv.token_hash <> v_hash THEN
        RAISE EXCEPTION 'INVALID_INVITATION_TOKEN';
    END IF;

    IF v_inv.status = 'ACCEPTED' THEN
        RAISE EXCEPTION 'INVITATION_ALREADY_ACCEPTED';
    END IF;
    IF v_inv.status = 'REVOKED' THEN
        RAISE EXCEPTION 'INVITATION_REVOKED';
    END IF;
    IF v_inv.status = 'EXPIRED' OR v_inv.expires_at < now() THEN
        UPDATE public.invitations SET status = 'EXPIRED' WHERE id = p_invitation_id;
        RAISE EXCEPTION 'INVITATION_EXPIRED';
    END IF;
    IF v_inv.status <> 'PENDING' THEN
        RAISE EXCEPTION 'INVITATION_NOT_PENDING';
    END IF;

    PERFORM public.ensure_profile_exists();

    SELECT lower(trim(email)) INTO v_user_email
    FROM public.profiles
    WHERE id = v_uid;

    IF v_user_email IS NULL OR v_user_email = '' THEN
        SELECT lower(trim(email)) INTO v_user_email
        FROM auth.users
        WHERE id = v_uid;
    END IF;

    IF v_user_email IS NULL OR lower(trim(v_inv.email)) <> v_user_email THEN
        RAISE EXCEPTION 'EMAIL_MISMATCH';
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM public.congregation_members
        WHERE congregation_id = v_inv.congregation_id
          AND user_id = v_uid
          AND status = 'ACTIVE'
    ) INTO v_already;

    -- Sempre MEMBER para novos vínculos. Nunca promove a ADMIN/COORDINATOR.
    -- Preserva papéis superiores já existentes (não faz downgrade).
    INSERT INTO public.congregation_members (
        congregation_id,
        user_id,
        role,
        status
    ) VALUES (
        v_inv.congregation_id,
        v_uid,
        'MEMBER',
        'ACTIVE'
    )
    ON CONFLICT (congregation_id, user_id) DO UPDATE SET
        role = CASE
            WHEN public.congregation_members.role = 'ADMIN' THEN 'ADMIN'
            WHEN public.congregation_members.role = 'COORDINATOR' THEN 'COORDINATOR'
            WHEN public.congregation_members.role = 'CAPTAIN' THEN 'CAPTAIN'
            ELSE 'MEMBER'
        END::public.member_role,
        status = 'ACTIVE',
        updated_at = now();

    -- Propositadamente NÃO insere event_staff / permissions / vehicle staff.

    UPDATE public.invitations
    SET status = 'ACCEPTED',
        accepted_at = now()
    WHERE id = p_invitation_id;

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
        v_inv.congregation_id,
        v_inv.event_id,
        v_uid,
        'MEMBER',
        'ACCEPT_ENVIRONMENT_INVITATION',
        'invitations',
        p_invitation_id,
        jsonb_build_object(
            'member_role', 'MEMBER',
            'already_member', v_already,
            'event_staff_created', false
        ),
        jsonb_build_object('scope_event_id', v_inv.event_id)
    );

    RETURN jsonb_build_object(
        'success', true,
        'invitation_id', p_invitation_id,
        'congregation_id', v_inv.congregation_id,
        'event_id', v_inv.event_id,
        'member_role', 'MEMBER',
        'already_member', v_already
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- ---------------------------------------------------------------------
-- Revogar (somente ADMIN, pendente)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.revoke_environment_invitation(
    p_invitation_id UUID
) RETURNS JSONB AS $$
DECLARE
    v_inv public.invitations;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_inv
    FROM public.invitations
    WHERE id = p_invitation_id
    FOR UPDATE;

    IF v_inv.id IS NULL THEN
        RAISE EXCEPTION 'INVITATION_NOT_FOUND';
    END IF;

    IF v_inv.invite_kind <> 'ENVIRONMENT_MEMBERSHIP' THEN
        RAISE EXCEPTION 'INVITATION_KIND_UNSUPPORTED';
    END IF;

    IF NOT public.is_environment_admin(v_inv.congregation_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF v_inv.status <> 'PENDING' THEN
        RAISE EXCEPTION 'INVITATION_NOT_PENDING';
    END IF;

    UPDATE public.invitations
    SET status = 'REVOKED'
    WHERE id = p_invitation_id;

    INSERT INTO public.audit_logs (
        congregation_id,
        event_id,
        actor_user_id,
        actor_role,
        action,
        entity_type,
        entity_id,
        after_data
    ) VALUES (
        v_inv.congregation_id,
        v_inv.event_id,
        auth.uid(),
        'ADMIN',
        'REVOKE_ENVIRONMENT_INVITATION',
        'invitations',
        p_invitation_id,
        jsonb_build_object('status', 'REVOKED')
    );

    RETURN jsonb_build_object('success', true, 'invitation_id', p_invitation_id);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- ---------------------------------------------------------------------
-- Listar convites do ambiente (somente ADMIN)
-- Não devolve token nem token_hash.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.list_environment_invitations(
    p_congregation_id UUID
) RETURNS TABLE (
    invitation_id UUID,
    email TEXT,
    congregation_id UUID,
    event_id UUID,
    status invitation_status,
    expires_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ,
    accepted_at TIMESTAMPTZ,
    invited_by UUID,
    invite_kind TEXT
) AS $$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_environment_admin(p_congregation_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Marca expirados pendentes (best-effort)
    UPDATE public.invitations i
    SET status = 'EXPIRED'
    WHERE i.congregation_id = p_congregation_id
      AND i.invite_kind = 'ENVIRONMENT_MEMBERSHIP'
      AND i.status = 'PENDING'
      AND i.expires_at < now();

    RETURN QUERY
    SELECT
        i.id,
        i.email,
        i.congregation_id,
        i.event_id,
        i.status,
        i.expires_at,
        i.created_at,
        i.accepted_at,
        i.invited_by,
        i.invite_kind
    FROM public.invitations i
    WHERE i.congregation_id = p_congregation_id
      AND i.invite_kind = 'ENVIRONMENT_MEMBERSHIP'
    ORDER BY i.created_at DESC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- ---------------------------------------------------------------------
-- Peek mínimo com token (sem vazar e-mail completo do destinatário)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.peek_environment_invitation(
    p_invitation_id UUID,
    p_token TEXT
) RETURNS JSONB AS $$
DECLARE
    v_inv public.invitations;
    v_hash TEXT;
    v_name TEXT;
    v_status TEXT;
BEGIN
    v_hash := public._hash_invitation_token(p_token);
    IF v_hash IS NULL THEN
        RAISE EXCEPTION 'INVALID_INVITATION_TOKEN';
    END IF;

    SELECT * INTO v_inv
    FROM public.invitations
    WHERE id = p_invitation_id;

    IF v_inv.id IS NULL
       OR v_inv.invite_kind <> 'ENVIRONMENT_MEMBERSHIP'
       OR v_inv.token_hash IS NULL
       OR v_inv.token_hash <> v_hash THEN
        RAISE EXCEPTION 'INVITATION_NOT_FOUND';
    END IF;

    IF v_inv.status = 'PENDING' AND v_inv.expires_at < now() THEN
        UPDATE public.invitations SET status = 'EXPIRED' WHERE id = p_invitation_id;
        v_status := 'EXPIRED';
    ELSE
        v_status := v_inv.status::TEXT;
    END IF;

    SELECT name INTO v_name FROM public.congregations WHERE id = v_inv.congregation_id;

    RETURN jsonb_build_object(
        'success', true,
        'invitation_id', v_inv.id,
        'status', v_status,
        'environment_name', COALESCE(v_name, ''),
        'congregation_id', v_inv.congregation_id,
        'expires_at', v_inv.expires_at,
        'email_hint', CASE
            WHEN position('@' in v_inv.email) > 2 THEN
                left(v_inv.email, 1) || '***' || substring(v_inv.email from position('@' in v_inv.email))
            ELSE '***'
        END
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- ---------------------------------------------------------------------
-- Recriar link: só ADMIN, só PENDING válido; emite NOVO token (rota o anterior)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.rotate_environment_invitation_token(
    p_invitation_id UUID
) RETURNS JSONB AS $$
DECLARE
    v_inv public.invitations;
    v_token TEXT;
    v_hash TEXT;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_inv
    FROM public.invitations
    WHERE id = p_invitation_id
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

    IF v_inv.expires_at < now() THEN
        UPDATE public.invitations SET status = 'EXPIRED' WHERE id = p_invitation_id;
        RAISE EXCEPTION 'INVITATION_EXPIRED';
    END IF;

    v_token := encode(gen_random_bytes(32), 'hex');
    v_hash := public._hash_invitation_token(v_token);

    UPDATE public.invitations
    SET token_hash = v_hash
    WHERE id = p_invitation_id;

    RETURN jsonb_build_object(
        'success', true,
        'invitation_id', p_invitation_id,
        'token', v_token,
        'expires_at', v_inv.expires_at
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION public.is_environment_admin(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public._hash_invitation_token(TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_environment_invitation(TEXT, UUID, INTEGER, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.accept_environment_invitation(UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.revoke_environment_invitation(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_environment_invitations(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.peek_environment_invitation(UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rotate_environment_invitation_token(UUID) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.is_environment_admin(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_environment_invitation(TEXT, UUID, INTEGER, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accept_environment_invitation(UUID, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.revoke_environment_invitation(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_environment_invitations(UUID) TO authenticated, service_role;
-- Peek pode ser usado antes do login (token prova posse do link).
GRANT EXECUTE ON FUNCTION public.peek_environment_invitation(UUID, TEXT) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.rotate_environment_invitation_token(UUID) TO authenticated, service_role;
