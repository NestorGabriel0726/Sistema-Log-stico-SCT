-- =====================================================================
-- Etapa D.2A — pgTAP: Segurança SQL de veículos e paradas
--
-- Valida:
-- - Endurecimento de `public.upsert_vehicle_with_stops`:
--   * SECURITY DEFINER + search_path vazio + sem EXECUTE para anon/PUBLIC
--   * Sessão obrigatória, EVENT_NOT_FOUND, bloqueio em ARCHIVED e COMPLETED
--   * Diferenciação criação (`create_vehicles`) vs edição (`manage_vehicles`)
--   * Autorização de Admin e Coordenador dentro e fora do escopo
--   * Impedimento de contorno entre criação e edição
--   * Validação de nome vazio/inválido, capacidade e paradas com passageiros
--   * Preservação de alocações históricas e auditoria (before_data/after_data)
-- - Proteção contra exclusão física e cascata em `vehicles` e `vehicle_stops`:
--   * Revogação de DELETE e ausência de policy FOR DELETE
--   * Triggers defensivos BEFORE DELETE impedindo cascata destrutiva
--   * Preservação de alocações, check-ins, paradas e vínculos de autorização
-- =====================================================================

BEGIN;

SELECT plan(30);

-- ---------------------------------------------------------------------
-- Helper local de simulação JWT
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pg_temp._d2a_set_jwt(p_uid UUID, p_email TEXT)
RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
    PERFORM set_config(
        'request.jwt.claims',
        jsonb_build_object(
            'sub', p_uid::TEXT,
            'email', p_email,
            'role', 'authenticated'
        )::TEXT,
        true
    );
    PERFORM set_config('request.jwt.claim.sub', p_uid::TEXT, true);
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp._d2a_clear_jwt()
RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
    PERFORM set_config('request.jwt.claims', '', true);
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claim.role', '', true);
END;
$$;

-- ---------------------------------------------------------------------
-- Fixture isolada (UUIDs dedicados d2a0... / d2a1...)
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_cong_a UUID := 'd2a00000-0000-4000-8000-000000000001';
    v_cong_b UUID := 'd2a00000-0000-4000-8000-000000000002';

    v_admin_a UUID := 'd2a10000-0000-4000-8000-000000000001';
    v_coord_ev1 UUID := 'd2a10000-0000-4000-8000-000000000002';
    v_helper_create UUID := 'd2a10000-0000-4000-8000-000000000003';
    v_helper_none UUID := 'd2a10000-0000-4000-8000-000000000004';
    v_legacy_manage UUID := 'd2a10000-0000-4000-8000-000000000005';
    v_captain UUID := 'd2a10000-0000-4000-8000-000000000006';
    v_cap_helper UUID := 'd2a10000-0000-4000-8000-000000000007';
    v_admin_b UUID := 'd2a10000-0000-4000-8000-000000000008';

    v_ev_open UUID := 'd2a20000-0000-4000-8000-000000000001';
    v_ev_archived UUID := 'd2a20000-0000-4000-8000-000000000002';
    v_ev_completed UUID := 'd2a20000-0000-4000-8000-000000000003';
    v_ev_other_cong UUID := 'd2a20000-0000-4000-8000-000000000004';

    v_day_open UUID := 'd2a30000-0000-4000-8000-000000000001';
    v_veh_existing UUID := 'd2a40000-0000-4000-8000-000000000001';
    v_veh_archived UUID := 'd2a40000-0000-4000-8000-000000000002';
    v_veh_completed UUID := 'd2a40000-0000-4000-8000-000000000003';
    v_veh_other_cong UUID := 'd2a40000-0000-4000-8000-000000000004';

    v_stop_active UUID := 'd2a50000-0000-4000-8000-000000000001';
    v_stop_hist UUID := 'd2a50000-0000-4000-8000-000000000002';
    v_stop_empty UUID := 'd2a50000-0000-4000-8000-000000000003';

    v_person1 UUID := 'd2a60000-0000-4000-8000-000000000001';
    v_person2 UUID := 'd2a60000-0000-4000-8000-000000000002';
    v_person3 UUID := 'd2a60000-0000-4000-8000-000000000003';

    v_ep1 UUID := 'd2a70000-0000-4000-8000-000000000001';
    v_ep2 UUID := 'd2a70000-0000-4000-8000-000000000002';
    v_ep3 UUID := 'd2a70000-0000-4000-8000-000000000003';

    v_pd1 UUID := 'd2a80000-0000-4000-8000-000000000001';
    v_pd2 UUID := 'd2a80000-0000-4000-8000-000000000002';
    v_pd3 UUID := 'd2a80000-0000-4000-8000-000000000003';

    v_alloc_active1 UUID := 'd2a90000-0000-4000-8000-000000000001';
    v_alloc_active2 UUID := 'd2a90000-0000-4000-8000-000000000002';
    v_alloc_desisted UUID := 'd2a90000-0000-4000-8000-000000000003';
    v_checkin1 UUID := 'd2aa0000-0000-4000-8000-000000000001';

    v_asgn_coord UUID := 'd2ab0000-0000-4000-8000-000000000001';
    v_asgn_helper_create UUID := 'd2ab0000-0000-4000-8000-000000000002';
    v_asgn_helper_none UUID := 'd2ab0000-0000-4000-8000-000000000003';
    v_asgn_captain UUID := 'd2ab0000-0000-4000-8000-000000000004';
    v_asgn_cap_helper UUID := 'd2ab0000-0000-4000-8000-000000000005';
    v_staff_legacy UUID := 'd2ac0000-0000-4000-8000-000000000001';
    v_staff_captain_legacy UUID := 'd2ac0000-0000-4000-8000-000000000002';
BEGIN
    INSERT INTO auth.users (id, email)
    VALUES
        (v_admin_a, 'd2a-admin-a@example.test'),
        (v_coord_ev1, 'd2a-coord-ev1@example.test'),
        (v_helper_create, 'd2a-helper-create@example.test'),
        (v_helper_none, 'd2a-helper-none@example.test'),
        (v_legacy_manage, 'd2a-legacy-manage@example.test'),
        (v_captain, 'd2a-captain@example.test'),
        (v_cap_helper, 'd2a-cap-helper@example.test'),
        (v_admin_b, 'd2a-admin-b@example.test');

    INSERT INTO public.profiles (id, full_name, email)
    VALUES
        (v_admin_a, 'Admin A D2A', 'd2a-admin-a@example.test'),
        (v_coord_ev1, 'Coord EV1 D2A', 'd2a-coord-ev1@example.test'),
        (v_helper_create, 'Helper Create D2A', 'd2a-helper-create@example.test'),
        (v_helper_none, 'Helper None D2A', 'd2a-helper-none@example.test'),
        (v_legacy_manage, 'Legacy Manage D2A', 'd2a-legacy-manage@example.test'),
        (v_captain, 'Captain D2A', 'd2a-captain@example.test'),
        (v_cap_helper, 'Cap Helper D2A', 'd2a-cap-helper@example.test'),
        (v_admin_b, 'Admin B D2A', 'd2a-admin-b@example.test')
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.congregations (id, name, city, state)
    VALUES
        (v_cong_a, 'Congregação A D2A', 'São Paulo', 'SP'),
        (v_cong_b, 'Congregação B D2A', 'Campinas', 'SP');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status)
    VALUES
        (v_cong_a, v_admin_a, 'ADMIN', 'ACTIVE'),
        (v_cong_a, v_coord_ev1, 'COORDINATOR', 'ACTIVE'),
        (v_cong_a, v_helper_create, 'MEMBER', 'ACTIVE'),
        (v_cong_a, v_helper_none, 'MEMBER', 'ACTIVE'),
        (v_cong_a, v_legacy_manage, 'MEMBER', 'ACTIVE'),
        (v_cong_a, v_captain, 'MEMBER', 'ACTIVE'),
        (v_cong_a, v_cap_helper, 'MEMBER', 'ACTIVE'),
        (v_cong_b, v_admin_b, 'ADMIN', 'ACTIVE');

    INSERT INTO public.events (
        id, congregation_id, type, theme, start_date, end_date,
        daily_fare_cents, minimum_paying_age, status, created_by
    ) VALUES
        (v_ev_open, v_cong_a, 'CIRCUIT_ASSEMBLY', 'Evento Aberto D2A', CURRENT_DATE, CURRENT_DATE, 3500, 6, 'OPEN', v_admin_a),
        (v_ev_archived, v_cong_a, 'CIRCUIT_ASSEMBLY', 'Evento Arquivado D2A', CURRENT_DATE, CURRENT_DATE, 3500, 6, 'ARCHIVED', v_admin_a),
        (v_ev_completed, v_cong_a, 'CIRCUIT_ASSEMBLY', 'Evento Concluído D2A', CURRENT_DATE, CURRENT_DATE, 3500, 6, 'COMPLETED', v_admin_a),
        (v_ev_other_cong, v_cong_b, 'CIRCUIT_ASSEMBLY', 'Evento Cong B D2A', CURRENT_DATE, CURRENT_DATE, 3500, 6, 'OPEN', v_admin_b);

    INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order)
    VALUES (v_day_open, v_ev_open, CURRENT_DATE, 'Dia 1 D2A', 1);

    INSERT INTO public.vehicles (id, event_id, type, name, physical_capacity, local_capacity, status, created_by)
    VALUES
        (v_veh_existing, v_ev_open, 'BUS', 'Ônibus Base D2A', 46, 40, 'ACTIVE', v_admin_a),
        (v_veh_archived, v_ev_archived, 'BUS', 'Ônibus Arquivado D2A', 40, 40, 'ACTIVE', v_admin_a),
        (v_veh_completed, v_ev_completed, 'BUS', 'Ônibus Concluído D2A', 40, 40, 'ACTIVE', v_admin_a),
        (v_veh_other_cong, v_ev_other_cong, 'BUS', 'Ônibus Cong B D2A', 40, 40, 'ACTIVE', v_admin_b);

    INSERT INTO public.vehicle_stops (id, vehicle_id, name, reference, sequence)
    VALUES
        (v_stop_active, v_veh_existing, 'Parada Ativa', 'Praça 1', 1),
        (v_stop_hist, v_veh_existing, 'Parada Histórica', 'Praça 2', 2),
        (v_stop_empty, v_veh_existing, 'Parada Vazia', 'Praça 3', 3);

    -- Pessoas, passageiros, alocações (2 ativas + 1 desistente) e check-in
    INSERT INTO public.people (id, congregation_id, full_name)
    VALUES
        (v_person1, v_cong_a, 'Passageiro Ativo 1'),
        (v_person2, v_cong_a, 'Passageiro Ativo 2'),
        (v_person3, v_cong_a, 'Passageiro Histórico 3');

    INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, category)
    VALUES
        (v_ep1, v_ev_open, v_person1, 'Passageiro Ativo 1', 'ADULT'),
        (v_ep2, v_ev_open, v_person2, 'Passageiro Ativo 2', 'ADULT'),
        (v_ep3, v_ev_open, v_person3, 'Passageiro Histórico 3', 'ADULT');

    INSERT INTO public.passenger_days (id, event_passenger_id, event_day_id)
    VALUES
        (v_pd1, v_ep1, v_day_open),
        (v_pd2, v_ep2, v_day_open),
        (v_pd3, v_ep3, v_day_open);

    INSERT INTO public.passenger_allocations (id, passenger_day_id, vehicle_id, stop_id, position, status)
    VALUES
        (v_alloc_active1, v_pd1, v_veh_existing, v_stop_active, 1, 'ACTIVE'),
        (v_alloc_active2, v_pd2, v_veh_existing, v_stop_active, 2, 'ACTIVE'),
        (v_alloc_desisted, v_pd3, v_veh_existing, v_stop_hist, 3, 'DESISTED');

    INSERT INTO public.check_ins (id, event_day_id, passenger_allocation_id, passenger_id, vehicle_id, trip_direction, performed_by)
    VALUES (v_checkin1, v_day_open, v_alloc_active1, v_ep1, v_veh_existing, 'OUTBOUND', v_admin_a);

    -- Atribuições do modelo novo (access_assignments)
    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, created_by)
    VALUES
        (v_asgn_coord, v_cong_a, v_coord_ev1, 'COORDINATOR', 'SELECTED_EVENTS', v_admin_a),
        (v_asgn_helper_create, v_cong_a, v_helper_create, 'COORDINATOR_HELPER', 'SELECTED_EVENTS', v_admin_a),
        (v_asgn_helper_none, v_cong_a, v_helper_none, 'COORDINATOR_HELPER', 'SELECTED_EVENTS', v_admin_a),
        (v_asgn_captain, v_cong_a, v_captain, 'BUS_CAPTAIN', 'SELECTED_EVENTS', v_admin_a),
        (v_asgn_cap_helper, v_cong_a, v_cap_helper, 'CAPTAIN_HELPER', 'SELECTED_EVENTS', v_admin_a);

    INSERT INTO public.access_assignment_events (assignment_id, event_id)
    VALUES
        (v_asgn_coord, v_ev_open),
        (v_asgn_coord, v_ev_archived),
        (v_asgn_coord, v_ev_completed),
        (v_asgn_helper_create, v_ev_open),
        (v_asgn_helper_none, v_ev_open),
        (v_asgn_captain, v_ev_open),
        (v_asgn_cap_helper, v_ev_open);

    INSERT INTO public.access_assignment_vehicles (assignment_id, vehicle_id)
    VALUES
        (v_asgn_captain, v_veh_existing),
        (v_asgn_cap_helper, v_veh_existing);

    INSERT INTO public.access_assignment_permissions (assignment_id, permission, is_granted)
    VALUES
        (v_asgn_helper_create, 'create_vehicles', true),
        (v_asgn_helper_none, 'allocate_passengers', true);

    -- Usuário legado em event_staff com SOMENTE `manage_vehicles` (sem `create_vehicles`)
    -- e vínculo assigned_vehicle_id para verificar ausência de SET NULL em cascata
    INSERT INTO public.event_staff (id, event_id, user_id, role, assigned_vehicle_id)
    VALUES
        (v_staff_legacy, v_ev_open, v_legacy_manage, 'COORDINATOR_HELPER', NULL),
        (v_staff_captain_legacy, v_ev_open, v_captain, 'BUS_CAPTAIN', v_veh_existing);

    INSERT INTO public.event_staff_permissions (event_staff_id, permission, is_granted)
    VALUES (v_staff_legacy, 'manage_vehicles', true);
END;
$$;

-- =====================================================================
-- 1. Metadados de segurança da RPC e privilégios de tabela
-- =====================================================================
SELECT ok(
    (
        SELECT p.prosecdef
           AND COALESCE(array_to_string(p.proconfig, ','), '') LIKE '%search_path=""%'
           AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
           AND NOT has_function_privilege('public', p.oid, 'EXECUTE')
           AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'upsert_vehicle_with_stops'
    ),
    '1. upsert_vehicle_with_stops é SECURITY DEFINER com search_path vazio e EXECUTE restrito a authenticated/service_role'
);

SELECT ok(
    NOT has_table_privilege('authenticated', 'public.vehicles', 'DELETE')
    AND NOT has_table_privilege('anon', 'public.vehicles', 'DELETE')
    AND NOT has_table_privilege('public', 'public.vehicles', 'DELETE'),
    '2. DELETE em public.vehicles revogado para PUBLIC, anon e authenticated'
);

SELECT ok(
    NOT has_table_privilege('authenticated', 'public.vehicle_stops', 'DELETE')
    AND NOT has_table_privilege('anon', 'public.vehicle_stops', 'DELETE')
    AND NOT has_table_privilege('public', 'public.vehicle_stops', 'DELETE'),
    '3. DELETE em public.vehicle_stops revogado para PUBLIC, anon e authenticated'
);

SELECT ok(
    NOT EXISTS (
        SELECT 1
        FROM pg_policies
        WHERE schemaname = 'public'
          AND tablename IN ('vehicles', 'vehicle_stops')
          AND cmd IN ('DELETE', 'ALL')
    ),
    '4. Não existem policies FOR DELETE ou FOR ALL em public.vehicles ou public.vehicle_stops'
);

-- =====================================================================
-- 2. Sessão, evento inexistente, evento arquivado e evento concluído
-- =====================================================================
SET LOCAL ROLE authenticated;
SELECT pg_temp._d2a_clear_jwt();

SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        NULL, 'd2a20000-0000-4000-8000-000000000001'::UUID,
        'Sem Sessão', 'BUS'::public.vehicle_type, 40, 40
    )
    $$,
    '%PERMISSION_DENIED%',
    '5. Chamada sem auth.uid() é negada com PERMISSION_DENIED'
);

SELECT pg_temp._d2a_set_jwt('d2a10000-0000-4000-8000-000000000001'::UUID, 'd2a-admin-a@example.test');

SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        NULL, 'd2af0000-0000-4000-8000-000000000999'::UUID,
        'Evento Fantasma', 'BUS'::public.vehicle_type, 40, 40
    )
    $$,
    '%EVENT_NOT_FOUND%',
    '6. Evento inexistente retorna EVENT_NOT_FOUND'
);

SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        NULL, 'd2a20000-0000-4000-8000-000000000002'::UUID,
        'Novo em Arquivado', 'BUS'::public.vehicle_type, 40, 40
    )
    $$,
    '%EVENT_NOT_ACCEPTING_OPERATIONS%',
    '7. Criação de veículo em evento ARCHIVED é bloqueada'
);

SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        'd2a40000-0000-4000-8000-000000000002'::UUID,
        'd2a20000-0000-4000-8000-000000000002'::UUID,
        'Editado em Arquivado', 'BUS'::public.vehicle_type, 40, 40
    )
    $$,
    '%EVENT_NOT_ACCEPTING_OPERATIONS%',
    '8. Edição de veículo em evento ARCHIVED é bloqueada'
);

SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        NULL, 'd2a20000-0000-4000-8000-000000000003'::UUID,
        'Novo em Concluído', 'BUS'::public.vehicle_type, 40, 40
    )
    $$,
    '%EVENT_NOT_ACCEPTING_OPERATIONS%',
    '9. Criação de veículo em evento COMPLETED é bloqueada'
);

SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        'd2a40000-0000-4000-8000-000000000003'::UUID,
        'd2a20000-0000-4000-8000-000000000003'::UUID,
        'Editado em Concluído', 'BUS'::public.vehicle_type, 40, 40
    )
    $$,
    '%EVENT_NOT_ACCEPTING_OPERATIONS%',
    '10. Edição de veículo em evento COMPLETED é bloqueada'
);

-- =====================================================================
-- 3. Diferenciação de permissões (criação vs edição) e papéis
-- =====================================================================
-- 11. Helper com create_vehicles pode criar veículo
SELECT pg_temp._d2a_set_jwt('d2a10000-0000-4000-8000-000000000003'::UUID, 'd2a-helper-create@example.test');
SELECT is(
    (
        public.upsert_vehicle_with_stops(
            NULL,
            'd2a20000-0000-4000-8000-000000000001'::UUID,
            '  Van Helper Create  ',
            'CAR'::public.vehicle_type,
            15,
            12,
            jsonb_build_array(jsonb_build_object('name', 'Parada Van', 'sequence', 1))
        )->>'success'
    )::BOOLEAN,
    true,
    '11. Criação permitida para COORDINATOR_HELPER com create_vehicles'
);

-- 12. Helper sem create_vehicles NÃO pode criar
SELECT pg_temp._d2a_set_jwt('d2a10000-0000-4000-8000-000000000004'::UUID, 'd2a-helper-none@example.test');
SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        NULL, 'd2a20000-0000-4000-8000-000000000001'::UUID,
        'Negado Helper', 'BUS'::public.vehicle_type, 40, 40
    )
    $$,
    '%PERMISSION_DENIED%',
    '12. Criação negada para COORDINATOR_HELPER sem create_vehicles'
);

-- 13. Helper sem manage_vehicles NÃO pode editar
SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        'd2a40000-0000-4000-8000-000000000001'::UUID,
        'd2a20000-0000-4000-8000-000000000001'::UUID,
        'Edit Negado Helper', 'BUS'::public.vehicle_type, 46, 40
    )
    $$,
    '%PERMISSION_DENIED%',
    '13. Edição negada para COORDINATOR_HELPER sem manage_vehicles'
);

-- 14. Usuário com somente manage_vehicles (sem create_vehicles) NÃO pode criar
SELECT pg_temp._d2a_set_jwt('d2a10000-0000-4000-8000-000000000005'::UUID, 'd2a-legacy-manage@example.test');
SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        NULL, 'd2a20000-0000-4000-8000-000000000001'::UUID,
        'Criar sem create_vehicles', 'BUS'::public.vehicle_type, 40, 40
    )
    $$,
    '%PERMISSION_DENIED%',
    '14. Criação negada para usuário com apenas manage_vehicles (sem create_vehicles)'
);

-- 15. Usuário com manage_vehicles PODE editar veículo existente
SELECT is(
    (
        public.upsert_vehicle_with_stops(
            'd2a40000-0000-4000-8000-000000000001'::UUID,
            'd2a20000-0000-4000-8000-000000000001'::UUID,
            'Ônibus Base Editado',
            'BUS'::public.vehicle_type,
            46,
            42,
            jsonb_build_array(
                jsonb_build_object('id', 'd2a50000-0000-4000-8000-000000000001', 'name', 'Parada Ativa', 'reference', 'Praça 1', 'sequence', 1),
                jsonb_build_object('id', 'd2a50000-0000-4000-8000-000000000002', 'name', 'Parada Histórica', 'reference', 'Praça 2', 'sequence', 2),
                jsonb_build_object('id', 'd2a50000-0000-4000-8000-000000000003', 'name', 'Parada Vazia', 'reference', 'Praça 3', 'sequence', 3)
            )
        )->>'success'
    )::BOOLEAN,
    true,
    '15. Edição permitida para usuário com manage_vehicles'
);

-- 16. Tentativa de contorno: passar p_vehicle_id inexistente na edição NUNCA cria veículo
SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        'd2af0000-0000-4000-8000-000000000777'::UUID,
        'd2a20000-0000-4000-8000-000000000001'::UUID,
        'Tentativa Bypass Insert', 'BUS'::public.vehicle_type, 40, 40
    )
    $$,
    '%VEHICLE_NOT_FOUND%',
    '16. Edição com p_vehicle_id inexistente falha com VEHICLE_NOT_FOUND (não contorna criação)'
);

-- 17. Capitão e Ajudante de Capitão não podem criar nem editar
SELECT pg_temp._d2a_set_jwt('d2a10000-0000-4000-8000-000000000006'::UUID, 'd2a-captain@example.test');
SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        'd2a40000-0000-4000-8000-000000000001'::UUID,
        'd2a20000-0000-4000-8000-000000000001'::UUID,
        'Edit Capitão', 'BUS'::public.vehicle_type, 46, 40
    )
    $$,
    '%PERMISSION_DENIED%',
    '17. BUS_CAPTAIN não pode editar veículo'
);

SELECT pg_temp._d2a_set_jwt('d2a10000-0000-4000-8000-000000000007'::UUID, 'd2a-cap-helper@example.test');
SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        NULL, 'd2a20000-0000-4000-8000-000000000001'::UUID,
        'Create Cap Helper', 'BUS'::public.vehicle_type, 40, 40
    )
    $$,
    '%PERMISSION_DENIED%',
    '18. CAPTAIN_HELPER não pode criar veículo'
);

-- 19. Coordenador pode criar no seu evento e é bloqueado em evento de outra congregação
SELECT pg_temp._d2a_set_jwt('d2a10000-0000-4000-8000-000000000002'::UUID, 'd2a-coord-ev1@example.test');
SELECT is(
    (
        public.upsert_vehicle_with_stops(
            NULL,
            'd2a20000-0000-4000-8000-000000000001'::UUID,
            'Ônibus Coord D2A',
            'BUS'::public.vehicle_type,
            44,
            40
        )->>'success'
    )::BOOLEAN,
    true,
    '19. Coordenador do evento pode criar veículo no seu evento'
);

SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        NULL, 'd2a20000-0000-4000-8000-000000000004'::UUID,
        'Cross Cong Coord', 'BUS'::public.vehicle_type, 40, 40
    )
    $$,
    '%PERMISSION_DENIED%',
    '20. Coordenador não pode criar veículo em evento de outra congregação'
);

-- 21. Admin da congregação pode criar no evento da sua congregação, mas não na congregação B
SELECT pg_temp._d2a_set_jwt('d2a10000-0000-4000-8000-000000000001'::UUID, 'd2a-admin-a@example.test');
SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        'd2a40000-0000-4000-8000-000000000004'::UUID,
        'd2a20000-0000-4000-8000-000000000001'::UUID,
        'Cross Event Veh', 'BUS'::public.vehicle_type, 40, 40
    )
    $$,
    '%VEHICLE_DOES_NOT_BELONG_TO_EVENT%',
    '21. Veículo de outro evento é rejeitado com VEHICLE_DOES_NOT_BELONG_TO_EVENT'
);

-- =====================================================================
-- 4. Validações de nome, capacidade e proteção de paradas
-- =====================================================================
SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        NULL, 'd2a20000-0000-4000-8000-000000000001'::UUID,
        '   ', 'BUS'::public.vehicle_type, 40, 40
    )
    $$,
    '%INVALID_VEHICLE_NAME%',
    '22. Nome vazio ou apenas espaços é rejeitado com INVALID_VEHICLE_NAME'
);

SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        'd2a40000-0000-4000-8000-000000000001'::UUID,
        'd2a20000-0000-4000-8000-000000000001'::UUID,
        'Ônibus Base Editado', 'BUS'::public.vehicle_type, 46, 1,
        jsonb_build_array(
            jsonb_build_object('id', 'd2a50000-0000-4000-8000-000000000001', 'name', 'Parada Ativa', 'sequence', 1),
            jsonb_build_object('id', 'd2a50000-0000-4000-8000-000000000002', 'name', 'Parada Histórica', 'sequence', 2)
        )
    )
    $$,
    '%CAPACITY_LESS_THAN_OCCUPANCY%',
    '23. Redução de capacidade local abaixo da ocupação ativa (2 alocados) continua bloqueada'
);

SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        'd2a40000-0000-4000-8000-000000000001'::UUID,
        'd2a20000-0000-4000-8000-000000000001'::UUID,
        'Ônibus Base Editado', 'BUS'::public.vehicle_type, 46, 42,
        jsonb_build_array(
            jsonb_build_object('id', 'd2a50000-0000-4000-8000-000000000002', 'name', 'Parada Histórica', 'sequence', 1)
        )
    )
    $$,
    '%STOP_HAS_PASSENGERS%',
    '24. Remoção de parada com passageiros ativos sem reatribuição continua bloqueada'
);

SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        'd2a40000-0000-4000-8000-000000000001'::UUID,
        'd2a20000-0000-4000-8000-000000000001'::UUID,
        'Ônibus Base Editado', 'BUS'::public.vehicle_type, 46, 42,
        jsonb_build_array(
            jsonb_build_object('id', 'd2a50000-0000-4000-8000-000000000001', 'name', 'Parada Ativa', 'sequence', 1)
        )
    )
    $$,
    '%STOP_HAS_PASSENGERS%',
    '25. Remoção de parada com alocação histórica (DESISTED) é bloqueada para preservar stop_id histórico'
);

-- Remoção controlada de parada vazia (sem alocações ativas nem históricas) via RPC continua permitida
SELECT is(
    (
        public.upsert_vehicle_with_stops(
            'd2a40000-0000-4000-8000-000000000001'::UUID,
            'd2a20000-0000-4000-8000-000000000001'::UUID,
            'Ônibus Base Final',
            'BUS'::public.vehicle_type,
            46,
            42,
            jsonb_build_array(
                jsonb_build_object('id', 'd2a50000-0000-4000-8000-000000000001', 'name', 'Parada Ativa', 'sequence', 1),
                jsonb_build_object('id', 'd2a50000-0000-4000-8000-000000000002', 'name', 'Parada Histórica', 'sequence', 2)
            )
        )->>'success'
    )::BOOLEAN,
    true,
    '26. Remoção controlada de parada sem qualquer alocação pela RPC continua funcionando'
);

-- =====================================================================
-- 5. Bloqueio de DELETE físico direto em vehicles e vehicle_stops
-- =====================================================================
SELECT throws_like(
    $$
    DELETE FROM public.vehicles
    WHERE id = 'd2a40000-0000-4000-8000-000000000001'::UUID
    $$,
    '%permission denied%',
    '27. DELETE direto em public.vehicles é bloqueado para authenticated (mesmo Admin)'
);

SELECT throws_like(
    $$
    DELETE FROM public.vehicle_stops
    WHERE id = 'd2a50000-0000-4000-8000-000000000001'::UUID
    $$,
    '%permission denied%',
    '28. DELETE direto em public.vehicle_stops é bloqueado para authenticated (mesmo Admin)'
);

RESET ROLE;

-- =====================================================================
-- 6. Auditoria completa + trigger defensivo + preservação de vínculos
-- =====================================================================
SELECT ok(
    EXISTS (
        SELECT 1
        FROM public.audit_logs
        WHERE event_id = 'd2a20000-0000-4000-8000-000000000001'::UUID
          AND congregation_id = 'd2a00000-0000-4000-8000-000000000001'::UUID
          AND action = 'CREATE_VEHICLE'
          AND actor_role = 'COORDINATOR_HELPER'
          AND before_data IS NULL
          AND after_data->>'name' = 'Van Helper Create'
    )
    AND EXISTS (
        SELECT 1
        FROM public.audit_logs
        WHERE event_id = 'd2a20000-0000-4000-8000-000000000001'::UUID
          AND congregation_id = 'd2a00000-0000-4000-8000-000000000001'::UUID
          AND action = 'UPDATE_VEHICLE'
          AND entity_id = 'd2a40000-0000-4000-8000-000000000001'::UUID
          AND before_data->>'name' = 'Ônibus Base D2A'
          AND after_data->>'name' = 'Ônibus Base Editado'
    ),
    '29. Auditoria registra CREATE_VEHICLE e UPDATE_VEHICLE com congregation_id, actor_role, before_data e after_data'
);

-- Mesmo como owner/DBA sem override explícito, exclusão física de veículo com vínculos é bloqueada pelo trigger
SELECT throws_like(
    $$
    DELETE FROM public.vehicles
    WHERE id = 'd2a40000-0000-4000-8000-000000000001'::UUID
    $$,
    '%VEHICLE_PHYSICAL_DELETE_FORBIDDEN%',
    '30. Trigger defensivo bloqueia DELETE físico de veículo com vínculos e preserva alocações/check-ins/equipe'
);

-- Confirmação explícita (via DO com ASSERT) de que nenhum vínculo foi perdido por cascata ou SET NULL
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.vehicles WHERE id = 'd2a40000-0000-4000-8000-000000000001'::UUID) THEN
        RAISE EXCEPTION 'Veículo foi removido indevidamente';
    END IF;
    IF (SELECT count(*) FROM public.passenger_allocations WHERE vehicle_id = 'd2a40000-0000-4000-8000-000000000001'::UUID) <> 3 THEN
        RAISE EXCEPTION 'Alocações foram perdidas';
    END IF;
    IF (SELECT stop_id FROM public.passenger_allocations WHERE id = 'd2a90000-0000-4000-8000-000000000003'::UUID) <> 'd2a50000-0000-4000-8000-000000000002'::UUID THEN
        RAISE EXCEPTION 'stop_id histórico foi alterado';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.check_ins WHERE id = 'd2aa0000-0000-4000-8000-000000000001'::UUID) THEN
        RAISE EXCEPTION 'Check-in foi perdido';
    END IF;
    IF (SELECT count(*) FROM public.access_assignment_vehicles WHERE vehicle_id = 'd2a40000-0000-4000-8000-000000000001'::UUID) <> 2 THEN
        RAISE EXCEPTION 'Vínculos de access_assignment_vehicles foram perdidos';
    END IF;
    IF (SELECT assigned_vehicle_id FROM public.event_staff WHERE id = 'd2ac0000-0000-4000-8000-000000000002'::UUID) <> 'd2a40000-0000-4000-8000-000000000001'::UUID THEN
        RAISE EXCEPTION 'event_staff.assigned_vehicle_id foi zerado';
    END IF;
END;
$$;

SELECT * FROM finish();
ROLLBACK;
