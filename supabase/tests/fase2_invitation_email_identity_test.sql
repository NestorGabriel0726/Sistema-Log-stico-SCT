-- E-mail de convite preso a auth.users e helper interno fora do cliente.
BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap;

SELECT plan(6);

CREATE TEMP TABLE _id_vars (
    k TEXT PRIMARY KEY,
    v TEXT NOT NULL
);
GRANT SELECT, INSERT, UPDATE ON TABLE _id_vars TO authenticated;

DO $$
DECLARE
    u_admin UUID := 'a2100000-0000-4000-8000-000000000001';
    u_attacker UUID := 'a2100000-0000-4000-8000-000000000002';
    u_victim UUID := 'a2100000-0000-4000-8000-000000000003';
    cong UUID := 'a2100000-0000-4000-8000-0000000000c1';
    v_res JSONB;
BEGIN
    INSERT INTO auth.users (
        id, email, aud, role, encrypted_password,
        email_confirmed_at, created_at, updated_at
    ) VALUES
        (u_admin, 'id.admin@sct.test', 'authenticated', 'authenticated', '', now(), now(), now()),
        (u_attacker, 'id.attacker@sct.test', 'authenticated', 'authenticated', '', now(), now(), now()),
        (u_victim, 'id.victim@sct.test', 'authenticated', 'authenticated', '', now(), now(), now());

    INSERT INTO public.profiles (id, email, full_name) VALUES
        (u_admin, 'id.admin@sct.test', 'Admin Identidade'),
        (u_attacker, 'id.attacker@sct.test', 'Atacante'),
        (u_victim, 'id.victim@sct.test', 'Convidado')
    ON CONFLICT (id) DO UPDATE SET email = EXCLUDED.email, full_name = EXCLUDED.full_name;

    INSERT INTO public.congregations (id, name, code, city, state)
    VALUES (cong, 'Ambiente Identidade', 'ID-001', 'Salvador', 'BA');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status)
    VALUES (cong, u_admin, 'ADMIN', 'ACTIVE');

    PERFORM set_config(
        'request.jwt.claims',
        json_build_object('sub', u_admin::TEXT, 'email', 'id.admin@sct.test')::TEXT,
        true
    );
    PERFORM set_config('request.jwt.claim.sub', u_admin::TEXT, true);

    v_res := public.create_environment_invitation('id.victim@sct.test', cong, 7, NULL);
    INSERT INTO _id_vars (k, v) VALUES
        ('inv_id', v_res->>'invitation_id'),
        ('token', v_res->>'token');
END;
$$;

SET LOCAL ROLE authenticated;
SELECT set_config(
    'request.jwt.claims',
    json_build_object(
        'sub', 'a2100000-0000-4000-8000-000000000002',
        'email', 'id.attacker@sct.test'
    )::TEXT,
    true
);
SELECT set_config('request.jwt.claim.sub', 'a2100000-0000-4000-8000-000000000002', true);

SELECT throws_like(
    $$
    UPDATE public.profiles
    SET email = 'id.victim@sct.test'
    WHERE id = 'a2100000-0000-4000-8000-000000000002'::UUID
    $$,
    '%PROFILE_EMAIL_IMMUTABLE%',
    '1. Conta autenticada não troca o próprio e-mail de perfil para o do convite'
);

-- Mesmo com profiles.email forjado, a policy lê auth.users.
RESET ROLE;
ALTER TABLE public.profiles DISABLE TRIGGER trg_prevent_profile_email_impersonation;
UPDATE public.profiles
SET email = 'id.victim@sct.test'
WHERE id = 'a2100000-0000-4000-8000-000000000002'::UUID;
ALTER TABLE public.profiles ENABLE TRIGGER trg_prevent_profile_email_impersonation;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', 'a2100000-0000-4000-8000-000000000002', true);

SELECT is(
    (SELECT count(*)::INTEGER FROM public.invitations WHERE email = 'id.victim@sct.test'),
    0,
    '2. E-mail forjado em profiles não revela convites desse endereço'
);

SELECT throws_like(
    $$
    SELECT public.accept_environment_invitation(
        (SELECT v::UUID FROM _id_vars WHERE k = 'inv_id'),
        (SELECT v FROM _id_vars WHERE k = 'token')
    )
    $$,
    '%EMAIL_MISMATCH%',
    '3. Aceite com token válido recusa conta cujo auth.users.email não é o do convite'
);

SELECT throws_ok(
    $$ SELECT public.assignment_covers_event(
        'a2100000-0000-4000-8000-0000000000c1'::UUID,
        'a2100000-0000-4000-8000-0000000000c1'::UUID
    ) $$,
    '42501',
    NULL,
    '4. authenticated não executa assignment_covers_event'
);

SELECT is(
    public.current_auth_email(),
    'id.attacker@sct.test',
    '5. current_auth_email permanece o e-mail de auth.users mesmo com profiles.email forjado'
);

SELECT set_config('request.jwt.claim.sub', 'a2100000-0000-4000-8000-000000000003', true);
SELECT set_config(
    'request.jwt.claims',
    json_build_object(
        'sub', 'a2100000-0000-4000-8000-000000000003',
        'email', 'id.victim@sct.test'
    )::TEXT,
    true
);

INSERT INTO _id_vars (k, v)
SELECT 'accept',
       public.accept_environment_invitation(
           (SELECT v::UUID FROM _id_vars WHERE k = 'inv_id'),
           (SELECT v FROM _id_vars WHERE k = 'token')
       )::TEXT;

SELECT ok(
    (SELECT (v::JSONB ->> 'success')::BOOLEAN FROM _id_vars WHERE k = 'accept')
    AND EXISTS (
        SELECT 1
        FROM public.congregation_members
        WHERE user_id = 'a2100000-0000-4000-8000-000000000003'::UUID
          AND congregation_id = 'a2100000-0000-4000-8000-0000000000c1'::UUID
          AND role = 'MEMBER'::public.member_role
          AND status = 'ACTIVE'
    ),
    '6. Titular do auth.users.email aceita o convite e vira MEMBER ativo'
);

SELECT * FROM finish();
ROLLBACK;
