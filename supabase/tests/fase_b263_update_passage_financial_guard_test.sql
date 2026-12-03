-- =====================================================================
-- Fase B.2.6.3: Testes pgTAP — Proteção da integridade financeira em
-- `public.update_passage_group`.
-- NÃO executar em produção; rodar apenas no PostgreSQL local.
-- =====================================================================

BEGIN;

SELECT plan(18);

CREATE TEMP TABLE _b263_ids (k TEXT PRIMARY KEY, v UUID NOT NULL);
GRANT ALL ON TABLE _b263_ids TO authenticated;

DO $$
DECLARE
    v_admin   UUID := gen_random_uuid();
    v_helper  UUID := gen_random_uuid();
    v_cong    UUID := gen_random_uuid();
    v_event   UUID := gen_random_uuid();
    v_day1    UUID := gen_random_uuid();
    v_day2    UUID := gen_random_uuid();
    v_day3    UUID := gen_random_uuid();
    v_vehicle UUID := gen_random_uuid();
    v_assign_helper UUID := gen_random_uuid();
BEGIN
    INSERT INTO auth.users (id, email, encrypted_password, email_confirmed_at, created_at, updated_at, raw_app_meta_data, raw_user_meta_data, aud, role)
    VALUES
        (
            v_admin,
            'b263.admin@sct.test',
            'x',
            now(),
            now(),
            now(),
            '{"provider":"email","providers":["email"]}'::jsonb,
            '{}'::jsonb,
            'authenticated',
            'authenticated'
        ),
        (
            v_helper,
            'b263.helper@sct.test',
            'x',
            now(),
            now(),
            now(),
            '{"provider":"email","providers":["email"]}'::jsonb,
            '{}'::jsonb,
            'authenticated',
            'authenticated'
        );

    INSERT INTO public.profiles (id, email, full_name)
    VALUES
        (v_admin, 'b263.admin@sct.test', 'Admin B263'),
        (v_helper, 'b263.helper@sct.test', 'Helper Sem Financeiro B263')
    ON CONFLICT (id) DO UPDATE SET full_name = EXCLUDED.full_name;

    INSERT INTO public.congregations (id, name, city, state)
    VALUES (v_cong, 'Congregacao B263', 'Curitiba', 'PR');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status)
    VALUES
        (v_cong, v_admin, 'ADMIN', 'ACTIVE'),
        (v_cong, v_helper, 'MEMBER', 'ACTIVE');

    -- Evento com tarifa diária de R$ 50,00 (5000 centavos), 3 dias, idade mínima 6 anos
    INSERT INTO public.events (
        id, congregation_id, theme, type, start_date, end_date,
        daily_fare_cents, minimum_paying_age, status, created_by
    ) VALUES (
        v_event, v_cong, 'Congresso B263', 'REGIONAL_CONVENTION',
        DATE '2026-12-11', DATE '2026-12-13',
        5000, 6, 'OPEN', v_admin
    );

    INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order) VALUES
        (v_day1, v_event, DATE '2026-12-11', 'Sexta', 1),
        (v_day2, v_event, DATE '2026-12-12', 'Sábado', 2),
        (v_day3, v_event, DATE '2026-12-13', 'Domingo', 3);

    INSERT INTO public.vehicles (id, event_id, type, name, physical_capacity, local_capacity, created_by)
    VALUES (v_vehicle, v_event, 'BUS', 'Ônibus B263', 44, 40, v_admin);

    -- Ajudante do Coordenador com edit_passages e SEM view_financial_data
    INSERT INTO public.access_assignments (
        id, congregation_id, user_id, role, scope_kind,
        check_in_authorized, check_out_authorized, created_by
    ) VALUES (
        v_assign_helper,
        v_cong,
        v_helper,
        'COORDINATOR_HELPER',
        'SPECIFIC_EVENT',
        false,
        false,
        v_admin
    );

    INSERT INTO public.access_assignment_events (assignment_id, event_id)
    VALUES (v_assign_helper, v_event);

    INSERT INTO public.access_assignment_permissions (assignment_id, permission, is_granted) VALUES
        (v_assign_helper, 'view_passages', true),
        (v_assign_helper, 'edit_passages', true),
        (v_assign_helper, 'view_financial_data', false);

    INSERT INTO _b263_ids (k, v) VALUES
        ('admin',   v_admin),
        ('helper',  v_helper),
        ('cong',    v_cong),
        ('event',   v_event),
        ('day1',    v_day1),
        ('day2',    v_day2),
        ('day3',    v_day3),
        ('vehicle', v_vehicle);
END;
$$;

SET LOCAL ROLE authenticated;

-- Autenticar como Admin B263
SELECT set_config('request.jwt.claims', json_build_object('sub', (SELECT v::text FROM _b263_ids WHERE k = 'admin'), 'role', 'authenticated')::text, true);

-- ---------------------------------------------------------------------
-- 1. Edição sem pagamentos recebidos (esperado R$ 150 -> R$ 50) deve passar
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_res JSONB;
    v_pass UUID;
    v_pax UUID;
BEGIN
    v_res := public.create_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Sem Pagamento',
        0,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'name', 'Adulto Sem Pagto',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(
                    (SELECT v FROM _b263_ids WHERE k = 'day1'),
                    (SELECT v FROM _b263_ids WHERE k = 'day2'),
                    (SELECT v FROM _b263_ids WHERE k = 'day3')
                )
            )
        )
    );
    v_pass := (v_res->>'passage_id')::UUID;
    SELECT event_passenger_id INTO v_pax FROM public.passage_passengers WHERE passage_id = v_pass LIMIT 1;
    INSERT INTO _b263_ids (k, v) VALUES ('pass_unpaid', v_pass), ('pax_unpaid', v_pax);
END;
$$;

SELECT lives_ok(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'pass_unpaid'),
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Sem Pagamento Editado',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_unpaid'),
                'name', 'Adulto Sem Pagto',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'))
            )
        )
    )
    $$,
    '1. Edição sem pagamentos recebidos permite reduzir dias (R$ 150 -> R$ 50)'
);

-- ---------------------------------------------------------------------
-- Setup Passagem Principal: 2 adultos x 3 dias = R$ 300,00; pago R$ 200,00
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_res JSONB;
    v_pass UUID;
    v_pax1 UUID;
    v_pax2 UUID;
BEGIN
    v_res := public.create_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Familia Principal',
        20000,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'name', 'Adulto Um',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(
                    (SELECT v FROM _b263_ids WHERE k = 'day1'),
                    (SELECT v FROM _b263_ids WHERE k = 'day2'),
                    (SELECT v FROM _b263_ids WHERE k = 'day3')
                )
            ),
            jsonb_build_object(
                'name', 'Adulto Dois',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(
                    (SELECT v FROM _b263_ids WHERE k = 'day1'),
                    (SELECT v FROM _b263_ids WHERE k = 'day2'),
                    (SELECT v FROM _b263_ids WHERE k = 'day3')
                )
            )
        )
    );
    v_pass := (v_res->>'passage_id')::UUID;
    SELECT ep.id INTO v_pax1
    FROM public.passage_passengers pp
    JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id
    WHERE pp.passage_id = v_pass AND ep.full_name_snapshot = 'Adulto Um';

    SELECT ep.id INTO v_pax2
    FROM public.passage_passengers pp
    JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id
    WHERE pp.passage_id = v_pass AND ep.full_name_snapshot = 'Adulto Dois';

    INSERT INTO _b263_ids (k, v) VALUES
        ('pass_main', v_pass),
        ('pax_main_1', v_pax1),
        ('pax_main_2', v_pax2);
END;
$$;

-- ---------------------------------------------------------------------
-- 2. Edição mantendo esperado ACIMA do recebido (R$ 300 -> R$ 250, pago R$ 200)
-- ---------------------------------------------------------------------
SELECT lives_ok(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'pass_main'),
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Familia Principal',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_1'),
                'name', 'Adulto Um',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(
                    (SELECT v FROM _b263_ids WHERE k = 'day1'),
                    (SELECT v FROM _b263_ids WHERE k = 'day2'),
                    (SELECT v FROM _b263_ids WHERE k = 'day3')
                )
            ),
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_2'),
                'name', 'Adulto Dois',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(
                    (SELECT v FROM _b263_ids WHERE k = 'day1'),
                    (SELECT v FROM _b263_ids WHERE k = 'day2')
                )
            )
        )
    )
    $$,
    '2. Edição que mantém esperado acima do recebido (R$ 250 >= R$ 200) é permitida'
);

-- ---------------------------------------------------------------------
-- 3. Edição mantendo esperado IGUAL ao recebido (R$ 250 -> R$ 200, pago R$ 200)
-- ---------------------------------------------------------------------
SELECT lives_ok(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'pass_main'),
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Familia Principal',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_1'),
                'name', 'Adulto Um',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(
                    (SELECT v FROM _b263_ids WHERE k = 'day1'),
                    (SELECT v FROM _b263_ids WHERE k = 'day2')
                )
            ),
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_2'),
                'name', 'Adulto Dois',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(
                    (SELECT v FROM _b263_ids WHERE k = 'day1'),
                    (SELECT v FROM _b263_ids WHERE k = 'day2')
                )
            )
        )
    )
    $$,
    '3. Edição que mantém esperado igual ao recebido (R$ 200 == R$ 200) é permitida'
);

-- ---------------------------------------------------------------------
-- 4. Remoção de dias reduzindo esperado abaixo do recebido (R$ 150 < R$ 200) -> falha
-- ---------------------------------------------------------------------
SELECT throws_ok(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'pass_main'),
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Nome Que Nao Deve Persistir',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_1'),
                'name', 'Adulto Um Alterado',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'))
            ),
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_2'),
                'name', 'Adulto Dois',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(
                    (SELECT v FROM _b263_ids WHERE k = 'day1'),
                    (SELECT v FROM _b263_ids WHERE k = 'day2')
                )
            )
        )
    )
    $$,
    'EXPECTED_AMOUNT_BELOW_RECEIVED',
    '4. Remoção de dias reduzindo esperado abaixo do recebido (R$ 150 < R$ 200) falha'
);

-- ---------------------------------------------------------------------
-- 5. Atomicidade: falha anterior não persistiu buyer, nome nem dias
-- ---------------------------------------------------------------------
SELECT is(
    (
        SELECT p.buyer_name_snapshot || '|' || ep.full_name_snapshot || '|' ||
               (SELECT count(*) FROM public.passenger_days pd WHERE pd.event_passenger_id = ep.id)::TEXT
        FROM public.passages p
        JOIN public.event_passengers ep ON ep.id = (SELECT v FROM _b263_ids WHERE k = 'pax_main_1')
        WHERE p.id = (SELECT v FROM _b263_ids WHERE k = 'pass_main')
    ),
    'Familia Principal|Adulto Um|2',
    '5. Falha por EXPECTED_AMOUNT_BELOW_RECEIVED não deixa persistência parcial'
);

-- ---------------------------------------------------------------------
-- 6. Alteração de categoria (ADULT -> COLO isento) reduzindo esperado abaixo do recebido -> falha
-- ---------------------------------------------------------------------
SELECT throws_ok(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'pass_main'),
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Familia Principal',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_1'),
                'name', 'Adulto Um',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(
                    (SELECT v FROM _b263_ids WHERE k = 'day1'),
                    (SELECT v FROM _b263_ids WHERE k = 'day2')
                )
            ),
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_2'),
                'name', 'Adulto Dois Virou Colo',
                'category', 'COLO',
                'birth_date', '2024-05-10',
                'document_type', 'CERTIDAO',
                'document_number', 'CERT-999',
                'responsible_passenger_id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_1'),
                'day_ids', jsonb_build_array(
                    (SELECT v FROM _b263_ids WHERE k = 'day1'),
                    (SELECT v FROM _b263_ids WHERE k = 'day2')
                )
            )
        )
    )
    $$,
    'EXPECTED_AMOUNT_BELOW_RECEIVED',
    '6. Alterar pagante para COLO isento reduzindo esperado abaixo do recebido (R$ 100 < R$ 200) falha'
);

-- ---------------------------------------------------------------------
-- 7. Pagamento compartilhado (3 passageiros, 1 pagamento de R$ 200) contabilizado 1 única vez
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_res JSONB;
    v_pass UUID;
    v_p1 UUID;
    v_p2 UUID;
    v_p3 UUID;
BEGIN
    v_res := public.create_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Grupo Compartilhado',
        20000,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object('name', 'Comp 1', 'category', 'ADULT', 'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'), (SELECT v FROM _b263_ids WHERE k = 'day2'))),
            jsonb_build_object('name', 'Comp 2', 'category', 'ADULT', 'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'), (SELECT v FROM _b263_ids WHERE k = 'day2'))),
            jsonb_build_object('name', 'Comp 3', 'category', 'ADULT', 'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'), (SELECT v FROM _b263_ids WHERE k = 'day2')))
        )
    );
    v_pass := (v_res->>'passage_id')::UUID;
    SELECT ep.id INTO v_p1 FROM public.passage_passengers pp JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id WHERE pp.passage_id = v_pass AND ep.full_name_snapshot = 'Comp 1';
    SELECT ep.id INTO v_p2 FROM public.passage_passengers pp JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id WHERE pp.passage_id = v_pass AND ep.full_name_snapshot = 'Comp 2';
    SELECT ep.id INTO v_p3 FROM public.passage_passengers pp JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id WHERE pp.passage_id = v_pass AND ep.full_name_snapshot = 'Comp 3';

    INSERT INTO _b263_ids (k, v) VALUES
        ('pass_shared', v_pass),
        ('pax_shared_1', v_p1),
        ('pax_shared_2', v_p2),
        ('pax_shared_3', v_p3);
END;
$$;

SELECT lives_ok(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'pass_shared'),
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Grupo Compartilhado',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object('id', (SELECT v FROM _b263_ids WHERE k = 'pax_shared_1'), 'name', 'Comp 1', 'category', 'ADULT', 'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'), (SELECT v FROM _b263_ids WHERE k = 'day2'))),
            jsonb_build_object('id', (SELECT v FROM _b263_ids WHERE k = 'pax_shared_2'), 'name', 'Comp 2', 'category', 'ADULT', 'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'))),
            jsonb_build_object('id', (SELECT v FROM _b263_ids WHERE k = 'pax_shared_3'), 'name', 'Comp 3', 'category', 'ADULT', 'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1')))
        )
    )
    $$,
    '7. Pagamento compartilhado de R$ 200 entre 3 passageiros é contabilizado uma única vez (R$ 200 esperado passa)'
);

SELECT throws_ok(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'pass_shared'),
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Grupo Compartilhado',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object('id', (SELECT v FROM _b263_ids WHERE k = 'pax_shared_1'), 'name', 'Comp 1', 'category', 'ADULT', 'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'))),
            jsonb_build_object('id', (SELECT v FROM _b263_ids WHERE k = 'pax_shared_2'), 'name', 'Comp 2', 'category', 'ADULT', 'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'))),
            jsonb_build_object('id', (SELECT v FROM _b263_ids WHERE k = 'pax_shared_3'), 'name', 'Comp 3', 'category', 'ADULT', 'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1')))
        )
    )
    $$,
    'EXPECTED_AMOUNT_BELOW_RECEIVED',
    '8. Pagamento compartilhado de R$ 200 bloqueia redução para R$ 150'
);

-- ---------------------------------------------------------------------
-- 9. Múltiplos recibos/destinações auxiliares em payment_receipts não duplicam receita
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_res JSONB;
    v_pass UUID;
    v_pax UUID;
    v_pay UUID;
BEGIN
    v_res := public.create_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Com Recibos',
        10000,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'name', 'Pagante Recibos',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(
                    (SELECT v FROM _b263_ids WHERE k = 'day1'),
                    (SELECT v FROM _b263_ids WHERE k = 'day2'),
                    (SELECT v FROM _b263_ids WHERE k = 'day3')
                )
            )
        )
    );
    v_pass := (v_res->>'passage_id')::UUID;
    SELECT event_passenger_id INTO v_pax FROM public.passage_passengers WHERE passage_id = v_pass LIMIT 1;
    SELECT id INTO v_pay FROM public.payments WHERE passage_id = v_pass LIMIT 1;

    -- 3 comprovantes para o mesmo pagamento de R$ 100 não podem multiplicar a receita para R$ 300
    RESET ROLE;
    INSERT INTO public.payment_receipts (payment_id, storage_path, file_name, mime_type)
    VALUES
        (v_pay, 'evt/rec1.jpg', 'rec1.jpg', 'image/jpeg'),
        (v_pay, 'evt/rec2.jpg', 'rec2.jpg', 'image/jpeg'),
        (v_pay, 'evt/rec3.jpg', 'rec3.jpg', 'image/jpeg');
    SET LOCAL ROLE authenticated;

    INSERT INTO _b263_ids (k, v) VALUES ('pass_receipts', v_pass), ('pax_receipts', v_pax);
END;
$$;

SELECT lives_ok(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'pass_receipts'),
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Com Recibos',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_receipts'),
                'name', 'Pagante Recibos',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(
                    (SELECT v FROM _b263_ids WHERE k = 'day1'),
                    (SELECT v FROM _b263_ids WHERE k = 'day2')
                )
            )
        )
    )
    $$,
    '9. Múltiplos registros vinculados ao pagamento não duplicam receita (R$ 100 esperado == R$ 100 recebido)'
);

-- ---------------------------------------------------------------------
-- 10 & 11. Passageiro COLO sem cobrança e passageiro MENOR com cobrança
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_res JSONB;
    v_pass UUID;
    v_adult UUID;
    v_minor UUID;
    v_colo UUID;
BEGIN
    -- Adulto (2 dias = R$ 100) + Menor (2 dias = R$ 100) + Colo isento (2 dias = R$ 0) = R$ 200; pago R$ 200
    v_res := public.create_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Familia Colo Menor',
        20000,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', 'draft_adult',
                'name', 'Mae Pagante',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'), (SELECT v FROM _b263_ids WHERE k = 'day2'))
            ),
            jsonb_build_object(
                'id', 'draft_minor',
                'name', 'Filho Menor',
                'category', 'MINOR',
                'birth_date', '2015-05-01',
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'), (SELECT v FROM _b263_ids WHERE k = 'day2'))
            ),
            jsonb_build_object(
                'id', 'draft_colo',
                'name', 'Bebe Colo',
                'category', 'COLO',
                'birth_date', '2024-06-01',
                'document_type', 'CERTIDAO',
                'document_number', 'CERT-COLO-1',
                'responsible_passenger_id', 'draft_adult',
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'), (SELECT v FROM _b263_ids WHERE k = 'day2'))
            )
        )
    );
    v_pass := (v_res->>'passage_id')::UUID;
    SELECT ep.id INTO v_adult FROM public.passage_passengers pp JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id WHERE pp.passage_id = v_pass AND ep.full_name_snapshot = 'Mae Pagante';
    SELECT ep.id INTO v_minor FROM public.passage_passengers pp JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id WHERE pp.passage_id = v_pass AND ep.full_name_snapshot = 'Filho Menor';
    SELECT ep.id INTO v_colo  FROM public.passage_passengers pp JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id WHERE pp.passage_id = v_pass AND ep.full_name_snapshot = 'Bebe Colo';

    INSERT INTO _b263_ids (k, v) VALUES
        ('pass_cm', v_pass),
        ('pax_cm_adult', v_adult),
        ('pax_cm_minor', v_minor),
        ('pax_cm_colo', v_colo);
END;
$$;

-- Adicionar dia 3 ao COLO não compensa remover dia 2 do MENOR (esperado cairia para R$ 150 < R$ 200)
SELECT throws_ok(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'pass_cm'),
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Familia Colo Menor',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_cm_adult'),
                'name', 'Mae Pagante',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'), (SELECT v FROM _b263_ids WHERE k = 'day2'))
            ),
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_cm_minor'),
                'name', 'Filho Menor',
                'category', 'MINOR',
                'birth_date', '2015-05-01',
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'))
            ),
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_cm_colo'),
                'name', 'Bebe Colo',
                'category', 'COLO',
                'birth_date', '2024-06-01',
                'document_type', 'CERTIDAO',
                'document_number', 'CERT-COLO-1',
                'responsible_passenger_id', (SELECT v FROM _b263_ids WHERE k = 'pax_cm_adult'),
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'), (SELECT v FROM _b263_ids WHERE k = 'day2'))
            )
        )
    )
    $$,
    'EXPECTED_AMOUNT_BELOW_RECEIVED',
    '10. COLO não gera cobrança e MENOR é cobrado: reduzir 1 dia do MENOR cai para R$ 150 < R$ 200 e falha'
);

-- Mas aumentar dia do adulto para 3 dias (R$ 150) e reduzir MENOR para 1 dia (R$ 50) mantém R$ 200 == R$ 200 -> passa
SELECT lives_ok(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'pass_cm'),
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Familia Colo Menor',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_cm_adult'),
                'name', 'Mae Pagante',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(
                    (SELECT v FROM _b263_ids WHERE k = 'day1'),
                    (SELECT v FROM _b263_ids WHERE k = 'day2'),
                    (SELECT v FROM _b263_ids WHERE k = 'day3')
                )
            ),
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_cm_minor'),
                'name', 'Filho Menor',
                'category', 'MINOR',
                'birth_date', '2015-05-01',
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'))
            ),
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_cm_colo'),
                'name', 'Bebe Colo',
                'category', 'COLO',
                'birth_date', '2024-06-01',
                'document_type', 'CERTIDAO',
                'document_number', 'CERT-COLO-1',
                'responsible_passenger_id', (SELECT v FROM _b263_ids WHERE k = 'pax_cm_adult'),
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'), (SELECT v FROM _b263_ids WHERE k = 'day2'))
            )
        )
    )
    $$,
    '11. MENOR pagante (R$ 50) + Adulto (R$ 150) + COLO isento (R$ 0) = R$ 200 == R$ 200 é permitido'
);

-- ---------------------------------------------------------------------
-- 12 & 13. Desistência operacional NÃO reduz o valor esperado
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_res JSONB;
    v_pass UUID;
    v_pax UUID;
    v_pd UUID;
    v_alloc UUID;
BEGIN
    v_res := public.create_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Desistente Pago',
        10000,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'name', 'Adulto Desistente',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'), (SELECT v FROM _b263_ids WHERE k = 'day2'))
            )
        )
    );
    v_pass := (v_res->>'passage_id')::UUID;
    SELECT event_passenger_id INTO v_pax FROM public.passage_passengers WHERE passage_id = v_pass LIMIT 1;
    SELECT id INTO v_pd FROM public.passenger_days WHERE event_passenger_id = v_pax AND event_day_id = (SELECT v FROM _b263_ids WHERE k = 'day1');

    RESET ROLE;
    INSERT INTO public.passenger_allocations (vehicle_id, passenger_day_id, position, status)
    VALUES ((SELECT v FROM _b263_ids WHERE k = 'vehicle'), v_pd, 1, 'ACTIVE')
    RETURNING id INTO v_alloc;
    SET LOCAL ROLE authenticated;

    PERFORM public.mark_passenger_desisted(v_alloc, 'Desistiu no dia 1');

    INSERT INTO _b263_ids (k, v) VALUES ('pass_desist', v_pass), ('pax_desist', v_pax);
END;
$$;

SELECT is(
    (SELECT total_expected_cents FROM public.passage_financial_summary WHERE passage_id = (SELECT v FROM _b263_ids WHERE k = 'pass_desist')),
    10000,
    '12. Desistência operacional preserva integralmente o valor esperado na passagem (R$ 100)'
);

SELECT lives_ok(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'pass_desist'),
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Desistente Pago Atualizado',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_desist'),
                'name', 'Adulto Desistente',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'), (SELECT v FROM _b263_ids WHERE k = 'day2'))
            )
        )
    )
    $$,
    '13. Edição da passagem com passageiro desistente preserva o valor esperado e passa'
);

-- ---------------------------------------------------------------------
-- 14. Anti-duplicidade: não permite inflar esperado repetindo mesmo ID no payload
-- ---------------------------------------------------------------------
SELECT throws_ok(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'pass_main'),
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Familia Principal',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_1'),
                'name', 'Adulto Um',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'), (SELECT v FROM _b263_ids WHERE k = 'day2'))
            ),
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_1'),
                'name', 'Adulto Um Duplicado',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'), (SELECT v FROM _b263_ids WHERE k = 'day2'))
            ),
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_2'),
                'name', 'Adulto Dois',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'))
            )
        )
    )
    $$,
    'DUPLICATE_PASSENGER_IN_PAYLOAD',
    '14. Payload com ID de passageiro duplicado é rejeitado antes do cálculo financeiro'
);

-- ---------------------------------------------------------------------
-- 15. Dias repetidos no array day_ids não inflam o valor esperado
-- ---------------------------------------------------------------------
SELECT throws_ok(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'pass_main'),
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Familia Principal',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_1'),
                'name', 'Adulto Um',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(
                    (SELECT v FROM _b263_ids WHERE k = 'day1'),
                    (SELECT v FROM _b263_ids WHERE k = 'day1'),
                    (SELECT v FROM _b263_ids WHERE k = 'day1')
                )
            ),
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_2'),
                'name', 'Adulto Dois',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'))
            )
        )
    )
    $$,
    'EXPECTED_AMOUNT_BELOW_RECEIVED',
    '15. Dias duplicados no payload não inflam o valor esperado (2 dias distintos = R$ 100 < R$ 200)'
);

-- ---------------------------------------------------------------------
-- 16. Inclusão de novo passageiro na mesma edição é considerada no valor esperado final
-- ---------------------------------------------------------------------
SELECT lives_ok(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b263_ids WHERE k = 'pass_main'),
        (SELECT v FROM _b263_ids WHERE k = 'event'),
        'Familia Principal',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_1'),
                'name', 'Adulto Um',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'))
            ),
            jsonb_build_object(
                'id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_2'),
                'name', 'Adulto Dois',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'))
            ),
            jsonb_build_object(
                'id', 'draft_new_3',
                'name', 'Adulto Tres Novo',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(
                    (SELECT v FROM _b263_ids WHERE k = 'day1'),
                    (SELECT v FROM _b263_ids WHERE k = 'day2')
                )
            )
        )
    )
    $$,
    '16. Novo passageiro incluído na edição compõe o valor esperado final (R$ 50 + R$ 50 + R$ 100 == R$ 200)'
);

-- ---------------------------------------------------------------------
-- 17 & 18. Ajudante SEM view_financial_data: bloqueado por EXPECTED_AMOUNT_BELOW_RECEIVED
-- sem vazar valores financeiros na mensagem/DETAIL; pagamentos permanecem intactos
-- ---------------------------------------------------------------------
SELECT set_config('request.jwt.claims', json_build_object('sub', (SELECT v::text FROM _b263_ids WHERE k = 'helper'), 'role', 'authenticated')::text, true);

DO $$
DECLARE
    v_msg TEXT := '';
    v_detail TEXT := '';
BEGIN
    BEGIN
        PERFORM public.update_passage_group(
            (SELECT v FROM _b263_ids WHERE k = 'pass_main'),
            (SELECT v FROM _b263_ids WHERE k = 'event'),
            'Familia Principal',
            'PIX'::public.payment_method,
            jsonb_build_array(
                jsonb_build_object('id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_1'), 'name', 'Adulto Um', 'category', 'ADULT', 'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'))),
                jsonb_build_object('id', (SELECT v FROM _b263_ids WHERE k = 'pax_main_2'), 'name', 'Adulto Dois', 'category', 'ADULT', 'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'))),
                jsonb_build_object(
                    'id', (SELECT ep.id FROM public.passage_passengers pp JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id WHERE pp.passage_id = (SELECT v FROM _b263_ids WHERE k = 'pass_main') AND ep.full_name_snapshot = 'Adulto Tres Novo'),
                    'name', 'Adulto Tres Novo',
                    'category', 'ADULT',
                    'day_ids', jsonb_build_array((SELECT v FROM _b263_ids WHERE k = 'day1'))
                )
            )
        );
        RAISE EXCEPTION 'ESPERAVA_ERRO_FINANCEIRO';
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT, v_detail = PG_EXCEPTION_DETAIL;
        IF v_msg <> 'EXPECTED_AMOUNT_BELOW_RECEIVED' THEN
            RAISE EXCEPTION 'Erro inesperado: %', v_msg;
        END IF;
        -- Não pode conter valores monetários (20000, 15000, 200, 150, R$)
        IF v_msg ~ '[0-9]' OR v_detail ~ '[0-9]' OR v_detail ILIKE '%R$%' THEN
            RAISE EXCEPTION 'Vazamento de informação financeira detectado: msg=% detail=%', v_msg, v_detail;
        END IF;
    END;
END;
$$;

SELECT pass('17. Usuário sem view_financial_data recebe EXPECTED_AMOUNT_BELOW_RECEIVED sem exposição de valores monetários');

-- Volta para Admin para confirmar que nenhum pagamento foi alterado ou removido
SELECT set_config('request.jwt.claims', json_build_object('sub', (SELECT v::text FROM _b263_ids WHERE k = 'admin'), 'role', 'authenticated')::text, true);

SELECT is(
    (SELECT COALESCE(sum(amount_cents), 0)::INTEGER FROM public.payments WHERE passage_id = (SELECT v FROM _b263_ids WHERE k = 'pass_main')),
    20000,
    '18. Histórico de pagamentos da passagem permanece intacto após edições válidas e rejeitadas'
);

SELECT * FROM finish();

ROLLBACK;
