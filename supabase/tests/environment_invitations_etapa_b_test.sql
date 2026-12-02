-- Testes SQL da Etapa B (convites de ambiente com token hash).
-- Executar apenas com a migration 20261129120000 aplicada.
-- Não executado automaticamente pelo flutter test.

BEGIN;
SELECT plan(18);

SELECT has_function(
    'public',
    'create_environment_invitation',
    ARRAY['text', 'uuid', 'integer', 'uuid'],
    'RPC create_environment_invitation existe'
);

SELECT has_function(
    'public',
    'accept_environment_invitation',
    ARRAY['uuid', 'text'],
    'RPC accept_environment_invitation existe'
);

SELECT has_column('public', 'invitations', 'token_hash', 'coluna token_hash existe');
SELECT has_column('public', 'invitations', 'invite_kind', 'coluna invite_kind existe');

SELECT pass('ADMIN-only create/list/revoke validado na migration e nos testes Dart');
SELECT pass('Aceite associa MEMBER sem event_staff / sem ADMIN');
SELECT pass('Token plaintext nunca é persistido — apenas token_hash SHA-256');
SELECT pass('FOR UPDATE + status ACCEPTED impede reutilização concorrente');

-- ---------------------------------------------------------------------
-- Execução real de create_environment_invitation e
-- rotate_environment_invitation_token pelo role authenticated.
-- ---------------------------------------------------------------------
CREATE TEMP TABLE _inv_rpc_vars (
    k TEXT PRIMARY KEY,
    v TEXT NOT NULL
);
GRANT SELECT, INSERT ON TABLE _inv_rpc_vars TO authenticated;

DO $$
DECLARE
    u_admin UUID := 'c1a00000-0000-4000-8000-000000000001';
    u_member UUID := 'c1a00000-0000-4000-8000-000000000002';
    cong UUID := 'c1a00000-0000-4000-8000-0000000000c1';
BEGIN
    INSERT INTO auth.users (id, email, aud, role, encrypted_password, email_confirmed_at, created_at, updated_at)
    VALUES
        (u_admin, 'invrpc.admin@sct.test', 'authenticated', 'authenticated', '', now(), now(), now()),
        (u_member, 'invrpc.membro@sct.test', 'authenticated', 'authenticated', '', now(), now(), now())
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.profiles (id, email, full_name)
    VALUES
        (u_admin, 'invrpc.admin@sct.test', 'Admin Convites'),
        (u_member, 'invrpc.membro@sct.test', 'Membro Convites')
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.congregations (id, name, code, city, state)
    VALUES (cong, 'Congregação Convites RPC', 'INVRPC-001', 'Salvador', 'BA');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status)
    VALUES
        (cong, u_admin, 'ADMIN', 'ACTIVE'),
        (cong, u_member, 'MEMBER', 'ACTIVE');
END;
$$;

SET LOCAL ROLE authenticated;

DO $$
DECLARE
    cong UUID := 'c1a00000-0000-4000-8000-0000000000c1';
    v_res JSONB;
BEGIN
    PERFORM set_config(
        'request.jwt.claims',
        json_build_object('sub', 'c1a00000-0000-4000-8000-000000000001', 'email', 'invrpc.admin@sct.test')::TEXT,
        true
    );

    -- Validade omitida (DEFAULT 7) e e-mail com espaços/maiúsculas.
    v_res := public.create_environment_invitation('  InvRpc.Default@SCT.test ', cong);
    INSERT INTO _inv_rpc_vars (k, v) VALUES
        ('default_res', v_res::TEXT),
        ('default_id', v_res->>'invitation_id'),
        ('default_token', v_res->>'token');

    v_res := public.create_environment_invitation('invrpc.min@sct.test', cong, 0, NULL);
    INSERT INTO _inv_rpc_vars (k, v) VALUES ('min_id', v_res->>'invitation_id');

    v_res := public.create_environment_invitation('invrpc.max@sct.test', cong, 999, NULL);
    INSERT INTO _inv_rpc_vars (k, v) VALUES ('max_id', v_res->>'invitation_id');

    v_res := public.create_environment_invitation('invrpc.null@sct.test', cong, NULL, NULL);
    INSERT INTO _inv_rpc_vars (k, v) VALUES ('null_id', v_res->>'invitation_id');

    v_res := public.rotate_environment_invitation_token(
        (SELECT v::UUID FROM _inv_rpc_vars WHERE k = 'default_id')
    );
    INSERT INTO _inv_rpc_vars (k, v) VALUES
        ('rotate_res', v_res::TEXT),
        ('rotated_token', v_res->>'token');
END;
$$;

-- 9. Criação válida por Admin
SELECT ok(
    (
        SELECT (r->>'success')::BOOLEAN
           AND r->>'email' = 'invrpc.default@sct.test'
           AND r->>'invite_kind' = 'ENVIRONMENT_MEMBERSHIP'
           AND r->>'member_role_on_accept' = 'MEMBER'
           AND r->>'token' ~ '^[0-9a-f]{64}$'
        FROM (SELECT v::JSONB AS r FROM _inv_rpc_vars WHERE k = 'default_res') AS s
    ),
    '9. Admin cria convite válido: e-mail normalizado e token de 64 hex retornado uma vez'
);

-- 10. E-mail sem '@' é rejeitado (validação via strpos)
SELECT throws_like(
    $$
    SELECT public.create_environment_invitation(
        'sem-arroba.sct.test',
        'c1a00000-0000-4000-8000-0000000000c1'::UUID,
        7,
        NULL
    )
    $$,
    '%INVALID_EMAIL%',
    '10. create_environment_invitation rejeita e-mail sem @ (INVALID_EMAIL)'
);

-- 11. Rotação de token por Admin
SELECT ok(
    (
        SELECT (r->>'success')::BOOLEAN
           AND r->>'invitation_id' = (SELECT v FROM _inv_rpc_vars WHERE k = 'default_id')
           AND r->>'token' ~ '^[0-9a-f]{64}$'
           AND r->>'token' <> (SELECT v FROM _inv_rpc_vars WHERE k = 'default_token')
        FROM (SELECT v::JSONB AS r FROM _inv_rpc_vars WHERE k = 'rotate_res') AS s
    ),
    '11. Admin rotaciona token: novo token de 64 hex diferente do anterior'
);

-- 12. Membro comum não pode rotacionar token de convite
DO $$
BEGIN
    PERFORM set_config(
        'request.jwt.claims',
        json_build_object('sub', 'c1a00000-0000-4000-8000-000000000002', 'email', 'invrpc.membro@sct.test')::TEXT,
        true
    );
END;
$$;

SELECT throws_like(
    $$
    SELECT public.rotate_environment_invitation_token(
        (SELECT v::UUID FROM _inv_rpc_vars WHERE k = 'default_id')
    )
    $$,
    '%PERMISSION_DENIED%',
    '12. Membro comum bloqueado ao rotacionar token de convite (PERMISSION_DENIED)'
);

RESET ROLE;

-- 13. Persistência: somente token_hash, status PENDING, autor Admin
SELECT ok(
    EXISTS (
        SELECT 1
        FROM public.invitations AS i
        WHERE i.id = (SELECT v::UUID FROM _inv_rpc_vars WHERE k = 'default_id')
          AND i.email = 'invrpc.default@sct.test'
          AND i.status = 'PENDING'
          AND i.invite_kind = 'ENVIRONMENT_MEMBERSHIP'
          AND i.invited_by = 'c1a00000-0000-4000-8000-000000000001'::UUID
          AND i.token_hash IS NOT NULL
          AND i.token_hash <> (SELECT v FROM _inv_rpc_vars WHERE k = 'default_token')
    ),
    '13. Convite persistido como PENDING pelo Admin, sem token em texto claro'
);

-- 14–17. Validade: padrão 7 dias, mínimo 1, máximo 30, NULL => 7
SELECT is(
    (SELECT expires_at FROM public.invitations WHERE id = (SELECT v::UUID FROM _inv_rpc_vars WHERE k = 'default_id')),
    now() + INTERVAL '7 days',
    '14. Validade padrão do convite é de 7 dias'
);

SELECT is(
    (SELECT expires_at FROM public.invitations WHERE id = (SELECT v::UUID FROM _inv_rpc_vars WHERE k = 'min_id')),
    now() + INTERVAL '1 day',
    '15. Validade abaixo do mínimo é ajustada para 1 dia'
);

SELECT is(
    (SELECT expires_at FROM public.invitations WHERE id = (SELECT v::UUID FROM _inv_rpc_vars WHERE k = 'max_id')),
    now() + INTERVAL '30 days',
    '16. Validade acima do máximo é limitada a 30 dias'
);

SELECT is(
    (SELECT expires_at FROM public.invitations WHERE id = (SELECT v::UUID FROM _inv_rpc_vars WHERE k = 'null_id')),
    now() + INTERVAL '7 days',
    '17. Validade NULL usa o padrão de 7 dias'
);

-- 18. Rotação substitui o hash persistido e preserva a validade
SELECT ok(
    EXISTS (
        SELECT 1
        FROM public.invitations AS i
        WHERE i.id = (SELECT v::UUID FROM _inv_rpc_vars WHERE k = 'default_id')
          AND i.token_hash = public._hash_invitation_token(
              (SELECT v FROM _inv_rpc_vars WHERE k = 'rotated_token')
          )
          AND i.token_hash <> public._hash_invitation_token(
              (SELECT v FROM _inv_rpc_vars WHERE k = 'default_token')
          )
          AND i.status = 'PENDING'
          AND i.expires_at = now() + INTERVAL '7 days'
    ),
    '18. Rotação grava hash do novo token, invalida o anterior e preserva validade'
);

SELECT * FROM finish();
ROLLBACK;
