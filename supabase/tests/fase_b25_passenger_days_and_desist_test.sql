-- =====================================================================
-- Fase B.2.5: Testes pgTAP — Alinhamento de permissões e integridade
-- operacional em public.replace_passenger_days e public.mark_passenger_desisted.
-- NÃO executar em produção; rodar apenas no PostgreSQL local.
-- =====================================================================

BEGIN;

SELECT plan(28);

CREATE TEMP TABLE _b25_ids (k TEXT PRIMARY KEY, v UUID NOT NULL);
GRANT ALL ON TABLE _b25_ids TO authenticated;

DO $$
DECLARE
    v_admin           UUID := gen_random_uuid();
    v_coord           UUID := gen_random_uuid();
    v_helper_edit     UUID := gen_random_uuid();
    v_helper_alloc    UUID := gen_random_uuid();
    v_helper_no_perm  UUID := gen_random_uuid();
    v_captain_v1      UUID := gen_random_uuid();
    v_cap_helper_v1   UUID := gen_random_uuid();
    v_cap_helper_off  UUID := gen_random_uuid();
    v_outsider        UUID := gen_random_uuid();

    v_cong            UUID := gen_random_uuid();
    v_event_a         UUID := gen_random_uuid();
    v_event_b         UUID := gen_random_uuid();

    v_day_a1          UUID := gen_random_uuid();
    v_day_a2          UUID := gen_random_uuid();
    v_day_a3          UUID := gen_random_uuid();
    v_day_b1          UUID := gen_random_uuid();

    v_veh_a1          UUID := gen_random_uuid();
    v_veh_a2          UUID := gen_random_uuid();
    v_veh_b1          UUID := gen_random_uuid();

    v_assign_coord    UUID := gen_random_uuid();
    v_assign_edit     UUID := gen_random_uuid();
    v_assign_alloc    UUID := gen_random_uuid();
    v_assign_noperm   UUID := gen_random_uuid();
    v_assign_cap      UUID := gen_random_uuid();
    v_assign_cap_h    UUID := gen_random_uuid();
    v_assign_cap_hoff UUID := gen_random_uuid();

    v_person_adult1   UUID := gen_random_uuid();
    v_person_adult2   UUID := gen_random_uuid();
    v_person_colo     UUID := gen_random_uuid();
    v_person_colo_bad UUID := gen_random_uuid();
    v_person_cancel   UUID := gen_random_uuid();
    v_person_orphan   UUID := gen_random_uuid();
    v_person_evb      UUID := gen_random_uuid();
    v_person_des1     UUID := gen_random_uuid();
    v_person_des2     UUID := gen_random_uuid();
    v_person_des3     UUID := gen_random_uuid();
    v_person_des4     UUID := gen_random_uuid();
    v_person_des_bad  UUID := gen_random_uuid();

    v_pass_family     UUID := gen_random_uuid();
    v_pass_bad        UUID := gen_random_uuid();
    v_pass_evb        UUID := gen_random_uuid();
    v_pass_des        UUID := gen_random_uuid();

    v_pax_adult1      UUID := gen_random_uuid();
    v_pax_adult2      UUID := gen_random_uuid();
    v_pax_colo        UUID := gen_random_uuid();
    v_pax_colo_bad    UUID := gen_random_uuid();
    v_pax_cancel      UUID := gen_random_uuid();
    v_pax_orphan      UUID := gen_random_uuid();
    v_pax_evb         UUID := gen_random_uuid();
    v_pax_des1        UUID := gen_random_uuid();
    v_pax_des2        UUID := gen_random_uuid();
    v_pax_des3        UUID := gen_random_uuid();
    v_pax_des4        UUID := gen_random_uuid();
    v_pax_des_bad     UUID := gen_random_uuid();

    v_pd_adult1_d1    UUID := gen_random_uuid();
    v_pd_adult1_d2    UUID := gen_random_uuid();
    v_pd_adult2_d1    UUID := gen_random_uuid();
    v_pd_adult2_d2    UUID := gen_random_uuid();
    v_pd_des1_d1      UUID := gen_random_uuid();
    v_pd_des1_d2      UUID := gen_random_uuid();
    v_pd_des2_d1      UUID := gen_random_uuid();
    v_pd_des3_d1      UUID := gen_random_uuid();
    v_pd_des4_d1      UUID := gen_random_uuid();
    v_pd_des_bad_d1   UUID := gen_random_uuid();

    v_alloc_a1_d1     UUID := gen_random_uuid();
    v_alloc_a2_d1     UUID := gen_random_uuid();
    v_alloc_des_coord UUID := gen_random_uuid();
    v_alloc_des_d2    UUID := gen_random_uuid();
    v_alloc_des_alloc UUID := gen_random_uuid();
    v_alloc_des_v1_c  UUID := gen_random_uuid();
    v_alloc_des_v1_h  UUID := gen_random_uuid();
    v_alloc_des_v2    UUID := gen_random_uuid();
    v_alloc_mismatch  UUID := gen_random_uuid();

    v_payment_des     UUID := gen_random_uuid();
BEGIN
    -- Usuários auth + profiles
    INSERT INTO auth.users (id, email, encrypted_password, email_confirmed_at, created_at, updated_at, raw_app_meta_data, raw_user_meta_data, aud, role)
    VALUES
        (v_admin,          'b25.admin@sct.test',          'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_coord,          'b25.coord@sct.test',          'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_helper_edit,    'b25.helper.edit@sct.test',    'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_helper_alloc,   'b25.helper.alloc@sct.test',   'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_helper_no_perm, 'b25.helper.noperm@sct.test',  'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_captain_v1,     'b25.captain.v1@sct.test',     'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_cap_helper_v1,  'b25.caphelper.v1@sct.test',   'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_cap_helper_off, 'b25.caphelper.off@sct.test',  'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_outsider,       'b25.outsider@sct.test',       'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated');

    INSERT INTO public.profiles (id, email, full_name) VALUES
        (v_admin,          'b25.admin@sct.test',          'Admin B25'),
        (v_coord,          'b25.coord@sct.test',          'Coordenador B25'),
        (v_helper_edit,    'b25.helper.edit@sct.test',    'Ajudante Edit B25'),
        (v_helper_alloc,   'b25.helper.alloc@sct.test',   'Ajudante Alloc B25'),
        (v_helper_no_perm, 'b25.helper.noperm@sct.test',  'Ajudante Sem Perm B25'),
        (v_captain_v1,     'b25.captain.v1@sct.test',     'Capitao V1 B25'),
        (v_cap_helper_v1,  'b25.caphelper.v1@sct.test',   'Ajudante Cap V1 B25'),
        (v_cap_helper_off, 'b25.caphelper.off@sct.test',  'Ajudante Cap Off B25'),
        (v_outsider,       'b25.outsider@sct.test',       'Outsider B25')
    ON CONFLICT (id) DO UPDATE SET full_name = EXCLUDED.full_name;

    -- Congregação e membros
    INSERT INTO public.congregations (id, name, city, state)
    VALUES (v_cong, 'Congregacao B25', 'Curitiba', 'PR');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status) VALUES
        (v_cong, v_admin,          'ADMIN',  'ACTIVE'),
        (v_cong, v_coord,          'MEMBER', 'ACTIVE'),
        (v_cong, v_helper_edit,    'MEMBER', 'ACTIVE'),
        (v_cong, v_helper_alloc,   'MEMBER', 'ACTIVE'),
        (v_cong, v_helper_no_perm, 'MEMBER', 'ACTIVE'),
        (v_cong, v_captain_v1,     'MEMBER', 'ACTIVE'),
        (v_cong, v_cap_helper_v1,  'MEMBER', 'ACTIVE'),
        (v_cong, v_cap_helper_off, 'MEMBER', 'ACTIVE'),
        (v_cong, v_outsider,       'MEMBER', 'ACTIVE');

    -- Eventos A e B
    INSERT INTO public.events (
        id, congregation_id, theme, type, start_date, end_date,
        daily_fare_cents, minimum_paying_age, status, created_by
    ) VALUES
        (v_event_a, v_cong, 'Congresso A B25', 'CIRCUIT_ASSEMBLY', DATE '2026-12-11', DATE '2026-12-13', 3000, 5, 'OPEN', v_admin),
        (v_event_b, v_cong, 'Assembleia B B25', 'CIRCUIT_ASSEMBLY', DATE '2026-12-20', DATE '2026-12-20', 3000, 5, 'OPEN', v_admin);

    INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order) VALUES
        (v_day_a1, v_event_a, DATE '2026-12-11', 'Sexta',   1),
        (v_day_a2, v_event_a, DATE '2026-12-12', 'Sábado',  2),
        (v_day_a3, v_event_a, DATE '2026-12-13', 'Domingo', 3),
        (v_day_b1, v_event_b, DATE '2026-12-20', 'Domingo B', 1);

    INSERT INTO public.vehicles (id, event_id, type, name, physical_capacity, local_capacity, created_by) VALUES
        (v_veh_a1, v_event_a, 'BUS', 'Ônibus A1', 44, 40, v_admin),
        (v_veh_a2, v_event_a, 'BUS', 'Ônibus A2', 44, 40, v_admin),
        (v_veh_b1, v_event_b, 'BUS', 'Ônibus B1', 44, 40, v_admin);

    -- Atribuições canônicas no Evento A (access_assignments)
    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, check_in_authorized, check_out_authorized, created_by) VALUES
        (v_assign_coord,    v_cong, v_coord,          'COORDINATOR',        'SPECIFIC_EVENT', false, false, v_admin),
        (v_assign_edit,     v_cong, v_helper_edit,    'COORDINATOR_HELPER', 'SPECIFIC_EVENT', false, false, v_admin),
        (v_assign_alloc,    v_cong, v_helper_alloc,   'COORDINATOR_HELPER', 'SPECIFIC_EVENT', false, false, v_admin),
        (v_assign_noperm,   v_cong, v_helper_no_perm, 'COORDINATOR_HELPER', 'SPECIFIC_EVENT', false, false, v_admin),
        (v_assign_cap,      v_cong, v_captain_v1,     'BUS_CAPTAIN',        'SPECIFIC_EVENT', false, false, v_admin),
        (v_assign_cap_h,    v_cong, v_cap_helper_v1,  'CAPTAIN_HELPER',     'SPECIFIC_EVENT', true,  false, v_admin),
        (v_assign_cap_hoff, v_cong, v_cap_helper_off, 'CAPTAIN_HELPER',     'SPECIFIC_EVENT', false, false, v_admin);

    INSERT INTO public.access_assignment_events (assignment_id, event_id) VALUES
        (v_assign_coord,    v_event_a),
        (v_assign_edit,     v_event_a),
        (v_assign_alloc,    v_event_a),
        (v_assign_noperm,   v_event_a),
        (v_assign_cap,      v_event_a),
        (v_assign_cap_h,    v_event_a),
        (v_assign_cap_hoff, v_event_a);

    INSERT INTO public.access_assignment_permissions (assignment_id, permission, is_granted) VALUES
        (v_assign_edit,   'edit_passages',       true),
        (v_assign_alloc,  'allocate_passengers', true),
        (v_assign_noperm, 'perform_checkin',     true),
        (v_assign_noperm, 'manage_passengers',   true),
        (v_assign_noperm, 'edit_passenger_list', true);

    INSERT INTO public.access_assignment_vehicles (assignment_id, vehicle_id) VALUES
        (v_assign_cap,      v_veh_a1),
        (v_assign_cap_h,    v_veh_a1),
        (v_assign_cap_hoff, v_veh_a1);

    -- Pessoas
    INSERT INTO public.people (id, congregation_id, full_name, normalized_name) VALUES
        (v_person_adult1,   v_cong, 'Adulto Responsavel B25', public.normalize_text('Adulto Responsavel B25')),
        (v_person_adult2,   v_cong, 'Adulto Alocado B25',     public.normalize_text('Adulto Alocado B25')),
        (v_person_colo,     v_cong, 'Colo Valido B25',        public.normalize_text('Colo Valido B25')),
        (v_person_colo_bad, v_cong, 'Colo Sem Resp B25',      public.normalize_text('Colo Sem Resp B25')),
        (v_person_cancel,   v_cong, 'Cancelado B25',          public.normalize_text('Cancelado B25')),
        (v_person_orphan,   v_cong, 'Orfao Sem Passagem B25', public.normalize_text('Orfao Sem Passagem B25')),
        (v_person_evb,      v_cong, 'Passageiro Evento B',    public.normalize_text('Passageiro Evento B')),
        (v_person_des1,     v_cong, 'Desist Coord B25',       public.normalize_text('Desist Coord B25')),
        (v_person_des2,     v_cong, 'Desist Alloc B25',       public.normalize_text('Desist Alloc B25')),
        (v_person_des3,     v_cong, 'Desist Cap V1 B25',      public.normalize_text('Desist Cap V1 B25')),
        (v_person_des4,     v_cong, 'Desist CapH V1 B25',     public.normalize_text('Desist CapH V1 B25')),
        (v_person_des_bad,  v_cong, 'Desist Mismatch B25',    public.normalize_text('Desist Mismatch B25'));

    -- Passagens
    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by) VALUES
        (v_pass_family, v_event_a, v_person_adult1,   'Adulto Responsavel B25', 'ACTIVE', v_admin),
        (v_pass_bad,    v_event_a, v_person_colo_bad, 'Colo Sem Resp B25',      'ACTIVE', v_admin),
        (v_pass_evb,    v_event_b, v_person_evb,      'Passageiro Evento B',    'ACTIVE', v_admin),
        (v_pass_des,    v_event_a, v_person_des1,     'Desist Coord B25',       'ACTIVE', v_admin);

    -- Passageiros
    INSERT INTO public.event_passengers (
        id, event_id, person_id, full_name_snapshot, birth_date_snapshot, category, responsible_passenger_id, status
    ) VALUES
        (v_pax_adult1,   v_event_a, v_person_adult1,   'Adulto Responsavel B25', DATE '1990-01-01', 'ADULT', NULL,         'ACTIVE'),
        (v_pax_adult2,   v_event_a, v_person_adult2,   'Adulto Alocado B25',     DATE '1992-01-01', 'ADULT', NULL,         'ACTIVE'),
        (v_pax_colo,     v_event_a, v_person_colo,     'Colo Valido B25',        DATE '2024-05-01', 'COLO',  v_pax_adult1, 'ACTIVE'),
        (v_pax_colo_bad, v_event_a, v_person_colo_bad, 'Colo Sem Resp B25',      DATE '2024-06-01', 'COLO',  NULL,         'ACTIVE'),
        (v_pax_cancel,   v_event_a, v_person_cancel,   'Cancelado B25',          DATE '1991-01-01', 'ADULT', NULL,         'CANCELLED'),
        (v_pax_orphan,   v_event_a, v_person_orphan,   'Orfao Sem Passagem B25', DATE '1993-01-01', 'ADULT', NULL,         'ACTIVE'),
        (v_pax_evb,      v_event_b, v_person_evb,      'Passageiro Evento B',    DATE '1989-01-01', 'ADULT', NULL,         'ACTIVE'),
        (v_pax_des1,     v_event_a, v_person_des1,     'Desist Coord B25',       DATE '1988-01-01', 'ADULT', NULL,         'ACTIVE'),
        (v_pax_des2,     v_event_a, v_person_des2,     'Desist Alloc B25',       DATE '1987-01-01', 'ADULT', NULL,         'ACTIVE'),
        (v_pax_des3,     v_event_a, v_person_des3,     'Desist Cap V1 B25',      DATE '1986-01-01', 'ADULT', NULL,         'ACTIVE'),
        (v_pax_des4,     v_event_a, v_person_des4,     'Desist CapH V1 B25',     DATE '1985-01-01', 'ADULT', NULL,         'ACTIVE'),
        (v_pax_des_bad,  v_event_a, v_person_des_bad,  'Desist Mismatch B25',    DATE '1984-01-01', 'ADULT', NULL,         'ACTIVE');

    INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES
        (v_pass_family, v_pax_adult1),
        (v_pass_family, v_pax_adult2),
        (v_pass_family, v_pax_colo),
        (v_pass_bad,    v_pax_colo_bad),
        (v_pass_bad,    v_pax_cancel),
        (v_pass_evb,    v_pax_evb),
        (v_pass_des,    v_pax_des1),
        (v_pass_des,    v_pax_des2),
        (v_pass_des,    v_pax_des3),
        (v_pass_des,    v_pax_des4),
        (v_pass_des,    v_pax_des_bad);

    -- Dias iniciais
    INSERT INTO public.passenger_days (id, event_passenger_id, event_day_id) VALUES
        (v_pd_adult1_d1,  v_pax_adult1,   v_day_a1),
        (v_pd_adult1_d2,  v_pax_adult1,   v_day_a2),
        (v_pd_adult2_d1,  v_pax_adult2,   v_day_a1),
        (v_pd_adult2_d2,  v_pax_adult2,   v_day_a2),
        (gen_random_uuid(), v_pax_colo,   v_day_a1),
        (gen_random_uuid(), v_pax_colo_bad, v_day_a1),
        (gen_random_uuid(), v_pax_cancel, v_day_a1),
        (gen_random_uuid(), v_pax_orphan, v_day_a1),
        (gen_random_uuid(), v_pax_evb,    v_day_b1),
        (v_pd_des1_d1,    v_pax_des1,     v_day_a1),
        (v_pd_des1_d2,    v_pax_des1,     v_day_a2),
        (v_pd_des2_d1,    v_pax_des2,     v_day_a1),
        (v_pd_des3_d1,    v_pax_des3,     v_day_a1),
        (v_pd_des4_d1,    v_pax_des4,     v_day_a1),
        (v_pd_des_bad_d1, v_pax_des_bad,  v_day_a1);

    -- Alocações para testes de histórico em replace_passenger_days
    INSERT INTO public.passenger_allocations (id, passenger_day_id, vehicle_id, position, status, assigned_by) VALUES
        (v_alloc_a1_d1, v_pd_adult1_d1, v_veh_a1, 1, 'ACTIVE', v_admin),
        (v_alloc_a2_d1, v_pd_adult2_d1, v_veh_a1, 2, 'ACTIVE', v_admin);

    -- Check-in no dia 1 de adult2
    INSERT INTO public.check_ins (event_day_id, passenger_allocation_id, passenger_id, vehicle_id, trip_direction, performed_by)
    VALUES (v_day_a1, v_alloc_a2_d1, v_pax_adult2, v_veh_a1, 'OUTBOUND', v_admin);

    -- Alocações para testes de mark_passenger_desisted
    INSERT INTO public.passenger_allocations (id, passenger_day_id, vehicle_id, position, status, assigned_by) VALUES
        (v_alloc_des_coord, v_pd_des1_d1,    v_veh_a1, 10, 'ACTIVE', v_admin),
        (v_alloc_des_d2,    v_pd_des1_d2,    v_veh_a1, 11, 'ACTIVE', v_admin),
        (v_alloc_des_alloc, v_pd_des2_d1,    v_veh_a2, 12, 'ACTIVE', v_admin),
        (v_alloc_des_v1_c,  v_pd_des3_d1,    v_veh_a1, 13, 'ACTIVE', v_admin),
        (v_alloc_des_v1_h,  v_pd_des4_d1,    v_veh_a1, 14, 'ACTIVE', v_admin),
        (v_alloc_des_v2,    v_pd_des_bad_d1, v_veh_a2, 15, 'ACTIVE', v_admin);

    -- Check-in de ida (OUTBOUND) na alocação de des1 no dia 1 (para validar preservação de ida/volta)
    INSERT INTO public.check_ins (event_day_id, passenger_allocation_id, passenger_id, vehicle_id, trip_direction, performed_by)
    VALUES (v_day_a1, v_alloc_des_coord, v_pax_des1, v_veh_a1, 'OUTBOUND', v_admin);

    -- Pagamento vinculado à passagem v_pass_des (para validar preservação financeira)
    INSERT INTO public.payments (id, passage_id, amount_cents, payment_method, paid_at, registered_by)
    VALUES (v_payment_des, v_pass_des, 6000, 'PIX', now(), v_admin);

    -- Alocação propositalmente inconsistente (passageiro do Evento A alocado no veículo do Evento B)
    -- para validar a guarda defensiva de mark_passenger_desisted contra eventuais registros legados;
    -- desde E.1A a trigger de integridade bloqueia novos inserts inconsistentes.
    ALTER TABLE public.passenger_allocations DISABLE TRIGGER trg_passenger_allocations_validate_integrity;
    INSERT INTO public.passenger_allocations (id, passenger_day_id, vehicle_id, position, status, assigned_by)
    VALUES (v_alloc_mismatch, v_pd_adult2_d2, v_veh_b1, 99, 'ACTIVE', v_admin);
    ALTER TABLE public.passenger_allocations ENABLE TRIGGER trg_passenger_allocations_validate_integrity;

    INSERT INTO _b25_ids (k, v) VALUES
        ('admin',           v_admin),
        ('coord',           v_coord),
        ('helper_edit',     v_helper_edit),
        ('helper_alloc',    v_helper_alloc),
        ('helper_no_perm',  v_helper_no_perm),
        ('captain_v1',      v_captain_v1),
        ('cap_helper_v1',   v_cap_helper_v1),
        ('cap_helper_off',  v_cap_helper_off),
        ('outsider',        v_outsider),
        ('event_a',         v_event_a),
        ('event_b',         v_event_b),
        ('day_a1',          v_day_a1),
        ('day_a2',          v_day_a2),
        ('day_a3',          v_day_a3),
        ('day_b1',          v_day_b1),
        ('veh_a1',          v_veh_a1),
        ('veh_a2',          v_veh_a2),
        ('pass_family',     v_pass_family),
        ('pass_des',        v_pass_des),
        ('pax_adult1',      v_pax_adult1),
        ('pax_adult2',      v_pax_adult2),
        ('pax_colo',        v_pax_colo),
        ('pax_colo_bad',    v_pax_colo_bad),
        ('pax_cancel',      v_pax_cancel),
        ('pax_orphan',      v_pax_orphan),
        ('pax_evb',         v_pax_evb),
        ('pax_des1',        v_pax_des1),
        ('alloc_des_coord', v_alloc_des_coord),
        ('alloc_des_d2',    v_alloc_des_d2),
        ('alloc_des_alloc', v_alloc_des_alloc),
        ('alloc_des_v1_c',  v_alloc_des_v1_c),
        ('alloc_des_v1_h',  v_alloc_des_v1_h),
        ('alloc_des_v2',    v_alloc_des_v2),
        ('alloc_mismatch',  v_alloc_mismatch),
        ('payment_des',     v_payment_des);
END;
$$;

-- Helper local de impersonação JWT
CREATE OR REPLACE FUNCTION pg_temp._as_user(p_key TEXT) RETURNS VOID
LANGUAGE plpgsql AS $$
DECLARE
    v_uid UUID;
BEGIN
    SELECT v INTO v_uid FROM _b25_ids WHERE k = p_key;
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_uid::text, 'role', 'authenticated')::text, true);
    PERFORM set_config('request.jwt.claim.sub', v_uid::text, true);
END;
$$;

-- =====================================================================
-- PARTE 1: public.replace_passenger_days
-- =====================================================================

-- Teste 1: Usuário com permissão canônica 'edit_passages' substitui dias preservando expected_total
SET LOCAL ROLE authenticated;
SELECT pg_temp._as_user('helper_edit');
SELECT is(
    (
        SELECT (public.replace_passenger_days(
            (SELECT v FROM _b25_ids WHERE k = 'pax_adult1'),
            ARRAY[
                (SELECT v FROM _b25_ids WHERE k = 'day_a1'),
                (SELECT v FROM _b25_ids WHERE k = 'day_a2'),
                (SELECT v FROM _b25_ids WHERE k = 'day_a3')
            ]
        )->>'success')::boolean
    ),
    true,
    'replace_passenger_days: usuário com permissão canônica edit_passages substitui dias com sucesso'
);

-- Teste 2: Usuário sem permissão (incluindo helper com apenas manage_passengers legado) é bloqueado
SELECT pg_temp._as_user('helper_no_perm');
SELECT throws_ok(
    $$
    SELECT public.replace_passenger_days(
        (SELECT v FROM _b25_ids WHERE k = 'pax_adult1'),
        ARRAY[(SELECT v FROM _b25_ids WHERE k = 'day_a1'), (SELECT v FROM _b25_ids WHERE k = 'day_a2')]
    )
    $$,
    'P0001',
    'PERMISSION_DENIED',
    'replace_passenger_days: rejeita usuário sem edit_passages mesmo com manage_passengers legado'
);

-- Teste 3: Passageiro de outro evento é bloqueado para usuário autorizado apenas no Evento A
SELECT pg_temp._as_user('helper_edit');
SELECT throws_ok(
    $$
    SELECT public.replace_passenger_days(
        (SELECT v FROM _b25_ids WHERE k = 'pax_evb'),
        ARRAY[(SELECT v FROM _b25_ids WHERE k = 'day_b1')]
    )
    $$,
    'P0001',
    'PERMISSION_DENIED',
    'replace_passenger_days: rejeita alteração de passageiro de outro evento'
);

-- Teste 4: Dia de outro evento é bloqueado
SELECT pg_temp._as_user('helper_edit');
SELECT throws_ok(
    $$
    SELECT public.replace_passenger_days(
        (SELECT v FROM _b25_ids WHERE k = 'pax_adult1'),
        ARRAY[(SELECT v FROM _b25_ids WHERE k = 'day_a1'), (SELECT v FROM _b25_ids WHERE k = 'day_b1')]
    )
    $$,
    'P0001',
    'INVALID_EVENT_DAYS',
    'replace_passenger_days: rejeita dia pertencente a outro evento'
);

-- Teste 5: Lista vazia de dias é bloqueada (impede deixar passageiro sem dias)
SELECT pg_temp._as_user('helper_edit');
SELECT throws_ok(
    $$
    SELECT public.replace_passenger_days(
        (SELECT v FROM _b25_ids WHERE k = 'pax_adult1'),
        ARRAY[]::uuid[]
    )
    $$,
    'P0001',
    'DAY_IDS_EMPTY',
    'replace_passenger_days: rejeita remoção total dos dias do passageiro'
);

-- Teste 6: Remoção de dia com alocação existente é bloqueada
SELECT pg_temp._as_user('helper_edit');
SELECT throws_ok(
    $$
    SELECT public.replace_passenger_days(
        (SELECT v FROM _b25_ids WHERE k = 'pax_adult1'),
        ARRAY[(SELECT v FROM _b25_ids WHERE k = 'day_a2')]
    )
    $$,
    'P0001',
    'PASSENGER_HAS_OPERATIONAL_HISTORY_ON_REMOVED_DAY',
    'replace_passenger_days: bloqueia remoção de dia com alocação existente'
);

-- R6.12: leitura local da fixture antes da rejeição; a RPC continua autenticada.
RESET ROLE;
CREATE TEMP VIEW _r612_b25_state AS
SELECT jsonb_build_object(
    'days', (SELECT coalesce(jsonb_agg(to_jsonb(pd) ORDER BY pd.id), '[]'::jsonb)
             FROM public.passenger_days pd
             WHERE pd.event_passenger_id = (SELECT v FROM _b25_ids WHERE k = 'pax_adult2')),
    'allocations', (SELECT coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.id), '[]'::jsonb)
                     FROM public.passenger_allocations a
                     JOIN public.passenger_days pd ON pd.id = a.passenger_day_id
                     WHERE pd.event_passenger_id = (SELECT v FROM _b25_ids WHERE k = 'pax_adult2')),
    'checkins', (SELECT coalesce(jsonb_agg(to_jsonb(c) ORDER BY c.id), '[]'::jsonb)
                 FROM public.check_ins c
                 JOIN public.passenger_allocations a ON a.id = c.passenger_allocation_id
                 JOIN public.passenger_days pd ON pd.id = a.passenger_day_id
                 WHERE pd.event_passenger_id = (SELECT v FROM _b25_ids WHERE k = 'pax_adult2')),
    'finance', (SELECT to_jsonb(f) FROM public.passage_financial_summary f
                WHERE f.passage_id = (SELECT v FROM _b25_ids WHERE k = 'pass_family'))
) AS snapshot;
CREATE TEMP TABLE _r612_b25_before AS SELECT snapshot FROM _r612_b25_state;
SET LOCAL ROLE authenticated;
-- Teste 7: Remoção de dia com check-in existente é bloqueada
SELECT pg_temp._as_user('helper_edit');
SELECT throws_ok(
    $$
    SELECT public.replace_passenger_days(
        (SELECT v FROM _b25_ids WHERE k = 'pax_adult2'),
        ARRAY[(SELECT v FROM _b25_ids WHERE k = 'day_a2')]
    )
    $$,
    'P0001',
    'PASSENGER_HAS_OPERATIONAL_HISTORY_ON_REMOVED_DAY',
    'replace_passenger_days: bloqueia remoção de dia com check-in existente'
);
RESET ROLE;
SELECT ok(
    (SELECT jsonb_array_length(b.snapshot->'days') = 2
        -- A fixture has two historical allocation rows for this passenger.
        AND jsonb_array_length(b.snapshot->'allocations') = 2
        AND jsonb_array_length(b.snapshot->'checkins') = 1
        AND jsonb_typeof(b.snapshot->'finance') = 'object'
        AND b.snapshot = s.snapshot
     FROM _r612_b25_before b CROSS JOIN _r612_b25_state s),
    'R612_B25_ROLLBACK: rejected day removal preserves exact days, allocations, check-ins and finance'
);
SET LOCAL ROLE authenticated;

-- Teste 8: COLO com responsável cobrindo todos os dias (day_a1 e day_a2) é aceito
SELECT pg_temp._as_user('helper_edit');
SELECT is(
    (
        SELECT (public.replace_passenger_days(
            (SELECT v FROM _b25_ids WHERE k = 'pax_colo'),
            ARRAY[
                (SELECT v FROM _b25_ids WHERE k = 'day_a1'),
                (SELECT v FROM _b25_ids WHERE k = 'day_a2')
            ]
        )->>'success')::boolean
    ),
    true,
    'replace_passenger_days: aceita alteração de dias do COLO quando responsável cobre todos os dias'
);

-- Teste 9: Primeiro reduzimos o responsável para day_a1 + day_a2 (day_a3 removido sem alocação)
-- e tentamos adicionar day_a3 ao COLO -> rejeitado porque responsável não cobre day_a3
SELECT pg_temp._as_user('helper_edit');
SELECT lives_ok(
    $$
    SELECT public.replace_passenger_days(
        (SELECT v FROM _b25_ids WHERE k = 'pax_adult1'),
        ARRAY[(SELECT v FROM _b25_ids WHERE k = 'day_a1'), (SELECT v FROM _b25_ids WHERE k = 'day_a2')]
    )
    $$,
    'replace_passenger_days: responsável pode remover dia extra não usado pelo COLO'
);

SELECT throws_ok(
    $$
    SELECT public.replace_passenger_days(
        (SELECT v FROM _b25_ids WHERE k = 'pax_colo'),
        ARRAY[
            (SELECT v FROM _b25_ids WHERE k = 'day_a1'),
            (SELECT v FROM _b25_ids WHERE k = 'day_a2'),
            (SELECT v FROM _b25_ids WHERE k = 'day_a3')
        ]
    )
    $$,
    'P0001',
    'RESPONSIBLE_MISSING_COLO_DAYS',
    'replace_passenger_days: bloqueia COLO quando responsável não cobre um dos dias'
);

-- Teste 11: Alteração dos dias do responsável que prejudique COLO dependente (remover day_a2)
SELECT pg_temp._as_user('helper_edit');
SELECT throws_ok(
    $$
    SELECT public.replace_passenger_days(
        (SELECT v FROM _b25_ids WHERE k = 'pax_adult1'),
        ARRAY[(SELECT v FROM _b25_ids WHERE k = 'day_a1')]
    )
    $$,
    'P0001',
    'RESPONSIBLE_MISSING_COLO_DAYS',
    'replace_passenger_days: bloqueia remoção de dia do responsável usado por COLO dependente'
);

-- Teste 12: Estado inconsistente — COLO sem responsável é rejeitado com erro explícito
SELECT pg_temp._as_user('helper_edit');
SELECT throws_ok(
    $$
    SELECT public.replace_passenger_days(
        (SELECT v FROM _b25_ids WHERE k = 'pax_colo_bad'),
        ARRAY[(SELECT v FROM _b25_ids WHERE k = 'day_a1')]
    )
    $$,
    'P0001',
    'COLO_REQUIRES_RESPONSIBLE',
    'replace_passenger_days: rejeita COLO em estado inconsistente sem responsável'
);

-- Teste 13: Estado inconsistente — passageiro cancelado ou órfão sem passagem ativa
SELECT pg_temp._as_user('helper_edit');
SELECT throws_ok(
    $$
    SELECT public.replace_passenger_days(
        (SELECT v FROM _b25_ids WHERE k = 'pax_cancel'),
        ARRAY[(SELECT v FROM _b25_ids WHERE k = 'day_a1')]
    )
    $$,
    'P0001',
    'PASSENGER_INACTIVE',
    'replace_passenger_days: rejeita passageiro cancelado'
);

SELECT throws_ok(
    $$
    SELECT public.replace_passenger_days(
        (SELECT v FROM _b25_ids WHERE k = 'pax_orphan'),
        ARRAY[(SELECT v FROM _b25_ids WHERE k = 'day_a1')]
    )
    $$,
    'P0001',
    'PASSAGE_NOT_FOUND',
    'replace_passenger_days: rejeita passageiro órfão sem passagem ativa'
);

-- =====================================================================
-- PARTE 2: public.mark_passenger_desisted
-- =====================================================================

-- Teste 15: Coordenador autorizado registra desistência
SELECT pg_temp._as_user('coord');
SELECT is(
    (
        SELECT (public.mark_passenger_desisted(
            (SELECT v FROM _b25_ids WHERE k = 'alloc_des_coord'),
            'Imprevisto familiar'
        )->>'success')::boolean
    ),
    true,
    'mark_passenger_desisted: coordenador autorizado registra desistência com sucesso'
);

-- Teste 16: Ajudante do Coordenador com permissão canônica 'allocate_passengers' registra desistência
SELECT pg_temp._as_user('helper_alloc');
SELECT is(
    (
        SELECT (public.mark_passenger_desisted(
            (SELECT v FROM _b25_ids WHERE k = 'alloc_des_alloc'),
            'Remanejamento'
        )->>'success')::boolean
    ),
    true,
    'mark_passenger_desisted: ajudante do coordenador com allocate_passengers registra desistência'
);

-- Teste 17: Usuário sem permissão (e helper com apenas edit_passenger_list legado / perform_checkin) bloqueado
SELECT pg_temp._as_user('helper_no_perm');
SELECT throws_ok(
    $$
    SELECT public.mark_passenger_desisted(
        (SELECT v FROM _b25_ids WHERE k = 'alloc_des_v2'),
        'Tentativa legado'
    )
    $$,
    'P0001',
    'PERMISSION_DENIED',
    'mark_passenger_desisted: rejeita helper sem allocate_passengers mesmo com edit_passenger_list legado'
);

SELECT pg_temp._as_user('outsider');
SELECT throws_ok(
    $$
    SELECT public.mark_passenger_desisted(
        (SELECT v FROM _b25_ids WHERE k = 'alloc_des_v2'),
        'Tentativa sem permissão'
    )
    $$,
    'P0001',
    'PERMISSION_DENIED',
    'mark_passenger_desisted: rejeita usuário sem permissão'
);

-- Teste 19: Capitão com veículo autorizado (V1) consegue desistir no V1
SELECT pg_temp._as_user('captain_v1');
SELECT is(
    (
        SELECT (public.mark_passenger_desisted(
            (SELECT v FROM _b25_ids WHERE k = 'alloc_des_v1_c'),
            'Desistência no embarque V1'
        )->>'success')::boolean
    ),
    true,
    'mark_passenger_desisted: capitão com veículo autorizado (V1) registra desistência no V1'
);

-- Teste 20: Capitão tentando desistir de alocação em veículo não autorizado (V2) é bloqueado
SELECT pg_temp._as_user('captain_v1');
SELECT throws_ok(
    $$
    SELECT public.mark_passenger_desisted(
        (SELECT v FROM _b25_ids WHERE k = 'alloc_des_v2'),
        'Tentativa V2'
    )
    $$,
    'P0001',
    'PERMISSION_DENIED',
    'mark_passenger_desisted: bloqueia capitão operando veículo não autorizado (V2)'
);

-- Teste 21: Ajudante de Capitão (CAPTAIN_HELPER) com veículo autorizado (V1) e flag operacional registra desistência no V1
SELECT pg_temp._as_user('cap_helper_v1');
SELECT is(
    (
        SELECT (public.mark_passenger_desisted(
            (SELECT v FROM _b25_ids WHERE k = 'alloc_des_v1_h'),
            'Desistência pelo ajudante V1'
        )->>'success')::boolean
    ),
    true,
    'mark_passenger_desisted: ajudante de capitão com veículo autorizado (V1) registra desistência no V1'
);

-- Teste 22: Ajudante de Capitão tentando operar veículo não autorizado (V2) é bloqueado
SELECT pg_temp._as_user('cap_helper_v1');
SELECT throws_ok(
    $$
    SELECT public.mark_passenger_desisted(
        (SELECT v FROM _b25_ids WHERE k = 'alloc_des_v2'),
        'Tentativa ajudante V2'
    )
    $$,
    'P0001',
    'PERMISSION_DENIED',
    'mark_passenger_desisted: bloqueia ajudante operando veículo não autorizado (V2)'
);

-- Teste 23: Ajudante de Capitão sem autorização operacional (flags false) falha de forma fechada no V1
SELECT pg_temp._as_user('cap_helper_off');
SELECT throws_ok(
    $$
    SELECT public.mark_passenger_desisted(
        (SELECT v FROM _b25_ids WHERE k = 'alloc_des_d2'),
        'Tentativa sem flag operacional'
    )
    $$,
    'P0001',
    'PERMISSION_DENIED',
    'mark_passenger_desisted: ajudante sem autorização operacional falha de forma fechada'
);

-- Teste 24: Alocação inexistente e alocação incompatível com evento são rejeitadas
SELECT pg_temp._as_user('coord');
SELECT throws_ok(
    $$
    SELECT public.mark_passenger_desisted(gen_random_uuid(), 'Inexistente')
    $$,
    'P0001',
    'ALLOCATION_NOT_FOUND_OR_INACTIVE',
    'mark_passenger_desisted: rejeita alocação inexistente'
);

SELECT throws_ok(
    $$
    SELECT public.mark_passenger_desisted(
        (SELECT v FROM _b25_ids WHERE k = 'alloc_mismatch'),
        'Evento divergente'
    )
    $$,
    'P0001',
    'ALLOCATION_EVENT_MISMATCH',
    'mark_passenger_desisted: rejeita alocação inconsistente entre passageiro/dia e veículo de outro evento'
);

-- Teste 26: Preservação integral de dias, passagem, pagamentos, valor esperado e independência ida/volta
RESET ROLE;
SELECT ok(
    -- Alocação do dia 1 está DESISTED, enquanto alocação do dia 2 permanece ACTIVE
    (SELECT status = 'DESISTED'::public.allocation_status
     FROM public.passenger_allocations
     WHERE id = (SELECT v FROM _b25_ids WHERE k = 'alloc_des_coord'))
    AND
    (SELECT status = 'ACTIVE'::public.allocation_status
     FROM public.passenger_allocations
     WHERE id = (SELECT v FROM _b25_ids WHERE k = 'alloc_des_d2'))
    AND
    -- Passageiro e ambos os dias preservados
    (SELECT status = 'ACTIVE'::public.passenger_status
     FROM public.event_passengers
     WHERE id = (SELECT v FROM _b25_ids WHERE k = 'pax_des1'))
    AND
    (SELECT count(*) = 2
     FROM public.passenger_days
     WHERE event_passenger_id = (SELECT v FROM _b25_ids WHERE k = 'pax_des1'))
    AND
    -- Passagem, valor esperado (6 dias * 3000 = 18000 centavos) e pagamento preservados
    (SELECT status = 'ACTIVE'::public.passage_status
     FROM public.passages
     WHERE id = (SELECT v FROM _b25_ids WHERE k = 'pass_des'))
    AND
    (SELECT total_expected_cents = 18000 AND total_paid_cents = 6000
     FROM public.passage_financial_summary
     WHERE passage_id = (SELECT v FROM _b25_ids WHERE k = 'pass_des'))
    AND
    (SELECT count(*) = 1 AND sum(amount_cents) = 6000
     FROM public.payments
     WHERE id = (SELECT v FROM _b25_ids WHERE k = 'payment_des'))
    AND
    -- Independência ida/volta: OUTBOUND permanece registrado, RETURN não foi criado/alterado
    (SELECT count(*) = 1
     FROM public.check_ins
     WHERE passenger_allocation_id = (SELECT v FROM _b25_ids WHERE k = 'alloc_des_coord')
       AND trip_direction = 'OUTBOUND'::public.trip_direction)
    AND
    (SELECT count(*) = 0
     FROM public.check_ins
     WHERE passenger_allocation_id = (SELECT v FROM _b25_ids WHERE k = 'alloc_des_coord')
       AND trip_direction = 'RETURN'::public.trip_direction),
    'Semântica preservada: dias, passagem, pagamentos, valor esperado e independência ida/volta intactos'
);

-- Teste 27: Segurança SQL — ambas as RPCs são SECURITY DEFINER, search_path='' e revogadas de PUBLIC/anon
SELECT ok(
    (
        SELECT count(*) = 2
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname IN ('replace_passenger_days', 'mark_passenger_desisted')
          AND p.prosecdef = true
          AND 'search_path=""' = ANY(p.proconfig)
          AND NOT has_function_privilege('public', p.oid, 'EXECUTE')
          AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
          AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
    ),
    'Segurança SQL: replace_passenger_days e mark_passenger_desisted preservam SECURITY DEFINER, search_path vazio e privilégios mínimos'
);

SELECT * FROM finish();
ROLLBACK;
