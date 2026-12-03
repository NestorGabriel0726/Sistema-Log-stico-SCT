-- =====================================================================
-- Fase B.2.7.2A: Testes pgTAP — RPC `public.add_colo_passenger`.
-- NÃO executar em produção; rodar apenas no PostgreSQL local.
-- =====================================================================

BEGIN;

SELECT plan(36);

CREATE TEMP TABLE _b272_ids (k TEXT PRIMARY KEY, v UUID NOT NULL);
GRANT ALL ON TABLE _b272_ids TO authenticated;

DO $$
DECLARE
    v_admin        UUID := gen_random_uuid();
    v_helper_edit  UUID := gen_random_uuid();
    v_captain      UUID := gen_random_uuid();
    v_outsider     UUID := gen_random_uuid();
    v_cong         UUID := gen_random_uuid();
    v_event        UUID := gen_random_uuid();
    v_other_event  UUID := gen_random_uuid();
    v_archived_evt UUID := gen_random_uuid();
    v_day1         UUID := gen_random_uuid();
    v_day2         UUID := gen_random_uuid();
    v_day3         UUID := gen_random_uuid();
    v_other_day    UUID := gen_random_uuid();
    v_arch_day     UUID := gen_random_uuid();
    v_assign_edit  UUID := gen_random_uuid();
    v_assign_cap   UUID := gen_random_uuid();
    v_res_p1       JSONB;
    v_res_p2       JSONB;
    v_res_canc     JSONB;
    v_res_arch     JSONB;
    v_p1_id        UUID;
    v_p2_id        UUID;
    v_p_canc_id    UUID;
    v_p_arch_id    UUID;
    v_resp_p1_id   UUID;
    v_resp_p2_id   UUID;
    v_resp_arch_id UUID;
    v_exempt_person_id UUID := gen_random_uuid();
    v_exempt_pax_id    UUID := gen_random_uuid();
    v_canc_person_id   UUID := gen_random_uuid();
    v_canc_pax_id      UUID := gen_random_uuid();
BEGIN
    INSERT INTO auth.users (
        id, email, encrypted_password, email_confirmed_at,
        created_at, updated_at, raw_app_meta_data, raw_user_meta_data, aud, role
    ) VALUES
        (v_admin,       'b272.admin@sct.test',    'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_helper_edit, 'b272.helper@sct.test',   'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_captain,     'b272.captain@sct.test',  'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_outsider,    'b272.outsider@sct.test', 'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated');

    INSERT INTO public.profiles (id, email, full_name) VALUES
        (v_admin,       'b272.admin@sct.test',    'Admin B272'),
        (v_helper_edit, 'b272.helper@sct.test',   'Helper Edit B272'),
        (v_captain,     'b272.captain@sct.test',  'Captain B272'),
        (v_outsider,    'b272.outsider@sct.test', 'Outsider B272')
    ON CONFLICT (id) DO UPDATE SET full_name = EXCLUDED.full_name;

    INSERT INTO public.congregations (id, name, city, state)
    VALUES (v_cong, 'Congregacao B272', 'Curitiba', 'PR');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status) VALUES
        (v_cong, v_admin,       'ADMIN',  'ACTIVE'),
        (v_cong, v_helper_edit, 'MEMBER', 'ACTIVE'),
        (v_cong, v_captain,     'MEMBER', 'ACTIVE');

    -- Evento principal: tarifa diária R$ 50,00 (5000 centavos), idade mínima pagante = 6
    INSERT INTO public.events (
        id, congregation_id, theme, type, start_date, end_date,
        daily_fare_cents, minimum_paying_age, status, created_by
    ) VALUES
        (v_event, v_cong, 'Congresso B272', 'REGIONAL_CONVENTION',
         DATE '2026-12-11', DATE '2026-12-13', 5000, 6, 'OPEN', v_admin),
        (v_other_event, v_cong, 'Outro Evento B272', 'CIRCUIT_ASSEMBLY',
         DATE '2026-11-01', DATE '2026-11-01', 4000, 6, 'OPEN', v_admin),
        (v_archived_evt, v_cong, 'Evento Arquivado B272', 'CIRCUIT_ASSEMBLY',
         DATE '2026-10-01', DATE '2026-10-01', 4000, 6, 'OPEN', v_admin);

    INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order) VALUES
        (v_day1,      v_event,        DATE '2026-12-11', 'Sexta',   1),
        (v_day2,      v_event,        DATE '2026-12-12', 'Sábado',  2),
        (v_day3,      v_event,        DATE '2026-12-13', 'Domingo', 3),
        (v_other_day, v_other_event,  DATE '2026-11-01', 'Dia Outro', 1),
        (v_arch_day,  v_archived_evt, DATE '2026-10-01', 'Dia Arquivado', 1);

    -- Ajudante com edit_passages e SEM view_financial_data
    INSERT INTO public.access_assignments (
        id, congregation_id, user_id, role, scope_kind,
        check_in_authorized, check_out_authorized, created_by
    ) VALUES
        (v_assign_edit, v_cong, v_helper_edit, 'COORDINATOR_HELPER', 'SPECIFIC_EVENT', false, false, v_admin),
        (v_assign_cap,  v_cong, v_captain,     'BUS_CAPTAIN',        'SPECIFIC_EVENT', false, false, v_admin);

    INSERT INTO public.access_assignment_events (assignment_id, event_id) VALUES
        (v_assign_edit, v_event),
        (v_assign_cap,  v_event);

    INSERT INTO public.access_assignment_permissions (assignment_id, permission, is_granted) VALUES
        (v_assign_edit, 'view_passages',       true),
        (v_assign_edit, 'edit_passages',       true),
        (v_assign_edit, 'view_financial_data', false),
        (v_assign_cap,  'view_passages',       true),
        (v_assign_cap,  'edit_passages',       false);

    -- Criar passagens base como Admin
    PERFORM set_config('request.jwt.claim.sub', v_admin::text, true);
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);

    -- Passagem 1: Responsável Pagante (Sexta + Sábado = 2 dias -> R$ 100,00 esperado; R$ 70,00 pago)
    v_res_p1 := public.create_passage_group(
        v_event,
        'Comprador P1',
        7000,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'name', 'Responsavel P1',
                'document_type', 'CPF',
                'document_number', '11122233344',
                'birth_date', '1988-05-10',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(v_day1::text, v_day2::text)
            )
        ),
        'Pagamento inicial P1',
        false
    );
    v_p1_id := (v_res_p1->>'passage_id')::UUID;

    SELECT pp.event_passenger_id INTO v_resp_p1_id
    FROM public.passage_passengers pp
    WHERE pp.passage_id = v_p1_id
    LIMIT 1;

    -- Passageiro legado EXEMPT (não pagante) na P1 para testar rejeição de responsável não pagante
    INSERT INTO public.people (id, congregation_id, full_name, normalized_name, document_type, document_number, birth_date)
    VALUES (v_exempt_person_id, v_cong, 'Legado Isento P1', public.normalize_text('Legado Isento P1'), 'RG', '99887766', DATE '1990-01-01');

    INSERT INTO public.event_passengers (
        id, event_id, person_id, full_name_snapshot, document_type_snapshot,
        document_number_snapshot, birth_date_snapshot, category, status
    ) VALUES (
        v_exempt_pax_id, v_event, v_exempt_person_id, 'Legado Isento P1', 'RG',
        '99887766', DATE '1990-01-01', 'EXEMPT'::public.passenger_category, 'ACTIVE'::public.passenger_status
    );
    INSERT INTO public.passenger_days (event_passenger_id, event_day_id) VALUES
        (v_exempt_pax_id, v_day1),
        (v_exempt_pax_id, v_day2);
    INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES (v_p1_id, v_exempt_pax_id);

    -- Passageiro adulto CANCELLED na P1 para testar rejeição de responsável inativo
    INSERT INTO public.people (id, congregation_id, full_name, normalized_name, document_type, document_number, birth_date)
    VALUES (v_canc_person_id, v_cong, 'Adulto Cancelado P1', public.normalize_text('Adulto Cancelado P1'), 'CPF', '22233344455', DATE '1985-02-02');

    INSERT INTO public.event_passengers (
        id, event_id, person_id, full_name_snapshot, document_type_snapshot,
        document_number_snapshot, birth_date_snapshot, category, status
    ) VALUES (
        v_canc_pax_id, v_event, v_canc_person_id, 'Adulto Cancelado P1', 'CPF',
        '22233344455', DATE '1985-02-02', 'ADULT'::public.passenger_category, 'CANCELLED'::public.passenger_status
    );
    INSERT INTO public.passenger_days (event_passenger_id, event_day_id) VALUES (v_canc_pax_id, v_day1);
    INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES (v_p1_id, v_canc_pax_id);

    -- Passagem 2 no mesmo evento (outro responsável pagante)
    v_res_p2 := public.create_passage_group(
        v_event,
        'Comprador P2',
        5000,
        'CASH'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'name', 'Responsavel P2',
                'document_type', 'CPF',
                'document_number', '55566677788',
                'birth_date', '1991-03-15',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(v_day1::text, v_day2::text, v_day3::text)
            )
        ),
        NULL,
        false
    );
    v_p2_id := (v_res_p2->>'passage_id')::UUID;

    SELECT pp.event_passenger_id INTO v_resp_p2_id
    FROM public.passage_passengers pp
    WHERE pp.passage_id = v_p2_id
    LIMIT 1;

    -- Passagem cancelada no evento principal
    v_res_canc := public.create_passage_group(
        v_event,
        'Comprador Cancelado',
        0,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'name', 'Adulto Passagem Cancelada',
                'document_type', 'CPF',
                'document_number', '77788899900',
                'birth_date', '1989-07-07',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(v_day1::text)
            )
        ),
        NULL,
        false
    );
    v_p_canc_id := (v_res_canc->>'passage_id')::UUID;
    UPDATE public.passages SET status = 'CANCELLED'::public.passage_status WHERE id = v_p_canc_id;

    -- Passagem em evento posteriormente arquivado
    v_res_arch := public.create_passage_group(
        v_archived_evt,
        'Comprador Arquivado',
        0,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'name', 'Responsavel Arquivado',
                'document_type', 'CPF',
                'document_number', '88899900011',
                'birth_date', '1987-09-09',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(v_arch_day::text)
            )
        ),
        NULL,
        false
    );
    v_p_arch_id := (v_res_arch->>'passage_id')::UUID;
    SELECT pp.event_passenger_id INTO v_resp_arch_id
    FROM public.passage_passengers pp
    WHERE pp.passage_id = v_p_arch_id
    LIMIT 1;
    UPDATE public.events SET status = 'ARCHIVED'::public.event_status WHERE id = v_archived_evt;

    INSERT INTO _b272_ids (k, v) VALUES
        ('admin',        v_admin),
        ('helper_edit',  v_helper_edit),
        ('captain',      v_captain),
        ('outsider',     v_outsider),
        ('cong',         v_cong),
        ('event',        v_event),
        ('other_event',  v_other_event),
        ('archived_evt', v_archived_evt),
        ('day1',         v_day1),
        ('day2',         v_day2),
        ('day3',         v_day3),
        ('other_day',    v_other_day),
        ('arch_day',     v_arch_day),
        ('p1',           v_p1_id),
        ('p2',           v_p2_id),
        ('p_canc',       v_p_canc_id),
        ('p_arch',       v_p_arch_id),
        ('resp_p1',      v_resp_p1_id),
        ('resp_p2',      v_resp_p2_id),
        ('resp_arch',    v_resp_arch_id),
        ('exempt_p1',    v_exempt_pax_id),
        ('canc_p1',      v_canc_pax_id);
END;
$$;

-- =====================================================================
-- 1. Hardening da função: SECURITY DEFINER, search_path vazio e privilégios
-- =====================================================================
SELECT ok(
    EXISTS (
        SELECT 1
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'add_colo_passenger'
          AND p.prosecdef = true
          AND 'search_path=""' = ANY(p.proconfig)
    ),
    '1. add_colo_passenger é SECURITY DEFINER com search_path vazio'
);

SELECT ok(
    NOT has_function_privilege(
        'anon',
        'public.add_colo_passenger(uuid,text,text,text,date,uuid,uuid[])',
        'EXECUTE'
    )
    AND has_function_privilege(
        'authenticated',
        'public.add_colo_passenger(uuid,text,text,text,date,uuid,uuid[])',
        'EXECUTE'
    ),
    '2. EXECUTE revogado de anon/PUBLIC e concedido a authenticated'
);

-- =====================================================================
-- 2. Autorização: rejeita anônimo, capitão sem edit_passages e outsider
-- =====================================================================
SET LOCAL ROLE authenticated;

SELECT set_config('request.jwt.claim.sub', '', true);
SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        'Colo Sem Auth',
        'CERTIDAO',
        'CERT-0001',
        DATE '2023-05-01',
        (SELECT v FROM _b272_ids WHERE k = 'resp_p1'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1')]
    )
    $$,
    'P0001',
    'PERMISSION_DENIED',
    '3. Rejeita chamada sem usuário autenticado'
);

SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b272_ids WHERE k = 'captain'), true);
SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        'Colo Capitao',
        'CERTIDAO',
        'CERT-0002',
        DATE '2023-05-01',
        (SELECT v FROM _b272_ids WHERE k = 'resp_p1'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1')]
    )
    $$,
    'P0001',
    'PERMISSION_DENIED',
    '4. Rejeita usuário autenticado sem permissão edit_passages (busCaptain)'
);

SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b272_ids WHERE k = 'outsider'), true);
SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        'Colo Outsider',
        'CERTIDAO',
        'CERT-0003',
        DATE '2023-05-01',
        (SELECT v FROM _b272_ids WHERE k = 'resp_p1'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1')]
    )
    $$,
    'P0001',
    'PERMISSION_DENIED',
    '5. Rejeita usuário sem vínculo com o evento'
);

-- =====================================================================
-- 3. Inclusão bem-sucedida de COLO ISENTO por usuário com edit_passages
--    (com dia duplicado no array para validar deduplicação e privacidade)
-- =====================================================================
SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b272_ids WHERE k = 'helper_edit'), true);

DO $$
DECLARE
    v_res JSONB;
    v_colo_id UUID;
BEGIN
    v_res := public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        'Bebe Isento B272',
        'certidao',
        'CERT-ISENTO-01',
        DATE '2023-06-15', -- 3 anos em 2026-12-11 (< 6 => isento)
        (SELECT v FROM _b272_ids WHERE k = 'resp_p1'),
        ARRAY[
            (SELECT v FROM _b272_ids WHERE k = 'day1'),
            (SELECT v FROM _b272_ids WHERE k = 'day1'),
            (SELECT v FROM _b272_ids WHERE k = 'day2')
        ]
    );
    v_colo_id := (v_res->>'event_passenger_id')::UUID;
    INSERT INTO _b272_ids (k, v) VALUES ('colo_exempt', v_colo_id);

    IF NOT COALESCE((v_res->>'success')::BOOLEAN, false) THEN
        RAISE EXCEPTION 'Expected success=true';
    END IF;
    IF (v_res->>'is_paying_passenger')::BOOLEAN IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'Expected is_paying_passenger=false for exempt COLO';
    END IF;
    IF v_res ? 'expected_cents' OR v_res ? 'paid_cents' OR v_res ? 'received_cents' OR v_res ? 'amount_cents' THEN
        RAISE EXCEPTION 'Return JSON leaked financial fields: %', v_res;
    END IF;
END;
$$;

RESET ROLE;

SELECT is(
    (SELECT ep.category::text FROM public.event_passengers ep WHERE ep.id = (SELECT v FROM _b272_ids WHERE k = 'colo_exempt')),
    'COLO',
    '6. COLO isento criado com categoria COLO por ajudante autorizado (edit_passages)'
);

SELECT ok(
    EXISTS (
        SELECT 1
        FROM public.event_passengers colo
        JOIN public.event_passengers resp ON resp.id = (SELECT v FROM _b272_ids WHERE k = 'resp_p1')
        WHERE colo.id = (SELECT v FROM _b272_ids WHERE k = 'colo_exempt')
          AND colo.responsible_passenger_id = resp.id
          AND colo.responsible_person_id = resp.person_id
          AND colo.responsible_name_snapshot = resp.full_name_snapshot
          AND colo.document_type_snapshot = 'CERTIDAO'
          AND colo.document_number_snapshot = 'CERT-ISENTO-01'
    ),
    '7. Vínculo responsável sincronizado (responsible_passenger_id, responsible_person_id, responsible_name_snapshot)'
);

SELECT is(
    (SELECT count(*)::int FROM public.passenger_days WHERE event_passenger_id = (SELECT v FROM _b272_ids WHERE k = 'colo_exempt')),
    2,
    '8. Dias do COLO inseridos corretamente e deduplicados (2 dias distintos)'
);

SELECT ok(
    EXISTS (
        SELECT 1
        FROM public.passage_passengers
        WHERE passage_id = (SELECT v FROM _b272_ids WHERE k = 'p1')
          AND event_passenger_id = (SELECT v FROM _b272_ids WHERE k = 'colo_exempt')
    ),
    '9. Vínculo em passage_passengers criado corretamente'
);

SELECT ok(
    EXISTS (
        SELECT 1
        FROM public.audit_logs
        WHERE action = 'ADD_COLO_PASSENGER'
          AND entity_type = 'event_passengers'
          AND entity_id = (SELECT v FROM _b272_ids WHERE k = 'colo_exempt')
          AND actor_user_id = (SELECT v FROM _b272_ids WHERE k = 'helper_edit')
    ),
    '10. Operação registrada em audit_logs com ator e entidade corretos'
);

-- P1 inicialmente tinha:
-- resp_p1 (ADULT, 2 dias = 10000), exempt_p1 (EXEMPT = 0), canc_p1 (ADULT CANCELLED, 1 dia = 5000 — desistência não reduz esperado)
-- Total esperado antes = 15000; pago = 7000.
-- Com COLO isento (3 anos < 6), total_expected_cents permanece 15000 e total_paid_cents permanece 7000!
SELECT is(
    (SELECT total_expected_cents FROM public.passage_financial_summary WHERE passage_id = (SELECT v FROM _b272_ids WHERE k = 'p1')),
    15000,
    '11. COLO isento não altera total_expected_cents na passage_financial_summary'
);

SELECT is(
    (SELECT total_paid_cents FROM public.passage_financial_summary WHERE passage_id = (SELECT v FROM _b272_ids WHERE k = 'p1')),
    7000,
    '12. COLO isento preserva total_paid_cents e pagamentos existentes'
);

-- =====================================================================
-- 4. Inclusão bem-sucedida de COLO NÃO-ISENTO por coordenador/admin
--    (idade >= minimum_paying_age => is_paying_passenger = true,
--     sobe expected_cents, mas preserva payments e demais passageiros)
-- =====================================================================
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b272_ids WHERE k = 'admin'), true);

DO $$
DECLARE
    v_res JSONB;
    v_colo_paying_id UUID;
BEGIN
    v_res := public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        'Crianca Pagante B272',
        'RG',
        'RG-PAG-02',
        DATE '2019-12-11', -- 7 anos exatos em 2026-12-11 (>= 6 => pagante)
        (SELECT v FROM _b272_ids WHERE k = 'resp_p1'),
        ARRAY[
            (SELECT v FROM _b272_ids WHERE k = 'day1'),
            (SELECT v FROM _b272_ids WHERE k = 'day2')
        ]
    );
    v_colo_paying_id := (v_res->>'event_passenger_id')::UUID;
    INSERT INTO _b272_ids (k, v) VALUES ('colo_paying', v_colo_paying_id);

    IF (v_res->>'is_paying_passenger')::BOOLEAN IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Expected is_paying_passenger=true for non-exempt COLO';
    END IF;
END;
$$;

RESET ROLE;

SELECT is(
    (SELECT total_expected_cents FROM public.passage_financial_summary WHERE passage_id = (SELECT v FROM _b272_ids WHERE k = 'p1')),
    25000,
    '13. COLO não-isento aumenta total_expected_cents (+2 dias * 5000 = +10000 -> 25000)'
);

SELECT is(
    (SELECT count(*)::int FROM public.payments WHERE passage_id = (SELECT v FROM _b272_ids WHERE k = 'p1')),
    1,
    '14. Quantidade de registros em payments permanece inalterada após COLO não-isento'
);

SELECT is(
    (SELECT total_paid_cents FROM public.passage_financial_summary WHERE passage_id = (SELECT v FROM _b272_ids WHERE k = 'p1')),
    7000,
    '15. total_paid_cents permanece intacto (7000) após inclusão de COLO não-isento'
);

SELECT ok(
    EXISTS (
        SELECT 1
        FROM public.event_passengers ep
        WHERE ep.id = (SELECT v FROM _b272_ids WHERE k = 'resp_p1')
          AND ep.full_name_snapshot = 'Responsavel P1'
          AND ep.document_number_snapshot = '11122233344'
          AND ep.category = 'ADULT'::public.passenger_category
          AND (SELECT count(*) FROM public.passenger_days pd WHERE pd.event_passenger_id = ep.id) = 2
    ),
    '16. Demais passageiros da passagem permanecem intactos'
);

-- =====================================================================
-- 5. Snapshot antes das tentativas rejeitadas (para provar rollback 100%)
-- =====================================================================
CREATE TEMP TABLE _b272_snapshot (
    people_cnt     INT NOT NULL,
    event_pax_cnt  INT NOT NULL,
    pax_days_cnt   INT NOT NULL,
    pass_pax_cnt   INT NOT NULL,
    payments_cnt   INT NOT NULL,
    payments_sum   INT NOT NULL,
    audit_cnt      INT NOT NULL
);

INSERT INTO _b272_snapshot
SELECT
    (SELECT count(*)::int FROM public.people WHERE congregation_id = (SELECT v FROM _b272_ids WHERE k = 'cong')),
    (SELECT count(*)::int FROM public.event_passengers WHERE event_id = (SELECT v FROM _b272_ids WHERE k = 'event')),
    (SELECT count(*)::int FROM public.passenger_days pd JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id WHERE ep.event_id = (SELECT v FROM _b272_ids WHERE k = 'event')),
    (SELECT count(*)::int FROM public.passage_passengers pp JOIN public.passages p ON p.id = pp.passage_id WHERE p.event_id = (SELECT v FROM _b272_ids WHERE k = 'event')),
    (SELECT count(*)::int FROM public.payments WHERE passage_id = (SELECT v FROM _b272_ids WHERE k = 'p1')),
    (SELECT COALESCE(sum(amount_cents), 0)::int FROM public.payments WHERE passage_id = (SELECT v FROM _b272_ids WHERE k = 'p1')),
    (SELECT count(*)::int FROM public.audit_logs WHERE event_id = (SELECT v FROM _b272_ids WHERE k = 'event'));

-- =====================================================================
-- 6. Rejeições de vínculo com responsável
-- =====================================================================
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b272_ids WHERE k = 'admin'), true);

SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        'Colo Resp Outra Passagem',
        'CERTIDAO',
        'CERT-ERR-01',
        DATE '2024-01-01',
        (SELECT v FROM _b272_ids WHERE k = 'resp_p2'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1')]
    )
    $$,
    'P0001',
    'RESPONSIBLE_NOT_IN_SAME_PASSAGE',
    '17. Rejeita responsável pertencente a outra passagem'
);

SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        'Colo Resp Colo Isento',
        'CERTIDAO',
        'CERT-ERR-02',
        DATE '2024-01-01',
        (SELECT v FROM _b272_ids WHERE k = 'colo_exempt'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1')]
    )
    $$,
    'P0001',
    'RESPONSIBLE_MUST_BE_PAYING_NON_COLO',
    '18. Rejeita responsável da categoria COLO (isento)'
);

SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        'Colo Resp Colo Pagante',
        'CERTIDAO',
        'CERT-ERR-02B',
        DATE '2024-01-01',
        (SELECT v FROM _b272_ids WHERE k = 'colo_paying'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1')]
    )
    $$,
    'P0001',
    'RESPONSIBLE_MUST_BE_PAYING_NON_COLO',
    '19. Rejeita responsável da categoria COLO mesmo quando pagante'
);

SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        'Colo Resp Nao Pagante',
        'CERTIDAO',
        'CERT-ERR-03',
        DATE '2024-01-01',
        (SELECT v FROM _b272_ids WHERE k = 'exempt_p1'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1')]
    )
    $$,
    'P0001',
    'RESPONSIBLE_MUST_BE_PAYING_NON_COLO',
    '20. Rejeita responsável não pagante (EXEMPT)'
);

SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        'Colo Resp Cancelado',
        'CERTIDAO',
        'CERT-ERR-04',
        DATE '2024-01-01',
        (SELECT v FROM _b272_ids WHERE k = 'canc_p1'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1')]
    )
    $$,
    'P0001',
    'RESPONSIBLE_NOT_IN_SAME_PASSAGE',
    '21. Rejeita responsável cancelado/desistente na mesma passagem'
);

SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        'Colo Dia Fora Resp',
        'CERTIDAO',
        'CERT-ERR-05',
        DATE '2024-01-01',
        (SELECT v FROM _b272_ids WHERE k = 'resp_p1'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1'), (SELECT v FROM _b272_ids WHERE k = 'day3')]
    )
    $$,
    'P0001',
    'RESPONSIBLE_MISSING_COLO_DAYS',
    '22. Rejeita COLO com dia não coberto pelo responsável (day3)'
);

-- =====================================================================
-- 7. Rejeições de dias, passagem e evento
-- =====================================================================
SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        'Colo Dia Outro Evento',
        'CERTIDAO',
        'CERT-ERR-06',
        DATE '2024-01-01',
        (SELECT v FROM _b272_ids WHERE k = 'resp_p1'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'other_day')]
    )
    $$,
    'P0001',
    'DAY_DOES_NOT_BELONG_TO_EVENT',
    '23. Rejeita dia pertencente a outro evento'
);

SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        gen_random_uuid(),
        'Colo Passagem Inexistente',
        'CERTIDAO',
        'CERT-ERR-07',
        DATE '2024-01-01',
        (SELECT v FROM _b272_ids WHERE k = 'resp_p1'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1')]
    )
    $$,
    'P0001',
    'PASSAGE_NOT_FOUND',
    '24. Rejeita passagem inexistente'
);

SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p_canc'),
        'Colo Passagem Cancelada',
        'CERTIDAO',
        'CERT-ERR-08',
        DATE '2024-01-01',
        (SELECT v FROM _b272_ids WHERE k = 'resp_p1'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1')]
    )
    $$,
    'P0001',
    'PASSAGE_NOT_ACTIVE',
    '25. Rejeita passagem cancelada'
);

SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p_arch'),
        'Colo Evento Arquivado',
        'CERTIDAO',
        'CERT-ERR-09',
        DATE '2024-01-01',
        (SELECT v FROM _b272_ids WHERE k = 'resp_arch'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'arch_day')]
    )
    $$,
    'P0001',
    'EVENT_NOT_ACCEPTING_OPERATIONS',
    '26. Rejeita evento arquivado/encerrado'
);

-- =====================================================================
-- 8. Rejeições de campos obrigatórios ausentes/inválidos
-- =====================================================================
SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        '   ',
        'CERTIDAO',
        'CERT-ERR-10',
        DATE '2024-01-01',
        (SELECT v FROM _b272_ids WHERE k = 'resp_p1'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1')]
    )
    $$,
    'P0001',
    'PASSENGER_NAME_REQUIRED',
    '27. Rejeita nome vazio'
);

SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        'Colo Sem Nascimento',
        'CERTIDAO',
        'CERT-ERR-11',
        NULL,
        (SELECT v FROM _b272_ids WHERE k = 'resp_p1'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1')]
    )
    $$,
    'P0001',
    'COLO_REQUIRES_BIRTH_DATE',
    '28. Rejeita data de nascimento nula'
);

SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        'Colo Sem Doc',
        'CERTIDAO',
        '   ',
        DATE '2024-01-01',
        (SELECT v FROM _b272_ids WHERE k = 'resp_p1'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1')]
    )
    $$,
    'P0001',
    'COLO_REQUIRES_DOCUMENT',
    '29. Rejeita número de documento vazio'
);

SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        'Colo Doc Tipo Invalido',
        'PASSAPORTE',
        'ABC1234',
        DATE '2024-01-01',
        (SELECT v FROM _b272_ids WHERE k = 'resp_p1'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1')]
    )
    $$,
    'P0001',
    'INVALID_DOCUMENT_TYPE',
    '30. Rejeita tipo de documento fora do domínio canônico'
);

SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        'Colo Sem Dias',
        'CERTIDAO',
        'CERT-ERR-12',
        DATE '2024-01-01',
        (SELECT v FROM _b272_ids WHERE k = 'resp_p1'),
        ARRAY[]::UUID[]
    )
    $$,
    'P0001',
    'PASSENGER_DAYS_REQUIRED',
    '31. Rejeita lista de dias vazia'
);

-- =====================================================================
-- 9. Rejeições de duplicidade (sem vazar SQLSTATE 23505)
-- =====================================================================
SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p1'),
        'Bebe Isento B272',
        'CERTIDAO',
        'CERT-ISENTO-01',
        DATE '2023-06-15',
        (SELECT v FROM _b272_ids WHERE k = 'resp_p1'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1')]
    )
    $$,
    'P0001',
    'PASSENGER_ALREADY_IN_PASSAGE',
    '32. Rejeita repetição do mesmo COLO na mesma passagem (idempotência / sem 23505)'
);

SELECT throws_ok(
    $$
    SELECT public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p2'),
        'Outro Nome Mesmo Doc',
        'CERTIDAO',
        'cert.isento-01',
        DATE '2024-02-02',
        (SELECT v FROM _b272_ids WHERE k = 'resp_p2'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1')]
    )
    $$,
    'P0001',
    'PASSENGER_ALREADY_IN_EVENT',
    '33. Rejeita mesmo documento já cadastrado em outra passagem do mesmo evento'
);

-- =====================================================================
-- 10. Rollback completo: nenhuma tentativa rejeitada deixou registro parcial
-- =====================================================================
RESET ROLE;

SELECT ok(
    (SELECT people_cnt FROM _b272_snapshot)
        = (SELECT count(*)::int FROM public.people WHERE congregation_id = (SELECT v FROM _b272_ids WHERE k = 'cong'))
    AND (SELECT event_pax_cnt FROM _b272_snapshot)
        = (SELECT count(*)::int FROM public.event_passengers WHERE event_id = (SELECT v FROM _b272_ids WHERE k = 'event'))
    AND (SELECT pax_days_cnt FROM _b272_snapshot)
        = (SELECT count(*)::int FROM public.passenger_days pd JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id WHERE ep.event_id = (SELECT v FROM _b272_ids WHERE k = 'event'))
    AND (SELECT pass_pax_cnt FROM _b272_snapshot)
        = (SELECT count(*)::int FROM public.passage_passengers pp JOIN public.passages p ON p.id = pp.passage_id WHERE p.event_id = (SELECT v FROM _b272_ids WHERE k = 'event'))
    AND (SELECT payments_cnt FROM _b272_snapshot)
        = (SELECT count(*)::int FROM public.payments WHERE passage_id = (SELECT v FROM _b272_ids WHERE k = 'p1'))
    AND (SELECT payments_sum FROM _b272_snapshot)
        = (SELECT COALESCE(sum(amount_cents), 0)::int FROM public.payments WHERE passage_id = (SELECT v FROM _b272_ids WHERE k = 'p1'))
    AND (SELECT audit_cnt FROM _b272_snapshot)
        = (SELECT count(*)::int FROM public.audit_logs WHERE event_id = (SELECT v FROM _b272_ids WHERE k = 'event')),
    '34. Rollback integral: todas as rejeições deixaram 0 registros parciais em people, event_passengers, passenger_days, passage_passengers, payments e audit_logs'
);

-- =====================================================================
-- 11. Homônimo legítimo (mesmo nome, documento e nascimento distintos)
--     em outra passagem do mesmo evento cria pessoa distinta em public.people
-- =====================================================================
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b272_ids WHERE k = 'admin'), true);

DO $$
DECLARE
    v_res JSONB;
BEGIN
    v_res := public.add_colo_passenger(
        (SELECT v FROM _b272_ids WHERE k = 'p2'),
        'Bebe Isento B272', -- mesmo nome normalizado do COLO da P1
        'CERTIDAO',
        'CERT-HOMONIMO-99', -- documento distinto
        DATE '2024-08-20',  -- data de nascimento distinta
        (SELECT v FROM _b272_ids WHERE k = 'resp_p2'),
        ARRAY[(SELECT v FROM _b272_ids WHERE k = 'day1')]
    );
    INSERT INTO _b272_ids (k, v) VALUES ('colo_homonym', (v_res->>'event_passenger_id')::UUID);
END;
$$;

RESET ROLE;

SELECT ok(
    (SELECT person_id FROM public.event_passengers WHERE id = (SELECT v FROM _b272_ids WHERE k = 'colo_homonym'))
    <> (SELECT person_id FROM public.event_passengers WHERE id = (SELECT v FROM _b272_ids WHERE k = 'colo_exempt')),
    '35. Homônimo legítimo em outra passagem não reutiliza person_id de outro passageiro (sem colisão unique_event_person)'
);

SELECT is(
    (SELECT total_expected_cents FROM public.passage_financial_summary WHERE passage_id = (SELECT v FROM _b272_ids WHERE k = 'p2')),
    15000,
    '36. Homônimo COLO isento na P2 mantém total_expected_cents da P2 intacto (3 dias * 5000 = 15000)'
);

SELECT * FROM finish();

ROLLBACK;
