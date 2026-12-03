-- =====================================================================
-- Etapa D.3 — pgTAP: Hardening de `public.assign_vehicle_staff`
--
-- Comprova:
-- - Designação válida de Capitão e Ajudante via `people.id`
-- - Rejeição de `event_passengers.id` passado no lugar de `people.id`
-- - Rejeição de pessoa inexistente, de outra congregação, sem vínculo
--   no evento ou inativa/cancelada no evento
-- - Rejeição da mesma pessoa como Capitão e Ajudante no mesmo veículo
-- - Bloqueio de veículo inexistente, inativo ou de outro evento
-- - Bloqueio em eventos ARCHIVED e COMPLETED
-- - Autorização estrita (Admin, Coordenador, manage_event_staff,
--   designate_captain granular, designate_helper granular, bloqueio para
--   helper sem permissão, BUS_CAPTAIN e CAPTAIN_HELPER)
-- - Nenhuma concessão automática de permissões administrativas nem
--   alteração em `event_staff` ou `access_assignments`
-- - Proteção contra duplicidade entre veículos do evento + índices únicos
--   e auditoria registrada em `public.audit_logs`
-- =====================================================================

BEGIN;

SELECT plan(26);

CREATE OR REPLACE FUNCTION pg_temp._d3_set_jwt(p_uid UUID, p_email TEXT)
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
    v_cong_a UUID := 'd3000000-0000-4000-8000-000000000001';
    v_cong_b UUID := 'd3000000-0000-4000-8000-000000000002';

    v_admin_a UUID := 'd3100000-0000-4000-8000-000000000001';
    v_coord_a UUID := 'd3100000-0000-4000-8000-000000000002';
    v_helper_cap UUID := 'd3100000-0000-4000-8000-000000000003';
    v_helper_hlp UUID := 'd3100000-0000-4000-8000-000000000004';
    v_helper_none UUID := 'd3100000-0000-4000-8000-000000000005';
    v_captain_user UUID := 'd3100000-0000-4000-8000-000000000006';
    v_cap_helper_user UUID := 'd3100000-0000-4000-8000-000000000007';
    v_admin_b UUID := 'd3100000-0000-4000-8000-000000000008';

    v_ev_open UUID := 'd3200000-0000-4000-8000-000000000001';
    v_ev_other UUID := 'd3200000-0000-4000-8000-000000000002';
    v_ev_archived UUID := 'd3200000-0000-4000-8000-000000000003';
    v_ev_completed UUID := 'd3200000-0000-4000-8000-000000000004';

    v_veh_1 UUID := 'd3300000-0000-4000-8000-000000000001';
    v_veh_2 UUID := 'd3300000-0000-4000-8000-000000000002';
    v_veh_other UUID := 'd3300000-0000-4000-8000-000000000003';
    v_veh_inactive UUID := 'd3300000-0000-4000-8000-000000000004';
    v_veh_archived UUID := 'd3300000-0000-4000-8000-000000000005';
    v_veh_completed UUID := 'd3300000-0000-4000-8000-000000000006';

    v_person_cap UUID := 'd3400000-0000-4000-8000-000000000001';
    v_person_hlp UUID := 'd3400000-0000-4000-8000-000000000002';
    v_person_extra UUID := 'd3400000-0000-4000-8000-000000000003';
    v_person_not_in_ev UUID := 'd3400000-0000-4000-8000-000000000004';
    v_person_cancelled UUID := 'd3400000-0000-4000-8000-000000000005';
    v_person_other_cong UUID := 'd3400000-0000-4000-8000-000000000006';

    v_ep_cap UUID := 'd3500000-0000-4000-8000-000000000001';
    v_ep_hlp UUID := 'd3500000-0000-4000-8000-000000000002';
    v_ep_extra UUID := 'd3500000-0000-4000-8000-000000000003';
    v_ep_cancelled UUID := 'd3500000-0000-4000-8000-000000000005';

    v_asgn_coord UUID := 'd3600000-0000-4000-8000-000000000001';
    v_asgn_hcap UUID := 'd3600000-0000-4000-8000-000000000002';
    v_asgn_hhlp UUID := 'd3600000-0000-4000-8000-000000000003';
    v_asgn_hnone UUID := 'd3600000-0000-4000-8000-000000000004';
    v_asgn_cap UUID := 'd3600000-0000-4000-8000-000000000005';
    v_asgn_ch UUID := 'd3600000-0000-4000-8000-000000000006';
BEGIN
    INSERT INTO auth.users (id, email)
    VALUES
        (v_admin_a, 'd3-admin-a@example.test'),
        (v_coord_a, 'd3-coord-a@example.test'),
        (v_helper_cap, 'd3-hcap@example.test'),
        (v_helper_hlp, 'd3-hhlp@example.test'),
        (v_helper_none, 'd3-hnone@example.test'),
        (v_captain_user, 'd3-cap@example.test'),
        (v_cap_helper_user, 'd3-ch@example.test'),
        (v_admin_b, 'd3-admin-b@example.test');

    INSERT INTO public.profiles (id, full_name, email)
    VALUES
        (v_admin_a, 'Admin A', 'd3-admin-a@example.test'),
        (v_coord_a, 'Coord A', 'd3-coord-a@example.test'),
        (v_helper_cap, 'Helper Cap', 'd3-hcap@example.test'),
        (v_helper_hlp, 'Helper Hlp', 'd3-hhlp@example.test'),
        (v_helper_none, 'Helper None', 'd3-hnone@example.test'),
        (v_captain_user, 'Captain User', 'd3-cap@example.test'),
        (v_cap_helper_user, 'Cap Helper User', 'd3-ch@example.test'),
        (v_admin_b, 'Admin B', 'd3-admin-b@example.test')
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.congregations (id, name, city, state)
    VALUES
        (v_cong_a, 'Cong A D3', 'São Paulo', 'SP'),
        (v_cong_b, 'Cong B D3', 'Campinas', 'SP');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status)
    VALUES
        (v_cong_a, v_admin_a, 'ADMIN', 'ACTIVE'),
        (v_cong_a, v_coord_a, 'COORDINATOR', 'ACTIVE'),
        (v_cong_a, v_helper_cap, 'MEMBER', 'ACTIVE'),
        (v_cong_a, v_helper_hlp, 'MEMBER', 'ACTIVE'),
        (v_cong_a, v_helper_none, 'MEMBER', 'ACTIVE'),
        (v_cong_a, v_captain_user, 'MEMBER', 'ACTIVE'),
        (v_cong_a, v_cap_helper_user, 'MEMBER', 'ACTIVE'),
        (v_cong_b, v_admin_b, 'ADMIN', 'ACTIVE');

    INSERT INTO public.events (
        id, congregation_id, type, theme, start_date, end_date,
        daily_fare_cents, minimum_paying_age, status, created_by
    ) VALUES
        (v_ev_open, v_cong_a, 'CIRCUIT_ASSEMBLY', 'Evento Aberto D3', CURRENT_DATE, CURRENT_DATE, 3500, 6, 'OPEN', v_admin_a),
        (v_ev_other, v_cong_a, 'CIRCUIT_ASSEMBLY', 'Outro Evento D3', CURRENT_DATE, CURRENT_DATE, 3500, 6, 'OPEN', v_admin_a),
        (v_ev_archived, v_cong_a, 'CIRCUIT_ASSEMBLY', 'Evento Arquivado D3', CURRENT_DATE, CURRENT_DATE, 3500, 6, 'ARCHIVED', v_admin_a),
        (v_ev_completed, v_cong_a, 'CIRCUIT_ASSEMBLY', 'Evento Concluído D3', CURRENT_DATE, CURRENT_DATE, 3500, 6, 'COMPLETED', v_admin_a);

    INSERT INTO public.vehicles (id, event_id, type, name, physical_capacity, local_capacity, status, created_by)
    VALUES
        (v_veh_1, v_ev_open, 'BUS', 'Ônibus 1 D3', 46, 40, 'ACTIVE', v_admin_a),
        (v_veh_2, v_ev_open, 'BUS', 'Ônibus 2 D3', 46, 40, 'ACTIVE', v_admin_a),
        (v_veh_other, v_ev_other, 'BUS', 'Ônibus Outro Evento', 46, 40, 'ACTIVE', v_admin_a),
        (v_veh_inactive, v_ev_open, 'BUS', 'Ônibus Inativo', 46, 40, 'INACTIVE', v_admin_a),
        (v_veh_archived, v_ev_archived, 'BUS', 'Ônibus Arquivado', 46, 40, 'ACTIVE', v_admin_a),
        (v_veh_completed, v_ev_completed, 'BUS', 'Ônibus Concluído', 46, 40, 'ACTIVE', v_admin_a);

    INSERT INTO public.people (id, congregation_id, full_name)
    VALUES
        (v_person_cap, v_cong_a, 'João Capitão'),
        (v_person_hlp, v_cong_a, 'Maria Ajudante'),
        (v_person_extra, v_cong_a, 'Carlos Reserva'),
        (v_person_not_in_ev, v_cong_a, 'Pedro Fora do Evento'),
        (v_person_cancelled, v_cong_a, 'Ana Cancelada'),
        (v_person_other_cong, v_cong_b, 'Lucas Outra Congregação');

    INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, category, status)
    VALUES
        (v_ep_cap, v_ev_open, v_person_cap, 'João Capitão', 'ADULT', 'ACTIVE'),
        (v_ep_hlp, v_ev_open, v_person_hlp, 'Maria Ajudante', 'ADULT', 'ACTIVE'),
        (v_ep_extra, v_ev_open, v_person_extra, 'Carlos Reserva', 'ADULT', 'ACTIVE'),
        (v_ep_cancelled, v_ev_open, v_person_cancelled, 'Ana Cancelada', 'ADULT', 'CANCELLED');

    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, created_by)
    VALUES
        (v_asgn_coord, v_cong_a, v_coord_a, 'COORDINATOR', 'SELECTED_EVENTS', v_admin_a),
        (v_asgn_hcap, v_cong_a, v_helper_cap, 'COORDINATOR_HELPER', 'SELECTED_EVENTS', v_admin_a),
        (v_asgn_hhlp, v_cong_a, v_helper_hlp, 'COORDINATOR_HELPER', 'SELECTED_EVENTS', v_admin_a),
        (v_asgn_hnone, v_cong_a, v_helper_none, 'COORDINATOR_HELPER', 'SELECTED_EVENTS', v_admin_a),
        (v_asgn_cap, v_cong_a, v_captain_user, 'BUS_CAPTAIN', 'SELECTED_EVENTS', v_admin_a),
        (v_asgn_ch, v_cong_a, v_cap_helper_user, 'CAPTAIN_HELPER', 'SELECTED_EVENTS', v_admin_a);

    INSERT INTO public.access_assignment_events (assignment_id, event_id)
    VALUES
        (v_asgn_coord, v_ev_open),
        (v_asgn_coord, v_ev_archived),
        (v_asgn_coord, v_ev_completed),
        (v_asgn_hcap, v_ev_open),
        (v_asgn_hhlp, v_ev_open),
        (v_asgn_hnone, v_ev_open),
        (v_asgn_cap, v_ev_open),
        (v_asgn_ch, v_ev_open);

    INSERT INTO public.access_assignment_vehicles (assignment_id, vehicle_id)
    VALUES
        (v_asgn_cap, v_veh_1),
        (v_asgn_ch, v_veh_1);

    INSERT INTO public.access_assignment_permissions (assignment_id, permission, is_granted)
    VALUES
        (v_asgn_hcap, 'designate_captain', true),
        (v_asgn_hhlp, 'designate_helper', true),
        (v_asgn_hnone, 'allocate_passengers', true);
END;
$$;

-- Contagens iniciais de event_staff e access_assignments para validar integridade
CREATE TEMP TABLE _d3_counts AS
SELECT
    (SELECT count(*) FROM public.event_staff) AS staff_before,
    (SELECT count(*) FROM public.access_assignments) AS assign_before;

SET LOCAL ROLE authenticated;

-- 1. Designação válida de Capitão via people.id (Coordenador)
SELECT pg_temp._d3_set_jwt('d3100000-0000-4000-8000-000000000002'::UUID, 'd3-coord-a@example.test');
SELECT ok(
    (
        public.assign_vehicle_staff(
            'd3200000-0000-4000-8000-000000000001'::UUID,
            'd3300000-0000-4000-8000-000000000001'::UUID,
            NULL,
            NULL,
            'd3400000-0000-4000-8000-000000000001'::UUID,
            NULL
        )->>'success'
    )::BOOLEAN = true,
    '1. Coordenador designa Capitão válido via people.id'
);

-- 2. Designação válida de Ajudante via people.id (mantendo Capitão)
SELECT ok(
    (
        public.assign_vehicle_staff(
            'd3200000-0000-4000-8000-000000000001'::UUID,
            'd3300000-0000-4000-8000-000000000001'::UUID,
            NULL,
            NULL,
            'd3400000-0000-4000-8000-000000000001'::UUID,
            'd3400000-0000-4000-8000-000000000002'::UUID
        )->>'access_granted'
    )::BOOLEAN = false,
    '2. Coordenador designa Ajudante válido via people.id com access_granted=false'
);

-- 3. Verifica persistência correta de people.id e nomes no veículo
RESET ROLE;
SELECT ok(
    EXISTS (
        SELECT 1
        FROM public.vehicles
        WHERE id = 'd3300000-0000-4000-8000-000000000001'::UUID
          AND operational_captain_person_id = 'd3400000-0000-4000-8000-000000000001'::UUID
          AND operational_captain_name = 'João Capitão'
          AND operational_helper_person_id = 'd3400000-0000-4000-8000-000000000002'::UUID
          AND operational_helper_name = 'Maria Ajudante'
    ),
    '3. Veículo grava corretamente operational_captain_person_id e operational_helper_person_id (people.id)'
);

SET LOCAL ROLE authenticated;
SELECT pg_temp._d3_set_jwt('d3100000-0000-4000-8000-000000000002'::UUID, 'd3-coord-a@example.test');

-- 4. Passar event_passengers.id no lugar de people.id é rejeitado (não assume equivalência!)
SELECT throws_like(
    $$
    SELECT public.assign_vehicle_staff(
        'd3200000-0000-4000-8000-000000000001'::UUID,
        'd3300000-0000-4000-8000-000000000001'::UUID,
        NULL,
        NULL,
        'd3500000-0000-4000-8000-000000000001'::UUID,
        NULL
    )
    $$,
    '%PERSON_NOT_FOUND%',
    '4. Passar event_passengers.id como p_captain_person_id é rejeitado com PERSON_NOT_FOUND'
);

-- 5. Pessoa inexistente é rejeitada
SELECT throws_like(
    $$
    SELECT public.assign_vehicle_staff(
        'd3200000-0000-4000-8000-000000000001'::UUID,
        'd3300000-0000-4000-8000-000000000001'::UUID,
        NULL,
        NULL,
        'd3999999-0000-4000-8000-000000000099'::UUID,
        NULL
    )
    $$,
    '%PERSON_NOT_FOUND%',
    '5. Pessoa inexistente é rejeitada com PERSON_NOT_FOUND'
);

-- 6. Pessoa de outra congregação é rejeitada
SELECT throws_like(
    $$
    SELECT public.assign_vehicle_staff(
        'd3200000-0000-4000-8000-000000000001'::UUID,
        'd3300000-0000-4000-8000-000000000001'::UUID,
        NULL,
        NULL,
        'd3400000-0000-4000-8000-000000000006'::UUID,
        NULL
    )
    $$,
    '%PERSON_DOES_NOT_BELONG_TO_CONGREGATION%',
    '6. Pessoa de outra congregação é rejeitada'
);

-- 7. Pessoa da mesma congregação mas sem vínculo ao evento é rejeitada
SELECT throws_like(
    $$
    SELECT public.assign_vehicle_staff(
        'd3200000-0000-4000-8000-000000000001'::UUID,
        'd3300000-0000-4000-8000-000000000001'::UUID,
        NULL,
        NULL,
        'd3400000-0000-4000-8000-000000000004'::UUID,
        NULL
    )
    $$,
    '%PERSON_NOT_IN_EVENT%',
    '7. Pessoa fora do evento é rejeitada com PERSON_NOT_IN_EVENT'
);

-- 8. Pessoa inativa/cancelada no evento é rejeitada
SELECT throws_like(
    $$
    SELECT public.assign_vehicle_staff(
        'd3200000-0000-4000-8000-000000000001'::UUID,
        'd3300000-0000-4000-8000-000000000001'::UUID,
        NULL,
        NULL,
        NULL,
        'd3400000-0000-4000-8000-000000000005'::UUID
    )
    $$,
    '%PERSON_INACTIVE_IN_EVENT%',
    '8. Pessoa cancelada no evento é rejeitada com PERSON_INACTIVE_IN_EVENT'
);

-- 9. Mesma pessoa como Capitão e Ajudante no mesmo veículo é rejeitada
SELECT throws_like(
    $$
    SELECT public.assign_vehicle_staff(
        'd3200000-0000-4000-8000-000000000001'::UUID,
        'd3300000-0000-4000-8000-000000000001'::UUID,
        NULL,
        NULL,
        'd3400000-0000-4000-8000-000000000001'::UUID,
        'd3400000-0000-4000-8000-000000000001'::UUID
    )
    $$,
    '%SAME_USER_CANNOT_BE_CAPTAIN_AND_HELPER%',
    '9. Mesma pessoa não pode ser Capitão e Ajudante simultaneamente'
);

-- 10. Veículo inexistente é bloqueado
SELECT throws_like(
    $$
    SELECT public.assign_vehicle_staff(
        'd3200000-0000-4000-8000-000000000001'::UUID,
        'd3999999-0000-4000-8000-000000000088'::UUID,
        NULL,
        NULL,
        'd3400000-0000-4000-8000-000000000001'::UUID,
        NULL
    )
    $$,
    '%VEHICLE_NOT_FOUND%',
    '10. Veículo inexistente é bloqueado com VEHICLE_NOT_FOUND'
);

-- 11. Veículo de outro evento é bloqueado
SELECT throws_like(
    $$
    SELECT public.assign_vehicle_staff(
        'd3200000-0000-4000-8000-000000000001'::UUID,
        'd3300000-0000-4000-8000-000000000003'::UUID,
        NULL,
        NULL,
        'd3400000-0000-4000-8000-000000000001'::UUID,
        NULL
    )
    $$,
    '%VEHICLE_DOES_NOT_BELONG_TO_EVENT%',
    '11. Veículo de outro evento é bloqueado com VEHICLE_DOES_NOT_BELONG_TO_EVENT'
);

-- 12. Veículo inativo é bloqueado
SELECT throws_like(
    $$
    SELECT public.assign_vehicle_staff(
        'd3200000-0000-4000-8000-000000000001'::UUID,
        'd3300000-0000-4000-8000-000000000004'::UUID,
        NULL,
        NULL,
        'd3400000-0000-4000-8000-000000000001'::UUID,
        NULL
    )
    $$,
    '%VEHICLE_INACTIVE%',
    '12. Veículo inativo é bloqueado com VEHICLE_INACTIVE'
);

-- 13. Evento ARCHIVED bloqueia designação
SELECT throws_like(
    $$
    SELECT public.assign_vehicle_staff(
        'd3200000-0000-4000-8000-000000000003'::UUID,
        'd3300000-0000-4000-8000-000000000005'::UUID,
        NULL,
        NULL,
        NULL,
        NULL
    )
    $$,
    '%EVENT_NOT_ACCEPTING_OPERATIONS%',
    '13. Evento ARCHIVED bloqueia designação de equipe'
);

-- 14. Evento COMPLETED bloqueia designação
SELECT throws_like(
    $$
    SELECT public.assign_vehicle_staff(
        'd3200000-0000-4000-8000-000000000004'::UUID,
        'd3300000-0000-4000-8000-000000000006'::UUID,
        NULL,
        NULL,
        NULL,
        NULL
    )
    $$,
    '%EVENT_NOT_ACCEPTING_OPERATIONS%',
    '14. Evento COMPLETED bloqueia designação de equipe'
);

-- 15. Helper só com designate_captain pode alterar capitão (mantendo ajudante)
SELECT pg_temp._d3_set_jwt('d3100000-0000-4000-8000-000000000003'::UUID, 'd3-hcap@example.test');
SELECT ok(
    (
        public.assign_vehicle_staff(
            'd3200000-0000-4000-8000-000000000001'::UUID,
            'd3300000-0000-4000-8000-000000000001'::UUID,
            NULL,
            NULL,
            'd3400000-0000-4000-8000-000000000003'::UUID,
            'd3400000-0000-4000-8000-000000000002'::UUID
        )->>'success'
    )::BOOLEAN = true,
    '15. Helper com designate_captain altera Capitão preservando Ajudante'
);

-- 16. Helper só com designate_captain NÃO pode alterar Ajudante
SELECT throws_like(
    $$
    SELECT public.assign_vehicle_staff(
        'd3200000-0000-4000-8000-000000000001'::UUID,
        'd3300000-0000-4000-8000-000000000001'::UUID,
        NULL,
        NULL,
        'd3400000-0000-4000-8000-000000000003'::UUID,
        NULL
    )
    $$,
    '%PERMISSION_DENIED%',
    '16. Helper somente com designate_captain não pode alterar Ajudante'
);

-- 17. Helper só com designate_helper pode alterar Ajudante (mantendo Capitão)
SELECT pg_temp._d3_set_jwt('d3100000-0000-4000-8000-000000000004'::UUID, 'd3-hhlp@example.test');
SELECT ok(
    (
        public.assign_vehicle_staff(
            'd3200000-0000-4000-8000-000000000001'::UUID,
            'd3300000-0000-4000-8000-000000000001'::UUID,
            NULL,
            NULL,
            'd3400000-0000-4000-8000-000000000003'::UUID,
            'd3400000-0000-4000-8000-000000000001'::UUID
        )->>'success'
    )::BOOLEAN = true,
    '17. Helper com designate_helper altera Ajudante preservando Capitão'
);

-- 18. Helper sem permissão de designação é bloqueado
SELECT pg_temp._d3_set_jwt('d3100000-0000-4000-8000-000000000005'::UUID, 'd3-hnone@example.test');
SELECT throws_like(
    $$
    SELECT public.assign_vehicle_staff(
        'd3200000-0000-4000-8000-000000000001'::UUID,
        'd3300000-0000-4000-8000-000000000001'::UUID,
        NULL,
        NULL,
        NULL,
        NULL
    )
    $$,
    '%PERMISSION_DENIED%',
    '18. Helper sem permissão de designação é bloqueado'
);

-- 19. BUS_CAPTAIN é bloqueado
SELECT pg_temp._d3_set_jwt('d3100000-0000-4000-8000-000000000006'::UUID, 'd3-cap@example.test');
SELECT throws_like(
    $$
    SELECT public.assign_vehicle_staff(
        'd3200000-0000-4000-8000-000000000001'::UUID,
        'd3300000-0000-4000-8000-000000000001'::UUID,
        NULL,
        NULL,
        NULL,
        NULL
    )
    $$,
    '%PERMISSION_DENIED%',
    '19. BUS_CAPTAIN não pode designar equipe de veículo'
);

-- 20. CAPTAIN_HELPER é bloqueado
SELECT pg_temp._d3_set_jwt('d3100000-0000-4000-8000-000000000007'::UUID, 'd3-ch@example.test');
SELECT throws_like(
    $$
    SELECT public.assign_vehicle_staff(
        'd3200000-0000-4000-8000-000000000001'::UUID,
        'd3300000-0000-4000-8000-000000000001'::UUID,
        NULL,
        NULL,
        NULL,
        NULL
    )
    $$,
    '%PERMISSION_DENIED%',
    '20. CAPTAIN_HELPER não pode designar equipe de veículo'
);

-- 21. Admin de outra congregação é bloqueado
SELECT pg_temp._d3_set_jwt('d3100000-0000-4000-8000-000000000008'::UUID, 'd3-admin-b@example.test');
SELECT throws_like(
    $$
    SELECT public.assign_vehicle_staff(
        'd3200000-0000-4000-8000-000000000001'::UUID,
        'd3300000-0000-4000-8000-000000000001'::UUID,
        NULL,
        NULL,
        NULL,
        NULL
    )
    $$,
    '%PERMISSION_DENIED%',
    '21. Admin de outra congregação não pode designar equipe no evento'
);

-- 22. Proteção contra duplicidade entre veículos do evento (troca limpa função anterior no outro veículo)
SELECT pg_temp._d3_set_jwt('d3100000-0000-4000-8000-000000000001'::UUID, 'd3-admin-a@example.test');
-- Estado atual no veh_1: captain = person_extra, helper = person_cap.
-- Agora designa person_cap como CAPITÃO no veh_2 e person_extra como AJUDANTE no veh_2.
SELECT ok(
    (
        public.assign_vehicle_staff(
            'd3200000-0000-4000-8000-000000000001'::UUID,
            'd3300000-0000-4000-8000-000000000002'::UUID,
            NULL,
            NULL,
            'd3400000-0000-4000-8000-000000000001'::UUID,
            'd3400000-0000-4000-8000-000000000003'::UUID
        )->>'success'
    )::BOOLEAN = true,
    '22. Admin designa pessoas em outro veículo do evento limpando funções anteriores conflitantes'
);

RESET ROLE;

-- 23. Veículo 1 ficou limpo (sem duplicidade de capitão/ajudante no mesmo evento)
SELECT ok(
    EXISTS (
        SELECT 1
        FROM public.vehicles
        WHERE id = 'd3300000-0000-4000-8000-000000000001'::UUID
          AND operational_captain_person_id IS NULL
          AND operational_helper_person_id IS NULL
    ),
    '23. Designações anteriores conflitantes foram limpas do veículo 1'
);

-- 24. Nenhuma linha criada em event_staff nem access_assignments
SELECT ok(
    (SELECT count(*) FROM public.event_staff) = (SELECT staff_before FROM _d3_counts)
    AND (SELECT count(*) FROM public.access_assignments) = (SELECT assign_before FROM _d3_counts),
    '24. Designação operacional não altera event_staff nem access_assignments'
);

-- 25. Auditoria registrada em audit_logs
SELECT ok(
    (
        SELECT count(*)
        FROM public.audit_logs
        WHERE event_id = 'd3200000-0000-4000-8000-000000000001'::UUID
          AND action = 'ASSIGN_VEHICLE_OPERATIONAL_STAFF'
          AND (after_data->>'access_granted')::BOOLEAN = false
    ) >= 4,
    '25. Auditoria ASSIGN_VEHICLE_OPERATIONAL_STAFF registrada com access_granted=false'
);

-- 26. Índices únicos parciais e constraint estrutural presentes
SELECT ok(
    EXISTS (
        SELECT 1 FROM pg_indexes
        WHERE schemaname = 'public' AND indexname = 'uq_vehicles_event_operational_captain'
    )
    AND EXISTS (
        SELECT 1 FROM pg_indexes
        WHERE schemaname = 'public' AND indexname = 'uq_vehicles_event_operational_helper'
    )
    AND EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conname = 'chk_vehicles_captain_not_same_as_helper'
    ),
    '26. Garantias estruturais contra duplicidade e conflito de papéis existem no schema'
);

SELECT * FROM finish();
ROLLBACK;
