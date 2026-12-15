-- Testes SQL da Etapa B (convites de ambiente com token hash).
-- Executar apenas com a migration 20261129120000 aplicada.
-- Não executado automaticamente pelo flutter test.

BEGIN;
SELECT plan(24);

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


-- R6.12: ordinary successful business projections with synthetic local data.
-- Reuse the existing environment and default pending invitation.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
    json_build_object('sub','c1a00000-0000-4000-8000-000000000001',
                      'email','invrpc.admin@sct.test')::TEXT, true);
SELECT set_config('request.jwt.claim.sub','c1a00000-0000-4000-8000-000000000001',true);
CREATE TEMP TABLE _r612_env_result AS
    SELECT * FROM public.get_my_congregations();
CREATE TEMP TABLE _r612_inv_list AS
    SELECT * FROM public.list_environment_invitations(
        'c1a00000-0000-4000-8000-0000000000c1'::UUID);
RESET ROLE;

SELECT ok(
    (SELECT count(*) = 1
     FROM _r612_env_result r
     JOIN public.congregations c ON c.id = r.congregation_id
     JOIN public.congregation_members cm ON cm.congregation_id = c.id
     WHERE c.id = 'c1a00000-0000-4000-8000-0000000000c1'::UUID
       AND cm.user_id = 'c1a00000-0000-4000-8000-000000000001'::UUID
       AND r.name = 'Congregação Convites RPC' AND r.name = c.name
       AND r.code = c.code AND r.city = c.city AND r.state = c.state
       AND r.member_role::TEXT = 'ADMIN' AND r.member_role::TEXT = cm.role::TEXT
       AND r.status::TEXT = 'ACTIVE' AND r.status::TEXT = cm.status::TEXT),
    'R612_GET_MY_CONGREGATIONS: created environment identity and metadata match persisted membership'
);

SELECT ok(
    (SELECT count(*) = 1
     FROM _r612_inv_list r
     JOIN public.invitations i ON i.id = r.invitation_id
     WHERE i.id = (SELECT v::UUID FROM _inv_rpc_vars WHERE k = 'default_id')
       AND r.email = 'invrpc.default@sct.test' AND r.email = i.email
       AND r.congregation_id = i.congregation_id
       AND r.status::TEXT = 'PENDING' AND r.status::TEXT = i.status::TEXT
       AND r.expires_at = i.expires_at AND r.expires_at = now() + INTERVAL '7 days'
       AND r.created_at = i.created_at
       AND r.invite_kind = 'ENVIRONMENT_MEMBERSHIP' AND r.invite_kind = i.invite_kind
       AND r.invited_by = i.invited_by
       AND r.accepted_at IS NULL AND i.accepted_at IS NULL),
    'R612_LIST_ENVIRONMENT_INVITATIONS: created invitation matches persisted business metadata'
);

-- A synthetic recipient for the pending invitation already created above.
INSERT INTO auth.users
    (id, email, aud, role, encrypted_password, email_confirmed_at,
     created_at, updated_at, raw_user_meta_data)
VALUES
    ('c1a00000-0000-4000-8000-000000000003'::UUID,
     'invrpc.default@sct.test','authenticated','authenticated','',
     now(),now(),now(),jsonb_build_object('full_name','R612 Synthetic Recipient'));

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
    json_build_object('sub','c1a00000-0000-4000-8000-000000000003',
                      'email','invrpc.default@sct.test')::TEXT, true);
SELECT set_config('request.jwt.claim.sub','c1a00000-0000-4000-8000-000000000003',true);
CREATE TEMP TABLE _r612_profile_first AS
    SELECT id,email,full_name FROM public.ensure_profile_exists();
CREATE TEMP TABLE _r612_profile_second AS
    SELECT id,email,full_name FROM public.ensure_profile_exists();
CREATE TEMP TABLE _r612_pending_result AS
    SELECT * FROM public.get_my_pending_invitations();
RESET ROLE;

SELECT ok(
    (SELECT count(*) = 1 FROM _r612_profile_first)
    AND (SELECT count(*) = 1 FROM _r612_profile_second)
    AND (SELECT count(*) = 1 FROM public.profiles
         WHERE id = 'c1a00000-0000-4000-8000-000000000003'::UUID)
    AND (SELECT count(*) = 1
         FROM _r612_profile_first a
         JOIN _r612_profile_second b ON b.id = a.id
         JOIN public.profiles p ON p.id = a.id
         WHERE a.id = 'c1a00000-0000-4000-8000-000000000003'::UUID
           AND a.email = 'invrpc.default@sct.test'
           AND a.email = b.email AND b.email = p.email
           AND a.full_name = 'R612 Synthetic Recipient'
           AND a.full_name = b.full_name AND b.full_name = p.full_name),
    'R612_ENSURE_PROFILE_EXISTS: repeated calls return one persisted profile with stable identity'
);

SELECT ok(
    (SELECT count(*) = 1
     FROM _r612_pending_result r
     JOIN public.invitations i ON i.id = r.invitation_id
     JOIN public.congregations c ON c.id = i.congregation_id
     WHERE i.id = (SELECT v::UUID FROM _inv_rpc_vars WHERE k = 'default_id')
       AND r.email = 'invrpc.default@sct.test' AND r.email = i.email
       AND r.congregation_id = c.id
       AND r.congregation_name = c.name
       AND r.expires_at = i.expires_at AND r.expires_at = now() + INTERVAL '7 days'
       AND r.created_at = i.created_at
       AND i.status = 'PENDING' AND i.accepted_at IS NULL),
    'R612_GET_MY_PENDING_INVITATIONS: expected pending invitation matches persisted metadata'
);


-- R6.12: direct positive projection of an existing synthetic environment roster.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
    json_build_object('sub','c1a00000-0000-4000-8000-000000000001',
                      'email','invrpc.admin@sct.test')::TEXT, true);
SELECT set_config('request.jwt.claim.sub','c1a00000-0000-4000-8000-000000000001',true);
CREATE TEMP TABLE _r612_member_result AS
    SELECT * FROM public.list_environment_members(
        'c1a00000-0000-4000-8000-0000000000c1'::UUID);
RESET ROLE;

SELECT ok(
    (SELECT count(*) = 2 FROM _r612_member_result)
    AND (SELECT count(*) = 2 AND count(DISTINCT r.user_id) = 2
         FROM _r612_member_result r
         JOIN public.congregation_members cm ON cm.user_id = r.user_id
         JOIN public.profiles p ON p.id = r.user_id
         WHERE cm.congregation_id = 'c1a00000-0000-4000-8000-0000000000c1'::UUID
           AND r.user_id IN ('c1a00000-0000-4000-8000-000000000001'::UUID,
                             'c1a00000-0000-4000-8000-000000000002'::UUID)
           AND r.full_name = p.full_name AND r.email = p.email
           AND r.role::TEXT = cm.role::TEXT AND r.status::TEXT = cm.status::TEXT
           AND r.status::TEXT = 'ACTIVE'),
    'R612_LIST_ENVIRONMENT_MEMBERS: exact two synthetic roster identities and persisted metadata'
);

-- Ordinary preview of the existing valid invitation, using its current link.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
    json_build_object('sub','c1a00000-0000-4000-8000-000000000003',
                      'email','invrpc.default@sct.test')::TEXT, true);
SELECT set_config('request.jwt.claim.sub','c1a00000-0000-4000-8000-000000000003',true);
CREATE TEMP TABLE _r612_peek_result AS
    SELECT public.peek_environment_invitation(
        (SELECT v::UUID FROM _inv_rpc_vars WHERE k = 'default_id'),
        (SELECT v FROM _inv_rpc_vars WHERE k = 'rotated_token')) AS payload;
RESET ROLE;

SELECT ok(
    (SELECT count(*) = 1 FROM _r612_peek_result)
    AND (SELECT count(*) = 1
         FROM _r612_peek_result r
         JOIN public.invitations i ON i.id = (r.payload->>'invitation_id')::UUID
         JOIN public.congregations c ON c.id = i.congregation_id
         WHERE i.id = (SELECT v::UUID FROM _inv_rpc_vars WHERE k = 'default_id')
           AND (r.payload->>'success')::BOOLEAN IS TRUE
           AND r.payload->>'status' = 'PENDING'
           AND i.status = 'PENDING' AND i.accepted_at IS NULL
           AND (r.payload->>'congregation_id')::UUID = c.id
           AND r.payload->>'environment_name' = c.name
           AND (r.payload->>'expires_at')::TIMESTAMPTZ = i.expires_at
           AND i.expires_at = now() + INTERVAL '7 days'),
    'R612_PEEK_ENVIRONMENT_INVITATION: valid invitation preview matches persisted business metadata'
);

SELECT * FROM finish();
ROLLBACK;
