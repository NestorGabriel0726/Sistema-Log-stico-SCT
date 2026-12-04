-- =====================================================================
-- TESTE pgTAP — SEGURANÇA DE BANCO, PERFIS, CONVITES E RLS
-- Arquivo: supabase/tests/database_security_test.sql
-- Convertido de forma controlada para pgTAP válido (Fase 1.1),
-- preservando todos os cenários de isolamento, convites e anti-escalada
-- alinhados às Etapas A–F e Fase 1 (sem dependência de seed externo).
-- =====================================================================

BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap;

SELECT plan(13);

CREATE TEMP TABLE _dbsec_vars (
    k TEXT PRIMARY KEY,
    v TEXT NOT NULL
);
GRANT SELECT ON TABLE _dbsec_vars TO authenticated;

DO $$
DECLARE
    u_admin_a UUID := '11111111-1111-4111-8111-111111111111';
    u_new_user UUID := '77777777-7777-4777-8777-777777777777';
    u_member_b UUID := '88888888-8888-4888-8888-888888888888';
    u_unauth UUID := '99999999-9999-4999-8999-999999999999';
    cong_a UUID := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    cong_b UUID := 'bbbbbbbb-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    v_res JSONB;
BEGIN
    INSERT INTO auth.users (id, email, aud, role, encrypted_password, email_confirmed_at, created_at, updated_at)
    VALUES
        (u_admin_a, 'dbsec.admin.a@sct.test', 'authenticated', 'authenticated', '', now(), now(), now()),
        (u_new_user, 'dbsec.novo@sct.test', 'authenticated', 'authenticated', '', now(), now(), now()),
        (u_member_b, 'dbsec.membro.b@sct.test', 'authenticated', 'authenticated', '', now(), now(), now()),
        (u_unauth, 'dbsec.semvinculo@sct.test', 'authenticated', 'authenticated', '', now(), now(), now())
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.profiles (id, email, full_name)
    VALUES
        (u_admin_a, 'dbsec.admin.a@sct.test', 'Admin A'),
        (u_new_user, 'dbsec.novo@sct.test', 'Novo Usuário'),
        (u_member_b, 'dbsec.membro.b@sct.test', 'Membro B'),
        (u_unauth, 'dbsec.semvinculo@sct.test', 'Sem Vínculo')
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.congregations (id, name, code, city, state)
    VALUES
        (cong_a, 'Congregação Sul', 'DBSEC-001', 'Salvador', 'BA'),
        (cong_b, 'Congregação Norte', 'DBSEC-002', 'Feira de Santana', 'BA');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status)
    VALUES
        (cong_a, u_admin_a, 'ADMIN', 'ACTIVE'),
        (cong_b, u_member_b, 'MEMBER', 'ACTIVE');

    -- Admin A cria convite válido de ambiente (Etapa B com token_hash)
    PERFORM set_config('request.jwt.claims', json_build_object('sub', u_admin_a::TEXT, 'email', 'dbsec.admin.a@sct.test')::TEXT, true);
    v_res := public.create_environment_invitation('dbsec.novo@sct.test', cong_a, 7, NULL);
    INSERT INTO _dbsec_vars (k, v) VALUES
        ('inv_valid_id', v_res->>'invitation_id'),
        ('inv_valid_token', v_res->>'token');

    -- Convite para outro e-mail
    v_res := public.create_environment_invitation('outro.destinatario@sct.test', cong_a, 7, NULL);
    INSERT INTO _dbsec_vars (k, v) VALUES
        ('inv_other_id', v_res->>'invitation_id'),
        ('inv_other_token', v_res->>'token');
END;
$$;

-- 1. Idempotência de perfil
INSERT INTO public.profiles (id, email, full_name)
VALUES ('77777777-7777-4777-8777-777777777777'::UUID, 'dbsec.novo@sct.test', 'Novo Usuário Atualizado')
ON CONFLICT (id) DO UPDATE SET full_name = EXCLUDED.full_name;

SELECT is(
    (SELECT count(*)::INTEGER FROM public.profiles WHERE id = '77777777-7777-4777-8777-777777777777'::UUID),
    1,
    '1. Perfil criado e atualizado de forma idempotente sem duplicação'
);

-- 2. RPC legada create_invitation permanece desabilitada
SELECT throws_like(
    $$
    SELECT public.create_invitation(
        'legado@sct.test',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::UUID,
        NULL,
        'BUS_CAPTAIN'::public.invitation_role,
        NULL,
        7
    )
    $$,
    '%LEGACY_INVITATION_DISABLED%',
    '2. create_invitation legado permanece desabilitada (LEGACY_INVITATION_DISABLED)'
);

-- 3. Aceite válido de convite de ambiente cria vínculo MEMBER (nunca ADMIN)
SET LOCAL ROLE authenticated;

DO $$
BEGIN
    PERFORM set_config(
        'request.jwt.claims',
        json_build_object('sub', '77777777-7777-4777-8777-777777777777', 'email', 'dbsec.novo@sct.test')::TEXT,
        true
    );
END;
$$;

-- Executar a RPC uma única vez e consultar o vínculo em uma nova
-- instrução, para que a leitura RLS observe os efeitos já persistidos.
SELECT public.accept_environment_invitation(
    (SELECT v::UUID FROM _dbsec_vars WHERE k = 'inv_valid_id'),
    (SELECT v FROM _dbsec_vars WHERE k = 'inv_valid_token')
) AS dbsec_t3_accept_result
\gset

SELECT ok(
    (:'dbsec_t3_accept_result'::JSONB->>'success')::BOOLEAN = true
    AND (:'dbsec_t3_accept_result'::JSONB->>'member_role') = 'MEMBER'
    AND (:'dbsec_t3_accept_result'::JSONB->>'congregation_id')::UUID
        = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::UUID
    AND EXISTS (
        SELECT 1
        FROM public.congregation_members
        WHERE congregation_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::UUID
          AND user_id = '77777777-7777-4777-8777-777777777777'::UUID
          AND role = 'MEMBER'::public.member_role
          AND status = 'ACTIVE'
    ),
    '3. Aceite válido de convite associa conta como MEMBER ativo'
);

-- 4. Reutilização de convite já aceito é bloqueada
SELECT throws_ok(
    $$
    SELECT public.accept_environment_invitation(
        (SELECT v::UUID FROM _dbsec_vars WHERE k = 'inv_valid_id'),
        (SELECT v FROM _dbsec_vars WHERE k = 'inv_valid_token')
    )
    $$,
    'P0001',
    'INVITATION_ALREADY_ACCEPTED',
    '4. Convite já aceito não pode ser reutilizado'
);

-- 5. Convite destinado a outro e-mail é rejeitado
SELECT throws_like(
    $$
    SELECT public.accept_environment_invitation(
        (SELECT v::UUID FROM _dbsec_vars WHERE k = 'inv_other_id'),
        (SELECT v FROM _dbsec_vars WHERE k = 'inv_other_token')
    )
    $$,
    '%EMAIL_MISMATCH%',
    '5. Convite destinado a outro e-mail rejeitado (EMAIL_MISMATCH)'
);

-- 6. Auto-promoção de role em congregation_members bloqueada por ACL/RLS
-- O papel authenticated possui somente SELECT nesta tabela. A tentativa
-- direta de UPDATE deve falhar com insufficient_privilege (SQLSTATE 42501).
SELECT throws_ok(
    $$
    UPDATE public.congregation_members
    SET role = 'ADMIN'::public.member_role
    WHERE user_id = '77777777-7777-4777-8777-777777777777'::UUID
    RETURNING id
    $$,
    '42501',
    NULL,
    '6a. Tentativa de auto-promoção para ADMIN bloqueada por falta de privilégio (42501)'
);

-- Confirmar o estado persistido em uma instrução separada, ainda sob
-- authenticated e com o mesmo JWT; ausência do vínculo também falha.
SELECT ok(
    EXISTS (
        SELECT 1 FROM public.congregation_members
        WHERE congregation_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::UUID
          AND user_id = '77777777-7777-4777-8777-777777777777'::UUID
          AND role = 'MEMBER'::public.member_role
          AND status = 'ACTIVE'
    )
    AND NOT EXISTS (
        SELECT 1 FROM public.congregation_members
        WHERE user_id = '77777777-7777-4777-8777-777777777777'::UUID
          AND role = 'ADMIN'::public.member_role
    ),
    '6b. Após tentativa de auto-promoção, vínculo permanece MEMBER ativo e sem papel ADMIN visível'
);

-- 7. Usuário sem membership não visualiza congregações
DO $$
BEGIN
    PERFORM set_config(
        'request.jwt.claims',
        json_build_object('sub', '99999999-9999-4999-8999-999999999999', 'email', 'dbsec.semvinculo@sct.test')::TEXT,
        true
    );
END;
$$;

SELECT is(
    (SELECT count(*)::INTEGER FROM public.congregations),
    0,
    '7. Usuário sem membership não visualiza nenhuma congregação via RLS'
);

-- 8. Usuário sem convite não visualiza convites alheios
SELECT is(
    (SELECT count(*)::INTEGER FROM public.invitations),
    0,
    '8. Usuário sem vínculo não visualiza convites de outros usuários via RLS'
);

-- 9. Isolamento estrito entre congregações
DO $$
BEGIN
    PERFORM set_config(
        'request.jwt.claims',
        json_build_object('sub', '88888888-8888-4888-8888-888888888888', 'email', 'dbsec.membro.b@sct.test')::TEXT,
        true
    );
END;
$$;

SELECT ok(
    (SELECT count(*) FROM public.congregations WHERE id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::UUID) = 0
    AND (SELECT count(*) FROM public.congregations WHERE id = 'bbbbbbbb-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::UUID) = 1,
    '9. Membro da Congregação B vê apenas Congregação B (nunca Congregação A)'
);

-- 10. Membro comum não pode criar convite administrativo
SELECT throws_like(
    $$
    SELECT public.create_environment_invitation(
        'hacker@sct.test',
        'bbbbbbbb-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::UUID,
        7,
        NULL
    )
    $$,
    '%PERMISSION_DENIED%',
    '10. Membro comum bloqueado ao tentar criar convite de ambiente'
);

-- 11. Token em texto claro nunca é persistido em invitations (somente token_hash)
RESET ROLE;

SELECT ok(
    EXISTS (
        SELECT 1
        FROM public.invitations
        WHERE id = (SELECT v::UUID FROM _dbsec_vars WHERE k = 'inv_valid_id')
          AND token_hash IS NOT NULL
          AND length(token_hash) = 64
          AND token_hash <> (SELECT v FROM _dbsec_vars WHERE k = 'inv_valid_token')
    ),
    '11. Convite armazena exclusivamente token_hash SHA-256 (64 hex chars)'
);

-- 12. Escalada direta em event_staff_permissions bloqueada por RLS para membro comum
SET LOCAL ROLE authenticated;

DO $$
BEGIN
    PERFORM set_config(
        'request.jwt.claims',
        json_build_object('sub', '88888888-8888-4888-8888-888888888888', 'email', 'dbsec.membro.b@sct.test')::TEXT,
        true
    );
END;
$$;

SELECT throws_ok(
    $$
    INSERT INTO public.event_staff_permissions (event_staff_id, permission, is_granted)
    VALUES ('11111111-1111-4111-8111-111111111111'::UUID, 'manage_payments', true)
    $$,
    '42501',
    NULL,
    '12. Escalada direta em event_staff_permissions bloqueada por RLS (42501)'
);

RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
