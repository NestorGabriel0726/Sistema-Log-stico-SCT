-- =====================================================================
-- Etapa E.1A — pgTAP: Hardening SQL de alocações e realocações
--
-- Comprova:
-- 1. Proteção financeira (Etapa G): revogação de EXECUTE de PUBLIC,
--    anon e authenticated em allocate_passenger e relocate_passenger
--    (comportamental 42501 para admin, coordenador e ajudante),
--    preservando service_role/postgres e upsert_vehicle_with_stops.
-- 2. allocate_passenger: bloqueio de CANCELLED, ARCHIVED, COMPLETED,
--    incompatibilidade entre evento/passageiro/dia/veículo, parada
--    inválida, veículo inativo, capacidade excedida, COLO sem assento,
--    multi-veículo em dias diferentes e permissão fail-closed.
-- 3. relocate_passenger: bloqueio de ARCHIVED, COMPLETED, CANCELLED,
--    incompatibilidade de evento/veículo/parada, capacidade excedida,
--    preservação integral da alocação original em caso de falha,
--    COLO sem assento, realocação atômica válida e permissão fail-closed.
-- 4. upsert_vehicle_with_stops: COLO não contado como assento na
--    redução de local_capacity; adultos continuam bloqueando redução.
-- 5. Trigger trg_passenger_allocations_validate_integrity em INSERT e
--    UPDATE (dia/evento, veículo/evento, stop_id/veículo e inexistentes).
-- 6. Ordem determinística de locks e search_path seguro nas RPCs.
-- =====================================================================

BEGIN;

SELECT plan(46);

CREATE OR REPLACE FUNCTION pg_temp._e1a_set_jwt(p_uid UUID, p_email TEXT)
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

CREATE TEMP TABLE _e1a_ids (
    k TEXT PRIMARY KEY,
    v UUID NOT NULL
) ON COMMIT DROP;
GRANT SELECT, INSERT, UPDATE ON TABLE _e1a_ids TO authenticated, service_role;

CREATE TEMP TABLE _e1a_json (
    k TEXT PRIMARY KEY,
    v JSONB NOT NULL
) ON COMMIT DROP;
GRANT SELECT, INSERT, UPDATE ON TABLE _e1a_json TO authenticated, service_role;

DO $$
DECLARE
    v_cong UUID := 'e1a00000-0000-4000-8000-000000000001';

    v_admin UUID := 'e1a10000-0000-4000-8000-000000000001';
    v_coord UUID := 'e1a10000-0000-4000-8000-000000000002';
    v_helper UUID := 'e1a10000-0000-4000-8000-000000000003';
    v_basic UUID := 'e1a10000-0000-4000-8000-000000000004';

    v_ev_open UUID := 'e1a20000-0000-4000-8000-000000000001';
    v_ev_other UUID := 'e1a20000-0000-4000-8000-000000000002';
    v_ev_arch UUID := 'e1a20000-0000-4000-8000-000000000003';
    v_ev_comp UUID := 'e1a20000-0000-4000-8000-000000000004';

    v_day_1 UUID := 'e1a30000-0000-4000-8000-000000000001';
    v_day_2 UUID := 'e1a30000-0000-4000-8000-000000000002';
    v_day_other UUID := 'e1a30000-0000-4000-8000-000000000003';
    v_day_arch UUID := 'e1a30000-0000-4000-8000-000000000004';
    v_day_comp UUID := 'e1a30000-0000-4000-8000-000000000005';

    v_veh_1 UUID := 'e1a40000-0000-4000-8000-000000000001';
    v_veh_2 UUID := 'e1a40000-0000-4000-8000-000000000002';
    v_veh_3 UUID := 'e1a40000-0000-4000-8000-000000000003';
    v_veh_inact UUID := 'e1a40000-0000-4000-8000-000000000004';
    v_veh_other UUID := 'e1a40000-0000-4000-8000-000000000005';
    v_veh_arch_1 UUID := 'e1a40000-0000-4000-8000-000000000006';
    v_veh_arch_2 UUID := 'e1a40000-0000-4000-8000-000000000007';
    v_veh_comp_1 UUID := 'e1a40000-0000-4000-8000-000000000008';
    v_veh_comp_2 UUID := 'e1a40000-0000-4000-8000-000000000009';
    v_veh_cap2 UUID := 'e1a40000-0000-4000-8000-000000000010';

    v_stop_v1_a UUID := 'e1a50000-0000-4000-8000-000000000001';
    v_stop_v1_b UUID := 'e1a50000-0000-4000-8000-000000000002';
    v_stop_v2_a UUID := 'e1a50000-0000-4000-8000-000000000003';
    v_stop_v3_a UUID := 'e1a50000-0000-4000-8000-000000000004';

    v_p1 UUID := 'e1a60000-0000-4000-8000-000000000001';
    v_p2 UUID := 'e1a60000-0000-4000-8000-000000000002';
    v_p3 UUID := 'e1a60000-0000-4000-8000-000000000003';
    v_p_colo UUID := 'e1a60000-0000-4000-8000-000000000004';
    v_p_canc UUID := 'e1a60000-0000-4000-8000-000000000005';
    v_p_canc_reloc UUID := 'e1a60000-0000-4000-8000-000000000006';
    v_p_arch UUID := 'e1a60000-0000-4000-8000-000000000007';
    v_p_comp UUID := 'e1a60000-0000-4000-8000-000000000008';
    v_p_cap_a UUID := 'e1a60000-0000-4000-8000-000000000009';
    v_p_cap_b UUID := 'e1a60000-0000-4000-8000-000000000010';

    v_ep_1 UUID := 'e1a70000-0000-4000-8000-000000000001';
    v_ep_2 UUID := 'e1a70000-0000-4000-8000-000000000002';
    v_ep_3 UUID := 'e1a70000-0000-4000-8000-000000000003';
    v_ep_colo UUID := 'e1a70000-0000-4000-8000-000000000004';
    v_ep_canc UUID := 'e1a70000-0000-4000-8000-000000000005';
    v_ep_canc_reloc UUID := 'e1a70000-0000-4000-8000-000000000006';
    v_ep_arch UUID := 'e1a70000-0000-4000-8000-000000000007';
    v_ep_comp UUID := 'e1a70000-0000-4000-8000-000000000008';
    v_ep_cap_a UUID := 'e1a70000-0000-4000-8000-000000000009';
    v_ep_cap_b UUID := 'e1a70000-0000-4000-8000-000000000010';

    v_pd_1_d1 UUID := 'e1a80000-0000-4000-8000-000000000001';
    v_pd_1_d2 UUID := 'e1a80000-0000-4000-8000-000000000002';
    v_pd_2_d1 UUID := 'e1a80000-0000-4000-8000-000000000003';
    v_pd_3_d1 UUID := 'e1a80000-0000-4000-8000-000000000004';
    v_pd_colo_d1 UUID := 'e1a80000-0000-4000-8000-000000000005';
    v_pd_canc_d1 UUID := 'e1a80000-0000-4000-8000-000000000006';
    v_pd_canc_reloc_d1 UUID := 'e1a80000-0000-4000-8000-000000000007';
    v_pd_mismatch UUID := 'e1a80000-0000-4000-8000-000000000008';
    v_pd_arch_d1 UUID := 'e1a80000-0000-4000-8000-000000000009';
    v_pd_comp_d1 UUID := 'e1a80000-0000-4000-8000-000000000010';
    v_pd_cap_a_d1 UUID := 'e1a80000-0000-4000-8000-000000000011';
    v_pd_cap_b_d1 UUID := 'e1a80000-0000-4000-8000-000000000012';

    v_alloc_arch UUID := 'e1a90000-0000-4000-8000-000000000001';
    v_alloc_comp UUID := 'e1a90000-0000-4000-8000-000000000002';
    v_alloc_canc_reloc UUID := 'e1a90000-0000-4000-8000-000000000003';
    v_alloc_v2_full UUID := 'e1a90000-0000-4000-8000-000000000004';
    v_alloc_cap_a UUID := 'e1a90000-0000-4000-8000-000000000005';
    v_alloc_cap_b UUID := 'e1a90000-0000-4000-8000-000000000006';
BEGIN
    INSERT INTO auth.users (id, email)
    VALUES
        (v_admin, 'e1a-admin@example.test'),
        (v_coord, 'e1a-coord@example.test'),
        (v_helper, 'e1a-helper@example.test'),
        (v_basic, 'e1a-basic@example.test');

    INSERT INTO public.profiles (id, full_name, email)
    VALUES
        (v_admin, 'Admin E1A', 'e1a-admin@example.test'),
        (v_coord, 'Coord E1A', 'e1a-coord@example.test'),
        (v_helper, 'Helper E1A', 'e1a-helper@example.test'),
        (v_basic, 'Basic E1A', 'e1a-basic@example.test')
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.congregations (id, name, city, state)
    VALUES (v_cong, 'Cong E1A', 'São Paulo', 'SP');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status)
    VALUES
        (v_cong, v_admin, 'ADMIN', 'ACTIVE'),
        (v_cong, v_coord, 'COORDINATOR', 'ACTIVE'),
        (v_cong, v_helper, 'MEMBER', 'ACTIVE'),
        (v_cong, v_basic, 'MEMBER', 'ACTIVE');

    INSERT INTO public.events (
        id, congregation_id, theme, type, start_date, end_date,
        daily_fare_cents, minimum_paying_age, status, created_by
    )
    VALUES
        (v_ev_open, v_cong, 'Evento Aberto E1A', 'CIRCUIT_ASSEMBLY', DATE '2026-12-12', DATE '2026-12-13', 3000, 6, 'OPEN', v_admin),
        (v_ev_other, v_cong, 'Outro Evento E1A', 'CIRCUIT_ASSEMBLY', DATE '2026-12-19', DATE '2026-12-19', 3000, 6, 'OPEN', v_admin),
        (v_ev_arch, v_cong, 'Evento Arquivado E1A', 'CIRCUIT_ASSEMBLY', DATE '2026-11-10', DATE '2026-11-10', 3000, 6, 'ARCHIVED', v_admin),
        (v_ev_comp, v_cong, 'Evento Concluido E1A', 'CIRCUIT_ASSEMBLY', DATE '2026-11-20', DATE '2026-11-20', 3000, 6, 'COMPLETED', v_admin);

    INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order)
    VALUES
        (v_day_1, v_ev_open, DATE '2026-12-12', 'Sábado', 1),
        (v_day_2, v_ev_open, DATE '2026-12-13', 'Domingo', 2),
        (v_day_other, v_ev_other, DATE '2026-12-19', 'Sábado Outro', 1),
        (v_day_arch, v_ev_arch, DATE '2026-11-10', 'Dia Arquivado', 1),
        (v_day_comp, v_ev_comp, DATE '2026-11-20', 'Dia Concluido', 1);

    INSERT INTO public.vehicles (id, event_id, name, type, physical_capacity, local_capacity, status, created_by)
    VALUES
        (v_veh_1, v_ev_open, 'Ônibus 1 Cap1', 'BUS', 46, 1, 'ACTIVE', v_admin),
        (v_veh_2, v_ev_open, 'Ônibus 2 Cap1 Cheio', 'BUS', 46, 1, 'ACTIVE', v_admin),
        (v_veh_3, v_ev_open, 'Ônibus 3 Livre', 'BUS', 46, 5, 'ACTIVE', v_admin),
        (v_veh_inact, v_ev_open, 'Ônibus Inativo', 'BUS', 46, 10, 'INACTIVE', v_admin),
        (v_veh_other, v_ev_other, 'Ônibus Outro Evento', 'BUS', 46, 10, 'ACTIVE', v_admin),
        (v_veh_arch_1, v_ev_arch, 'Ônibus Arch 1', 'BUS', 46, 10, 'ACTIVE', v_admin),
        (v_veh_arch_2, v_ev_arch, 'Ônibus Arch 2', 'BUS', 46, 10, 'ACTIVE', v_admin),
        (v_veh_comp_1, v_ev_comp, 'Ônibus Comp 1', 'BUS', 46, 10, 'ACTIVE', v_admin),
        (v_veh_comp_2, v_ev_comp, 'Ônibus Comp 2', 'BUS', 46, 10, 'ACTIVE', v_admin),
        (v_veh_cap2, v_ev_open, 'Ônibus Cap2 Teste', 'BUS', 46, 2, 'ACTIVE', v_admin);

    INSERT INTO public.vehicle_stops (id, vehicle_id, name, sequence)
    VALUES
        (v_stop_v1_a, v_veh_1, 'Parada V1 A', 1),
        (v_stop_v1_b, v_veh_1, 'Parada V1 B', 2),
        (v_stop_v2_a, v_veh_2, 'Parada V2 A', 1),
        (v_stop_v3_a, v_veh_3, 'Parada V3 A', 1);

    INSERT INTO public.people (id, congregation_id, full_name, birth_date)
    VALUES
        (v_p1, v_cong, 'Adulto 1 E1A', DATE '1990-01-01'),
        (v_p2, v_cong, 'Adulto 2 E1A', DATE '1991-01-01'),
        (v_p3, v_cong, 'Adulto 3 V2 E1A', DATE '1992-01-01'),
        (v_p_colo, v_cong, 'Bebe Colo E1A', DATE '2024-05-01'),
        (v_p_canc, v_cong, 'Cancelado Alloc E1A', DATE '1989-01-01'),
        (v_p_canc_reloc, v_cong, 'Cancelado Reloc E1A', DATE '1988-01-01'),
        (v_p_arch, v_cong, 'Passageiro Arch E1A', DATE '1987-01-01'),
        (v_p_comp, v_cong, 'Passageiro Comp E1A', DATE '1986-01-01'),
        (v_p_cap_a, v_cong, 'Adulto Cap A E1A', DATE '1985-01-01'),
        (v_p_cap_b, v_cong, 'Adulto Cap B E1A', DATE '1984-01-01');

    INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, category, status, responsible_passenger_id)
    VALUES
        (v_ep_1, v_ev_open, v_p1, 'Adulto 1 E1A', 'ADULT', 'ACTIVE', NULL),
        (v_ep_2, v_ev_open, v_p2, 'Adulto 2 E1A', 'ADULT', 'ACTIVE', NULL),
        (v_ep_3, v_ev_open, v_p3, 'Adulto 3 V2 E1A', 'ADULT', 'ACTIVE', NULL),
        (v_ep_colo, v_ev_open, v_p_colo, 'Bebe Colo E1A', 'COLO', 'ACTIVE', v_ep_1),
        (v_ep_canc, v_ev_open, v_p_canc, 'Cancelado Alloc E1A', 'ADULT', 'CANCELLED', NULL),
        (v_ep_canc_reloc, v_ev_open, v_p_canc_reloc, 'Cancelado Reloc E1A', 'ADULT', 'CANCELLED', NULL),
        (v_ep_arch, v_ev_arch, v_p_arch, 'Passageiro Arch E1A', 'ADULT', 'ACTIVE', NULL),
        (v_ep_comp, v_ev_comp, v_p_comp, 'Passageiro Comp E1A', 'ADULT', 'ACTIVE', NULL),
        (v_ep_cap_a, v_ev_open, v_p_cap_a, 'Adulto Cap A E1A', 'ADULT', 'ACTIVE', NULL),
        (v_ep_cap_b, v_ev_open, v_p_cap_b, 'Adulto Cap B E1A', 'ADULT', 'ACTIVE', NULL);

    INSERT INTO public.passenger_days (id, event_passenger_id, event_day_id)
    VALUES
        (v_pd_1_d1, v_ep_1, v_day_1),
        (v_pd_1_d2, v_ep_1, v_day_2),
        (v_pd_2_d1, v_ep_2, v_day_1),
        (v_pd_3_d1, v_ep_3, v_day_1),
        (v_pd_colo_d1, v_ep_colo, v_day_1),
        (v_pd_canc_d1, v_ep_canc, v_day_1),
        (v_pd_canc_reloc_d1, v_ep_canc_reloc, v_day_1),
        (v_pd_mismatch, v_ep_2, v_day_other),
        (v_pd_arch_d1, v_ep_arch, v_day_arch),
        (v_pd_comp_d1, v_ep_comp, v_day_comp),
        (v_pd_cap_a_d1, v_ep_cap_a, v_day_1),
        (v_pd_cap_b_d1, v_ep_cap_b, v_day_1);

    -- E.1B.4: the previously valid allocation cases now need explicit coverage.
    UPDATE public.event_passengers SET birth_date_snapshot = DATE '2024-05-01' WHERE id = v_ep_colo;
    INSERT INTO public.passages(id,event_id,buyer_person_id,buyer_name_snapshot,created_by)
    VALUES ('e1ab0000-0000-4000-8000-000000000001',v_ev_open,v_p1,'Adulto 1 E1A',v_admin);
    INSERT INTO public.passage_passengers(passage_id,event_passenger_id)
    VALUES ('e1ab0000-0000-4000-8000-000000000001',v_ep_1),
           ('e1ab0000-0000-4000-8000-000000000001',v_ep_colo);
    INSERT INTO public.payments(id,passage_id,amount_cents,payment_method,allocations_known,registered_by)
    VALUES ('e1ab0000-0000-4000-8000-000000000002','e1ab0000-0000-4000-8000-000000000001',6000,'PIX',true,v_admin);
    INSERT INTO public.payment_allocations(payment_id,passenger_day_id,amount_cents)
    VALUES ('e1ab0000-0000-4000-8000-000000000002',v_pd_1_d1,3000),
           ('e1ab0000-0000-4000-8000-000000000002',v_pd_1_d2,3000);

    -- Alocações pré-existentes válidas para testar relocate e redução de capacidade
    INSERT INTO public.passenger_allocations (id, passenger_day_id, vehicle_id, position, status, stop_id, assigned_by)
    VALUES
        (v_alloc_arch, v_pd_arch_d1, v_veh_arch_1, 1, 'ACTIVE', NULL, v_admin),
        (v_alloc_comp, v_pd_comp_d1, v_veh_comp_1, 1, 'ACTIVE', NULL, v_admin),
        (v_alloc_canc_reloc, v_pd_canc_reloc_d1, v_veh_3, 1, 'ACTIVE', v_stop_v3_a, v_admin),
        (v_alloc_v2_full, v_pd_3_d1, v_veh_2, 1, 'ACTIVE', v_stop_v2_a, v_admin),
        (v_alloc_cap_a, v_pd_cap_a_d1, v_veh_cap2, 1, 'ACTIVE', NULL, v_admin),
        (v_alloc_cap_b, v_pd_cap_b_d1, v_veh_cap2, 2, 'ACTIVE', NULL, v_admin);

    -- Permissões de acesso
    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, created_by)
    VALUES
        ('e1aa0000-0000-4000-8000-000000000001', v_cong, v_coord, 'COORDINATOR', 'SPECIFIC_EVENT', v_admin),
        ('e1aa0000-0000-4000-8000-000000000002', v_cong, v_helper, 'COORDINATOR_HELPER', 'SPECIFIC_EVENT', v_admin);

    INSERT INTO public.access_assignment_events (assignment_id, event_id)
    VALUES
        ('e1aa0000-0000-4000-8000-000000000001', v_ev_open),
        ('e1aa0000-0000-4000-8000-000000000002', v_ev_open);

    INSERT INTO public.access_assignment_permissions (assignment_id, permission, is_granted)
    VALUES
        ('e1aa0000-0000-4000-8000-000000000002', 'allocate_passengers', true);

    INSERT INTO _e1a_ids (k, v) VALUES
        ('admin', v_admin),
        ('coord', v_coord),
        ('helper', v_helper),
        ('basic', v_basic),
        ('ev_open', v_ev_open),
        ('ev_other', v_ev_other),
        ('ev_arch', v_ev_arch),
        ('ev_comp', v_ev_comp),
        ('day_1', v_day_1),
        ('day_2', v_day_2),
        ('veh_1', v_veh_1),
        ('veh_2', v_veh_2),
        ('veh_3', v_veh_3),
        ('veh_inact', v_veh_inact),
        ('veh_other', v_veh_other),
        ('veh_arch_2', v_veh_arch_2),
        ('veh_comp_2', v_veh_comp_2),
        ('veh_cap2', v_veh_cap2),
        ('stop_v1_a', v_stop_v1_a),
        ('stop_v1_b', v_stop_v1_b),
        ('stop_v2_a', v_stop_v2_a),
        ('stop_v3_a', v_stop_v3_a),
        ('pd_1_d1', v_pd_1_d1),
        ('pd_1_d2', v_pd_1_d2),
        ('pd_2_d1', v_pd_2_d1),
        ('pd_colo_d1', v_pd_colo_d1),
        ('pd_canc_d1', v_pd_canc_d1),
        ('pd_mismatch', v_pd_mismatch),
        ('pd_arch_d1', v_pd_arch_d1),
        ('pd_comp_d1', v_pd_comp_d1),
        ('alloc_arch', v_alloc_arch),
        ('alloc_comp', v_alloc_comp),
        ('alloc_canc_reloc', v_alloc_canc_reloc),
        ('alloc_v2_full', v_alloc_v2_full);
END;
$$;

-- =====================================================================
-- 1. Proteção financeira: EXECUTE revogado de PUBLIC, anon e authenticated
-- =====================================================================

SELECT ok(
    NOT has_function_privilege('authenticated', 'public.allocate_passenger(uuid, uuid, uuid)', 'EXECUTE')
    AND NOT has_function_privilege('anon', 'public.allocate_passenger(uuid, uuid, uuid)', 'EXECUTE')
    AND has_function_privilege('service_role', 'public.allocate_passenger(uuid, uuid, uuid)', 'EXECUTE')
    AND NOT has_function_privilege('authenticated', 'public.relocate_passenger(uuid, uuid, uuid)', 'EXECUTE')
    AND NOT has_function_privilege('anon', 'public.relocate_passenger(uuid, uuid, uuid)', 'EXECUTE')
    AND has_function_privilege('service_role', 'public.relocate_passenger(uuid, uuid, uuid)', 'EXECUTE')
    AND has_function_privilege('authenticated', 'public.upsert_vehicle_with_stops(uuid, uuid, text, public.vehicle_type, integer, integer, jsonb, jsonb)', 'EXECUTE'),
    '1. EXECUTE em allocate_passenger e relocate_passenger revogado de authenticated/anon e preservado em service_role'
);

SET LOCAL ROLE authenticated;

SELECT pg_temp._e1a_set_jwt((SELECT v FROM _e1a_ids WHERE k = 'admin'), 'e1a-admin@example.test');
SELECT throws_ok(
    $$SELECT public.allocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'pd_1_d1'), (SELECT v FROM _e1a_ids WHERE k = 'veh_1'), (SELECT v FROM _e1a_ids WHERE k = 'stop_v1_a'))$$,
    '42501', NULL,
    '2. Admin (authenticated) é impedido de executar allocate_passenger diretamente sem gate financeiro'
);
SELECT throws_ok(
    $$SELECT public.relocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'alloc_v2_full'), (SELECT v FROM _e1a_ids WHERE k = 'veh_3'), (SELECT v FROM _e1a_ids WHERE k = 'stop_v3_a'))$$,
    '42501', NULL,
    '3. Admin (authenticated) é impedido de executar relocate_passenger diretamente sem gate financeiro'
);

SELECT pg_temp._e1a_set_jwt((SELECT v FROM _e1a_ids WHERE k = 'coord'), 'e1a-coord@example.test');
SELECT throws_ok(
    $$SELECT public.allocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'pd_1_d1'), (SELECT v FROM _e1a_ids WHERE k = 'veh_1'), NULL)$$,
    '42501', NULL,
    '4. Coordenador (authenticated) é impedido de executar allocate_passenger diretamente sem gate financeiro'
);
SELECT throws_ok(
    $$SELECT public.relocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'alloc_v2_full'), (SELECT v FROM _e1a_ids WHERE k = 'veh_3'), NULL)$$,
    '42501', NULL,
    '5. Coordenador (authenticated) é impedido de executar relocate_passenger diretamente sem gate financeiro'
);

SELECT pg_temp._e1a_set_jwt((SELECT v FROM _e1a_ids WHERE k = 'helper'), 'e1a-helper@example.test');
SELECT throws_ok(
    $$SELECT public.allocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'pd_1_d1'), (SELECT v FROM _e1a_ids WHERE k = 'veh_1'), NULL)$$,
    '42501', NULL,
    '6. Ajudante com allocate_passengers (authenticated) é impedido de executar allocate_passenger diretamente sem gate financeiro'
);

-- =====================================================================
-- 2. allocate_passenger (executada sob service_role com JWT real)
-- =====================================================================

RESET ROLE;
SET LOCAL ROLE service_role;

-- Sem permissão
SELECT pg_temp._e1a_set_jwt((SELECT v FROM _e1a_ids WHERE k = 'basic'), 'e1a-basic@example.test');
SELECT throws_like(
    $$SELECT public.allocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'pd_1_d1'), (SELECT v FROM _e1a_ids WHERE k = 'veh_1'), NULL)$$,
    '%PERMISSION_DENIED%',
    '7. allocate_passenger rejeita usuário sem permissão (fail-closed)'
);

-- Autorizado (Admin)
SELECT pg_temp._e1a_set_jwt((SELECT v FROM _e1a_ids WHERE k = 'admin'), 'e1a-admin@example.test');

SELECT throws_like(
    $$SELECT public.allocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'pd_canc_d1'), (SELECT v FROM _e1a_ids WHERE k = 'veh_3'), NULL)$$,
    '%PASSENGER_INACTIVE%',
    '8. allocate_passenger rejeita passageiro CANCELLED'
);

SELECT throws_like(
    $$SELECT public.allocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'pd_arch_d1'), (SELECT v FROM _e1a_ids WHERE k = 'veh_arch_2'), NULL)$$,
    '%EVENT_NOT_ACCEPTING_OPERATIONS%',
    '9. allocate_passenger rejeita evento ARCHIVED'
);

SELECT throws_like(
    $$SELECT public.allocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'pd_comp_d1'), (SELECT v FROM _e1a_ids WHERE k = 'veh_comp_2'), NULL)$$,
    '%EVENT_NOT_ACCEPTING_OPERATIONS%',
    '10. allocate_passenger rejeita evento COMPLETED'
);

SELECT throws_like(
    $$SELECT public.allocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'pd_mismatch'), (SELECT v FROM _e1a_ids WHERE k = 'veh_3'), NULL)$$,
    '%PASSENGER_DAY_EVENT_MISMATCH%',
    '11. allocate_passenger rejeita passenger_day cujo event_day pertence a outro evento'
);

SELECT throws_like(
    $$SELECT public.allocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'pd_1_d1'), (SELECT v FROM _e1a_ids WHERE k = 'veh_other'), NULL)$$,
    '%VEHICLE_NOT_FOUND%',
    '12. allocate_passenger rejeita veículo de outro evento'
);

SELECT throws_like(
    $$SELECT public.allocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'pd_1_d1'), (SELECT v FROM _e1a_ids WHERE k = 'veh_inact'), NULL)$$,
    '%VEHICLE_INACTIVE%',
    '13. allocate_passenger rejeita veículo INACTIVE'
);

SELECT throws_like(
    $$SELECT public.allocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'pd_1_d1'), (SELECT v FROM _e1a_ids WHERE k = 'veh_1'), (SELECT v FROM _e1a_ids WHERE k = 'stop_v2_a'))$$,
    '%STOP_NOT_FOUND_FOR_VEHICLE%',
    '14. allocate_passenger rejeita stop_id de outro veículo'
);

SELECT throws_like(
    $$SELECT public.allocate_passenger('e1afffff-ffff-4fff-8fff-ffffffffffff'::UUID, (SELECT v FROM _e1a_ids WHERE k = 'veh_1'), NULL)$$,
    '%PASSENGER_NOT_FOUND%',
    '15. allocate_passenger rejeita passenger_day inexistente/removido concorrentemente'
);

-- Alocação válida (Adulto 1 no Veh 1 cap=1 no Dia 1)
INSERT INTO _e1a_json (k, v)
SELECT 'alloc_p1_d1',
       public.allocate_passenger(
           (SELECT v FROM _e1a_ids WHERE k = 'pd_1_d1'),
           (SELECT v FROM _e1a_ids WHERE k = 'veh_1'),
           (SELECT v FROM _e1a_ids WHERE k = 'stop_v1_a')
       );

SELECT ok(
    (SELECT (v ->> 'success')::BOOLEAN FROM _e1a_json WHERE k = 'alloc_p1_d1')
    AND (SELECT (v ->> 'allocation_id')::UUID FROM _e1a_json WHERE k = 'alloc_p1_d1') IS NOT NULL,
    '16. allocate_passenger aloca adulto válido no Dia 1 (Veh 1 cap=1)'
);

INSERT INTO _e1a_ids (k, v)
SELECT 'alloc_p1_d1_id', (v ->> 'allocation_id')::UUID FROM _e1a_json WHERE k = 'alloc_p1_d1';

SELECT throws_like(
    $$SELECT public.allocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'pd_1_d1'), (SELECT v FROM _e1a_ids WHERE k = 'veh_3'), NULL)$$,
    '%PASSENGER_ALREADY_ALLOCATED%',
    '17. allocate_passenger bloqueia segunda alocação ativa no mesmo dia'
);

SELECT throws_like(
    $$SELECT public.allocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'pd_2_d1'), (SELECT v FROM _e1a_ids WHERE k = 'veh_1'), (SELECT v FROM _e1a_ids WHERE k = 'stop_v1_a'))$$,
    '%VEHICLE_FULL%',
    '18. allocate_passenger bloqueia adulto quando capacidade local do veículo está esgotada'
);

-- COLO aloca no Veh 1 mesmo com 1/1 assento ocupado
INSERT INTO _e1a_json (k, v)
SELECT 'alloc_colo_d1',
       public.allocate_passenger(
           (SELECT v FROM _e1a_ids WHERE k = 'pd_colo_d1'),
           (SELECT v FROM _e1a_ids WHERE k = 'veh_1'),
           (SELECT v FROM _e1a_ids WHERE k = 'stop_v1_a')
       );

SELECT ok(
    (SELECT (v ->> 'success')::BOOLEAN FROM _e1a_json WHERE k = 'alloc_colo_d1'),
    '19. allocate_passenger permite COLO em veículo lotado (COLO não ocupa assento)'
);

INSERT INTO _e1a_ids (k, v)
SELECT 'alloc_colo_d1_id', (v ->> 'allocation_id')::UUID FROM _e1a_json WHERE k = 'alloc_colo_d1';

-- Mesmo passageiro em outro veículo no Dia 2
INSERT INTO _e1a_json (k, v)
SELECT 'alloc_p1_d2',
       public.allocate_passenger(
           (SELECT v FROM _e1a_ids WHERE k = 'pd_1_d2'),
           (SELECT v FROM _e1a_ids WHERE k = 'veh_3'),
           (SELECT v FROM _e1a_ids WHERE k = 'stop_v3_a')
       );

SELECT ok(
    (SELECT (v ->> 'success')::BOOLEAN FROM _e1a_json WHERE k = 'alloc_p1_d2'),
    '20. allocate_passenger permite veículo diferente em dia diferente para o mesmo passageiro'
);

-- =====================================================================
-- 3. upsert_vehicle_with_stops: COLO não conta como assento na redução
-- =====================================================================

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_temp._e1a_set_jwt((SELECT v FROM _e1a_ids WHERE k = 'admin'), 'e1a-admin@example.test');

-- Veh 1 tem 1 adulto + 1 COLO ativos (2 pessoas, 1 assento): salvar local_capacity=1 deve funcionar
SELECT lives_ok(
    $$
    SELECT public.upsert_vehicle_with_stops(
        (SELECT v FROM _e1a_ids WHERE k = 'veh_1'),
        (SELECT v FROM _e1a_ids WHERE k = 'ev_open'),
        'Ônibus 1 Cap1 Atualizado',
        'BUS'::public.vehicle_type,
        46,
        1,
        jsonb_build_array(
            jsonb_build_object('id', (SELECT v::TEXT FROM _e1a_ids WHERE k = 'stop_v1_a'), 'name', 'Parada V1 A', 'sequence', 1),
            jsonb_build_object('id', (SELECT v::TEXT FROM _e1a_ids WHERE k = 'stop_v1_b'), 'name', 'Parada V1 B', 'sequence', 2)
        )
    )
    $$,
    '21. upsert_vehicle_with_stops aceita local_capacity=1 com 1 adulto + 1 COLO ativos (COLO não ocupa assento)'
);

-- Veh Cap2 tem 2 adultos ativos (2 assentos): reduzir para local_capacity=1 deve bloquear
SELECT throws_like(
    $$
    SELECT public.upsert_vehicle_with_stops(
        (SELECT v FROM _e1a_ids WHERE k = 'veh_cap2'),
        (SELECT v FROM _e1a_ids WHERE k = 'ev_open'),
        'Ônibus Cap2 Reduzido',
        'BUS'::public.vehicle_type,
        46,
        1,
        '[]'::jsonb
    )
    $$,
    '%CAPACITY_LESS_THAN_OCCUPANCY%',
    '22. upsert_vehicle_with_stops bloqueia redução de local_capacity abaixo de assentos ocupados por adultos'
);

-- =====================================================================
-- 4. relocate_passenger (sob service_role com JWT real)
-- =====================================================================

RESET ROLE;
SET LOCAL ROLE service_role;

SELECT pg_temp._e1a_set_jwt((SELECT v FROM _e1a_ids WHERE k = 'basic'), 'e1a-basic@example.test');
SELECT throws_like(
    $$SELECT public.relocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'alloc_p1_d1_id'), (SELECT v FROM _e1a_ids WHERE k = 'veh_3'), NULL)$$,
    '%PERMISSION_DENIED%',
    '23. relocate_passenger rejeita usuário sem permissão (fail-closed)'
);

SELECT pg_temp._e1a_set_jwt((SELECT v FROM _e1a_ids WHERE k = 'admin'), 'e1a-admin@example.test');

SELECT throws_like(
    $$SELECT public.relocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'alloc_arch'), (SELECT v FROM _e1a_ids WHERE k = 'veh_arch_2'), NULL)$$,
    '%EVENT_NOT_ACCEPTING_OPERATIONS%',
    '24. relocate_passenger bloqueia evento ARCHIVED'
);

SELECT throws_like(
    $$SELECT public.relocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'alloc_comp'), (SELECT v FROM _e1a_ids WHERE k = 'veh_comp_2'), NULL)$$,
    '%EVENT_NOT_ACCEPTING_OPERATIONS%',
    '25. relocate_passenger bloqueia evento COMPLETED'
);

SELECT throws_like(
    $$SELECT public.relocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'alloc_canc_reloc'), (SELECT v FROM _e1a_ids WHERE k = 'veh_2'), NULL)$$,
    '%PASSENGER_INACTIVE%',
    '26. relocate_passenger bloqueia passageiro CANCELLED'
);

SELECT throws_like(
    $$SELECT public.relocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'alloc_p1_d1_id'), (SELECT v FROM _e1a_ids WHERE k = 'veh_1'), NULL)$$,
    '%CANNOT_RELOCATE_TO_SAME_VEHICLE%',
    '27. relocate_passenger bloqueia realocação para o mesmo veículo'
);

SELECT throws_like(
    $$SELECT public.relocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'alloc_p1_d1_id'), (SELECT v FROM _e1a_ids WHERE k = 'veh_other'), NULL)$$,
    '%TARGET_VEHICLE_NOT_FOUND%',
    '28. relocate_passenger bloqueia veículo de destino de outro evento'
);

SELECT throws_like(
    $$SELECT public.relocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'alloc_p1_d1_id'), (SELECT v FROM _e1a_ids WHERE k = 'veh_inact'), NULL)$$,
    '%TARGET_VEHICLE_INACTIVE%',
    '29. relocate_passenger bloqueia veículo de destino INACTIVE'
);

SELECT throws_like(
    $$SELECT public.relocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'alloc_p1_d1_id'), (SELECT v FROM _e1a_ids WHERE k = 'veh_3'), (SELECT v FROM _e1a_ids WHERE k = 'stop_v2_a'))$$,
    '%STOP_NOT_FOUND_FOR_VEHICLE%',
    '30. relocate_passenger bloqueia parada que não pertence ao veículo de destino'
);

SELECT throws_like(
    $$SELECT public.relocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'alloc_p1_d1_id'), (SELECT v FROM _e1a_ids WHERE k = 'veh_2'), (SELECT v FROM _e1a_ids WHERE k = 'stop_v2_a'))$$,
    '%VEHICLE_FULL%',
    '31. relocate_passenger bloqueia adulto quando veículo de destino está lotado'
);

-- Verificar preservação integral das alocações originais após falhas
SELECT ok(
    (SELECT status FROM public.passenger_allocations WHERE id = (SELECT v FROM _e1a_ids WHERE k = 'alloc_p1_d1_id')) = 'ACTIVE'::public.allocation_status
    AND (SELECT status FROM public.passenger_allocations WHERE id = (SELECT v FROM _e1a_ids WHERE k = 'alloc_arch')) = 'ACTIVE'::public.allocation_status
    AND (SELECT status FROM public.passenger_allocations WHERE id = (SELECT v FROM _e1a_ids WHERE k = 'alloc_comp')) = 'ACTIVE'::public.allocation_status
    AND (SELECT status FROM public.passenger_allocations WHERE id = (SELECT v FROM _e1a_ids WHERE k = 'alloc_canc_reloc')) = 'ACTIVE'::public.allocation_status,
    '32. Alocações originais permanecem intactas (ACTIVE) após falhas de relocate_passenger'
);

-- COLO realoca para Veh 2 mesmo lotado (1/1 assento ocupado)
INSERT INTO _e1a_json (k, v)
SELECT 'reloc_colo',
       public.relocate_passenger(
           (SELECT v FROM _e1a_ids WHERE k = 'alloc_colo_d1_id'),
           (SELECT v FROM _e1a_ids WHERE k = 'veh_2'),
           (SELECT v FROM _e1a_ids WHERE k = 'stop_v2_a')
       );

SELECT ok(
    (SELECT (v ->> 'success')::BOOLEAN FROM _e1a_json WHERE k = 'reloc_colo')
    AND (SELECT status FROM public.passenger_allocations WHERE id = (SELECT v FROM _e1a_ids WHERE k = 'alloc_colo_d1_id')) = 'RELOCATED'::public.allocation_status,
    '33. relocate_passenger permite COLO realocar para veículo lotado (COLO não ocupa assento)'
);

-- Realocação válida de Adulto 1 (Veh 1 -> Veh 3)
INSERT INTO _e1a_json (k, v)
SELECT 'reloc_p1',
       public.relocate_passenger(
           (SELECT v FROM _e1a_ids WHERE k = 'alloc_p1_d1_id'),
           (SELECT v FROM _e1a_ids WHERE k = 'veh_3'),
           (SELECT v FROM _e1a_ids WHERE k = 'stop_v3_a')
       );

SELECT ok(
    (SELECT (v ->> 'success')::BOOLEAN FROM _e1a_json WHERE k = 'reloc_p1')
    AND (SELECT status FROM public.passenger_allocations WHERE id = (SELECT v FROM _e1a_ids WHERE k = 'alloc_p1_d1_id')) = 'RELOCATED'::public.allocation_status
    AND (SELECT relocated_to_allocation_id FROM public.passenger_allocations WHERE id = (SELECT v FROM _e1a_ids WHERE k = 'alloc_p1_d1_id'))
        = (SELECT (v ->> 'new_allocation_id')::UUID FROM _e1a_json WHERE k = 'reloc_p1')
    AND (SELECT relocated_from_allocation_id FROM public.passenger_allocations WHERE id = (SELECT (v ->> 'new_allocation_id')::UUID FROM _e1a_json WHERE k = 'reloc_p1'))
        = (SELECT v FROM _e1a_ids WHERE k = 'alloc_p1_d1_id'),
    '34. relocate_passenger realiza realocação atômica vinculando origem RELOCATED e destino ACTIVE'
);

SELECT throws_like(
    $$SELECT public.relocate_passenger((SELECT v FROM _e1a_ids WHERE k = 'alloc_p1_d1_id'), (SELECT v FROM _e1a_ids WHERE k = 'veh_1'), NULL)$$,
    '%ALLOCATION_NOT_FOUND_OR_INACTIVE%',
    '35. relocate_passenger recusa alocação já marcada como RELOCATED'
);

-- =====================================================================
-- 5. Trigger de integridade em public.passenger_allocations (INSERT/UPDATE)
-- =====================================================================

RESET ROLE;

SELECT throws_ok(
    $$INSERT INTO public.passenger_allocations (passenger_day_id, vehicle_id, position, status) VALUES ((SELECT v FROM _e1a_ids WHERE k = 'pd_mismatch'), (SELECT v FROM _e1a_ids WHERE k = 'veh_3'), 99, 'ACTIVE')$$,
    '23514',
    'ALLOCATION_DAY_EVENT_MISMATCH: Passenger day does not belong to passenger event.',
    '36. Trigger bloqueia INSERT quando event_day não pertence ao evento do passageiro'
);

SELECT throws_ok(
    $$INSERT INTO public.passenger_allocations (passenger_day_id, vehicle_id, position, status) VALUES ((SELECT v FROM _e1a_ids WHERE k = 'pd_2_d1'), (SELECT v FROM _e1a_ids WHERE k = 'veh_other'), 99, 'ACTIVE')$$,
    '23514',
    'ALLOCATION_VEHICLE_EVENT_MISMATCH: Vehicle does not belong to allocation event.',
    '37. Trigger bloqueia INSERT quando vehicle_id pertence a outro evento'
);

SELECT throws_ok(
    $$INSERT INTO public.passenger_allocations (passenger_day_id, vehicle_id, position, status, stop_id) VALUES ((SELECT v FROM _e1a_ids WHERE k = 'pd_2_d1'), (SELECT v FROM _e1a_ids WHERE k = 'veh_1'), 99, 'ACTIVE', (SELECT v FROM _e1a_ids WHERE k = 'stop_v2_a'))$$,
    '23514',
    'STOP_NOT_FOUND_FOR_VEHICLE: Stop does not belong to allocation vehicle.',
    '38. Trigger bloqueia INSERT quando stop_id pertence a outro veículo'
);

SELECT throws_ok(
    $$INSERT INTO public.passenger_allocations (passenger_day_id, vehicle_id, position, status, stop_id) VALUES ((SELECT v FROM _e1a_ids WHERE k = 'pd_2_d1'), (SELECT v FROM _e1a_ids WHERE k = 'veh_1'), 99, 'ACTIVE', 'e1afffff-ffff-4fff-8fff-ffffffffffff'::UUID)$$,
    '23503',
    'STOP_NOT_FOUND: Stop does not exist.',
    '39. Trigger bloqueia INSERT quando stop_id é inexistente'
);

-- Inserir alocação válida para testar UPDATEs no trigger
SELECT lives_ok(
    $$INSERT INTO public.passenger_allocations (id, passenger_day_id, vehicle_id, position, status, stop_id) VALUES ('e1a90000-0000-4000-8000-000000000099'::UUID, (SELECT v FROM _e1a_ids WHERE k = 'pd_2_d1'), (SELECT v FROM _e1a_ids WHERE k = 'veh_1'), 50, 'ACTIVE', (SELECT v FROM _e1a_ids WHERE k = 'stop_v1_a'))$$,
    '40. Trigger aceita INSERT consistente (evento, dia, veículo e parada)'
);

SELECT throws_ok(
    $$UPDATE public.passenger_allocations SET stop_id = (SELECT v FROM _e1a_ids WHERE k = 'stop_v2_a') WHERE id = 'e1a90000-0000-4000-8000-000000000099'::UUID$$,
    '23514',
    'STOP_NOT_FOUND_FOR_VEHICLE: Stop does not belong to allocation vehicle.',
    '41. Trigger bloqueia UPDATE de stop_id para parada de outro veículo'
);

SELECT throws_ok(
    $$UPDATE public.passenger_allocations SET vehicle_id = (SELECT v FROM _e1a_ids WHERE k = 'veh_other'), stop_id = NULL WHERE id = 'e1a90000-0000-4000-8000-000000000099'::UUID$$,
    '23514',
    'ALLOCATION_VEHICLE_EVENT_MISMATCH: Vehicle does not belong to allocation event.',
    '42. Trigger bloqueia UPDATE de vehicle_id para veículo de outro evento'
);

SELECT throws_ok(
    $$UPDATE public.passenger_allocations SET vehicle_id = (SELECT v FROM _e1a_ids WHERE k = 'veh_3') WHERE id = 'e1a90000-0000-4000-8000-000000000099'::UUID$$,
    '23514',
    'STOP_NOT_FOUND_FOR_VEHICLE: Stop does not belong to allocation vehicle.',
    '43. Trigger bloqueia UPDATE mudando vehicle_id sem ajustar stop_id do veículo anterior'
);

SELECT lives_ok(
    $$UPDATE public.passenger_allocations SET stop_id = (SELECT v FROM _e1a_ids WHERE k = 'stop_v1_b') WHERE id = 'e1a90000-0000-4000-8000-000000000099'::UUID$$,
    '44. Trigger aceita UPDATE de stop_id para outra parada do mesmo veículo'
);

SELECT lives_ok(
    $$UPDATE public.passenger_allocations SET stop_id = NULL WHERE id = 'e1a90000-0000-4000-8000-000000000099'::UUID$$,
    '45. Trigger aceita UPDATE de stop_id para NULL'
);

-- =====================================================================
-- 6. Verificação de segurança/locks determinísticos nas definições SQL
-- =====================================================================

SELECT ok(
    (
        SELECT proconfig @> ARRAY['search_path=""']
           AND pg_get_functiondef(oid) LIKE '%FROM public.events%FOR SHARE%'
           AND pg_get_functiondef(oid) LIKE '%FROM public.vehicles%FOR UPDATE%'
           AND pg_get_functiondef(oid) LIKE '%FROM public.event_passengers%FOR UPDATE%'
           AND pg_get_functiondef(oid) LIKE '%FROM public.passenger_days%FOR UPDATE%'
        FROM pg_proc
        WHERE pronamespace = 'public'::regnamespace
          AND proname = 'allocate_passenger'
    )
    AND (
        SELECT proconfig @> ARRAY['search_path=""']
           AND pg_get_functiondef(oid) LIKE '%FROM public.events%FOR SHARE%'
           AND pg_get_functiondef(oid) LIKE '%v_source_vehicle_id < p_target_vehicle_id%'
           AND pg_get_functiondef(oid) LIKE '%FROM public.event_passengers%FOR UPDATE%'
           AND pg_get_functiondef(oid) LIKE '%FROM public.passenger_days%FOR UPDATE%'
           AND pg_get_functiondef(oid) LIKE '%FROM public.passenger_allocations%FOR UPDATE%'
        FROM pg_proc
        WHERE pronamespace = 'public'::regnamespace
          AND proname = 'relocate_passenger'
    )
    AND (
        SELECT proconfig @> ARRAY['search_path=""']
           AND NOT has_function_privilege('authenticated', oid, 'EXECUTE')
           AND NOT has_function_privilege('anon', oid, 'EXECUTE')
        FROM pg_proc
        WHERE pronamespace = 'public'::regnamespace
          AND proname = 'trg_validate_passenger_allocation_integrity'
    ),
    '46. Funções possuem search_path vazio, locks determinísticos completos e trigger function protegida'
);

SELECT * FROM finish();
ROLLBACK;
