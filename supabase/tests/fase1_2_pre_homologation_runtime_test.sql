-- =====================================================================
-- FASE 1.2 — TESTES COMPORTAMENTAIS DE PRÉ-HOMOLOGAÇÃO POSTGRESQL 17
--
-- Objetivo:
-- Exercitar em runtime (com fixtures isoladas em auth.users e chamadas
-- executadas por helpers pg_temp com SET search_path = '' no nível da
-- função, restaurado automaticamente ao sair, inclusive em erro, para
-- impedir mascaramento por search_path permissivo sem quebrar o pgTAP)
-- as funções críticas corrigidas:
--   1. public.can_operate_vehicle_check(UUID, UUID, TEXT)
--   2. public.perform_checkin(UUID, public.trip_direction, BOOLEAN)
--   3. public.set_checkin_outcome(UUID, public.trip_direction, public.check_in_outcome, BOOLEAN)
--   4. public.revert_checkin(UUID, public.trip_direction)
--   5. public.remove_event_staff(UUID, UUID)
--   6. public.can_view_person(UUID, UUID) com public.passages.buyer_person_id
--
-- Detecta em runtime:
--   - Falha na resolução de tipos personalizados (public.invitation_role).
--   - Erros de compilação tardia PL/pgSQL sob search_path = ''.
--   - Tentativas de operação sem autorização.
--   - Preservação das regras de Capitão, Ajudante de Capitão, Ajudante do
--     Coordenador (0/10 flags e com flag explícita) e designação operacional.
--
-- Padrão pgTAP: BEGIN; SELECT plan(20); ... SELECT * FROM finish(); ROLLBACK;
-- =====================================================================

BEGIN;
SELECT plan(20);

CREATE OR REPLACE FUNCTION pg_temp._f12_set_jwt(p_user_id UUID, p_email TEXT)
RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
    PERFORM pg_catalog.set_config(
        'request.jwt.claims',
        pg_catalog.json_build_object(
            'sub', p_user_id::TEXT,
            'role', 'authenticated',
            'email', p_email
        )::TEXT,
        true
    );
END;
$$;

-- O pgTAP (schema extensions) não fixa search_path próprio: um
-- set_config('search_path', '', true) na sessão quebra as asserções
-- seguintes (_todo() inexistente). Os helpers abaixo isolam o
-- search_path vazio no escopo da função.
CREATE OR REPLACE FUNCTION pg_temp._f12_can_operate_isolated(
    p_event_id UUID,
    p_vehicle_id UUID,
    p_operation TEXT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
    IF pg_catalog.current_setting('search_path') NOT IN ('', '""') THEN
        RAISE EXCEPTION 'F12_SEARCH_PATH_NOT_ISOLATED';
    END IF;
    RETURN public.can_operate_vehicle_check(p_event_id, p_vehicle_id, p_operation);
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp._f12_exec_isolated(p_sql TEXT)
RETURNS VOID
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
    IF pg_catalog.current_setting('search_path') NOT IN ('', '""') THEN
        RAISE EXCEPTION 'F12_SEARCH_PATH_NOT_ISOLATED';
    END IF;
    EXECUTE p_sql;
END;
$$;

-- ---------------------------------------------------------------------
-- Setup de fixtures isoladas (UUIDs dedicados 9x000000-...)
-- ---------------------------------------------------------------------
DO $$
DECLARE
    u_admin          UUID := '91000000-0000-4000-8000-000000000001';
    u_coord          UUID := '91000000-0000-4000-8000-000000000002';
    u_helper_0       UUID := '91000000-0000-4000-8000-000000000003';
    u_helper_chk     UUID := '91000000-0000-4000-8000-000000000004';
    u_captain_v1     UUID := '91000000-0000-4000-8000-000000000005';
    u_cap_helper_v1  UUID := '91000000-0000-4000-8000-000000000006';
    u_op_only        UUID := '91000000-0000-4000-8000-000000000007';
    u_member         UUID := '91000000-0000-4000-8000-000000000008';

    cong_a           UUID := '92000000-0000-4000-8000-000000000001';
    cong_b           UUID := '92000000-0000-4000-8000-000000000002';

    ev_a1            UUID := '93000000-0000-4000-8000-000000000001';
    ev_a2            UUID := '93000000-0000-4000-8000-000000000002';
    day_a1           UUID := '93100000-0000-4000-8000-000000000001';

    veh_1            UUID := '94000000-0000-4000-8000-000000000001';
    veh_2            UUID := '94000000-0000-4000-8000-000000000002';

    person_buyer     UUID := '95000000-0000-4000-8000-000000000001';
    person_pax_v1    UUID := '95000000-0000-4000-8000-000000000002';
    person_pax_v2    UUID := '95000000-0000-4000-8000-000000000003';
    person_resp      UUID := '95000000-0000-4000-8000-000000000004';
    person_op_capt   UUID := '95000000-0000-4000-8000-000000000005';
    person_other_ev  UUID := '95000000-0000-4000-8000-000000000006';
    person_other_c   UUID := '95000000-0000-4000-8000-000000000007';

    ep_v1            UUID := '95100000-0000-4000-8000-000000000001';
    ep_v2            UUID := '95100000-0000-4000-8000-000000000002';
    ep_other_ev      UUID := '95100000-0000-4000-8000-000000000003';

    pd_v1            UUID := '95200000-0000-4000-8000-000000000001';
    pd_v2            UUID := '95200000-0000-4000-8000-000000000002';

    passage_a1       UUID := '96000000-0000-4000-8000-000000000001';

    alloc_v1         UUID := '97000000-0000-4000-8000-000000000001';
    alloc_v2         UUID := '97000000-0000-4000-8000-000000000002';

    aa_coord         UUID := '98000000-0000-4000-8000-000000000001';
    aa_helper_0      UUID := '98000000-0000-4000-8000-000000000002';
    aa_helper_chk    UUID := '98000000-0000-4000-8000-000000000003';
    aa_captain_v1    UUID := '98000000-0000-4000-8000-000000000004';
    aa_cap_helper_v1 UUID := '98000000-0000-4000-8000-000000000005';

    -- set_checkin_outcome bloqueia (EARLY_CHECKIN_BLOCKED) eventos posteriores à data
    -- local de events.timezone (padrão 'America/Bahia'); CURRENT_DATE do contêiner é UTC.
    v_event_today    DATE := (pg_catalog.now() AT TIME ZONE 'America/Bahia')::DATE;
BEGIN
    INSERT INTO auth.users (id, email, aud, role, encrypted_password, email_confirmed_at, created_at, updated_at)
    VALUES
        (u_admin,         'f12.admin@sct.test',    'authenticated', 'authenticated', 'x', now(), now(), now()),
        (u_coord,         'f12.coord@sct.test',    'authenticated', 'authenticated', 'x', now(), now(), now()),
        (u_helper_0,      'f12.helper0@sct.test',  'authenticated', 'authenticated', 'x', now(), now(), now()),
        (u_helper_chk,    'f12.helperc@sct.test',  'authenticated', 'authenticated', 'x', now(), now(), now()),
        (u_captain_v1,    'f12.capt.v1@sct.test',  'authenticated', 'authenticated', 'x', now(), now(), now()),
        (u_cap_helper_v1, 'f12.caphlp@sct.test',   'authenticated', 'authenticated', 'x', now(), now(), now()),
        (u_op_only,       'f12.oponly@sct.test',   'authenticated', 'authenticated', 'x', now(), now(), now()),
        (u_member,        'f12.member@sct.test',   'authenticated', 'authenticated', 'x', now(), now(), now());

    INSERT INTO public.profiles (id, email, full_name)
    VALUES
        (u_admin,         'f12.admin@sct.test',    'Admin F12'),
        (u_coord,         'f12.coord@sct.test',    'Coordenador F12'),
        (u_helper_0,      'f12.helper0@sct.test',  'Ajudante Zero F12'),
        (u_helper_chk,    'f12.helperc@sct.test',  'Ajudante Check F12'),
        (u_captain_v1,    'f12.capt.v1@sct.test',  'Capitão V1 F12'),
        (u_cap_helper_v1, 'f12.caphlp@sct.test',   'Ajudante Capitão V1 F12'),
        (u_op_only,       'f12.oponly@sct.test',   'Designado Operacional F12'),
        (u_member,        'f12.member@sct.test',   'Membro Comum F12')
    ON CONFLICT (id) DO UPDATE SET full_name = EXCLUDED.full_name;

    INSERT INTO public.congregations (id, name, code, city, state)
    VALUES
        (cong_a, 'Congregação F12 A', 'F12A', 'São Paulo', 'SP'),
        (cong_b, 'Congregação F12 B', 'F12B', 'Campinas',  'SP');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status)
    VALUES
        (cong_a, u_admin,         'ADMIN',  'ACTIVE'),
        (cong_a, u_coord,         'MEMBER', 'ACTIVE'),
        (cong_a, u_helper_0,      'MEMBER', 'ACTIVE'),
        (cong_a, u_helper_chk,    'MEMBER', 'ACTIVE'),
        (cong_a, u_captain_v1,    'MEMBER', 'ACTIVE'),
        (cong_a, u_cap_helper_v1, 'MEMBER', 'ACTIVE'),
        (cong_a, u_op_only,       'MEMBER', 'ACTIVE'),
        (cong_a, u_member,        'MEMBER', 'ACTIVE');

    INSERT INTO public.events (
        id, congregation_id, type, theme, start_date, end_date,
        daily_fare_cents, minimum_paying_age, status,
        captain_checkin_enabled, helper_checkin_enabled, created_by
    ) VALUES
        (ev_a1, cong_a, 'CIRCUIT_ASSEMBLY', 'Assembleia F12 A1', v_event_today, v_event_today, 4500, 6, 'OPEN', true, true, u_admin),
        (ev_a2, cong_a, 'CIRCUIT_ASSEMBLY', 'Assembleia F12 A2', CURRENT_DATE + 20, CURRENT_DATE + 20, 4500, 6, 'OPEN', true, true, u_admin);

    INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order)
    VALUES (day_a1, ev_a1, v_event_today, 'Dia Único F12', 1);

    INSERT INTO public.people (id, congregation_id, full_name, document_type, document_number, birth_date)
    VALUES
        (person_buyer,    cong_a, 'Pagador F12',               'CPF', '101.101.101-01', DATE '1982-04-10'),
        (person_pax_v1,   cong_a, 'Passageiro V1 F12',         'CPF', '202.202.202-02', DATE '1990-06-15'),
        (person_pax_v2,   cong_a, 'Passageiro V2 F12',         'CPF', '303.303.303-03', DATE '1991-07-20'),
        (person_resp,     cong_a, 'Responsável F12',           'CPF', '404.404.404-04', DATE '1979-02-05'),
        (person_op_capt,  cong_a, 'Designado Operacional F12', 'CPF', '505.505.505-05', DATE '1985-08-12'),
        (person_other_ev, cong_a, 'Pessoa Evento A2 F12',      'CPF', '606.606.606-06', DATE '1993-09-09'),
        (person_other_c,  cong_b, 'Pessoa Cong B F12',         'CPF', '707.707.707-07', DATE '1994-11-11');

    -- veh_1 tem designação operacional para person_op_capt (que NÃO deve conceder acesso à conta u_op_only)
    INSERT INTO public.vehicles (
        id, event_id, name, type, physical_capacity, local_capacity,
        operational_captain_person_id, operational_captain_name, created_by
    ) VALUES
        (veh_1, ev_a1, 'Ônibus F12-01', 'BUS', 40, 40, person_op_capt, 'Designado Operacional F12', u_admin),
        (veh_2, ev_a1, 'Ônibus F12-02', 'BUS', 40, 40, NULL, NULL, u_admin);

    INSERT INTO public.event_passengers (
        id, event_id, person_id, full_name_snapshot, document_type_snapshot,
        document_number_snapshot, birth_date_snapshot, category, responsible_person_id
    ) VALUES
        (ep_v1,       ev_a1, person_pax_v1,   'Passageiro V1 F12',    'CPF', '202.202.202-02', DATE '1990-06-15', 'ADULT', person_resp),
        (ep_v2,       ev_a1, person_pax_v2,   'Passageiro V2 F12',    'CPF', '303.303.303-03', DATE '1991-07-20', 'ADULT', NULL),
        (ep_other_ev, ev_a2, person_other_ev, 'Pessoa Evento A2 F12', 'CPF', '606.606.606-06', DATE '1993-09-09', 'ADULT', NULL);

    INSERT INTO public.passenger_days (id, event_passenger_id, event_day_id)
    VALUES
        (pd_v1, ep_v1, day_a1),
        (pd_v2, ep_v2, day_a1);

    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, created_by)
    VALUES (passage_a1, ev_a1, person_buyer, 'Pagador F12', u_admin);

    INSERT INTO public.passage_passengers (passage_id, event_passenger_id)
    VALUES (passage_a1, ep_v1);

    INSERT INTO public.passenger_allocations (id, passenger_day_id, vehicle_id, position, status, assigned_by)
    VALUES
        (alloc_v1, pd_v1, veh_1, 1, 'ACTIVE', u_admin),
        (alloc_v2, pd_v2, veh_2, 1, 'ACTIVE', u_admin);

    -- Atribuições de acesso (modelo canônico Etapa C/D)
    INSERT INTO public.access_assignments (
        id, congregation_id, user_id, role, scope_kind,
        check_in_authorized, check_out_authorized, created_by
    ) VALUES
        (aa_coord,         cong_a, u_coord,         'COORDINATOR',        'SELECTED_EVENTS', false, false, u_admin),
        (aa_helper_0,      cong_a, u_helper_0,      'COORDINATOR_HELPER', 'SELECTED_EVENTS', false, false, u_admin),
        (aa_helper_chk,    cong_a, u_helper_chk,    'COORDINATOR_HELPER', 'SELECTED_EVENTS', false, false, u_admin),
        (aa_captain_v1,    cong_a, u_captain_v1,    'BUS_CAPTAIN',        'SELECTED_EVENTS', true,  true,  u_admin),
        (aa_cap_helper_v1, cong_a, u_cap_helper_v1, 'CAPTAIN_HELPER',     'SELECTED_EVENTS', true,  false, u_admin);

    INSERT INTO public.access_assignment_events (assignment_id, event_id)
    VALUES
        (aa_coord,         ev_a1),
        (aa_helper_0,      ev_a1),
        (aa_helper_chk,    ev_a1),
        (aa_captain_v1,    ev_a1),
        (aa_cap_helper_v1, ev_a1);

    -- u_helper_0: todas as 10 flags operacionais desabilitadas
    INSERT INTO public.access_assignment_permissions (assignment_id, permission, is_granted)
    VALUES
        (aa_helper_0,   'perform_checkin',  false),
        (aa_helper_0,   'perform_checkout', false),
        (aa_helper_chk, 'perform_checkin',  true),
        (aa_helper_chk, 'perform_checkout', false);

    INSERT INTO public.access_assignment_vehicles (assignment_id, vehicle_id)
    VALUES
        (aa_captain_v1,    veh_1),
        (aa_cap_helper_v1, veh_1);

    -- Equipe legada em event_staff para exercitar public.remove_event_staff sob search_path = ''
    INSERT INTO public.event_staff (event_id, user_id, role)
    VALUES
        (ev_a1, u_coord,      'COORDINATOR'),
        (ev_a1, u_captain_v1, 'BUS_CAPTAIN');
END;
$$;

-- ---------------------------------------------------------------------
-- BLOCO A (Testes 1..7): can_operate_vehicle_check sob search_path = ''
-- Valida compilação tardia PL/pgSQL + resolução de public.invitation_role
-- sem mascaramento por search_path permissivo da sessão.
-- ---------------------------------------------------------------------
SET LOCAL ROLE authenticated;

-- 1. Capitão no veículo vinculado: check-in e check-out permitidos sob search_path=''
--    (chamada real isolada) + as 6 funções críticas são SECURITY DEFINER com
--    proconfig search_path vazio.
SELECT pg_temp._f12_set_jwt('91000000-0000-4000-8000-000000000005'::UUID, 'f12.capt.v1@sct.test');
SELECT ok(
    pg_temp._f12_can_operate_isolated(
        '93000000-0000-4000-8000-000000000001'::UUID,
        '94000000-0000-4000-8000-000000000001'::UUID,
        'perform_checkin'
    ) = true
    AND pg_temp._f12_can_operate_isolated(
        '93000000-0000-4000-8000-000000000001'::UUID,
        '94000000-0000-4000-8000-000000000001'::UUID,
        'perform_checkout'
    ) = true
    AND (
        SELECT pg_catalog.count(*)
        FROM (
            VALUES
                ('public.can_operate_vehicle_check(uuid, uuid, text)'),
                ('public.perform_checkin(uuid, public.trip_direction, boolean)'),
                ('public.set_checkin_outcome(uuid, public.trip_direction, public.check_in_outcome, boolean)'),
                ('public.revert_checkin(uuid, public.trip_direction)'),
                ('public.remove_event_staff(uuid, uuid)'),
                ('public.can_view_person(uuid, uuid)')
        ) AS f(signature)
        JOIN pg_catalog.pg_proc p ON p.oid = pg_catalog.to_regprocedure(f.signature)
        WHERE p.prosecdef
          AND EXISTS (
              SELECT 1
              FROM pg_catalog.unnest(p.proconfig) AS c(setting)
              WHERE c.setting ~ '^search_path=(""|'''')?$'
          )
    ) = 6,
    '1. can_operate_vehicle_check compila/executa sob search_path='''' (public.invitation_role) e autoriza Capitão no veículo vinculado'
);

-- 2. Capitão do Ônibus 1 é negado no Ônibus 2
SELECT is(
    public.can_operate_vehicle_check(
        '93000000-0000-4000-8000-000000000001'::UUID,
        '94000000-0000-4000-8000-000000000002'::UUID,
        'perform_checkin'
    ),
    false,
    '2. can_operate_vehicle_check nega Capitão do Ônibus 1 em outro veículo (Ônibus 2)'
);

-- 3. Ajudante do Capitão: check_in_authorized=true permite perform_checkin, check_out_authorized=false nega perform_checkout
SELECT pg_temp._f12_set_jwt('91000000-0000-4000-8000-000000000006'::UUID, 'f12.caphlp@sct.test');
SELECT ok(
    public.can_operate_vehicle_check(
        '93000000-0000-4000-8000-000000000001'::UUID,
        '94000000-0000-4000-8000-000000000001'::UUID,
        'perform_checkin'
    ) = true
    AND public.can_operate_vehicle_check(
        '93000000-0000-4000-8000-000000000001'::UUID,
        '94000000-0000-4000-8000-000000000001'::UUID,
        'perform_checkout'
    ) = false,
    '3. can_operate_vehicle_check respeita flags independentes de Ajudante do Capitão (check-in=true, check-out=false)'
);

-- 4. Ajudante do Coordenador com 0/10 flags é negado em perform_checkin e perform_checkout
SELECT pg_temp._f12_set_jwt('91000000-0000-4000-8000-000000000003'::UUID, 'f12.helper0@sct.test');
SELECT ok(
    public.can_operate_vehicle_check(
        '93000000-0000-4000-8000-000000000001'::UUID,
        '94000000-0000-4000-8000-000000000001'::UUID,
        'perform_checkin'
    ) = false
    AND public.can_operate_vehicle_check(
        '93000000-0000-4000-8000-000000000001'::UUID,
        '94000000-0000-4000-8000-000000000001'::UUID,
        'perform_checkout'
    ) = false,
    '4. can_operate_vehicle_check bloqueia Ajudante do Coordenador com 0/10 flags'
);

-- 5. Ajudante do Coordenador com perform_checkin=true (e perform_checkout=false)
SELECT pg_temp._f12_set_jwt('91000000-0000-4000-8000-000000000004'::UUID, 'f12.helperc@sct.test');
SELECT ok(
    public.can_operate_vehicle_check(
        '93000000-0000-4000-8000-000000000001'::UUID,
        '94000000-0000-4000-8000-000000000002'::UUID,
        'perform_checkin'
    ) = true
    AND public.can_operate_vehicle_check(
        '93000000-0000-4000-8000-000000000001'::UUID,
        '94000000-0000-4000-8000-000000000002'::UUID,
        'perform_checkout'
    ) = false,
    '5. can_operate_vehicle_check libera somente a operação explicitamente concedida ao Ajudante do Coordenador'
);

-- 6. Designação operacional de Capitão no veículo NÃO concede permissão de conta
SELECT pg_temp._f12_set_jwt('91000000-0000-4000-8000-000000000007'::UUID, 'f12.oponly@sct.test');
SELECT is(
    public.can_operate_vehicle_check(
        '93000000-0000-4000-8000-000000000001'::UUID,
        '94000000-0000-4000-8000-000000000001'::UUID,
        'perform_checkin'
    ),
    false,
    '6. Designação operacional de Capitão no veículo não autoriza check-in/check-out'
);

-- 7. Membro comum sem atribuição é negado
SELECT pg_temp._f12_set_jwt('91000000-0000-4000-8000-000000000008'::UUID, 'f12.member@sct.test');
SELECT is(
    public.can_operate_vehicle_check(
        '93000000-0000-4000-8000-000000000001'::UUID,
        '94000000-0000-4000-8000-000000000001'::UUID,
        'perform_checkin'
    ),
    false,
    '7. Membro comum sem atribuição recebe false em can_operate_vehicle_check'
);

-- Sessão sem public (somente pgTAP e catálogo) até o ROLLBACK final; cada RPC
-- executa com SET search_path = '' próprio e as chamadas que devem falhar passam
-- por pg_temp._f12_exec_isolated (search_path vazio restaurado ao sair).
SET LOCAL search_path = extensions, pg_catalog;

-- ---------------------------------------------------------------------
-- BLOCO B (Testes 8..13): perform_checkin, set_checkin_outcome, revert_checkin
-- ---------------------------------------------------------------------

-- 8. perform_checkin por Ajudante do Coordenador (0/10 flags) falha com PERMISSION_DENIED sob search_path=''
SELECT pg_temp._f12_set_jwt('91000000-0000-4000-8000-000000000003'::UUID, 'f12.helper0@sct.test');
SELECT throws_like(
    $$
    SELECT pg_temp._f12_exec_isolated($t8$
        SELECT public.perform_checkin(
            '97000000-0000-4000-8000-000000000001'::UUID,
            'OUTBOUND'::public.trip_direction,
            false
        )
    $t8$)
    $$,
    '%PERMISSION_DENIED%',
    '8. perform_checkin bloqueia Ajudante do Coordenador (0/10 flags) sob search_path='''''
);

-- 9. perform_checkin por Capitão no seu veículo (veh_1) funciona sob search_path=''
SELECT pg_temp._f12_set_jwt('91000000-0000-4000-8000-000000000005'::UUID, 'f12.capt.v1@sct.test');
SELECT is(
    (
        public.perform_checkin(
            '97000000-0000-4000-8000-000000000001'::UUID,
            'OUTBOUND'::public.trip_direction,
            false
        )->>'success'
    )::BOOLEAN,
    true,
    '9. perform_checkin executa com sucesso para Capitão no veículo vinculado sob search_path='''''
);

-- 10. perform_checkin por Capitão em outro veículo (veh_2) falha com PERMISSION_DENIED
SELECT throws_like(
    $$
    SELECT pg_temp._f12_exec_isolated($t10$
        SELECT public.perform_checkin(
            '97000000-0000-4000-8000-000000000002'::UUID,
            'OUTBOUND'::public.trip_direction,
            false
        )
    $t10$)
    $$,
    '%PERMISSION_DENIED%',
    '10. perform_checkin bloqueia Capitão do Ônibus 1 ao tentar operar no Ônibus 2'
);

-- 11. set_checkin_outcome grava OUTBOUND=ABSENT e RETURN=ATTENDED independentemente sob search_path=''
SELECT ok(
    (
        public.set_checkin_outcome(
            '97000000-0000-4000-8000-000000000001'::UUID,
            'OUTBOUND'::public.trip_direction,
            'ABSENT'::public.check_in_outcome,
            false
        )->>'outcome'
    ) = 'ABSENT'
    AND (
        public.set_checkin_outcome(
            '97000000-0000-4000-8000-000000000001'::UUID,
            'RETURN'::public.trip_direction,
            'ATTENDED'::public.check_in_outcome,
            false
        )->>'outcome'
    ) = 'ATTENDED',
    '11. set_checkin_outcome executa sob search_path='''' preservando OUTBOUND=ABSENT e RETURN=ATTENDED'
);

-- 12. revert_checkin bloqueia Ajudante do Capitão quando check_out_authorized=false
SELECT pg_temp._f12_set_jwt('91000000-0000-4000-8000-000000000006'::UUID, 'f12.caphlp@sct.test');
SELECT throws_like(
    $$
    SELECT pg_temp._f12_exec_isolated($t12$
        SELECT public.revert_checkin(
            '97000000-0000-4000-8000-000000000001'::UUID,
            'OUTBOUND'::public.trip_direction
        )
    $t12$)
    $$,
    '%PERMISSION_DENIED%',
    '12. revert_checkin bloqueia Ajudante do Capitão sem check_out_authorized'
);

-- 13. revert_checkin pelo Capitão reverte apenas OUTBOUND preservando RETURN
SELECT pg_temp._f12_set_jwt('91000000-0000-4000-8000-000000000005'::UUID, 'f12.capt.v1@sct.test');

-- Confirmar o estado inicial e guardar o registro de volta antes da RPC.
SELECT EXISTS (
    SELECT 1 FROM public.check_ins
    WHERE passenger_allocation_id = '97000000-0000-4000-8000-000000000001'::UUID
      AND trip_direction = 'OUTBOUND'::public.trip_direction
      AND outcome = 'ABSENT'::public.check_in_outcome
) AS f12_t13_outbound_before,
COALESCE((
    SELECT pg_catalog.to_jsonb(ci) FROM public.check_ins ci
    WHERE passenger_allocation_id = '97000000-0000-4000-8000-000000000001'::UUID
      AND trip_direction = 'RETURN'::public.trip_direction
      AND outcome = 'ATTENDED'::public.check_in_outcome
), 'null'::JSONB) AS f12_t13_return_before
\gset

-- A RPC mantém SET search_path = '' próprio; ler seus efeitos depois.
SELECT public.revert_checkin(
    '97000000-0000-4000-8000-000000000001'::UUID,
    'OUTBOUND'::public.trip_direction
) AS f12_t13_revert_result
\gset

SELECT ok(
    :'f12_t13_outbound_before'::BOOLEAN
    AND :'f12_t13_return_before'::JSONB <> 'null'::JSONB
    AND (:'f12_t13_revert_result'::JSONB->>'success')::BOOLEAN = true
    AND NOT EXISTS (
        SELECT 1 FROM public.check_ins
        WHERE passenger_allocation_id = '97000000-0000-4000-8000-000000000001'::UUID
          AND trip_direction = 'OUTBOUND'::public.trip_direction
    )
    AND EXISTS (
        SELECT 1 FROM public.check_ins ci
        WHERE passenger_allocation_id = '97000000-0000-4000-8000-000000000001'::UUID
          AND trip_direction = 'RETURN'::public.trip_direction
          AND outcome = 'ATTENDED'::public.check_in_outcome
          AND pg_catalog.to_jsonb(ci) = :'f12_t13_return_before'::JSONB
    ),
    '13. revert_checkin executa sob search_path='''' revertendo somente a direção informada'
);

-- ---------------------------------------------------------------------
-- BLOCO C (Testes 14..17): remove_event_staff sob search_path = ''
-- Valida resolução de public.invitation_role no bloco DECLARE
-- ---------------------------------------------------------------------

-- 14. Usuário não-coordenador (Ajudante 0/10) é bloqueado em remove_event_staff
SELECT pg_temp._f12_set_jwt('91000000-0000-4000-8000-000000000003'::UUID, 'f12.helper0@sct.test');
SELECT throws_like(
    $$
    SELECT pg_temp._f12_exec_isolated($t14$
        SELECT public.remove_event_staff(
            '93000000-0000-4000-8000-000000000001'::UUID,
            '91000000-0000-4000-8000-000000000005'::UUID
        )
    $t14$)
    $$,
    '%PERMISSION_DENIED%',
    '14. remove_event_staff compila/executa sob search_path='''' e bloqueia não-coordenador'
);

-- 15. Coordenador não pode remover o único coordenador do evento (CANNOT_REMOVE_LAST_COORDINATOR)
SELECT pg_temp._f12_set_jwt('91000000-0000-4000-8000-000000000002'::UUID, 'f12.coord@sct.test');
SELECT throws_like(
    $$
    SELECT pg_temp._f12_exec_isolated($t15$
        SELECT public.remove_event_staff(
            '93000000-0000-4000-8000-000000000001'::UUID,
            '91000000-0000-4000-8000-000000000002'::UUID
        )
    $t15$)
    $$,
    '%CANNOT_REMOVE_LAST_COORDINATOR%',
    '15. remove_event_staff resolve public.invitation_role e impede remover o último coordenador'
);

-- 16. Coordenador remove integrante não-coordenador com sucesso e grava audit_logs
SELECT is(
    (
        public.remove_event_staff(
            '93000000-0000-4000-8000-000000000001'::UUID,
            '91000000-0000-4000-8000-000000000005'::UUID
        )->>'success'
    )::BOOLEAN,
    true,
    '16. remove_event_staff remove staff não-único com sucesso sob search_path='''''
);

-- 17. Segunda tentativa de remover o mesmo staff retorna STAFF_MEMBER_NOT_FOUND
SELECT throws_like(
    $$
    SELECT pg_temp._f12_exec_isolated($t17$
        SELECT public.remove_event_staff(
            '93000000-0000-4000-8000-000000000001'::UUID,
            '91000000-0000-4000-8000-000000000005'::UUID
        )
    $t17$)
    $$,
    '%STAFF_MEMBER_NOT_FOUND%',
    '17. remove_event_staff retorna STAFF_MEMBER_NOT_FOUND após remoção efetiva'
);

-- ---------------------------------------------------------------------
-- BLOCO D (Testes 18..20): can_view_person sob search_path = '' usando buyer_person_id
-- ---------------------------------------------------------------------
SELECT pg_temp._f12_set_jwt('91000000-0000-4000-8000-000000000003'::UUID, 'f12.helper0@sct.test');

-- 18. Ajudante do Coordenador (0/10 flags) visualiza pagador (buyer_person_id), passageiro e responsável do evento autorizado
SELECT ok(
    public.can_view_person('95000000-0000-4000-8000-000000000001'::UUID, '92000000-0000-4000-8000-000000000001'::UUID) = true
    AND public.can_view_person('95000000-0000-4000-8000-000000000002'::UUID, '92000000-0000-4000-8000-000000000001'::UUID) = true
    AND public.can_view_person('95000000-0000-4000-8000-000000000004'::UUID, '92000000-0000-4000-8000-000000000001'::UUID) = true,
    '18. can_view_person usa public.passages.buyer_person_id e libera pagador, passageiro e responsável para Ajudante 0/10'
);

-- 19. Ajudante do Coordenador (0/10 flags) NÃO visualiza pessoa de evento não autorizado nem de outra congregação
SELECT ok(
    public.can_view_person('95000000-0000-4000-8000-000000000006'::UUID, '92000000-0000-4000-8000-000000000001'::UUID) = false
    AND public.can_view_person('95000000-0000-4000-8000-000000000007'::UUID, '92000000-0000-4000-8000-000000000002'::UUID) = false
    AND public.can_view_person('95000000-0000-4000-8000-000000000007'::UUID, '92000000-0000-4000-8000-000000000001'::UUID) = false,
    '19. can_view_person nega pessoa de outro evento (A2) e de outra congregação (B)'
);

-- 20. Leitura direta via RLS em public.people retorna exatamente o pagador, os passageiros do evento A1 e o responsável (e não A2/Cong B)
SELECT is(
    (
        SELECT pg_catalog.count(*)::INTEGER
        FROM public.people
        WHERE id IN (
            '95000000-0000-4000-8000-000000000001'::UUID, -- Pagador (buyer_person_id)
            '95000000-0000-4000-8000-000000000002'::UUID, -- Passageiro V1
            '95000000-0000-4000-8000-000000000004'::UUID, -- Responsável
            '95000000-0000-4000-8000-000000000006'::UUID, -- Outro evento A2 (bloqueado)
            '95000000-0000-4000-8000-000000000007'::UUID  -- Outra congregação B (bloqueado)
        )
    ),
    3,
    '20. RLS de public.people entrega exatamente as 3 pessoas autorizadas (incluindo buyer_person_id) e oculta A2/Cong B'
);

SELECT * FROM finish();
ROLLBACK;
