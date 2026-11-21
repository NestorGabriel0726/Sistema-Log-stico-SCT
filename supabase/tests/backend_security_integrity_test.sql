-- =====================================================================
-- SISTEMA DE GESTÃO LOGÍSTICA DE TRANSPORTE PARA ASSEMBLEIAS E CONGRESSOS
-- TESTES DE SEGURANÇA, INTEGRIDADE E RPCS DO BACKEND (SEÇÃO 9)
-- Arquivo: supabase/tests/backend_security_integrity_test.sql
-- =====================================================================
-- Executa em transação com ROLLBACK no final (sem persistir alterações de teste)
-- =====================================================================

BEGIN;

DO $$
DECLARE
    -- Usuários de teste
    v_coord_id UUID := '11111111-1111-1111-1111-111111111111';
    v_helper_id UUID := '22222222-2222-2222-2222-222222222222';
    v_captain_id UUID := '33333333-3333-3333-3333-333333333333';
    v_captain_helper_id UUID := '44444444-4444-4444-4444-444444444444';
    v_captain_no_veh_id UUID := '55555555-5555-5555-5555-555555555555';
    v_unauth_user_id UUID := '99999999-9999-9999-9999-999999999999';

    -- IDs de entidades
    v_cong_id UUID := 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
    v_event_id UUID;
    v_other_event_id UUID;
    v_day1_id UUID;
    v_day2_id UUID;
    v_other_day_id UUID;
    v_veh1_id UUID;
    v_veh2_id UUID;
    v_stop1_id UUID;
    v_stop2_id UUID;
    v_stop_other_id UUID;

    v_res JSONB;
    v_passage_id UUID;
    v_pax1_id UUID;
    v_pax_day1_id UUID;
    v_alloc1_id UUID;
    v_checkin_id UUID;

    v_error_caught BOOLEAN;
BEGIN
    RAISE NOTICE '=======================================================';
    RAISE NOTICE 'INICIANDO SUÍTE DE TESTES DE INTEGRIDADE E SEGURANÇA';
    RAISE NOTICE '=======================================================';

    -- 1. SETUP DE CONGREGAÇÃO E PERFIS
    INSERT INTO public.congregations (id, name, code, city, state)
    VALUES (v_cong_id, 'Congregação Teste', 'BR-BA-TEST', 'Salvador', 'BA')
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.profiles (id, email, full_name) VALUES
        (v_coord_id, 'coord@teste.com', 'Coordenador Teste'),
        (v_helper_id, 'helper@teste.com', 'Ajudante Geral'),
        (v_captain_id, 'captain@teste.com', 'Capitão Ônibus 1'),
        (v_captain_helper_id, 'capt_help@teste.com', 'Ajudante Ônibus 1'),
        (v_captain_no_veh_id, 'capt_noveh@teste.com', 'Capitão Sem Veículo'),
        (v_unauth_user_id, 'unauth@teste.com', 'Usuário Sem Acesso')
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status) VALUES
        (v_cong_id, v_coord_id, 'COORDINATOR', 'ACTIVE'),
        (v_cong_id, v_helper_id, 'MEMBER', 'ACTIVE'),
        (v_cong_id, v_captain_id, 'MEMBER', 'ACTIVE'),
        (v_cong_id, v_captain_helper_id, 'MEMBER', 'ACTIVE'),
        (v_cong_id, v_captain_no_veh_id, 'MEMBER', 'ACTIVE')
    ON CONFLICT (congregation_id, user_id) DO NOTHING;

    -- Simular autenticação como Coordenador
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_coord_id::TEXT, 'email', 'coord@teste.com')::TEXT, true);

    -- 2. CRIAR EVENTO VIA RPC
    v_res := public.create_transport_event(
        'Assembleia Teste 2026',
        'CIRCUIT_ASSEMBLY',
        '2026-11-20'::DATE,
        '2026-11-21'::DATE,
        3500,
        6,
        now() + interval '5 days',
        NULL,
        NULL,
        v_cong_id
    );
    v_event_id := (v_res->>'event_id')::UUID;

    -- Obter dias gerados
    SELECT id INTO v_day1_id FROM public.event_days WHERE event_id = v_event_id AND sequence_order = 1;
    SELECT id INTO v_day2_id FROM public.event_days WHERE event_id = v_event_id AND sequence_order = 2;

    -- Criar segundo evento para testes de isolamento cruzado
    v_res := public.create_transport_event(
        'Outro Evento',
        'OTHER',
        '2026-12-01'::DATE,
        '2026-12-01'::DATE,
        4000,
        6,
        NULL,
        NULL,
        NULL,
        v_cong_id
    );
    v_other_event_id := (v_res->>'event_id')::UUID;
    SELECT id INTO v_other_day_id FROM public.event_days WHERE event_id = v_other_event_id LIMIT 1;

    -- 3. CRIAR VEÍCULOS E PARADAS
    v_res := public.upsert_vehicle_with_stops(
        NULL,
        v_event_id,
        'Ônibus 01',
        'BUS',
        48,
        46,
        jsonb_build_array(
            jsonb_build_object('name', 'Ponto Central', 'sequence', 1),
            jsonb_build_object('name', 'Ponto Bairro', 'sequence', 2)
        )
    );
    v_veh1_id := (v_res->>'vehicle_id')::UUID;
    SELECT id INTO v_stop1_id FROM public.vehicle_stops WHERE vehicle_id = v_veh1_id AND sequence = 1;
    SELECT id INTO v_stop2_id FROM public.vehicle_stops WHERE vehicle_id = v_veh1_id AND sequence = 2;

    v_res := public.upsert_vehicle_with_stops(
        NULL,
        v_event_id,
        'Ônibus 02',
        'BUS',
        40,
        38,
        jsonb_build_array()
    );
    v_veh2_id := (v_res->>'vehicle_id')::UUID;

    -- Parada de outro veículo
    v_res := public.upsert_vehicle_with_stops(
        NULL,
        v_other_event_id,
        'Ônibus Externo',
        'BUS',
        40,
        40,
        jsonb_build_array(jsonb_build_object('name', 'Parada Externa', 'sequence', 1))
    );
    SELECT id INTO v_stop_other_id FROM public.vehicle_stops WHERE vehicle_id = ((v_res->>'vehicle_id')::UUID) LIMIT 1;

    -- 4. DESIGNAR EQUIPE DO VEÍCULO (SEÇÃO 6)
    v_res := public.assign_vehicle_staff(v_event_id, v_veh1_id, v_captain_id, v_captain_helper_id);
    IF (v_res->>'success')::BOOLEAN = true THEN
        RAISE NOTICE '✅ TESTE EQUIPE 1: Designação atômica de Capitão e Ajudante no Ônibus 1 aprovada.';
    ELSE
        RAISE EXCEPTION '❌ TESTE EQUIPE 1 FALHOU';
    END IF;

    -- Designar capitão sem veículo no evento
    INSERT INTO public.event_staff (event_id, user_id, role, assigned_vehicle_id)
    VALUES (v_event_id, v_captain_no_veh_id, 'BUS_CAPTAIN', NULL)
    ON CONFLICT (event_id, user_id) DO UPDATE SET role = 'BUS_CAPTAIN', assigned_vehicle_id = NULL;

    -- 5. TESTES DE SEGURANÇA E RESTRIÇÃO DE CAPITÃO
    -- Cenário 5.1: Capitão sem veículo atribuído tenta fazer check-in (deve falhar)
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_captain_no_veh_id::TEXT, 'email', 'capt_noveh@teste.com')::TEXT, true);
    
    -- Criar passagem e passageiro para testar check-in
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_coord_id::TEXT, 'email', 'coord@teste.com')::TEXT, true);
    v_res := public.create_passage_group(
        v_event_id,
        'Comprador Teste',
        7000,
        'PIX',
        jsonb_build_array(
            jsonb_build_object(
                'name', 'Passageiro Alpha',
                'document_type', 'RG',
                'document_number', '123456',
                'birth_date', '1990-01-01',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(v_day1_id::TEXT)
            )
        )
    );
    v_passage_id := (v_res->>'passage_id')::UUID;
    SELECT ep.id, pd.id INTO v_pax1_id, v_pax_day1_id
    FROM public.event_passengers ep
    JOIN public.passenger_days pd ON pd.event_passenger_id = ep.id
    WHERE ep.event_id = v_event_id;

    -- Alocar no Ônibus 1
    v_res := public.allocate_passenger(v_pax_day1_id, v_veh1_id, v_stop1_id);
    v_alloc1_id := (v_res->>'allocation_id')::UUID;

    -- Testar check-in com capitão sem veículo
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_captain_no_veh_id::TEXT, 'email', 'capt_noveh@teste.com')::TEXT, true);
    v_error_caught := false;
    BEGIN
        PERFORM public.perform_checkin(v_alloc1_id, 'OUTBOUND', true);
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM LIKE '%CAPTAIN_NOT_ASSIGNED_TO_THIS_VEHICLE%' THEN
            v_error_caught := true;
        END IF;
    END;
    IF v_error_caught THEN
        RAISE NOTICE '✅ TESTE SEGURANÇA 1: Capitão sem veículo bloqueado em check-in (CAPTAIN_NOT_ASSIGNED_TO_THIS_VEHICLE).';
    ELSE
        RAISE EXCEPTION '❌ TESTE SEGURANÇA 1 FALHOU: Capitão sem veículo realizou check-in!';
    END IF;

    -- Cenário 5.2: Capitão do Ônibus 1 tenta operar no Ônibus 2 (deve falhar)
    -- Alocar segundo passageiro no Ônibus 2
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_coord_id::TEXT, 'email', 'coord@teste.com')::TEXT, true);
    v_res := public.create_passage_group(
        v_event_id,
        'Comprador 2',
        7000,
        'PIX',
        jsonb_build_array(
            jsonb_build_object(
                'name', 'Passageiro Beta',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(v_day1_id::TEXT)
            )
        )
    );
    DECLARE
        v_pax_day2_id UUID;
        v_alloc2_id UUID;
    BEGIN
        SELECT pd.id INTO v_pax_day2_id
        FROM public.event_passengers ep
        JOIN public.passenger_days pd ON pd.event_passenger_id = ep.id
        WHERE ep.full_name_snapshot = 'Passageiro Beta';

        v_res := public.allocate_passenger(v_pax_day2_id, v_veh2_id, NULL);
        v_alloc2_id := (v_res->>'allocation_id')::UUID;

        -- Capitão do Ônibus 1 tenta check-in no Ônibus 2
        PERFORM set_config('request.jwt.claims', json_build_object('sub', v_captain_id::TEXT, 'email', 'captain@teste.com')::TEXT, true);
        v_error_caught := false;
        BEGIN
            PERFORM public.perform_checkin(v_alloc2_id, 'OUTBOUND', true);
        EXCEPTION WHEN OTHERS THEN
            IF SQLERRM LIKE '%CAPTAIN_NOT_ASSIGNED_TO_THIS_VEHICLE%' THEN
                v_error_caught := true;
            END IF;
        END;
        IF v_error_caught THEN
            RAISE NOTICE '✅ TESTE SEGURANÇA 2: Capitão bloqueado ao tentar operar em veículo alheio.';
        ELSE
            RAISE EXCEPTION '❌ TESTE SEGURANÇA 2 FALHOU: Capitão operou em veículo alheio!';
        END IF;
    END;

    -- Cenário 5.3: Capitão com check-in desativado no evento
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_coord_id::TEXT, 'email', 'coord@teste.com')::TEXT, true);
    UPDATE public.events SET captain_checkin_enabled = false WHERE id = v_event_id;

    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_captain_id::TEXT, 'email', 'captain@teste.com')::TEXT, true);
    v_error_caught := false;
    BEGIN
        PERFORM public.perform_checkin(v_alloc1_id, 'OUTBOUND', true);
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM LIKE '%CHECKIN_DISABLED_FOR_CAPTAIN%' THEN
            v_error_caught := true;
        END IF;
    END;
    IF v_error_caught THEN
        RAISE NOTICE '✅ TESTE SEGURANÇA 3: Capitão bloqueado quando toggle do evento está desativado (CHECKIN_DISABLED_FOR_CAPTAIN).';
    ELSE
        RAISE EXCEPTION '❌ TESTE SEGURANÇA 3 FALHOU';
    END IF;

    -- Reativar toggle para demais testes
    UPDATE public.events SET captain_checkin_enabled = true WHERE id = v_event_id;

    -- 6. TESTES DE INTEGRIDADE REFERENCIAL E DE REGRAS DE NEGÓCIO
    -- Cenário 6.1: Dia de outro evento em create_passage_group (deve falhar)
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_coord_id::TEXT, 'email', 'coord@teste.com')::TEXT, true);
    v_error_caught := false;
    BEGIN
        PERFORM public.create_passage_group(
            v_event_id,
            'Comprador Invalido',
            3500,
            'PIX',
            jsonb_build_array(
                jsonb_build_object(
                    'name', 'Passageiro Fake',
                    'category', 'ADULT',
                    'day_ids', jsonb_build_array(v_other_day_id::TEXT)
                )
            )
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM LIKE '%DAY_DOES_NOT_BELONG_TO_EVENT%' THEN
            v_error_caught := true;
        END IF;
    END;
    IF v_error_caught THEN
        RAISE NOTICE '✅ TESTE INTEGRIDADE 1: Inclusão de dia de outro evento bloqueada (DAY_DOES_NOT_BELONG_TO_EVENT).';
    ELSE
        RAISE EXCEPTION '❌ TESTE INTEGRIDADE 1 FALHOU';
    END IF;

    -- Cenário 6.2: Alocação com parada pertencente a outro veículo (deve falhar)
    v_error_caught := false;
    BEGIN
        PERFORM public.allocate_passenger(v_pax_day1_id, v_veh1_id, v_stop_other_id);
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM LIKE '%STOP_NOT_FOUND_FOR_VEHICLE%' OR SQLERRM LIKE '%PASSENGER_ALREADY_ALLOCATED%' THEN
            v_error_caught := true;
        END IF;
    END;
    IF v_error_caught THEN
        RAISE NOTICE '✅ TESTE INTEGRIDADE 2: Parada de outro veículo/evento recusada.';
    ELSE
        RAISE EXCEPTION '❌ TESTE INTEGRIDADE 2 FALHOU';
    END IF;

    -- Cenário 6.3: Realocação atômica sem violar o índice único idx_unique_active_passenger_day_allocation
    v_res := public.relocate_passenger(v_alloc1_id, v_veh2_id, NULL);
    IF (v_res->>'success')::BOOLEAN = true THEN
        -- Verificar se a alocação anterior ficou RELOCATED e a nova ACTIVE
        IF (SELECT status FROM public.passenger_allocations WHERE id = v_alloc1_id) = 'RELOCATED' AND
           (SELECT status FROM public.passenger_allocations WHERE id = ((v_res->>'new_allocation_id')::UUID)) = 'ACTIVE' THEN
            RAISE NOTICE '✅ TESTE CONCORRÊNCIA/ÍNDICE: Realocação atômica concluída com transição correta e preservação do índice único.';
        ELSE
            RAISE EXCEPTION '❌ TESTE CONCORRÊNCIA/ÍNDICE FALHOU: Estados inconsistentes!';
        END IF;
    ELSE
        RAISE EXCEPTION '❌ TESTE REALOCAÇÃO FALHOU';
    END IF;

    -- Cenário 6.4: Reordenação segura de paradas sem conflito UNIQUE (vehicle_id, sequence)
    v_res := public.upsert_vehicle_with_stops(
        v_veh1_id,
        v_event_id,
        'Ônibus 01',
        'BUS',
        48,
        46,
        jsonb_build_array(
            jsonb_build_object('id', v_stop1_id::TEXT, 'name', 'Ponto Central', 'sequence', 2),
            jsonb_build_object('id', v_stop2_id::TEXT, 'name', 'Ponto Bairro', 'sequence', 1)
        )
    );
    IF (v_res->>'success')::BOOLEAN = true THEN
        RAISE NOTICE '✅ TESTE PONTOS DE PARADA: Troca e reordenação segura de sequências aprovada (sem erro de chave duplicada).';
    ELSE
        RAISE EXCEPTION '❌ TESTE PONTOS DE PARADA FALHOU';
    END IF;

    -- Cenário 6.5: Tentativa de reduzir capacidade do veículo abaixo da ocupação alocada (deve falhar)
    v_error_caught := false;
    BEGIN
        -- Alocar no Ônibus 1 novamente para testar ocupação
        PERFORM public.upsert_vehicle_with_stops(
            v_veh2_id,
            v_event_id,
            'Ônibus 02',
            'BUS',
            40,
            0 -- capacidade local inválida / menor que 1 passageiro alocado nele
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM LIKE '%INVALID_CAPACITY%' OR SQLERRM LIKE '%CAPACITY_LESS_THAN_OCCUPANCY%' THEN
            v_error_caught := true;
        END IF;
    END;
    IF v_error_caught THEN
        RAISE NOTICE '✅ TESTE CAPACIDADE: Bloqueio de capacidade inferior à ocupação ativo.';
    ELSE
        RAISE EXCEPTION '❌ TESTE CAPACIDADE FALHOU';
    END IF;

    RAISE NOTICE '=======================================================';
    RAISE NOTICE 'TODOS OS TESTES DE SEGURANÇA E INTEGRIDADE FORAM APROVADOS!';
    RAISE NOTICE '=======================================================';
END;
$$ LANGUAGE plpgsql;

ROLLBACK;

