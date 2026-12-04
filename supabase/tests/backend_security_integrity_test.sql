-- =====================================================================
-- TESTE pgTAP — INTEGRIDADE OPERACIONAL, PARADAS, CAPACIDADE E CAPITÃO
-- Arquivo: supabase/tests/backend_security_integrity_test.sql
-- Convertido de forma controlada para pgTAP válido (Fase 1.1),
-- preservando todos os cenários operacionais e de integridade alinhados
-- às Etapas A–F e Fase 1 (assign_vehicle_staff de 6 UUIDs, ADMIN-only
-- create_transport_event, access_assignment_vehicles).
-- =====================================================================

BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap;

SELECT plan(10);

CREATE TEMP TABLE _bsi_ids (
    k TEXT PRIMARY KEY,
    v UUID NOT NULL
);
GRANT SELECT ON TABLE _bsi_ids TO authenticated;

DO $$
DECLARE
    u_admin UUID := '12121212-1212-4121-8121-121212121201';
    u_captain UUID := '12121212-1212-4121-8121-121212121202';
    u_captain_helper UUID := '12121212-1212-4121-8121-121212121203';
    u_captain_no_veh UUID := '12121212-1212-4121-8121-121212121204';
    cong_id UUID := 'a2a2a2a2-a2a2-4a2a-8a2a-a2a2a2a2a201';
    p_capt UUID := '52525252-5252-4525-8525-525252525201';
    p_help UUID := '52525252-5252-4525-8525-525252525202';

    v_res JSONB;
    ev_1 UUID;
    ev_2 UUID;
    day_1 UUID;
    day_other UUID;
    veh_1 UUID;
    veh_2 UUID;
    stop_1 UUID;
    stop_2 UUID;
    stop_other UUID;
    pax_day_1 UUID;
    pax_day_2 UUID;
    alloc_1 UUID;
    alloc_2 UUID;
    aa_capt UUID;
    aa_capt_noveh UUID;

    -- set_checkin_outcome bloqueia (EARLY_CHECKIN_BLOCKED) eventos posteriores à data
    -- local de events.timezone (padrão 'America/Bahia'); CURRENT_DATE do contêiner é UTC.
    v_event_today DATE := (pg_catalog.now() AT TIME ZONE 'America/Bahia')::DATE;
BEGIN
    INSERT INTO auth.users (id, email, aud, role, encrypted_password, email_confirmed_at, created_at, updated_at)
    VALUES
        (u_admin, 'bsi.admin@sct.test', 'authenticated', 'authenticated', '', now(), now(), now()),
        (u_captain, 'bsi.capt@sct.test', 'authenticated', 'authenticated', '', now(), now(), now()),
        (u_captain_helper, 'bsi.caphelp@sct.test', 'authenticated', 'authenticated', '', now(), now(), now()),
        (u_captain_no_veh, 'bsi.noveh@sct.test', 'authenticated', 'authenticated', '', now(), now(), now())
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.profiles (id, email, full_name)
    VALUES
        (u_admin, 'bsi.admin@sct.test', 'Admin BSI'),
        (u_captain, 'bsi.capt@sct.test', 'Capitão Ônibus 1'),
        (u_captain_helper, 'bsi.caphelp@sct.test', 'Ajudante Ônibus 1'),
        (u_captain_no_veh, 'bsi.noveh@sct.test', 'Capitão Sem Veículo')
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.congregations (id, name, code, city, state)
    VALUES (cong_id, 'Congregação BSI', 'BSI-001', 'Salvador', 'BA');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status)
    VALUES
        (cong_id, u_admin, 'ADMIN', 'ACTIVE'),
        (cong_id, u_captain, 'MEMBER', 'ACTIVE'),
        (cong_id, u_captain_helper, 'MEMBER', 'ACTIVE'),
        (cong_id, u_captain_no_veh, 'MEMBER', 'ACTIVE');

    INSERT INTO public.people (id, congregation_id, full_name)
    VALUES
        (p_capt, cong_id, 'Pessoa Capitão'),
        (p_help, cong_id, 'Pessoa Ajudante');

    PERFORM set_config('request.jwt.claims', json_build_object('sub', u_admin::TEXT, 'email', 'bsi.admin@sct.test')::TEXT, true);

    -- Criar dois eventos via RPC (ADMIN)
    v_res := public.create_transport_event(
        'Assembleia BSI 2026', 'CIRCUIT_ASSEMBLY',
        v_event_today, v_event_today + 1, 3500, 6, NULL, NULL, NULL, cong_id
    );
    ev_1 := (v_res->>'event_id')::UUID;
    SELECT id INTO day_1 FROM public.event_days WHERE event_id = ev_1 AND sequence_order = 1;

    v_res := public.create_transport_event(
        'Outro Evento BSI', 'OTHER',
        CURRENT_DATE + 10, CURRENT_DATE + 10, 4000, 6, NULL, NULL, NULL, cong_id
    );
    ev_2 := (v_res->>'event_id')::UUID;
    SELECT id INTO day_other FROM public.event_days WHERE event_id = ev_2 LIMIT 1;

    -- Criar veículos e paradas
    v_res := public.upsert_vehicle_with_stops(
        NULL, ev_1, 'Ônibus 01', 'BUS', 48, 46,
        jsonb_build_array(
            jsonb_build_object('name', 'Ponto Central', 'sequence', 1),
            jsonb_build_object('name', 'Ponto Bairro', 'sequence', 2)
        )
    );
    veh_1 := (v_res->>'vehicle_id')::UUID;
    SELECT id INTO stop_1 FROM public.vehicle_stops WHERE vehicle_id = veh_1 AND sequence = 1;
    SELECT id INTO stop_2 FROM public.vehicle_stops WHERE vehicle_id = veh_1 AND sequence = 2;

    v_res := public.upsert_vehicle_with_stops(NULL, ev_1, 'Ônibus 02', 'BUS', 40, 38, jsonb_build_array());
    veh_2 := (v_res->>'vehicle_id')::UUID;

    v_res := public.upsert_vehicle_with_stops(
        NULL, ev_2, 'Ônibus Externo', 'BUS', 40, 40,
        jsonb_build_array(jsonb_build_object('name', 'Parada Externa', 'sequence', 1))
    );
    SELECT id INTO stop_other FROM public.vehicle_stops WHERE vehicle_id = (v_res->>'vehicle_id')::UUID LIMIT 1;

    -- Atribuições de acesso via modelo novo (Etapa C/D)
    INSERT INTO public.access_assignments (congregation_id, user_id, role, scope_kind, check_in_authorized, check_out_authorized, created_by)
    VALUES (cong_id, u_captain, 'BUS_CAPTAIN', 'SELECTED_EVENTS', true, true, u_admin)
    RETURNING id INTO aa_capt;
    INSERT INTO public.access_assignment_events (assignment_id, event_id) VALUES (aa_capt, ev_1);
    INSERT INTO public.access_assignment_vehicles (assignment_id, vehicle_id)
    VALUES (aa_capt, veh_1);

    INSERT INTO public.access_assignments (congregation_id, user_id, role, scope_kind, created_by)
    VALUES (cong_id, u_captain_no_veh, 'BUS_CAPTAIN', 'SELECTED_EVENTS', u_admin)
    RETURNING id INTO aa_capt_noveh;
    INSERT INTO public.access_assignment_events (assignment_id, event_id) VALUES (aa_capt_noveh, ev_1);

    -- Criar dois passageiros e alocar em Ônibus 1 e Ônibus 2
    PERFORM public.create_passage_group(
        ev_1, 'Comprador 1', 3500, 'PIX',
        jsonb_build_array(
            jsonb_build_object('name', 'Passageiro Alpha', 'category', 'ADULT', 'day_ids', jsonb_build_array(day_1::TEXT))
        )
    );
    SELECT pd.id INTO pax_day_1
    FROM public.event_passengers ep JOIN public.passenger_days pd ON pd.event_passenger_id = ep.id
    WHERE ep.event_id = ev_1 AND ep.full_name_snapshot = 'Passageiro Alpha';

    PERFORM public.create_passage_group(
        ev_1, 'Comprador 2', 3500, 'PIX',
        jsonb_build_array(
            jsonb_build_object('name', 'Passageiro Beta', 'category', 'ADULT', 'day_ids', jsonb_build_array(day_1::TEXT))
        )
    );
    SELECT pd.id INTO pax_day_2
    FROM public.event_passengers ep JOIN public.passenger_days pd ON pd.event_passenger_id = ep.id
    WHERE ep.event_id = ev_1 AND ep.full_name_snapshot = 'Passageiro Beta';

    v_res := public.allocate_passenger(pax_day_1, veh_1, stop_1);
    alloc_1 := (v_res->>'allocation_id')::UUID;

    v_res := public.allocate_passenger(pax_day_2, veh_2, NULL);
    alloc_2 := (v_res->>'allocation_id')::UUID;

    INSERT INTO _bsi_ids (k, v) VALUES
        ('u_admin', u_admin),
        ('u_captain', u_captain),
        ('u_captain_no_veh', u_captain_no_veh),
        ('p_capt', p_capt),
        ('p_help', p_help),
        ('ev_1', ev_1),
        ('day_1', day_1),
        ('day_other', day_other),
        ('veh_1', veh_1),
        ('veh_2', veh_2),
        ('stop_1', stop_1),
        ('stop_2', stop_2),
        ('stop_other', stop_other),
        ('pax_day_1', pax_day_1),
        ('alloc_1', alloc_1),
        ('alloc_2', alloc_2);
END;
$$;

SET LOCAL ROLE authenticated;

-- 1. Designação operacional de 6 UUIDs atualiza veículo sem criar event_staff
DO $$
BEGIN
    PERFORM set_config('request.jwt.claims', json_build_object('sub', (SELECT v::TEXT FROM _bsi_ids WHERE k = 'u_admin'), 'email', 'bsi.admin@sct.test')::TEXT, true);
END;
$$;

SELECT ok(
    (
        public.assign_vehicle_staff(
            (SELECT v FROM _bsi_ids WHERE k = 'ev_1'),
            (SELECT v FROM _bsi_ids WHERE k = 'veh_1'),
            NULL,
            NULL,
            (SELECT v FROM _bsi_ids WHERE k = 'p_capt'),
            (SELECT v FROM _bsi_ids WHERE k = 'p_help')
        )->>'event_staff_created'
    )::BOOLEAN = false,
    '1. assign_vehicle_staff (6 UUIDs) grava designação operacional sem conceder event_staff'
);

-- 2. Capitão sem veículo vinculado é bloqueado em check-in
DO $$
BEGIN
    PERFORM set_config('request.jwt.claims', json_build_object('sub', (SELECT v::TEXT FROM _bsi_ids WHERE k = 'u_captain_no_veh'), 'email', 'bsi.noveh@sct.test')::TEXT, true);
END;
$$;

SELECT throws_like(
    $$
    SELECT public.perform_checkin(
        (SELECT v FROM _bsi_ids WHERE k = 'alloc_1'),
        'OUTBOUND'::public.trip_direction,
        false
    )
    $$,
    '%PERMISSION_DENIED%',
    '2. Capitão sem veículo vinculado é bloqueado no check-in'
);

-- 3. Capitão do Ônibus 1 é bloqueado ao tentar operar check-in no Ônibus 2
DO $$
BEGIN
    PERFORM set_config('request.jwt.claims', json_build_object('sub', (SELECT v::TEXT FROM _bsi_ids WHERE k = 'u_captain'), 'email', 'bsi.capt@sct.test')::TEXT, true);
END;
$$;

SELECT throws_like(
    $$
    SELECT public.perform_checkin(
        (SELECT v FROM _bsi_ids WHERE k = 'alloc_2'),
        'OUTBOUND'::public.trip_direction,
        false
    )
    $$,
    '%PERMISSION_DENIED%',
    '3. Capitão do Ônibus 1 é bloqueado ao operar no Ônibus 2'
);

-- 4. Capitão do Ônibus 1 consegue operar check-in no próprio veículo
SELECT is(
    (
        public.perform_checkin(
            (SELECT v FROM _bsi_ids WHERE k = 'alloc_1'),
            'OUTBOUND'::public.trip_direction,
            false
        )->>'success'
    )::BOOLEAN,
    true,
    '4. Capitão consegue realizar check-in no veículo vinculado'
);

-- 5. Capitão bloqueado quando captain_checkin_enabled = false
RESET ROLE;
UPDATE public.events SET captain_checkin_enabled = false WHERE id = (SELECT v FROM _bsi_ids WHERE k = 'ev_1');
SET LOCAL ROLE authenticated;

DO $$
BEGIN
    PERFORM set_config('request.jwt.claims', json_build_object('sub', (SELECT v::TEXT FROM _bsi_ids WHERE k = 'u_captain'), 'email', 'bsi.capt@sct.test')::TEXT, true);
END;
$$;

SELECT throws_like(
    $$
    SELECT public.perform_checkin(
        (SELECT v FROM _bsi_ids WHERE k = 'alloc_1'),
        'RETURN'::public.trip_direction,
        false
    )
    $$,
    '%CHECKIN_DISABLED_FOR_CAPTAIN%',
    '5. Capitão bloqueado quando captain_checkin_enabled = false'
);

RESET ROLE;
UPDATE public.events SET captain_checkin_enabled = true WHERE id = (SELECT v FROM _bsi_ids WHERE k = 'ev_1');
SET LOCAL ROLE authenticated;

-- 6. Dia de outro evento recusado em create_passage_group
DO $$
BEGIN
    PERFORM set_config('request.jwt.claims', json_build_object('sub', (SELECT v::TEXT FROM _bsi_ids WHERE k = 'u_admin'), 'email', 'bsi.admin@sct.test')::TEXT, true);
END;
$$;

SELECT throws_like(
    $$
    SELECT public.create_passage_group(
        (SELECT v FROM _bsi_ids WHERE k = 'ev_1'),
        'Comprador Invalido',
        3500,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'name', 'Passageiro Fake',
                'category', 'ADULT',
                'day_ids', jsonb_build_array((SELECT v::TEXT FROM _bsi_ids WHERE k = 'day_other'))
            )
        )
    )
    $$,
    '%DAY_DOES_NOT_BELONG_TO_EVENT%',
    '6. Inclusão de dia pertencente a outro evento bloqueada'
);

-- 7. Parada de outro veículo recusada em update_allocation_stop
SELECT throws_like(
    $$
    SELECT public.update_allocation_stop(
        (SELECT v FROM _bsi_ids WHERE k = 'alloc_1'),
        (SELECT v FROM _bsi_ids WHERE k = 'stop_other')
    )
    $$,
    '%STOP_NOT_FOUND_FOR_VEHICLE%',
    '7. Parada de outro veículo/evento recusada em update_allocation_stop'
);

-- 8. Realocação atômica preserva índice único (origem RELOCATED, destino ACTIVE)
-- Executar a RPC uma única vez; consultar o estado em instrução posterior,
-- ainda com o mesmo papel authenticated e JWT do administrador.
SELECT public.relocate_passenger(
    (SELECT v FROM _bsi_ids WHERE k = 'alloc_1'),
    (SELECT v FROM _bsi_ids WHERE k = 'veh_2'),
    NULL
) AS bsi_t8_relocate_result
\gset

SELECT ok(
    (:'bsi_t8_relocate_result'::JSONB->>'success')::BOOLEAN = true
    AND EXISTS (
        SELECT 1 FROM public.passenger_allocations
        WHERE id = (SELECT v FROM _bsi_ids WHERE k = 'alloc_1')
          AND vehicle_id = (SELECT v FROM _bsi_ids WHERE k = 'veh_1')
          AND passenger_day_id = (SELECT v FROM _bsi_ids WHERE k = 'pax_day_1')
          AND status = 'RELOCATED'::public.allocation_status
          AND relocated_to_allocation_id = (:'bsi_t8_relocate_result'::JSONB->>'new_allocation_id')::UUID
    )
    AND EXISTS (
        SELECT 1 FROM public.passenger_allocations
        WHERE id = (:'bsi_t8_relocate_result'::JSONB->>'new_allocation_id')::UUID
          AND id <> (SELECT v FROM _bsi_ids WHERE k = 'alloc_1')
          AND vehicle_id = (SELECT v FROM _bsi_ids WHERE k = 'veh_2')
          AND passenger_day_id = (SELECT v FROM _bsi_ids WHERE k = 'pax_day_1')
          AND status = 'ACTIVE'::public.allocation_status
          AND relocated_from_allocation_id = (SELECT v FROM _bsi_ids WHERE k = 'alloc_1')
    )
    AND (
        SELECT count(*) FROM public.passenger_allocations
        WHERE passenger_day_id = (SELECT v FROM _bsi_ids WHERE k = 'pax_day_1')
          AND status = 'ACTIVE'::public.allocation_status
    ) = 1
    AND EXISTS (
        SELECT 1 FROM public.vehicle_daily_capacity_summary
        WHERE vehicle_id = (SELECT v FROM _bsi_ids WHERE k = 'veh_1')
          AND event_day_id = (SELECT v FROM _bsi_ids WHERE k = 'day_1')
          AND active_allocations_count = 0
          AND available_seats = 46
    )
    AND EXISTS (
        SELECT 1 FROM public.vehicle_daily_capacity_summary
        WHERE vehicle_id = (SELECT v FROM _bsi_ids WHERE k = 'veh_2')
          AND event_day_id = (SELECT v FROM _bsi_ids WHERE k = 'day_1')
          AND active_allocations_count = 2
          AND available_seats = 36
    ),
    '8. Realocação atômica marca origem RELOCATED e cria destino ACTIVE sem violar índice único'
);

-- 9. Reordenação segura de paradas sem conflito UNIQUE (vehicle_id, sequence)
SELECT is(
    (
        public.upsert_vehicle_with_stops(
            (SELECT v FROM _bsi_ids WHERE k = 'veh_1'),
            (SELECT v FROM _bsi_ids WHERE k = 'ev_1'),
            'Ônibus 01',
            'BUS'::public.vehicle_type,
            48,
            46,
            jsonb_build_array(
                jsonb_build_object('id', (SELECT v::TEXT FROM _bsi_ids WHERE k = 'stop_1'), 'name', 'Ponto Central', 'sequence', 2),
                jsonb_build_object('id', (SELECT v::TEXT FROM _bsi_ids WHERE k = 'stop_2'), 'name', 'Ponto Bairro', 'sequence', 1)
            )
        )->>'success'
    )::BOOLEAN,
    true,
    '9. Reordenação de paradas troca sequências sem violar UNIQUE'
);

-- 10. Redução de capacidade abaixo da ocupação alocada é bloqueada
SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        (SELECT v FROM _bsi_ids WHERE k = 'veh_2'),
        (SELECT v FROM _bsi_ids WHERE k = 'ev_1'),
        'Ônibus 02',
        'BUS'::public.vehicle_type,
        40,
        1
    )
    $$,
    '%CAPACITY%',
    '10. Bloqueio de redução de capacidade local abaixo da ocupação ativa (2 alocados no Ônibus 2)'
);

RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
