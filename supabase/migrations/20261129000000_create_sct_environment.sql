-- =====================================================================
-- SISTEMA DE GESTÃO LOGÍSTICA DE TRANSPORTE PARA ASSEMBLEIAS E CONGRESSOS
-- MIGRATION 20261129000000_create_sct_environment.sql
-- ETAPA A: Criação atômica do ambiente SCT (congregation) + primeiro ADMIN
--
-- NÃO aplicar automaticamente em projeto remoto sem autorização expressa.
-- =====================================================================

-- Cria o ambiente (tabela congregations) e associa auth.uid() como ADMIN
-- em uma única transação SECURITY DEFINER.
--
-- Controles de segurança:
-- 1. Requer sessão autenticada (auth.uid()).
-- 2. O papel ADMIN é atribuído somente a auth.uid() — nunca a um UUID do cliente.
-- 3. Se o usuário já possui membership ACTIVE, a criação é bloqueada
--    (evita multiambiente implícito nesta etapa; convites virão depois).
-- 4. Advisory lock por usuário evita corrida que criaria dois ambientes
--    para o mesmo criador.
-- 5. INSERT em congregations/congregation_members ocorre só via esta RPC
--    (RLS existente não permite insert direto do cliente).

CREATE OR REPLACE FUNCTION public.create_sct_environment(
    p_name TEXT,
    p_city TEXT,
    p_state TEXT,
    p_code TEXT DEFAULT NULL,
    p_country_code TEXT DEFAULT 'BR'
) RETURNS JSONB AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_name TEXT;
    v_city TEXT;
    v_state TEXT;
    v_code TEXT;
    v_country TEXT;
    v_existing_count INTEGER;
    v_environment_id UUID;
    v_member_id UUID;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Serializa criações concorrentes do mesmo usuário
    PERFORM pg_advisory_xact_lock(hashtext('create_sct_environment:' || v_uid::text));

    v_name := trim(COALESCE(p_name, ''));
    v_city := trim(COALESCE(p_city, ''));
    v_state := upper(trim(COALESCE(p_state, '')));
    v_code := NULLIF(trim(COALESCE(p_code, '')), '');
    v_country := upper(trim(COALESCE(p_country_code, 'BR')));

    IF v_name = '' THEN
        RAISE EXCEPTION 'INVALID_ENVIRONMENT_NAME';
    END IF;
    IF v_city = '' THEN
        RAISE EXCEPTION 'INVALID_ENVIRONMENT_CITY';
    END IF;
    IF v_state = '' OR char_length(v_state) < 2 THEN
        RAISE EXCEPTION 'INVALID_ENVIRONMENT_STATE';
    END IF;
    IF v_country = '' THEN
        v_country := 'BR';
    END IF;

    -- Garantir perfil antes do membership
    PERFORM public.ensure_profile_exists();

    SELECT COUNT(*) INTO v_existing_count
    FROM public.congregation_members
    WHERE user_id = v_uid
      AND status = 'ACTIVE';

    IF v_existing_count > 0 THEN
        RAISE EXCEPTION 'ENVIRONMENT_ALREADY_ASSOCIATED';
    END IF;

    INSERT INTO public.congregations (
        name,
        code,
        city,
        state,
        country_code
    ) VALUES (
        v_name,
        v_code,
        v_city,
        v_state,
        v_country
    ) RETURNING id INTO v_environment_id;

    INSERT INTO public.congregation_members (
        congregation_id,
        user_id,
        role,
        status
    ) VALUES (
        v_environment_id,
        v_uid,
        'ADMIN',
        'ACTIVE'
    ) RETURNING id INTO v_member_id;

    INSERT INTO public.audit_logs (
        congregation_id,
        actor_user_id,
        actor_role,
        action,
        entity_type,
        entity_id,
        after_data,
        metadata
    ) VALUES (
        v_environment_id,
        v_uid,
        'ADMIN',
        'CREATE_SCT_ENVIRONMENT',
        'congregations',
        v_environment_id,
        jsonb_build_object(
            'name', v_name,
            'city', v_city,
            'state', v_state,
            'code', v_code,
            'admin_user_id', v_uid,
            'membership_id', v_member_id
        ),
        jsonb_build_object('source', 'create_sct_environment')
    );

    RETURN jsonb_build_object(
        'success', true,
        'congregation_id', v_environment_id,
        'environment_id', v_environment_id,
        'name', v_name,
        'city', v_city,
        'state', v_state,
        'code', v_code,
        'member_role', 'ADMIN',
        'status', 'ACTIVE'
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION public.create_sct_environment(TEXT, TEXT, TEXT, TEXT, TEXT)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_sct_environment(TEXT, TEXT, TEXT, TEXT, TEXT)
    TO authenticated, service_role;

-- Garante grants das RPCs de leitura de membership usadas pelo app
GRANT EXECUTE ON FUNCTION public.get_my_congregations() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.ensure_profile_exists() TO authenticated, service_role;
