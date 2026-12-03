-- =====================================================================
-- Etapa D.2A.1 — pgTAP: Verificação de RLS de `public.vehicle_stops`
--
-- Comprova diretamente como ROLE `authenticated` (PostgREST):
-- - Usuários sem autorização (helper sem permissão, BUS_CAPTAIN,
--   CAPTAIN_HELPER e admin de outra congregação) NÃO conseguem INSERT
--   nem UPDATE direto em `public.vehicle_stops`.
-- - Usuários autorizados (Admin, Coordenador, Helper com permissão)
--   mantêm os fluxos previstos em eventos abertos, inclusive via
--   `public.upsert_vehicle_with_stops`.
-- - Eventos ARCHIVED e COMPLETED continuam bloqueados para INSERT e
--   UPDATE diretos em `public.vehicle_stops`.
-- - DELETE direto em `public.vehicle_stops` continua bloqueado.
-- =====================================================================

BEGIN;

SELECT plan(14);

CREATE OR REPLACE FUNCTION pg_temp._d2a1_set_jwt(p_uid UUID, p_email TEXT)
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

DO $$
DECLARE
    v_cong_a UUID := 'd2b00000-0000-4000-8000-000000000001';
    v_cong_b UUID := 'd2b00000-0000-4000-8000-000000000002';

    v_admin_a UUID := 'd2b10000-0000-4000-8000-000000000001';
    v_coord_a UUID := 'd2b10000-0000-4000-8000-000000000002';
    v_helper_ok UUID := 'd2b10000-0000-4000-8000-000000000003';
    v_helper_no UUID := 'd2b10000-0000-4000-8000-000000000004';
    v_captain UUID := 'd2b10000-0000-4000-8000-000000000005';
    v_cap_helper UUID := 'd2b10000-0000-4000-8000-000000000006';
    v_admin_b UUID := 'd2b10000-0000-4000-8000-000000000007';

    v_ev_open UUID := 'd2b20000-0000-4000-8000-000000000001';
    v_ev_archived UUID := 'd2b20000-0000-4000-8000-000000000002';
    v_ev_completed UUID := 'd2b20000-0000-4000-8000-000000000003';

    v_veh_open UUID := 'd2b40000-0000-4000-8000-000000000001';
    v_veh_archived UUID := 'd2b40000-0000-4000-8000-000000000002';
    v_veh_completed UUID := 'd2b40000-0000-4000-8000-000000000003';

    v_stop_open UUID := 'd2b50000-0000-4000-8000-000000000001';
    v_stop_archived UUID := 'd2b50000-0000-4000-8000-000000000002';
    v_stop_completed UUID := 'd2b50000-0000-4000-8000-000000000003';

    v_asgn_coord UUID := 'd2b60000-0000-4000-8000-000000000001';
    v_asgn_helper_ok UUID := 'd2b60000-0000-4000-8000-000000000002';
    v_asgn_helper_no UUID := 'd2b60000-0000-4000-8000-000000000003';
    v_asgn_captain UUID := 'd2b60000-0000-4000-8000-000000000004';
    v_asgn_cap_helper UUID := 'd2b60000-0000-4000-8000-000000000005';
BEGIN
    INSERT INTO auth.users (id, email)
    VALUES
        (v_admin_a, 'd2a1-admin-a@example.test'),
        (v_coord_a, 'd2a1-coord-a@example.test'),
        (v_helper_ok, 'd2a1-helper-ok@example.test'),
        (v_helper_no, 'd2a1-helper-no@example.test'),
        (v_captain, 'd2a1-captain@example.test'),
        (v_cap_helper, 'd2a1-cap-helper@example.test'),
        (v_admin_b, 'd2a1-admin-b@example.test');

    INSERT INTO public.profiles (id, full_name, email)
    VALUES
        (v_admin_a, 'Admin A', 'd2a1-admin-a@example.test'),
        (v_coord_a, 'Coord A', 'd2a1-coord-a@example.test'),
        (v_helper_ok, 'Helper OK', 'd2a1-helper-ok@example.test'),
        (v_helper_no, 'Helper No', 'd2a1-helper-no@example.test'),
        (v_captain, 'Captain', 'd2a1-captain@example.test'),
        (v_cap_helper, 'Cap Helper', 'd2a1-cap-helper@example.test'),
        (v_admin_b, 'Admin B', 'd2a1-admin-b@example.test')
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.congregations (id, name, city, state)
    VALUES
        (v_cong_a, 'Cong A D2A1', 'São Paulo', 'SP'),
        (v_cong_b, 'Cong B D2A1', 'Campinas', 'SP');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status)
    VALUES
        (v_cong_a, v_admin_a, 'ADMIN', 'ACTIVE'),
        (v_cong_a, v_coord_a, 'COORDINATOR', 'ACTIVE'),
        (v_cong_a, v_helper_ok, 'MEMBER', 'ACTIVE'),
        (v_cong_a, v_helper_no, 'MEMBER', 'ACTIVE'),
        (v_cong_a, v_captain, 'MEMBER', 'ACTIVE'),
        (v_cong_a, v_cap_helper, 'MEMBER', 'ACTIVE'),
        (v_cong_b, v_admin_b, 'ADMIN', 'ACTIVE');

    INSERT INTO public.events (
        id, congregation_id, type, theme, start_date, end_date,
        daily_fare_cents, minimum_paying_age, status, created_by
    ) VALUES
        (v_ev_open, v_cong_a, 'CIRCUIT_ASSEMBLY', 'Aberto D2A1', CURRENT_DATE, CURRENT_DATE, 3500, 6, 'OPEN', v_admin_a),
        (v_ev_archived, v_cong_a, 'CIRCUIT_ASSEMBLY', 'Arquivado D2A1', CURRENT_DATE, CURRENT_DATE, 3500, 6, 'ARCHIVED', v_admin_a),
        (v_ev_completed, v_cong_a, 'CIRCUIT_ASSEMBLY', 'Concluído D2A1', CURRENT_DATE, CURRENT_DATE, 3500, 6, 'COMPLETED', v_admin_a);

    INSERT INTO public.vehicles (id, event_id, type, name, physical_capacity, local_capacity, status, created_by)
    VALUES
        (v_veh_open, v_ev_open, 'BUS', 'Ônibus Aberto', 40, 40, 'ACTIVE', v_admin_a),
        (v_veh_archived, v_ev_archived, 'BUS', 'Ônibus Arquivado', 40, 40, 'ACTIVE', v_admin_a),
        (v_veh_completed, v_ev_completed, 'BUS', 'Ônibus Concluído', 40, 40, 'ACTIVE', v_admin_a);

    INSERT INTO public.vehicle_stops (id, vehicle_id, name, sequence)
    VALUES
        (v_stop_open, v_veh_open, 'Parada Original', 1),
        (v_stop_archived, v_veh_archived, 'Parada Arquivada', 1),
        (v_stop_completed, v_veh_completed, 'Parada Concluída', 1);

    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, created_by)
    VALUES
        (v_asgn_coord, v_cong_a, v_coord_a, 'COORDINATOR', 'SELECTED_EVENTS', v_admin_a),
        (v_asgn_helper_ok, v_cong_a, v_helper_ok, 'COORDINATOR_HELPER', 'SELECTED_EVENTS', v_admin_a),
        (v_asgn_helper_no, v_cong_a, v_helper_no, 'COORDINATOR_HELPER', 'SELECTED_EVENTS', v_admin_a),
        (v_asgn_captain, v_cong_a, v_captain, 'BUS_CAPTAIN', 'SELECTED_EVENTS', v_admin_a),
        (v_asgn_cap_helper, v_cong_a, v_cap_helper, 'CAPTAIN_HELPER', 'SELECTED_EVENTS', v_admin_a);

    INSERT INTO public.access_assignment_events (assignment_id, event_id)
    VALUES
        (v_asgn_coord, v_ev_open),
        (v_asgn_coord, v_ev_archived),
        (v_asgn_coord, v_ev_completed),
        (v_asgn_helper_ok, v_ev_open),
        (v_asgn_helper_no, v_ev_open),
        (v_asgn_captain, v_ev_open),
        (v_asgn_cap_helper, v_ev_open);

    INSERT INTO public.access_assignment_vehicles (assignment_id, vehicle_id)
    VALUES
        (v_asgn_captain, v_veh_open),
        (v_asgn_cap_helper, v_veh_open);

    INSERT INTO public.access_assignment_permissions (assignment_id, permission, is_granted)
    VALUES
        (v_asgn_helper_ok, 'create_vehicles', true),
        (v_asgn_helper_no, 'allocate_passengers', true);
END;
$$;

SET LOCAL ROLE authenticated;

-- 1. Helper sem permissão NÃO consegue INSERT direto em vehicle_stops
SELECT pg_temp._d2a1_set_jwt('d2b10000-0000-4000-8000-000000000004'::UUID, 'd2a1-helper-no@example.test');
SELECT throws_like(
    $$
    INSERT INTO public.vehicle_stops (vehicle_id, name, sequence)
    VALUES ('d2b40000-0000-4000-8000-000000000001'::UUID, 'Invasão Helper', 10)
    $$,
    '%row-level security policy%',
    '1. Helper sem permissão não consegue INSERT direto em vehicle_stops'
);

-- 2. Helper sem permissão NÃO consegue UPDATE direto em vehicle_stops
UPDATE public.vehicle_stops
SET name = 'Alterado por Helper sem Permissão'
WHERE id = 'd2b50000-0000-4000-8000-000000000001'::UUID;

-- 3. BUS_CAPTAIN NÃO consegue INSERT direto em vehicle_stops
SELECT pg_temp._d2a1_set_jwt('d2b10000-0000-4000-8000-000000000005'::UUID, 'd2a1-captain@example.test');
SELECT throws_like(
    $$
    INSERT INTO public.vehicle_stops (vehicle_id, name, sequence)
    VALUES ('d2b40000-0000-4000-8000-000000000001'::UUID, 'Invasão Capitão', 11)
    $$,
    '%row-level security policy%',
    '2. BUS_CAPTAIN não consegue INSERT direto em vehicle_stops'
);

-- UPDATE direto pelo Capitão não deve alterar nada
UPDATE public.vehicle_stops
SET name = 'Alterado por Capitão'
WHERE id = 'd2b50000-0000-4000-8000-000000000001'::UUID;

-- 4. CAPTAIN_HELPER NÃO consegue INSERT direto em vehicle_stops
SELECT pg_temp._d2a1_set_jwt('d2b10000-0000-4000-8000-000000000006'::UUID, 'd2a1-cap-helper@example.test');
SELECT throws_like(
    $$
    INSERT INTO public.vehicle_stops (vehicle_id, name, sequence)
    VALUES ('d2b40000-0000-4000-8000-000000000001'::UUID, 'Invasão Ajudante Capitão', 12)
    $$,
    '%row-level security policy%',
    '3. CAPTAIN_HELPER não consegue INSERT direto em vehicle_stops'
);

UPDATE public.vehicle_stops
SET name = 'Alterado por Ajudante Capitão'
WHERE id = 'd2b50000-0000-4000-8000-000000000001'::UUID;

-- 5. Admin de outra congregação NÃO consegue INSERT nem UPDATE direto
SELECT pg_temp._d2a1_set_jwt('d2b10000-0000-4000-8000-000000000007'::UUID, 'd2a1-admin-b@example.test');
SELECT throws_like(
    $$
    INSERT INTO public.vehicle_stops (vehicle_id, name, sequence)
    VALUES ('d2b40000-0000-4000-8000-000000000001'::UUID, 'Invasão Outra Cong', 13)
    $$,
    '%row-level security policy%',
    '4. Admin de outra congregação não consegue INSERT direto em vehicle_stops'
);

UPDATE public.vehicle_stops
SET name = 'Alterado por Outra Cong'
WHERE id = 'd2b50000-0000-4000-8000-000000000001'::UUID;

-- Confirmar que NENHUM dos UPDATEs acima modificou a parada
RESET ROLE;
SELECT is(
    (SELECT name FROM public.vehicle_stops WHERE id = 'd2b50000-0000-4000-8000-000000000001'::UUID),
    'Parada Original',
    '5. Nenhum usuário sem autorização (Helper, Capitão, Ajudante ou outra congregação) conseguiu UPDATE direto'
);

-- 6. Eventos ARCHIVED e COMPLETED bloqueiam INSERT e UPDATE diretos mesmo para Admin/Coordenador
SET LOCAL ROLE authenticated;
SELECT pg_temp._d2a1_set_jwt('d2b10000-0000-4000-8000-000000000001'::UUID, 'd2a1-admin-a@example.test');

SELECT throws_like(
    $$
    INSERT INTO public.vehicle_stops (vehicle_id, name, sequence)
    VALUES ('d2b40000-0000-4000-8000-000000000002'::UUID, 'Parada em Arquivado', 2)
    $$,
    '%row-level security policy%',
    '6. INSERT direto em vehicle_stops de evento ARCHIVED é bloqueado'
);

SELECT throws_like(
    $$
    INSERT INTO public.vehicle_stops (vehicle_id, name, sequence)
    VALUES ('d2b40000-0000-4000-8000-000000000003'::UUID, 'Parada em Concluído', 2)
    $$,
    '%row-level security policy%',
    '7. INSERT direto em vehicle_stops de evento COMPLETED é bloqueado'
);

UPDATE public.vehicle_stops
SET name = 'Tentativa Update Arquivado'
WHERE id = 'd2b50000-0000-4000-8000-000000000002'::UUID;

UPDATE public.vehicle_stops
SET name = 'Tentativa Update Concluído'
WHERE id = 'd2b50000-0000-4000-8000-000000000003'::UUID;

RESET ROLE;
SELECT ok(
    (SELECT name FROM public.vehicle_stops WHERE id = 'd2b50000-0000-4000-8000-000000000002'::UUID) = 'Parada Arquivada'
    AND (SELECT name FROM public.vehicle_stops WHERE id = 'd2b50000-0000-4000-8000-000000000003'::UUID) = 'Parada Concluída',
    '8. UPDATE direto em vehicle_stops de eventos ARCHIVED e COMPLETED não altera nenhum registro'
);

-- 7. Usuários autorizados mantêm fluxos previstos em evento aberto (Coordenador, Helper autorizado e RPC)
SET LOCAL ROLE authenticated;
SELECT pg_temp._d2a1_set_jwt('d2b10000-0000-4000-8000-000000000002'::UUID, 'd2a1-coord-a@example.test');

SELECT lives_ok(
    $$
    INSERT INTO public.vehicle_stops (vehicle_id, name, sequence)
    VALUES ('d2b40000-0000-4000-8000-000000000001'::UUID, 'Parada Inserida Coord', 2)
    $$,
    '9. Coordenador autorizado mantém INSERT em evento aberto'
);

SELECT lives_ok(
    $$
    UPDATE public.vehicle_stops
    SET name = 'Parada Atualizada Coord'
    WHERE id = 'd2b50000-0000-4000-8000-000000000001'::UUID
    $$,
    '10. Coordenador autorizado mantém UPDATE em evento aberto'
);

-- 8. Helper autorizado mantém fluxo via upsert_vehicle_with_stops
SELECT pg_temp._d2a1_set_jwt('d2b10000-0000-4000-8000-000000000003'::UUID, 'd2a1-helper-ok@example.test');
SELECT is(
    (
        public.upsert_vehicle_with_stops(
            'd2b40000-0000-4000-8000-000000000001'::UUID,
            'd2b20000-0000-4000-8000-000000000001'::UUID,
            'Ônibus Aberto RPC',
            'BUS'::public.vehicle_type,
            40,
            40,
            jsonb_build_array(
                jsonb_build_object('id', 'd2b50000-0000-4000-8000-000000000001', 'name', 'Parada Via RPC', 'sequence', 1)
            )
        )->>'success'
    )::BOOLEAN,
    true,
    '11. Fluxo autorizado via upsert_vehicle_with_stops continua funcionando'
);

-- 9. DELETE direto continua bloqueado mesmo para Admin e Coordenador
SELECT pg_temp._d2a1_set_jwt('d2b10000-0000-4000-8000-000000000001'::UUID, 'd2a1-admin-a@example.test');
SELECT throws_like(
    $$
    DELETE FROM public.vehicle_stops
    WHERE id = 'd2b50000-0000-4000-8000-000000000001'::UUID
    $$,
    '%permission denied%',
    '12. DELETE direto em public.vehicle_stops continua bloqueado para Admin'
);

SELECT pg_temp._d2a1_set_jwt('d2b10000-0000-4000-8000-000000000002'::UUID, 'd2a1-coord-a@example.test');
SELECT throws_like(
    $$
    DELETE FROM public.vehicle_stops
    WHERE id = 'd2b50000-0000-4000-8000-000000000001'::UUID
    $$,
    '%permission denied%',
    '13. DELETE direto em public.vehicle_stops continua bloqueado para Coordenador'
);

RESET ROLE;

SELECT is(
    (SELECT name FROM public.vehicle_stops WHERE id = 'd2b50000-0000-4000-8000-000000000001'::UUID),
    'Parada Via RPC',
    '14. Estado final da parada reflete exclusivamente as alterações autorizadas'
);

SELECT * FROM finish();
ROLLBACK;
