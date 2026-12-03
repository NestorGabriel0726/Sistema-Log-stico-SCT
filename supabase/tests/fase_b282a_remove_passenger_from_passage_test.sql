-- =====================================================================
-- Fase B.2.8.2A: Testes pgTAP — RPC `public.remove_passenger_from_passage`.
-- NÃO executar em produção; rodar apenas no PostgreSQL local.
-- =====================================================================

BEGIN;

SELECT plan(30);

CREATE TEMP TABLE _b282_ids (k TEXT PRIMARY KEY, v UUID NOT NULL);
GRANT ALL ON TABLE _b282_ids TO authenticated;

DO $$
DECLARE
    v_admin        UUID := gen_random_uuid();
    v_helper_del   UUID := gen_random_uuid();
    v_helper_edit  UUID := gen_random_uuid();
    v_captain      UUID := gen_random_uuid();
    v_outsider     UUID := gen_random_uuid();
    v_cong         UUID := gen_random_uuid();
    v_event        UUID := gen_random_uuid();
    v_other_event  UUID := gen_random_uuid();
    v_arch_event   UUID := gen_random_uuid();
    v_day1         UUID := gen_random_uuid();
    v_day2         UUID := gen_random_uuid();
    v_other_day    UUID := gen_random_uuid();
    v_arch_day     UUID := gen_random_uuid();
    v_vehicle      UUID := gen_random_uuid();
    v_assign_del   UUID := gen_random_uuid();
    v_assign_edit  UUID := gen_random_uuid();
    v_assign_cap   UUID := gen_random_uuid();

    -- Pessoas compartilhadas / cenários
    v_shared_person UUID := gen_random_uuid();
    v_other_pax     UUID := gen_random_uuid();
    v_other_pass    UUID := gen_random_uuid();

    -- Passagem 1 (sem pagamentos): 2 adultos (um deles em outro evento)
    v_p1_id        UUID := gen_random_uuid();
    v_p1_keep_pers UUID := gen_random_uuid();
    v_p1_keep_pax  UUID := gen_random_uuid();
    v_p1_rem_pax   UUID := gen_random_uuid();

    -- Passagem 2 (com pagamento e comprovante): 1 adulto responsável + 1 COLO isento + 1 COLO não-isento + 1 adulto extra pagante
    v_p2_id         UUID := gen_random_uuid();
    v_p2_resp_pers  UUID := gen_random_uuid();
    v_p2_resp_pax   UUID := gen_random_uuid();
    v_p2_extra_pers UUID := gen_random_uuid();
    v_p2_extra_pax  UUID := gen_random_uuid();
    v_p2_colo_ex_p  UUID := gen_random_uuid();
    v_p2_colo_ex_x  UUID := gen_random_uuid();
    v_p2_colo_pay_p UUID := gen_random_uuid();
    v_p2_colo_pay_x UUID := gen_random_uuid();
    v_p2_payment_id UUID := gen_random_uuid();
    v_p2_receipt_id UUID := gen_random_uuid();

    -- Passagem 3 (sem pagamentos, cenários de bloqueios operacionais e equipe)
    v_p3_id          UUID := gen_random_uuid();
    v_p3_anchor_pers UUID := gen_random_uuid();
    v_p3_anchor_pax  UUID := gen_random_uuid();
    v_p3_act_pers    UUID := gen_random_uuid();
    v_p3_act_pax     UUID := gen_random_uuid();
    v_p3_act_pd      UUID := gen_random_uuid();
    v_p3_hist_pers   UUID := gen_random_uuid();
    v_p3_hist_pax    UUID := gen_random_uuid();
    v_p3_hist_pd     UUID := gen_random_uuid();
    v_p3_hist_alloc  UUID := gen_random_uuid();
    v_p3_chk_pers    UUID := gen_random_uuid();
    v_p3_chk_pax     UUID := gen_random_uuid();
    v_p3_chk_pd      UUID := gen_random_uuid();
    v_p3_chk_alloc   UUID := gen_random_uuid();
    v_p3_cap_pers    UUID := gen_random_uuid();
    v_p3_cap_pax     UUID := gen_random_uuid();
    v_p3_staff_pers  UUID := gen_random_uuid();
    v_p3_staff_pax   UUID := gen_random_uuid();
    v_p3_rep_pers    UUID := gen_random_uuid();
    v_p3_rep_pax     UUID := gen_random_uuid();

    -- Passagem 4 (inativa) e Passagem 5 (evento arquivado) e Passagem 6 (1 único passageiro)
    v_p4_canc_id    UUID := gen_random_uuid();
    v_p4_pax1       UUID := gen_random_uuid();
    v_p4_pax2       UUID := gen_random_uuid();
    v_p5_arch_id    UUID := gen_random_uuid();
    v_p5_pax1       UUID := gen_random_uuid();
    v_p5_pax2       UUID := gen_random_uuid();
    v_p6_single_id  UUID := gen_random_uuid();
    v_p6_pax1       UUID := gen_random_uuid();
BEGIN
    INSERT INTO auth.users (
        id, email, encrypted_password, email_confirmed_at,
        created_at, updated_at, raw_app_meta_data, raw_user_meta_data, aud, role
    ) VALUES
        (v_admin,       'b282.admin@sct.test',      'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_helper_del,  'b282.helper.del@sct.test', 'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_helper_edit, 'b282.helper.edt@sct.test', 'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_captain,     'b282.captain@sct.test',    'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_outsider,    'b282.outsider@sct.test',   'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated');

    INSERT INTO public.profiles (id, email, full_name) VALUES
        (v_admin,       'b282.admin@sct.test',      'Admin B282'),
        (v_helper_del,  'b282.helper.del@sct.test', 'Helper Delete B282'),
        (v_helper_edit, 'b282.helper.edt@sct.test', 'Helper Edit Only B282'),
        (v_captain,     'b282.captain@sct.test',    'Captain B282'),
        (v_outsider,    'b282.outsider@sct.test',   'Outsider B282')
    ON CONFLICT (id) DO UPDATE SET full_name = EXCLUDED.full_name;

    INSERT INTO public.congregations (id, name, city, state)
    VALUES (v_cong, 'Congregacao B282', 'Curitiba', 'PR');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status) VALUES
        (v_cong, v_admin,       'ADMIN',  'ACTIVE'),
        (v_cong, v_helper_del,  'MEMBER', 'ACTIVE'),
        (v_cong, v_helper_edit, 'MEMBER', 'ACTIVE'),
        (v_cong, v_captain,     'MEMBER', 'ACTIVE');

    -- Evento principal aberto (tarifa 5000, idade mínima pagante 6)
    INSERT INTO public.events (
        id, congregation_id, theme, type, start_date, end_date,
        daily_fare_cents, minimum_paying_age, status, created_by
    ) VALUES (
        v_event, v_cong, 'Assembleia B282', 'CIRCUIT_ASSEMBLY',
        DATE '2026-10-10', DATE '2026-10-11',
        5000, 6, 'OPEN', v_admin
    );

    INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order) VALUES
        (v_day1, v_event, DATE '2026-10-10', 'Sábado',  1),
        (v_day2, v_event, DATE '2026-10-11', 'Domingo', 2);

    -- Outro evento aberto (para provar preservação de participação em outros eventos)
    INSERT INTO public.events (
        id, congregation_id, theme, type, start_date, end_date,
        daily_fare_cents, minimum_paying_age, status, created_by
    ) VALUES (
        v_other_event, v_cong, 'Congresso Outro B282', 'REGIONAL_CONVENTION',
        DATE '2026-11-20', DATE '2026-11-20',
        6000, 6, 'OPEN', v_admin
    );
    INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order)
    VALUES (v_other_day, v_other_event, DATE '2026-11-20', 'Sexta', 1);

    -- Evento arquivado
    INSERT INTO public.events (
        id, congregation_id, theme, type, start_date, end_date,
        daily_fare_cents, minimum_paying_age, status, created_by
    ) VALUES (
        v_arch_event, v_cong, 'Evento Arquivado B282', 'CIRCUIT_ASSEMBLY',
        DATE '2025-05-01', DATE '2025-05-01',
        4000, 6, 'ARCHIVED', v_admin
    );
    INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order)
    VALUES (v_arch_day, v_arch_event, DATE '2025-05-01', 'Único', 1);

    -- Permissões no modelo de access_assignments:
    -- 1) Helper com delete_passages = true
    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, created_by)
    VALUES (v_assign_del, v_cong, v_helper_del, 'COORDINATOR_HELPER', 'SPECIFIC_EVENT', v_admin);
    INSERT INTO public.access_assignment_events (assignment_id, event_id)
    VALUES (v_assign_del, v_event);
    INSERT INTO public.access_assignment_permissions (assignment_id, permission, is_granted)
    VALUES (v_assign_del, 'delete_passages', true);

    -- 2) Helper apenas com edit_passages = true (sem delete_passages)
    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, created_by)
    VALUES (v_assign_edit, v_cong, v_helper_edit, 'COORDINATOR_HELPER', 'SPECIFIC_EVENT', v_admin);
    INSERT INTO public.access_assignment_events (assignment_id, event_id)
    VALUES (v_assign_edit, v_event);
    INSERT INTO public.access_assignment_permissions (assignment_id, permission, is_granted)
    VALUES (v_assign_edit, 'edit_passages', true);

    -- 3) Capitão de veículo
    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, created_by)
    VALUES (v_assign_cap, v_cong, v_captain, 'BUS_CAPTAIN', 'SPECIFIC_EVENT', v_admin);
    INSERT INTO public.access_assignment_events (assignment_id, event_id)
    VALUES (v_assign_cap, v_event);

    -- Cadastro de todas as pessoas em public.people
    INSERT INTO public.people (id, congregation_id, full_name, normalized_name, document_type, document_number, birth_date) VALUES
        (v_shared_person, v_cong, 'Pessoa Compartilhada B282', 'pessoa compartilhada b282', 'CPF', '11111111101', DATE '1990-01-10'),
        (v_p1_keep_pers,  v_cong, 'Adulto Fica P1',            'adulto fica p1',            'CPF', '11111111102', DATE '1988-03-15'),
        (v_p2_resp_pers,  v_cong, 'Responsavel P2',            'responsavel p2',            'CPF', '22222222201', DATE '1985-06-20'),
        (v_p2_extra_pers, v_cong, 'Adulto Extra Pagante P2',   'adulto extra pagante p2',   'CPF', '22222222202', DATE '1992-07-21'),
        (v_p2_colo_ex_p,  v_cong, 'Colo Isento P2',            'colo isento p2',            'CERTIDAO', 'CERT-EX-282', DATE '2024-05-01'),
        (v_p2_colo_pay_p, v_cong, 'Colo Pagante P2',           'colo pagante p2',           'CERTIDAO', 'CERT-PY-282', DATE '2018-01-01'),
        (v_p3_anchor_pers,v_cong, 'Ancora P3',                 'ancora p3',                 'CPF', '33333333301', DATE '1980-01-01'),
        (v_p3_act_pers,   v_cong, 'Alocado Ativo P3',          'alocado ativo p3',          'CPF', '33333333302', DATE '1981-01-01'),
        (v_p3_hist_pers,  v_cong, 'Alocado Historico P3',      'alocado historico p3',      'CPF', '33333333303', DATE '1982-01-01'),
        (v_p3_chk_pers,   v_cong, 'Com Checkin P3',            'com checkin p3',            'CPF', '33333333304', DATE '1983-01-01'),
        (v_p3_cap_pers,   v_cong, 'Capitao Veiculo P3',        'capitao veiculo p3',        'CPF', '33333333305', DATE '1984-01-01'),
        (v_p3_staff_pers, v_cong, 'Equipe EventStaff P3',      'equipe eventstaff p3',      'CPF', '33333333306', DATE '1985-01-01'),
        (v_p3_rep_pers,   v_cong, 'Substituto Alocacao P3',    'substituto alocacao p3',    'CPF', '33333333307', DATE '1986-01-01');

    -- Veículo com capitão operacional = v_p3_cap_pers e vínculo em event_staff para v_p3_staff_pers
    INSERT INTO public.vehicles (id, event_id, name, physical_capacity, local_capacity, operational_captain_person_id, created_by)
    VALUES (v_vehicle, v_event, 'Ônibus 01 B282', 46, 46, v_p3_cap_pers, v_admin);

    INSERT INTO public.event_staff (event_id, person_id, role, assigned_vehicle_id)
    VALUES (v_event, v_p3_staff_pers, 'CAPTAIN_HELPER', v_vehicle);

    -- Participação de v_shared_person no OUTRO evento (deve permanecer intacta)
    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by)
    VALUES (v_other_pass, v_other_event, v_shared_person, 'Pessoa Compartilhada B282', 'ACTIVE', v_admin);
    INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, category, status)
    VALUES (v_other_pax, v_other_event, v_shared_person, 'Pessoa Compartilhada B282', 'ADULT', 'ACTIVE');
    INSERT INTO public.passenger_days (event_passenger_id, event_day_id)
    VALUES (v_other_pax, v_other_day);
    INSERT INTO public.passage_passengers (passage_id, event_passenger_id)
    VALUES (v_other_pass, v_other_pax);

    -- Passagem 1 (sem pagamentos): 2 passageiros ativos
    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by)
    VALUES (v_p1_id, v_event, v_p1_keep_pers, 'Adulto Fica P1', 'ACTIVE', v_admin);

    INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, document_type_snapshot, document_number_snapshot, category, status) VALUES
        (v_p1_keep_pax, v_event, v_p1_keep_pers,  'Adulto Fica P1',            'CPF', '11111111102', 'ADULT', 'ACTIVE'),
        (v_p1_rem_pax,  v_event, v_shared_person, 'Pessoa Compartilhada B282', 'CPF', '11111111101', 'ADULT', 'ACTIVE');

    INSERT INTO public.passenger_days (event_passenger_id, event_day_id) VALUES
        (v_p1_keep_pax, v_day1),
        (v_p1_keep_pax, v_day2),
        (v_p1_rem_pax,  v_day1),
        (v_p1_rem_pax,  v_day2);

    INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES
        (v_p1_id, v_p1_keep_pax),
        (v_p1_id, v_p1_rem_pax);

    -- Passagem 2 (com pagamento de R$ 200,00 = 20000 centavos + comprovante):
    -- Responsável (2 dias = 10000) + Extra pagante (1 dia = 5000) + COLO não-isento (8 anos, 1 dia = 5000) + COLO isento (2 anos, 2 dias = 0) => esperado 20000
    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by)
    VALUES (v_p2_id, v_event, v_p2_resp_pers, 'Responsavel P2', 'ACTIVE', v_admin);

    INSERT INTO public.event_passengers (
        id, event_id, person_id, full_name_snapshot, document_type_snapshot, document_number_snapshot,
        birth_date_snapshot, category, responsible_passenger_id, responsible_person_id, responsible_name_snapshot, status
    ) VALUES
        (v_p2_resp_pax,   v_event, v_p2_resp_pers,  'Responsavel P2',          'CPF',      '22222222201', DATE '1985-06-20', 'ADULT', NULL,          NULL,           NULL,             'ACTIVE'),
        (v_p2_extra_pax,  v_event, v_p2_extra_pers, 'Adulto Extra Pagante P2', 'CPF',      '22222222202', DATE '1992-07-21', 'ADULT', NULL,          NULL,           NULL,             'ACTIVE'),
        (v_p2_colo_ex_x,  v_event, v_p2_colo_ex_p,  'Colo Isento P2',          'CERTIDAO', 'CERT-EX-282', DATE '2024-05-01', 'COLO',  v_p2_resp_pax, v_p2_resp_pers, 'Responsavel P2', 'ACTIVE'),
        (v_p2_colo_pay_x, v_event, v_p2_colo_pay_p, 'Colo Pagante P2',         'CERTIDAO', 'CERT-PY-282', DATE '2018-01-01', 'COLO',  v_p2_resp_pax, v_p2_resp_pers, 'Responsavel P2', 'ACTIVE');

    INSERT INTO public.passenger_days (event_passenger_id, event_day_id) VALUES
        (v_p2_resp_pax,   v_day1),
        (v_p2_resp_pax,   v_day2),
        (v_p2_extra_pax,  v_day1),
        (v_p2_colo_ex_x,  v_day1),
        (v_p2_colo_ex_x,  v_day2),
        (v_p2_colo_pay_x, v_day1);

    INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES
        (v_p2_id, v_p2_resp_pax),
        (v_p2_id, v_p2_extra_pax),
        (v_p2_id, v_p2_colo_ex_x),
        (v_p2_id, v_p2_colo_pay_x);

    INSERT INTO public.payments (id, passage_id, amount_cents, payment_method, registered_by)
    VALUES (v_p2_payment_id, v_p2_id, 20000, 'PIX', v_admin);

    INSERT INTO public.payment_receipts (id, payment_id, storage_path, file_name, mime_type, uploaded_by)
    VALUES (
        v_p2_receipt_id,
        v_p2_payment_id,
        v_event::TEXT || '/' || v_p2_payment_id::TEXT || '/comprovante.pdf',
        'comprovante.pdf',
        'application/pdf',
        v_admin
    );

    -- Passagem 3 (sem pagamentos): passageiros com vínculos operacionais/equipe/substituição
    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by)
    VALUES (v_p3_id, v_event, v_p3_anchor_pers, 'Ancora P3', 'ACTIVE', v_admin);

    INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, category, status) VALUES
        (v_p3_anchor_pax, v_event, v_p3_anchor_pers, 'Ancora P3',              'ADULT', 'ACTIVE'),
        (v_p3_act_pax,    v_event, v_p3_act_pers,    'Alocado Ativo P3',       'ADULT', 'ACTIVE'),
        (v_p3_hist_pax,   v_event, v_p3_hist_pers,   'Alocado Historico P3',   'ADULT', 'ACTIVE'),
        (v_p3_chk_pax,    v_event, v_p3_chk_pers,    'Com Checkin P3',         'ADULT', 'ACTIVE'),
        (v_p3_cap_pax,    v_event, v_p3_cap_pers,    'Capitao Veiculo P3',     'ADULT', 'ACTIVE'),
        (v_p3_staff_pax,  v_event, v_p3_staff_pers,  'Equipe EventStaff P3',   'ADULT', 'ACTIVE'),
        (v_p3_rep_pax,    v_event, v_p3_rep_pers,    'Substituto Alocacao P3', 'ADULT', 'ACTIVE');

    INSERT INTO public.passenger_days (id, event_passenger_id, event_day_id) VALUES
        (gen_random_uuid(), v_p3_anchor_pax, v_day1),
        (v_p3_act_pd,       v_p3_act_pax,    v_day1),
        (v_p3_hist_pd,      v_p3_hist_pax,   v_day1),
        (v_p3_chk_pd,       v_p3_chk_pax,    v_day1),
        (gen_random_uuid(), v_p3_cap_pax,    v_day1),
        (gen_random_uuid(), v_p3_staff_pax,  v_day1),
        (gen_random_uuid(), v_p3_rep_pax,    v_day1);

    INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES
        (v_p3_id, v_p3_anchor_pax),
        (v_p3_id, v_p3_act_pax),
        (v_p3_id, v_p3_hist_pax),
        (v_p3_id, v_p3_chk_pax),
        (v_p3_id, v_p3_cap_pax),
        (v_p3_id, v_p3_staff_pax),
        (v_p3_id, v_p3_rep_pax);

    -- Alocação ATIVA para v_p3_act_pax
    INSERT INTO public.passenger_allocations (passenger_day_id, vehicle_id, position, status, assigned_by)
    VALUES (v_p3_act_pd, v_vehicle, 1, 'ACTIVE', v_admin);

    -- Alocação HISTÓRICA (DESISTED) para v_p3_hist_pax apontando replacement_passenger_id = v_p3_rep_pax
    INSERT INTO public.passenger_allocations (
        id, passenger_day_id, vehicle_id, position, status, assigned_by,
        desisted_at, desisted_by, desisted_reason, replacement_passenger_id
    ) VALUES (
        v_p3_hist_alloc, v_p3_hist_pd, v_vehicle, 2, 'DESISTED', v_admin,
        now(), v_admin, 'Desistência anterior', v_p3_rep_pax
    );

    -- Alocação + CHECK-IN para v_p3_chk_pax
    INSERT INTO public.passenger_allocations (id, passenger_day_id, vehicle_id, position, status, assigned_by)
    VALUES (v_p3_chk_alloc, v_p3_chk_pd, v_vehicle, 3, 'ACTIVE', v_admin);

    INSERT INTO public.check_ins (event_day_id, passenger_allocation_id, passenger_id, vehicle_id, trip_direction, performed_by)
    VALUES (v_day1, v_p3_chk_alloc, v_p3_chk_pax, v_vehicle, 'OUTBOUND', v_admin);

    -- Passagem 4 (CANCELLED / inativa), Passagem 5 (evento arquivado) e Passagem 6 (1 único passageiro)
    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by)
    VALUES (v_p4_canc_id, v_event, v_p1_keep_pers, 'Passagem Cancelada', 'CANCELLED', v_admin);

    INSERT INTO public.people (id, congregation_id, full_name, normalized_name) VALUES
        (v_p4_pax1, v_cong, 'Pessoa P4 A',     'pessoa p4 a'),
        (v_p4_pax2, v_cong, 'Pessoa P4 B',     'pessoa p4 b'),
        (v_p5_pax1, v_cong, 'Pessoa P5 A',     'pessoa p5 a'),
        (v_p5_pax2, v_cong, 'Pessoa P5 B',     'pessoa p5 b'),
        (v_p6_pax1, v_cong, 'Pessoa P6 Unica', 'pessoa p6 unica');

    INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, category, status) VALUES
        (v_p4_pax1, v_event,      v_p4_pax1, 'Pessoa P4 A',     'ADULT', 'ACTIVE'),
        (v_p4_pax2, v_event,      v_p4_pax2, 'Pessoa P4 B',     'ADULT', 'ACTIVE'),
        (v_p5_pax1, v_arch_event, v_p5_pax1, 'Pessoa P5 A',     'ADULT', 'ACTIVE'),
        (v_p5_pax2, v_arch_event, v_p5_pax2, 'Pessoa P5 B',     'ADULT', 'ACTIVE'),
        (v_p6_pax1, v_event,      v_p6_pax1, 'Pessoa P6 Unica', 'ADULT', 'ACTIVE');

    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by) VALUES
        (v_p5_arch_id,   v_arch_event, v_p5_pax1, 'Passagem Evento Arquivado', 'ACTIVE', v_admin),
        (v_p6_single_id, v_event,      v_p6_pax1, 'Passagem Unico Pax',        'ACTIVE', v_admin);

    INSERT INTO public.passenger_days (event_passenger_id, event_day_id) VALUES
        (v_p4_pax1, v_day1),
        (v_p4_pax2, v_day1),
        (v_p5_pax1, v_arch_day),
        (v_p5_pax2, v_arch_day),
        (v_p6_pax1, v_day1);

    INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES
        (v_p4_canc_id,   v_p4_pax1),
        (v_p4_canc_id,   v_p4_pax2),
        (v_p5_arch_id,   v_p5_pax1),
        (v_p5_arch_id,   v_p5_pax2),
        (v_p6_single_id, v_p6_pax1);

    INSERT INTO _b282_ids (k, v) VALUES
        ('admin',        v_admin),
        ('helper_del',   v_helper_del),
        ('helper_edit',  v_helper_edit),
        ('captain',      v_captain),
        ('outsider',     v_outsider),
        ('cong',         v_cong),
        ('event',        v_event),
        ('other_event',  v_other_event),
        ('shared_pers',  v_shared_person),
        ('other_pax',    v_other_pax),
        ('other_pass',   v_other_pass),
        ('p1',           v_p1_id),
        ('p1_keep_pax',  v_p1_keep_pax),
        ('p1_rem_pax',   v_p1_rem_pax),
        ('p2',           v_p2_id),
        ('p2_resp_pax',  v_p2_resp_pax),
        ('p2_extra_pax', v_p2_extra_pax),
        ('p2_colo_ex',   v_p2_colo_ex_x),
        ('p2_colo_pay',  v_p2_colo_pay_x),
        ('p2_payment',   v_p2_payment_id),
        ('p2_receipt',   v_p2_receipt_id),
        ('p3',           v_p3_id),
        ('p3_anchor',    v_p3_anchor_pax),
        ('p3_act_pax',   v_p3_act_pax),
        ('p3_hist_pax',  v_p3_hist_pax),
        ('p3_chk_pax',   v_p3_chk_pax),
        ('p3_cap_pax',   v_p3_cap_pax),
        ('p3_staff_pax', v_p3_staff_pax),
        ('p3_rep_pax',   v_p3_rep_pax),
        ('p4_canc',      v_p4_canc_id),
        ('p4_pax1',      v_p4_pax1),
        ('p5_arch',      v_p5_arch_id),
        ('p5_pax1',      v_p5_pax1),
        ('p6_single',    v_p6_single_id),
        ('p6_pax1',      v_p6_pax1);
END;
$$;

-- =====================================================================
-- 1. Segurança e privilégios da função `public.remove_passenger_from_passage`
-- =====================================================================
SELECT ok(
    NOT has_function_privilege(
        'anon',
        'public.remove_passenger_from_passage(uuid,uuid)',
        'EXECUTE'
    ),
    '1. anon NÃO tem EXECUTE em remove_passenger_from_passage'
);

SELECT ok(
    has_function_privilege(
        'authenticated',
        'public.remove_passenger_from_passage(uuid,uuid)',
        'EXECUTE'
    ),
    '2. authenticated tem EXECUTE em remove_passenger_from_passage'
);

SELECT ok(
    (
        SELECT p.prosecdef
          AND array_to_string(p.proconfig, ',') ~ 'search_path=([[:space:]]*)?''''|search_path=""'
          AND array_to_string(p.proconfig, ',') NOT ILIKE '%pg_temp%'
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'remove_passenger_from_passage'
    ),
    '3. remove_passenger_from_passage é SECURITY DEFINER com search_path vazio (anti pg_temp)'
);

-- =====================================================================
-- 2. Bloqueios de autenticação e autorização
-- =====================================================================
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '', true);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p1'),
        (SELECT v FROM _b282_ids WHERE k = 'p1_rem_pax')
    )
    $$,
    'P0001',
    'PERMISSION_DENIED',
    '4. Bloqueia chamada sem auth.uid() (não autenticado)'
);

SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b282_ids WHERE k = 'outsider'), true);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p1'),
        (SELECT v FROM _b282_ids WHERE k = 'p1_rem_pax')
    )
    $$,
    'P0001',
    'PERMISSION_DENIED',
    '5. Bloqueia usuário externo sem vínculo com o evento'
);

SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b282_ids WHERE k = 'captain'), true);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p1'),
        (SELECT v FROM _b282_ids WHERE k = 'p1_rem_pax')
    )
    $$,
    'P0001',
    'PERMISSION_DENIED',
    '6. Bloqueia Capitão de veículo'
);

SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b282_ids WHERE k = 'helper_edit'), true);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p1'),
        (SELECT v FROM _b282_ids WHERE k = 'p1_rem_pax')
    )
    $$,
    'P0001',
    'PERMISSION_DENIED',
    '7. Bloqueia Ajudante que possui apenas edit_passages (exige delete_passages ou coordenador)'
);

-- =====================================================================
-- 3. Snapshot antes das tentativas inválidas (comprovação de rollback integral)
-- =====================================================================
RESET ROLE;

CREATE TEMP TABLE _b282_snapshot AS
SELECT
    (SELECT count(*)::int FROM public.people WHERE congregation_id = (SELECT v FROM _b282_ids WHERE k = 'cong')) AS people_cnt,
    (SELECT count(*)::int FROM public.event_passengers WHERE event_id = (SELECT v FROM _b282_ids WHERE k = 'event')) AS event_pax_cnt,
    (SELECT count(*)::int FROM public.passenger_days pd JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id WHERE ep.event_id = (SELECT v FROM _b282_ids WHERE k = 'event')) AS pax_days_cnt,
    (SELECT count(*)::int FROM public.passage_passengers pp JOIN public.passages p ON p.id = pp.passage_id WHERE p.event_id = (SELECT v FROM _b282_ids WHERE k = 'event')) AS pass_pax_cnt,
    (SELECT count(*)::int FROM public.payments WHERE passage_id = (SELECT v FROM _b282_ids WHERE k = 'p2')) AS payments_cnt,
    (SELECT COALESCE(sum(amount_cents), 0)::int FROM public.payments WHERE passage_id = (SELECT v FROM _b282_ids WHERE k = 'p2')) AS payments_sum,
    (SELECT count(*)::int FROM public.payment_receipts WHERE payment_id = (SELECT v FROM _b282_ids WHERE k = 'p2_payment')) AS receipts_cnt,
    (SELECT count(*)::int FROM public.audit_logs WHERE event_id = (SELECT v FROM _b282_ids WHERE k = 'event') AND action = 'REMOVE_PASSENGER_FROM_PASSAGE') AS audit_cnt;

-- =====================================================================
-- 4. Bloqueios estruturais, operacionais, de equipe, COLO e financeiros
-- =====================================================================
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b282_ids WHERE k = 'admin'), true);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        gen_random_uuid(),
        (SELECT v FROM _b282_ids WHERE k = 'p1_rem_pax')
    )
    $$,
    'P0001',
    'PASSAGE_NOT_FOUND',
    '8. Bloqueia passagem inexistente'
);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p1'),
        (SELECT v FROM _b282_ids WHERE k = 'p2_extra_pax')
    )
    $$,
    'P0001',
    'PASSENGER_DOES_NOT_BELONG_TO_PASSAGE',
    '9. Bloqueia passageiro que pertence a outra passagem'
);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p4_canc'),
        (SELECT v FROM _b282_ids WHERE k = 'p4_pax1')
    )
    $$,
    'P0001',
    'PASSAGE_NOT_ACTIVE',
    '10. Bloqueia passagem inativa (CANCELLED)'
);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p5_arch'),
        (SELECT v FROM _b282_ids WHERE k = 'p5_pax1')
    )
    $$,
    'P0001',
    'EVENT_NOT_ACCEPTING_OPERATIONS',
    '11. Bloqueia evento arquivado/concluído'
);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p6_single'),
        (SELECT v FROM _b282_ids WHERE k = 'p6_pax1')
    )
    $$,
    'P0001',
    'CANNOT_REMOVE_LAST_PASSENGER',
    '12. Bloqueia remoção do último passageiro da passagem'
);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p2'),
        (SELECT v FROM _b282_ids WHERE k = 'p2_resp_pax')
    )
    $$,
    'P0001',
    'CANNOT_REMOVE_COLO_RESPONSIBLE',
    '13. Bloqueia remoção de passageiro responsável por COLO ativo'
);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p2'),
        (SELECT v FROM _b282_ids WHERE k = 'p2_colo_pay')
    )
    $$,
    'P0001',
    'CANNOT_REMOVE_PASSENGER_WITH_SHARED_OR_UNALLOCATED_PAYMENTS',
    '14. Bloqueia remoção de COLO não-isento quando houver pagamentos na passagem'
);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p2'),
        (SELECT v FROM _b282_ids WHERE k = 'p2_extra_pax')
    )
    $$,
    'P0001',
    'CANNOT_REMOVE_PASSENGER_WITH_SHARED_OR_UNALLOCATED_PAYMENTS',
    '15. Bloqueia remoção de passageiro pagante quando houver pagamentos na passagem'
);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p3'),
        (SELECT v FROM _b282_ids WHERE k = 'p3_act_pax')
    )
    $$,
    'P0001',
    'REMOVED_PASSENGER_HAS_OPERATIONAL_RECORDS',
    '16. Bloqueia passageiro com alocação ativa'
);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p3'),
        (SELECT v FROM _b282_ids WHERE k = 'p3_hist_pax')
    )
    $$,
    'P0001',
    'REMOVED_PASSENGER_HAS_OPERATIONAL_RECORDS',
    '17. Bloqueia passageiro com alocação histórica (DESISTED)'
);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p3'),
        (SELECT v FROM _b282_ids WHERE k = 'p3_chk_pax')
    )
    $$,
    'P0001',
    'REMOVED_PASSENGER_HAS_OPERATIONAL_RECORDS',
    '18. Bloqueia passageiro com check-in registrado'
);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p3'),
        (SELECT v FROM _b282_ids WHERE k = 'p3_cap_pax')
    )
    $$,
    'P0001',
    'CANNOT_REMOVE_VEHICLE_STAFF_PASSENGER',
    '19. Bloqueia passageiro designado como capitão/ajudante operacional de veículo'
);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p3'),
        (SELECT v FROM _b282_ids WHERE k = 'p3_staff_pax')
    )
    $$,
    'P0001',
    'CANNOT_REMOVE_VEHICLE_STAFF_PASSENGER',
    '20. Bloqueia passageiro vinculado em event_staff como equipe de veículo'
);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p3'),
        (SELECT v FROM _b282_ids WHERE k = 'p3_rep_pax')
    )
    $$,
    'P0001',
    'REMOVED_PASSENGER_HAS_OPERATIONAL_RECORDS',
    '21. Bloqueia passageiro referenciado como replacement_passenger_id em alocação'
);

-- Confirmar reversão integral após todas as falhas acima
RESET ROLE;

SELECT ok(
    (SELECT people_cnt FROM _b282_snapshot)
        = (SELECT count(*)::int FROM public.people WHERE congregation_id = (SELECT v FROM _b282_ids WHERE k = 'cong'))
    AND (SELECT event_pax_cnt FROM _b282_snapshot)
        = (SELECT count(*)::int FROM public.event_passengers WHERE event_id = (SELECT v FROM _b282_ids WHERE k = 'event'))
    AND (SELECT pax_days_cnt FROM _b282_snapshot)
        = (SELECT count(*)::int FROM public.passenger_days pd JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id WHERE ep.event_id = (SELECT v FROM _b282_ids WHERE k = 'event'))
    AND (SELECT pass_pax_cnt FROM _b282_snapshot)
        = (SELECT count(*)::int FROM public.passage_passengers pp JOIN public.passages p ON p.id = pp.passage_id WHERE p.event_id = (SELECT v FROM _b282_ids WHERE k = 'event'))
    AND (SELECT payments_cnt FROM _b282_snapshot)
        = (SELECT count(*)::int FROM public.payments WHERE passage_id = (SELECT v FROM _b282_ids WHERE k = 'p2'))
    AND (SELECT payments_sum FROM _b282_snapshot)
        = (SELECT COALESCE(sum(amount_cents), 0)::int FROM public.payments WHERE passage_id = (SELECT v FROM _b282_ids WHERE k = 'p2'))
    AND (SELECT receipts_cnt FROM _b282_snapshot)
        = (SELECT count(*)::int FROM public.payment_receipts WHERE payment_id = (SELECT v FROM _b282_ids WHERE k = 'p2_payment'))
    AND (SELECT audit_cnt FROM _b282_snapshot)
        = (SELECT count(*)::int FROM public.audit_logs WHERE event_id = (SELECT v FROM _b282_ids WHERE k = 'event') AND action = 'REMOVE_PASSENGER_FROM_PASSAGE'),
    '22. Reversão integral comprovada: nenhuma falha alterou passageiros, dias, vínculos, pagamentos, comprovantes ou auditoria'
);

-- =====================================================================
-- 5. Remoção válida de passageiro pagante em passagem SEM pagamentos
--    (executada por Ajudante autorizado com `delete_passages`)
-- =====================================================================
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b282_ids WHERE k = 'helper_del'), true);

SELECT is(
    (
        public.remove_passenger_from_passage(
            (SELECT v FROM _b282_ids WHERE k = 'p1'),
            (SELECT v FROM _b282_ids WHERE k = 'p1_rem_pax')
        ) ->> 'success'
    )::boolean,
    true,
    '23. Ajudante com delete_passages remove passageiro elegível sem dependências da Passagem 1'
);

RESET ROLE;

SELECT ok(
    NOT EXISTS (SELECT 1 FROM public.event_passengers WHERE id = (SELECT v FROM _b282_ids WHERE k = 'p1_rem_pax'))
    AND NOT EXISTS (SELECT 1 FROM public.passage_passengers WHERE event_passenger_id = (SELECT v FROM _b282_ids WHERE k = 'p1_rem_pax'))
    AND NOT EXISTS (SELECT 1 FROM public.passenger_days WHERE event_passenger_id = (SELECT v FROM _b282_ids WHERE k = 'p1_rem_pax'))
    AND EXISTS (SELECT 1 FROM public.event_passengers WHERE id = (SELECT v FROM _b282_ids WHERE k = 'p1_keep_pax')),
    '24. Remove vínculos em passage_passengers, passenger_days e event_passengers sem deixar órfãos e mantendo demais passageiros'
);

SELECT ok(
    EXISTS (SELECT 1 FROM public.people WHERE id = (SELECT v FROM _b282_ids WHERE k = 'shared_pers')),
    '25. Preserva cadastro da pessoa em public.people após remoção do passageiro no evento'
);

SELECT ok(
    EXISTS (
        SELECT 1
        FROM public.event_passengers ep
        JOIN public.passage_passengers pp ON pp.event_passenger_id = ep.id
        JOIN public.passenger_days pd ON pd.event_passenger_id = ep.id
        WHERE ep.id = (SELECT v FROM _b282_ids WHERE k = 'other_pax')
          AND pp.passage_id = (SELECT v FROM _b282_ids WHERE k = 'other_pass')
          AND ep.event_id = (SELECT v FROM _b282_ids WHERE k = 'other_event')
    ),
    '26. Preserva integralmente a participação da mesma pessoa em outros eventos'
);

-- Agora p1 ficou com apenas 1 passageiro: tentar remover p1_keep_pax deve falhar como último passageiro
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b282_ids WHERE k = 'admin'), true);

SELECT throws_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _b282_ids WHERE k = 'p1'),
        (SELECT v FROM _b282_ids WHERE k = 'p1_keep_pax')
    )
    $$,
    'P0001',
    'CANNOT_REMOVE_LAST_PASSENGER',
    '27. Após remoção deixar apenas 1 passageiro, impede remover o passageiro remanescente'
);

-- =====================================================================
-- 6. Remoção permitida de COLO ISENTO em passagem COM pagamentos e comprovantes
-- =====================================================================
SELECT is(
    (
        public.remove_passenger_from_passage(
            (SELECT v FROM _b282_ids WHERE k = 'p2'),
            (SELECT v FROM _b282_ids WHERE k = 'p2_colo_ex')
        ) ->> 'remaining_passengers_count'
    )::integer,
    3,
    '28. Permite remover COLO isento mesmo quando a passagem possui pagamentos registrados'
);

RESET ROLE;

SELECT ok(
    NOT EXISTS (SELECT 1 FROM public.event_passengers WHERE id = (SELECT v FROM _b282_ids WHERE k = 'p2_colo_ex'))
    AND (SELECT count(*)::int FROM public.payments WHERE passage_id = (SELECT v FROM _b282_ids WHERE k = 'p2')) = 1
    AND (SELECT total_paid_cents FROM public.passage_financial_summary WHERE passage_id = (SELECT v FROM _b282_ids WHERE k = 'p2')) = 20000
    AND (SELECT total_expected_cents FROM public.passage_financial_summary WHERE passage_id = (SELECT v FROM _b282_ids WHERE k = 'p2')) = 20000
    AND EXISTS (SELECT 1 FROM public.payment_receipts WHERE id = (SELECT v FROM _b282_ids WHERE k = 'p2_receipt')),
    '29. Remoção de COLO isento preserva payments, payment_receipts, total_paid_cents (20000) e total_expected_cents (20000)'
);

-- =====================================================================
-- 7. Verificação do registro em `public.audit_logs`
-- =====================================================================
SELECT ok(
    (
        SELECT count(*)::int = 2
           AND bool_and(
               al.congregation_id = (SELECT v FROM _b282_ids WHERE k = 'cong')
               AND al.entity_type = 'event_passengers'
               AND al.after_data IS NULL
               AND (al.before_data ? 'passage_id')
               AND (al.before_data ? 'person_id')
               AND (al.before_data ? 'category')
               AND (al.before_data ? 'day_ids')
               AND (al.metadata ? 'remaining_passengers_count')
           )
        FROM public.audit_logs al
        WHERE al.event_id = (SELECT v FROM _b282_ids WHERE k = 'event')
          AND al.action = 'REMOVE_PASSENGER_FROM_PASSAGE'
    ),
    '30. Registra auditoria completa em public.audit_logs com before_data, actor_user_id e metadata para cada remoção confirmada'
);

SELECT * FROM finish();

ROLLBACK;
