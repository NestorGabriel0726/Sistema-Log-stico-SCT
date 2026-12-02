-- =====================================================================
-- Convite deixa de confiar no e-mail editável de public.profiles.
--
-- accept_environment_invitation e a policy de SELECT em invitations
-- comparavam o convite com profiles.email. A policy de UPDATE do perfil
-- só exige id = auth.uid(), então a própria conta pode gravar o e-mail
-- de outra pessoa, enxergar convites desse endereço e aceitar um link
-- encaminhado. A identidade passa a ser auth.users.email.
--
-- assignment_covers_event é SECURITY DEFINER, não consulta auth.uid()
-- e estava exposta a authenticated. O aplicativo não a chama; só funções
-- internas, que continuam a executá-la como dono.
-- =====================================================================

CREATE OR REPLACE FUNCTION public.current_auth_email()
RETURNS TEXT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT pg_catalog.lower(pg_catalog.btrim(u.email))
    FROM auth.users AS u
    WHERE u.id = auth.uid()
      AND u.email IS NOT NULL
      AND pg_catalog.btrim(u.email) <> '';
$$;

REVOKE ALL ON FUNCTION public.current_auth_email() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.current_auth_email() TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.prevent_profile_email_impersonation()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_auth_email TEXT;
BEGIN
    SELECT pg_catalog.lower(pg_catalog.btrim(u.email))
      INTO v_auth_email
    FROM auth.users AS u
    WHERE u.id = NEW.id
      AND u.email IS NOT NULL
      AND pg_catalog.btrim(u.email) <> '';

    IF v_auth_email IS NULL THEN
        RETURN NEW;
    END IF;

    IF pg_catalog.lower(pg_catalog.btrim(COALESCE(NEW.email, '')))
       IS DISTINCT FROM v_auth_email THEN
        IF TG_OP = 'UPDATE' AND NEW.email IS NOT DISTINCT FROM OLD.email THEN
            RETURN NEW;
        END IF;
        RAISE EXCEPTION 'PROFILE_EMAIL_IMMUTABLE';
    END IF;

    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.prevent_profile_email_impersonation()
    FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_prevent_profile_email_impersonation ON public.profiles;
CREATE TRIGGER trg_prevent_profile_email_impersonation
    BEFORE INSERT OR UPDATE OF email ON public.profiles
    FOR EACH ROW
    EXECUTE FUNCTION public.prevent_profile_email_impersonation();

DROP POLICY IF EXISTS "Users can view invitations addressed to their email"
    ON public.invitations;
CREATE POLICY "Users can view invitations addressed to their email"
    ON public.invitations FOR SELECT
    TO public
    USING (
        pg_catalog.lower(pg_catalog.btrim(email)) = public.current_auth_email()
        OR (
            event_id IS NOT NULL
            AND public.is_event_coordinator(event_id)
        )
        OR EXISTS (
            SELECT 1
            FROM public.congregation_members AS cm
            WHERE cm.congregation_id = invitations.congregation_id
              AND cm.user_id = auth.uid()
              AND cm.role IN (
                  'ADMIN'::public.member_role,
                  'COORDINATOR'::public.member_role
              )
              AND cm.status = 'ACTIVE'
        )
    );

-- GRANT SELECT da tabela inteira não é reduzido por REVOKE de uma coluna
-- neste PostgreSQL. token_hash continua legível só para quem a policy já
-- deixa ver a linha (o próprio convidado, admin ou coordenador). O hash
-- não reconstrói o token. O bloqueio do aceite é auth.users.email.

CREATE OR REPLACE FUNCTION public.accept_environment_invitation(
    p_invitation_id UUID,
    p_token TEXT
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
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
    IF v_inv.status = 'EXPIRED' OR v_inv.expires_at < pg_catalog.now() THEN
        UPDATE public.invitations
        SET status = 'EXPIRED'
        WHERE id = p_invitation_id;
        RAISE EXCEPTION 'INVITATION_EXPIRED';
    END IF;
    IF v_inv.status <> 'PENDING' THEN
        RAISE EXCEPTION 'INVITATION_NOT_PENDING';
    END IF;

    PERFORM public.ensure_profile_exists();

    -- Identidade do provedor de autenticação, nunca profiles.email.
    SELECT pg_catalog.lower(pg_catalog.btrim(u.email))
      INTO v_user_email
    FROM auth.users AS u
    WHERE u.id = v_uid;

    IF v_user_email IS NULL
       OR v_user_email = ''
       OR pg_catalog.lower(pg_catalog.btrim(v_inv.email)) <> v_user_email THEN
        RAISE EXCEPTION 'EMAIL_MISMATCH';
    END IF;

    SELECT EXISTS (
        SELECT 1
        FROM public.congregation_members
        WHERE congregation_id = v_inv.congregation_id
          AND user_id = v_uid
          AND status = 'ACTIVE'
    ) INTO v_already;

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
        updated_at = pg_catalog.now();

    UPDATE public.invitations
    SET status = 'ACCEPTED',
        accepted_at = pg_catalog.now()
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
        pg_catalog.jsonb_build_object(
            'member_role', 'MEMBER',
            'already_member', v_already,
            'event_staff_created', false
        ),
        pg_catalog.jsonb_build_object('scope_event_id', v_inv.event_id)
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'invitation_id', p_invitation_id,
        'congregation_id', v_inv.congregation_id,
        'event_id', v_inv.event_id,
        'member_role', 'MEMBER',
        'already_member', v_already
    );
END;
$$;

REVOKE ALL ON FUNCTION public.accept_environment_invitation(UUID, TEXT)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_environment_invitation(UUID, TEXT)
    TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.assignment_covers_event(UUID, UUID)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.assignment_covers_event(UUID, UUID)
    TO service_role;
