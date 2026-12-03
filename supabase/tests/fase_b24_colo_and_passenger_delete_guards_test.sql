-- =====================================================================
-- Fase B.2.4: Testes pgTAP — Integridade de COLO e proteção contra
-- exclusão implícita / DELETE direto de passageiros e passagens.
-- NÃO executar em produção; rodar apenas no PostgreSQL local.
-- =====================================================================

BEGIN;

SELECT plan(18);

CREATE TEMP TABLE _b24_ids (k TEXT PRIMARY KEY, v UUID NOT NULL);
GRANT ALL ON TABLE _b24_ids TO authenticated;

DO $$
DECLARE
    v_admin   UUID := gen_random_uuid();
    v_cong    UUID := gen_random_uuid();
    v_event   UUID := gen_random_uuid();
    v_day1    UUID := gen_random_uuid();
    v_day2    UUID := gen_random_uuid();
    v_vehicle UUID := gen_random_uuid();
    v_other_passage UUID;
    v_other_pax     UUID;
    v_exempt_person UUID := gen_random_uuid();
    v_exempt_pax    UUID := gen_random_uuid();
    v_exempt_pass   UUID := gen_random_uuid();
BEGIN
    INSERT INTO auth.users (id, email, encrypted_password, email_confirmed_at, created_at, updated_at, raw_app_meta_data, raw_user_meta_data, aud, role)
    VALUES (
        v_admin,
        'b24.admin@sct.test',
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
    VALUES (v_admin, 'b24.admin@sct.test', 'Admin B24')
    ON CONFLICT (id) DO UPDATE SET full_name = EXCLUDED.full_name;

    INSERT INTO public.congregations (id, name, city, state)
    VALUES (v_cong, 'Congregacao B24', 'Curitiba', 'PR');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status)
    VALUES (v_cong, v_admin, 'ADMIN', 'ACTIVE');

    INSERT INTO public.events (
        id, congregation_id, theme, type, start_date, end_date,
        daily_fare_cents, minimum_paying_age, status, created_by
    ) VALUES (
        v_event, v_cong, 'Assembleia B24', 'CIRCUIT_ASSEMBLY',
        DATE '2026-12-12', DATE '2026-12-13',
        3000, 5, 'OPEN', v_admin
    );

    INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order) VALUES
        (v_day1, v_event, DATE '2026-12-12', 'Sábado', 1),
        (v_day2, v_event, DATE '2026-12-13', 'Domingo', 2);

    INSERT INTO public.vehicles (id, event_id, type, name, physical_capacity, local_capacity, created_by)
    VALUES (v_vehicle, v_event, 'BUS', 'Ônibus B24', 44, 40, v_admin);

    -- Passageiro legado EXEMPT em passagem própria para validar bloqueio de responsável não pagante
    INSERT INTO public.people (id, congregation_id, full_name, normalized_name)
    VALUES (v_exempt_person, v_cong, 'Legado Isento B24', public.normalize_text('Legado Isento B24'));

    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by)
    VALUES (v_exempt_pass, v_event, v_exempt_person, 'Comprador Legado B24', 'ACTIVE', v_admin);

    INSERT INTO public.event_passengers (
        id, event_id, person_id, full_name_snapshot, category, status
    ) VALUES (
        v_exempt_pax, v_event, v_exempt_person, 'Legado Isento B24', 'EXEMPT', 'ACTIVE'
    );

    INSERT INTO public.passenger_days (event_passenger_id, event_day_id) VALUES
        (v_exempt_pax, v_day1),
        (v_exempt_pax, v_day2);

    INSERT INTO public.passage_passengers (passage_id, event_passenger_id)
    VALUES (v_exempt_pass, v_exempt_pax);

    INSERT INTO _b24_ids (k, v) VALUES
        ('admin', v_admin),
        ('cong', v_cong),
        ('event', v_event),
        ('day1', v_day1),
        ('day2', v_day2),
        ('vehicle', v_vehicle),
        ('exempt_pass', v_exempt_pass),
        ('exempt_pax', v_exempt_pax);
END;
$$;

-- Autenticar como ADMIN do ambiente
SET LOCAL ROLE authenticated;
SELECT set_config(
    'request.jwt.claims',
    json_build_object(
        'sub', (SELECT v::TEXT FROM _b24_ids WHERE k = 'admin'),
        'email', 'b24.admin@sct.test',
        'role', 'authenticated'
    )::TEXT,
    true
);

-- 1. Responsável e COLO criados na mesma operação (draft_1 -> draft_2) com isenção por idade preservada
DO $$
DECLARE
    v_res JSONB;
    v_pass_id UUID;
    v_resp_id UUID;
    v_colo_id UUID;
BEGIN
    v_res := public.create_passage_group(
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        'Comprador Familia B24',
        0,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', 'draft_1',
                'name', 'Maria Mae B24',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(
                    (SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'),
                    (SELECT v::TEXT FROM _b24_ids WHERE k = 'day2')
                )
            ),
            jsonb_build_object(
                'id', 'draft_2',
                'name', 'Bebe Colo B24',
                'category', 'COLO',
                'birth_date', '2024-05-10',
                'document_type', 'RG',
                'document_number', 'CERT-B24-1',
                'responsible_passenger_id', 'draft_1',
                'responsible_name', 'Maria Mae B24',
                'day_ids', jsonb_build_array(
                    (SELECT v::TEXT FROM _b24_ids WHERE k = 'day1')
                )
            )
        )
    );

    v_pass_id := (v_res ->> 'passage_id')::UUID;
    SELECT ep.id INTO v_resp_id FROM public.event_passengers ep
    WHERE ep.event_id = (SELECT v FROM _b24_ids WHERE k = 'event') AND ep.full_name_snapshot = 'Maria Mae B24';
    SELECT ep.id INTO v_colo_id FROM public.event_passengers ep
    WHERE ep.event_id = (SELECT v FROM _b24_ids WHERE k = 'event') AND ep.full_name_snapshot = 'Bebe Colo B24';

    INSERT INTO _b24_ids (k, v) VALUES
        ('pass_colo', v_pass_id),
        ('pax_resp', v_resp_id),
        ('pax_colo', v_colo_id);

    IF (v_res ->> 'expected_cents')::INTEGER <> 6000 THEN
        RAISE EXCEPTION 'UNEXPECTED_CENTS: %', v_res;
    END IF;
END;
$$;

SELECT ok(
    EXISTS (
        SELECT 1
        FROM public.event_passengers c
        JOIN public.event_passengers r ON r.id = c.responsible_passenger_id
        WHERE c.id = (SELECT v FROM _b24_ids WHERE k = 'pax_colo')
          AND r.id = (SELECT v FROM _b24_ids WHERE k = 'pax_resp')
          AND c.responsible_person_id = r.person_id
          AND c.responsible_name_snapshot = 'Maria Mae B24'
    ),
    '1. COLO e responsável criados na mesma operação persistem responsible_passenger_id, responsible_person_id e nome'
);

-- 2. COLO sem responsável é rejeitado explicitamente
SELECT throws_like(
    $$
    SELECT public.create_passage_group(
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        'Comprador Sem Resp',
        0,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', 'draft_1',
                'name', 'Bebe Sem Resp B24',
                'category', 'COLO',
                'birth_date', '2024-01-01',
                'document_type', 'RG',
                'document_number', 'CERT-NO-RESP',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            )
        )
    )
    $$,
    '%COLO_REQUIRES_RESPONSIBLE%',
    '2. COLO sem responsável é rejeitado com COLO_REQUIRES_RESPONSIBLE'
);

-- 3. Responsável inexistente (UUID inexistente) não grava NULL silenciosamente
SELECT throws_like(
    $$
    SELECT public.create_passage_group(
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        'Comprador Resp Inexistente',
        0,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', 'draft_1',
                'name', 'Bebe Resp Inexistente B24',
                'category', 'COLO',
                'birth_date', '2024-01-01',
                'document_type', 'RG',
                'document_number', 'CERT-404',
                'responsible_passenger_id', '99999999-9999-4999-8999-999999999999',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            )
        )
    )
    $$,
    '%RESPONSIBLE_PASSENGER_NOT_FOUND%',
    '3. Responsável inexistente é rejeitado com RESPONSIBLE_PASSENGER_NOT_FOUND (sem gravar NULL)'
);

-- 4. Responsável de outra passagem é rejeitado
SELECT throws_like(
    $$
    SELECT public.create_passage_group(
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        'Comprador Outra Passagem',
        0,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', 'draft_1',
                'name', 'Bebe Outra Passagem B24',
                'category', 'COLO',
                'birth_date', '2024-02-02',
                'document_type', 'RG',
                'document_number', 'CERT-OTHER',
                'responsible_passenger_id', (SELECT v::TEXT FROM _b24_ids WHERE k = 'pax_resp'),
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            )
        )
    )
    $$,
    '%RESPONSIBLE_NOT_IN_SAME_PASSAGE%',
    '4. Responsável pertencente a outra passagem é rejeitado com RESPONSIBLE_NOT_IN_SAME_PASSAGE'
);

-- 5. Responsável que também é COLO é rejeitado
SELECT throws_like(
    $$
    SELECT public.create_passage_group(
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        'Comprador Colo Sobre Colo',
        0,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', 'draft_adult',
                'name', 'Adulto Base B24',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            ),
            jsonb_build_object(
                'id', 'draft_colo1',
                'name', 'Colo Primeiro B24',
                'category', 'COLO',
                'birth_date', '2024-02-02',
                'document_type', 'RG',
                'document_number', 'CERT-C1',
                'responsible_passenger_id', 'draft_adult',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            ),
            jsonb_build_object(
                'id', 'draft_colo2',
                'name', 'Colo Segundo B24',
                'category', 'COLO',
                'birth_date', '2024-03-03',
                'document_type', 'RG',
                'document_number', 'CERT-C2',
                'responsible_passenger_id', 'draft_colo1',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            )
        )
    )
    $$,
    '%RESPONSIBLE_MUST_BE_PAYING_NON_COLO%',
    '5. Responsável que também é COLO é rejeitado com RESPONSIBLE_MUST_BE_PAYING_NON_COLO'
);

-- 6. Responsável não pagante (legado EXEMPT) é rejeitado ao adicionar COLO na mesma passagem
SELECT throws_like(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b24_ids WHERE k = 'exempt_pass'),
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        'Comprador Legado B24',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v::TEXT FROM _b24_ids WHERE k = 'exempt_pax'),
                'name', 'Legado Isento B24',
                'category', 'EXEMPT',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            ),
            jsonb_build_object(
                'id', 'draft_colo_exempt',
                'name', 'Bebe Em Exempt B24',
                'category', 'COLO',
                'birth_date', '2024-03-03',
                'document_type', 'RG',
                'document_number', 'CERT-EX',
                'responsible_passenger_id', (SELECT v::TEXT FROM _b24_ids WHERE k = 'exempt_pax'),
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            )
        )
    )
    $$,
    '%DEPRECATED_CATEGORY_EXEMPT%',
    '6a. update_passage_group continua bloqueando reenvio de categoria legada EXEMPT'
);

-- Teste direto de responsável não pagante (EXEMPT mantido em passagem) via update tentando apontar para ele:
-- Como EXEMPT não pode ser reenviado via update_passage_group, validamos também com COLO pagante (>= min_age):
-- um COLO de 6 anos (pagante por idade) continua NÃO podendo ser responsável de outro COLO.
SELECT throws_like(
    $$
    SELECT public.create_passage_group(
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        'Comprador Colo Pagante Resp',
        0,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', 'draft_adult_p',
                'name', 'Adulto Pagante Base B24',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            ),
            jsonb_build_object(
                'id', 'draft_colo_6y',
                'name', 'Colo Seis Anos B24',
                'category', 'COLO',
                'birth_date', '2020-01-01',
                'document_type', 'RG',
                'document_number', 'RG-6Y',
                'responsible_passenger_id', 'draft_adult_p',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            ),
            jsonb_build_object(
                'id', 'draft_colo_baby',
                'name', 'Colo Bebe Sobre 6y B24',
                'category', 'COLO',
                'birth_date', '2024-01-01',
                'document_type', 'RG',
                'document_number', 'CERT-B6Y',
                'responsible_passenger_id', 'draft_colo_6y',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            )
        )
    )
    $$,
    '%RESPONSIBLE_MUST_BE_PAYING_NON_COLO%',
    '6b. Mesmo COLO pagante por idade não pode ser responsável de outro COLO'
);

-- 7. Responsável sem cobertura de todos os dias do COLO é rejeitado na criação
SELECT throws_like(
    $$
    SELECT public.create_passage_group(
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        'Comprador Dias Incompletos',
        0,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', 'draft_resp',
                'name', 'Responsavel Um Dia B24',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            ),
            jsonb_build_object(
                'id', 'draft_colo',
                'name', 'Bebe Dois Dias B24',
                'category', 'COLO',
                'birth_date', '2024-01-01',
                'document_type', 'RG',
                'document_number', 'CERT-2D',
                'responsible_passenger_id', 'draft_resp',
                'day_ids', jsonb_build_array(
                    (SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'),
                    (SELECT v::TEXT FROM _b24_ids WHERE k = 'day2')
                )
            )
        )
    )
    $$,
    '%RESPONSIBLE_MISSING_COLO_DAYS%',
    '7. Responsável sem cobertura de todos os dias do COLO é rejeitado com RESPONSIBLE_MISSING_COLO_DAYS'
);

-- 8. Atualização que mantém todos os passageiros funciona e preserva vínculo de COLO
SELECT lives_ok(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b24_ids WHERE k = 'pass_colo'),
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        'Comprador Familia B24 Editado',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v::TEXT FROM _b24_ids WHERE k = 'pax_resp'),
                'name', 'Maria Mae B24',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(
                    (SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'),
                    (SELECT v::TEXT FROM _b24_ids WHERE k = 'day2')
                )
            ),
            jsonb_build_object(
                'id', (SELECT v::TEXT FROM _b24_ids WHERE k = 'pax_colo'),
                'name', 'Bebe Colo B24',
                'category', 'COLO',
                'birth_date', '2024-05-10',
                'document_type', 'RG',
                'document_number', 'CERT-B24-1',
                'responsible_passenger_id', (SELECT v::TEXT FROM _b24_ids WHERE k = 'pax_resp'),
                'responsible_name', 'Maria Mae B24',
                'day_ids', jsonb_build_array(
                    (SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'),
                    (SELECT v::TEXT FROM _b24_ids WHERE k = 'day2')
                )
            )
        )
    )
    $$,
    '8. update_passage_group mantendo todos os passageiros e vínculo válido de COLO executa com sucesso'
);

-- 9. Atualização que retira dia do responsável deixando COLO descoberto é rejeitada
SELECT throws_like(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b24_ids WHERE k = 'pass_colo'),
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        'Comprador Familia B24 Editado',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v::TEXT FROM _b24_ids WHERE k = 'pax_resp'),
                'name', 'Maria Mae B24',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            ),
            jsonb_build_object(
                'id', (SELECT v::TEXT FROM _b24_ids WHERE k = 'pax_colo'),
                'name', 'Bebe Colo B24',
                'category', 'COLO',
                'birth_date', '2024-05-10',
                'document_type', 'RG',
                'document_number', 'CERT-B24-1',
                'responsible_passenger_id', (SELECT v::TEXT FROM _b24_ids WHERE k = 'pax_resp'),
                'day_ids', jsonb_build_array(
                    (SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'),
                    (SELECT v::TEXT FROM _b24_ids WHERE k = 'day2')
                )
            )
        )
    )
    $$,
    '%RESPONSIBLE_MISSING_COLO_DAYS%',
    '9. update_passage_group rejeita remoção de dia do responsável que deixa COLO descoberto'
);

-- 10. Tentativa de deixar passagem vazia é rejeitada
SELECT throws_like(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b24_ids WHERE k = 'pass_colo'),
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        'Comprador Familia B24 Editado',
        'PIX'::public.payment_method,
        '[]'::jsonb
    )
    $$,
    '%PASSAGE_CANNOT_BE_EMPTY%',
    '10. update_passage_group rejeita lista vazia com PASSAGE_CANNOT_BE_EMPTY'
);

-- 11. Tentativa de omitir responsável de COLO é rejeitada com erro específico
SELECT throws_like(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b24_ids WHERE k = 'pass_colo'),
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        'Comprador Familia B24 Editado',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v::TEXT FROM _b24_ids WHERE k = 'pax_colo'),
                'name', 'Bebe Colo B24',
                'category', 'COLO',
                'birth_date', '2024-05-10',
                'document_type', 'RG',
                'document_number', 'CERT-B24-1',
                'responsible_passenger_id', (SELECT v::TEXT FROM _b24_ids WHERE k = 'pax_resp'),
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            )
        )
    )
    $$,
    '%CANNOT_REMOVE_COLO_RESPONSIBLE%',
    '11. Omitir responsável com COLO dependente é rejeitado com CANNOT_REMOVE_COLO_RESPONSIBLE'
);

-- Criar passagem com dois adultos sem pagamento para testar omissão simples, equipe de veículo e pagamento
DO $$
DECLARE
    v_res JSONB;
    v_p2 UUID;
    v_a1 UUID;
    v_a2 UUID;
    v_a2_person UUID;
BEGIN
    v_res := public.create_passage_group(
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        'Comprador Dois Adultos B24',
        0,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', 'd1',
                'name', 'Adulto Um B24',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            ),
            jsonb_build_object(
                'id', 'd2',
                'name', 'Adulto Dois B24',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            )
        )
    );
    v_p2 := (v_res ->> 'passage_id')::UUID;
    SELECT id INTO v_a1 FROM public.event_passengers
    WHERE event_id = (SELECT v FROM _b24_ids WHERE k = 'event') AND full_name_snapshot = 'Adulto Um B24';
    SELECT id, person_id INTO v_a2, v_a2_person FROM public.event_passengers
    WHERE event_id = (SELECT v FROM _b24_ids WHERE k = 'event') AND full_name_snapshot = 'Adulto Dois B24';

    INSERT INTO _b24_ids (k, v) VALUES
        ('pass_adults', v_p2),
        ('pax_a1', v_a1),
        ('pax_a2', v_a2),
        ('person_a2', v_a2_person);
END;
$$;

-- 12. Atualização que omite passageiro existente (sem vínculos) é rejeitada
SELECT throws_like(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b24_ids WHERE k = 'pass_adults'),
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        'Comprador Dois Adultos B24',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v::TEXT FROM _b24_ids WHERE k = 'pax_a1'),
                'name', 'Adulto Um B24',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            )
        )
    )
    $$,
    '%IMPLICIT_PASSENGER_REMOVAL_NOT_ALLOWED%',
    '12. update_passage_group rejeita exclusão implícita por omissão com IMPLICIT_PASSENGER_REMOVAL_NOT_ALLOWED'
);

-- 13. Designar Adulto Dois como capitão operacional do veículo e tentar omiti-lo
DO $$
BEGIN
    PERFORM public.assign_vehicle_staff(
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        (SELECT v FROM _b24_ids WHERE k = 'vehicle'),
        NULL,
        NULL,
        (SELECT v FROM _b24_ids WHERE k = 'person_a2'),
        NULL
    );
END;
$$;

SELECT throws_like(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b24_ids WHERE k = 'pass_adults'),
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        'Comprador Dois Adultos B24',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v::TEXT FROM _b24_ids WHERE k = 'pax_a1'),
                'name', 'Adulto Um B24',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            )
        )
    )
    $$,
    '%CANNOT_REMOVE_VEHICLE_STAFF_PASSENGER%',
    '13. Omitir passageiro designado para equipe do veículo é rejeitado com CANNOT_REMOVE_VEHICLE_STAFF_PASSENGER'
);

-- 14. Passagem com pagamento: omitir passageiro é rejeitado por integridade financeira
DO $$
DECLARE
    v_res JSONB;
    v_pp UUID;
    v_p1 UUID;
BEGIN
    v_res := public.create_passage_group(
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        'Comprador Pago B24',
        3000,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', 'dp1',
                'name', 'Pagante Um B24',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            ),
            jsonb_build_object(
                'id', 'dp2',
                'name', 'Pagante Dois B24',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            )
        )
    );
    v_pp := (v_res ->> 'passage_id')::UUID;
    SELECT id INTO v_p1 FROM public.event_passengers
    WHERE event_id = (SELECT v FROM _b24_ids WHERE k = 'event') AND full_name_snapshot = 'Pagante Um B24';
    INSERT INTO _b24_ids (k, v) VALUES ('pass_paid', v_pp), ('pax_paid1', v_p1);
END;
$$;

SELECT throws_like(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _b24_ids WHERE k = 'pass_paid'),
        (SELECT v FROM _b24_ids WHERE k = 'event'),
        'Comprador Pago B24',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v::TEXT FROM _b24_ids WHERE k = 'pax_paid1'),
                'name', 'Pagante Um B24',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _b24_ids WHERE k = 'day1'))
            )
        )
    )
    $$,
    '%CANNOT_REMOVE_PASSENGER_WITH_SHARED_OR_UNALLOCATED_PAYMENTS%',
    '14. Omitir passageiro em passagem com pagamentos é rejeitado com CANNOT_REMOVE_PASSENGER_WITH_SHARED_OR_UNALLOCATED_PAYMENTS'
);

-- 15. DELETE direto em public.event_passengers como authenticated (mesmo ADMIN) é bloqueado
SELECT throws_like(
    $$
    DELETE FROM public.event_passengers
    WHERE id = (SELECT v FROM _b24_ids WHERE k = 'pax_a1')
    $$,
    '%permission denied%',
    '15. DELETE direto em public.event_passengers por authenticated é bloqueado'
);

-- 16. DELETE direto em public.passages como authenticated (mesmo ADMIN) é bloqueado
SELECT throws_like(
    $$
    DELETE FROM public.passages
    WHERE id = (SELECT v FROM _b24_ids WHERE k = 'pass_adults')
    $$,
    '%permission denied%',
    '16. DELETE direto em public.passages por authenticated é bloqueado'
);

-- 17. Privilégios DELETE e policies DELETE foram revogados/removidos para authenticated e anon
SELECT ok(
    NOT has_table_privilege('authenticated', 'public.event_passengers', 'DELETE')
    AND NOT has_table_privilege('anon', 'public.event_passengers', 'DELETE')
    AND NOT has_table_privilege('authenticated', 'public.passages', 'DELETE')
    AND NOT has_table_privilege('anon', 'public.passages', 'DELETE'),
    '17. authenticated e anon não possuem privilégio DELETE em event_passengers nem passages'
);

SELECT * FROM finish();
ROLLBACK;
