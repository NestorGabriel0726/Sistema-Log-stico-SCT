-- =====================================================================
-- Fase B.2.8.3A: Testes pgTAP — RPC `public.delete_passage` e
-- hardening de DELETE direto em `public.payments` e `public.payment_receipts`.
-- NÃO executar em produção; rodar apenas no PostgreSQL local.
-- =====================================================================

BEGIN;

SELECT plan(36);

CREATE TEMP TABLE _b283_ids (k TEXT PRIMARY KEY, v UUID NOT NULL);
GRANT ALL ON TABLE _b283_ids TO authenticated;

DO $$
DECLARE
    -- Usuários / perfis
    v_admin        UUID := gen_random_uuid();
    v_coord        UUID := gen_random_uuid();
    v_other_coord  UUID := gen_random_uuid();
    v_helper_del   UUID := gen_random_uuid();
    v_helper_edit  UUID := gen_random_uuid();
    v_captain      UUID := gen_random_uuid();
    v_cap_helper   UUID := gen_random_uuid();
    v_outsider     UUID := gen_random_uuid();

    -- Congregação e eventos
    v_cong         UUID := gen_random_uuid();
    v_event        UUID := gen_random_uuid();
    v_other_event  UUID := gen_random_uuid();
    v_arch_event   UUID := gen_random_uuid();
    v_comp_event   UUID := gen_random_uuid();

    -- Dias e veículo
    v_day1         UUID := gen_random_uuid();
    v_day2         UUID := gen_random_uuid();
    v_other_day    UUID := gen_random_uuid();
    v_arch_day     UUID := gen_random_uuid();
    v_comp_day     UUID := gen_random_uuid();
    v_vehicle      UUID := gen_random_uuid();

    -- Atribuições de acesso
    v_assign_coord       UUID := gen_random_uuid();
    v_assign_other_coord UUID := gen_random_uuid();
    v_assign_del         UUID := gen_random_uuid();
    v_assign_edit        UUID := gen_random_uuid();
    v_assign_cap         UUID := gen_random_uuid();
    v_assign_cap_helper  UUID := gen_random_uuid();

    -- Pessoa compartilhada entre v_event e v_other_event
    v_shared_person UUID := gen_random_uuid();
    v_other_pass    UUID := gen_random_uuid();
    v_other_pax     UUID := gen_random_uuid();
    v_other_pd      UUID := gen_random_uuid();

    -- Passagem A: elegível para exclusão pelo Admin (com COLO + responsável + passageiro em outro evento)
    v_pa_id         UUID := gen_random_uuid();
    v_pa_resp_pers  UUID := gen_random_uuid();
    v_pa_resp_pax   UUID := gen_random_uuid();
    v_pa_colo_pers  UUID := gen_random_uuid();
    v_pa_colo_pax   UUID := gen_random_uuid();
    v_pa_shared_pax UUID := gen_random_uuid();

    -- Passagem B: elegível para exclusão pelo Coordenador do evento
    v_pb_id         UUID := gen_random_uuid();
    v_pb_pers       UUID := gen_random_uuid();
    v_pb_pax        UUID := gen_random_uuid();

    -- Passagem C: elegível para exclusão pelo Ajudante com delete_passages
    v_pc_id         UUID := gen_random_uuid();
    v_pc_pers       UUID := gen_random_uuid();
    v_pc_pax        UUID := gen_random_uuid();

    -- Passagem D: cancelada (inativa)
    v_pd_canc_id    UUID := gen_random_uuid();
    v_pd_pers       UUID := gen_random_uuid();
    v_pd_pax        UUID := gen_random_uuid();

    -- Passagem E: evento arquivado
    v_pe_arch_id    UUID := gen_random_uuid();
    v_pe_pers       UUID := gen_random_uuid();
    v_pe_pax        UUID := gen_random_uuid();

    -- Passagem F: evento concluído
    v_pf_comp_id    UUID := gen_random_uuid();
    v_pf_pers       UUID := gen_random_uuid();
    v_pf_pax        UUID := gen_random_uuid();

    -- Passagem G: com pagamento (sem comprovante)
    v_pg_pay_id     UUID := gen_random_uuid();
    v_pg_pers       UUID := gen_random_uuid();
    v_pg_pax        UUID := gen_random_uuid();
    v_pg_payment    UUID := gen_random_uuid();

    -- Passagem H: com pagamento e comprovante
    v_ph_rec_id     UUID := gen_random_uuid();
    v_ph_pers       UUID := gen_random_uuid();
    v_ph_pax        UUID := gen_random_uuid();
    v_ph_payment    UUID := gen_random_uuid();
    v_ph_receipt    UUID := gen_random_uuid();

    -- Passagem I: com alocação ativa
    v_pi_act_id     UUID := gen_random_uuid();
    v_pi_pers       UUID := gen_random_uuid();
    v_pi_pax        UUID := gen_random_uuid();
    v_pi_pd         UUID := gen_random_uuid();

    -- Passagem J: com alocação histórica (DESISTED) apontando substituto da Passagem L
    v_pj_hist_id    UUID := gen_random_uuid();
    v_pj_pers       UUID := gen_random_uuid();
    v_pj_pax        UUID := gen_random_uuid();
    v_pj_pd         UUID := gen_random_uuid();
    v_pj_alloc      UUID := gen_random_uuid();

    -- Passagem K: com check-in registrado
    v_pk_chk_id     UUID := gen_random_uuid();
    v_pk_pers       UUID := gen_random_uuid();
    v_pk_pax        UUID := gen_random_uuid();
    v_pk_pd         UUID := gen_random_uuid();
    v_pk_alloc      UUID := gen_random_uuid();

    -- Passagem L: passageiro sem alocação própria, mas referenciado como replacement_passenger_id
    v_pl_rep_id     UUID := gen_random_uuid();
    v_pl_pers       UUID := gen_random_uuid();
    v_pl_pax        UUID := gen_random_uuid();

    -- Passagem M: passageiro designado como capitão operacional em `vehicles`
    v_pm_cap_id     UUID := gen_random_uuid();
    v_pm_pers       UUID := gen_random_uuid();
    v_pm_pax        UUID := gen_random_uuid();

    -- Passagem N: passageiro designado como ajudante de capitão em `event_staff`
    v_pn_staff_id   UUID := gen_random_uuid();
    v_pn_pers       UUID := gen_random_uuid();
    v_pn_pax        UUID := gen_random_uuid();

    -- Passagem O: responsável referenciado por COLO de outra passagem (defesa anômala)
    v_po_resp_id    UUID := gen_random_uuid();
    v_po_resp_pers  UUID := gen_random_uuid();
    v_po_resp_pax   UUID := gen_random_uuid();
    v_po_ext_pass   UUID := gen_random_uuid();
    v_po_ext_pers   UUID := gen_random_uuid();
    v_po_ext_colo   UUID := gen_random_uuid();
BEGIN
    INSERT INTO auth.users (
        id, email, encrypted_password, email_confirmed_at,
        created_at, updated_at, raw_app_meta_data, raw_user_meta_data, aud, role
    ) VALUES
        (v_admin,       'b283.admin@sct.test',      'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_coord,       'b283.coord@sct.test',      'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_other_coord, 'b283.ocoord@sct.test',     'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_helper_del,  'b283.helper.del@sct.test', 'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_helper_edit, 'b283.helper.edt@sct.test', 'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_captain,     'b283.captain@sct.test',    'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_cap_helper,  'b283.cap.hlp@sct.test',    'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
        (v_outsider,    'b283.outsider@sct.test',   'x', now(), now(), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated');

    INSERT INTO public.profiles (id, email, full_name) VALUES
        (v_admin,       'b283.admin@sct.test',      'Admin B283'),
        (v_coord,       'b283.coord@sct.test',      'Coordenador B283'),
        (v_other_coord, 'b283.ocoord@sct.test',     'Outro Coordenador B283'),
        (v_helper_del,  'b283.helper.del@sct.test', 'Helper Delete B283'),
        (v_helper_edit, 'b283.helper.edt@sct.test', 'Helper Edit Only B283'),
        (v_captain,     'b283.captain@sct.test',    'Captain B283'),
        (v_cap_helper,  'b283.cap.hlp@sct.test',    'Captain Helper B283'),
        (v_outsider,    'b283.outsider@sct.test',   'Outsider B283')
    ON CONFLICT (id) DO UPDATE SET full_name = EXCLUDED.full_name;

    INSERT INTO public.congregations (id, name, city, state)
    VALUES (v_cong, 'Congregacao B283', 'Curitiba', 'PR');

    -- Apenas v_admin é ADMIN; v_coord e demais são MEMBER na congregação
    INSERT INTO public.congregation_members (congregation_id, user_id, role, status) VALUES
        (v_cong, v_admin,       'ADMIN',  'ACTIVE'),
        (v_cong, v_coord,       'MEMBER', 'ACTIVE'),
        (v_cong, v_other_coord, 'MEMBER', 'ACTIVE'),
        (v_cong, v_helper_del,  'MEMBER', 'ACTIVE'),
        (v_cong, v_helper_edit, 'MEMBER', 'ACTIVE'),
        (v_cong, v_captain,     'MEMBER', 'ACTIVE'),
        (v_cong, v_cap_helper,  'MEMBER', 'ACTIVE');

    INSERT INTO public.events (
        id, congregation_id, theme, type, start_date, end_date,
        daily_fare_cents, minimum_paying_age, status, created_by
    ) VALUES
        (v_event,       v_cong, 'Evento B283 Ativo',     'CIRCUIT_ASSEMBLY',    DATE '2026-07-10', DATE '2026-07-11', 5000, 6, 'OPEN',      v_admin),
        (v_other_event, v_cong, 'Evento B283 Outro',     'REGIONAL_CONVENTION', DATE '2026-08-10', DATE '2026-08-10', 5000, 6, 'OPEN',      v_admin),
        (v_arch_event,  v_cong, 'Evento B283 Arquivado', 'CIRCUIT_ASSEMBLY',    DATE '2026-09-10', DATE '2026-09-10', 5000, 6, 'ARCHIVED',  v_admin),
        (v_comp_event,  v_cong, 'Evento B283 Concluido', 'CIRCUIT_ASSEMBLY',    DATE '2026-10-10', DATE '2026-10-10', 5000, 6, 'COMPLETED', v_admin);

    INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order) VALUES
        (v_day1,      v_event,       DATE '2026-07-10', 'Sexta',         1),
        (v_day2,      v_event,       DATE '2026-07-11', 'Sábado',        2),
        (v_other_day, v_other_event, DATE '2026-08-10', 'Dia Único',     1),
        (v_arch_day,  v_arch_event,  DATE '2026-09-10', 'Dia Arquivado', 1),
        (v_comp_day,  v_comp_event,  DATE '2026-10-10', 'Dia Concluído', 1);

    -- Pessoas para todos os cenários
    INSERT INTO public.people (id, congregation_id, full_name, normalized_name, document_type, document_number, birth_date) VALUES
        (v_shared_person, v_cong, 'Pessoa Compartilhada B283', 'pessoa compartilhada b283', 'RG', '11.111.111-1', DATE '1990-01-01'),
        (v_pa_resp_pers,  v_cong, 'Responsavel PA B283',       'responsavel pa b283',       'RG', '12.222.222-2', DATE '1988-02-02'),
        (v_pa_colo_pers,  v_cong, 'Colo PA B283',              'colo pa b283',              'CERTIDAO', 'CN-283-A', DATE '2023-03-03'),
        (v_pb_pers,       v_cong, 'Passageiro PB B283',        'passageiro pb b283',        'RG', '13.333.333-3', DATE '1991-04-04'),
        (v_pc_pers,       v_cong, 'Passageiro PC B283',        'passageiro pc b283',        'RG', '14.444.444-4', DATE '1992-05-05'),
        (v_pd_pers,       v_cong, 'Passageiro PD Canc',        'passageiro pd canc',        'RG', '15.555.555-5', DATE '1993-06-06'),
        (v_pe_pers,       v_cong, 'Passageiro PE Arch',        'passageiro pe arch',        'RG', '16.666.666-6', DATE '1994-07-07'),
        (v_pf_pers,       v_cong, 'Passageiro PF Comp',        'passageiro pf comp',        'RG', '17.777.777-7', DATE '1995-08-08'),
        (v_pg_pers,       v_cong, 'Passageiro PG Pay',         'passageiro pg pay',         'RG', '18.888.888-8', DATE '1985-09-09'),
        (v_ph_pers,       v_cong, 'Passageiro PH Rec',         'passageiro ph rec',         'RG', '19.999.999-9', DATE '1986-10-10'),
        (v_pi_pers,       v_cong, 'Passageiro PI Act',         'passageiro pi act',         'RG', '20.000.000-0', DATE '1987-11-11'),
        (v_pj_pers,       v_cong, 'Passageiro PJ Hist',        'passageiro pj hist',        'RG', '21.111.111-1', DATE '1988-12-12'),
        (v_pk_pers,       v_cong, 'Passageiro PK Chk',         'passageiro pk chk',         'RG', '22.222.222-2', DATE '1989-01-13'),
        (v_pl_pers,       v_cong, 'Passageiro PL Rep',         'passageiro pl rep',         'RG', '23.333.333-3', DATE '1990-02-14'),
        (v_pm_pers,       v_cong, 'Passageiro PM Cap',         'passageiro pm cap',         'RG', '24.444.444-4', DATE '1980-03-15'),
        (v_pn_pers,       v_cong, 'Passageiro PN Staff',       'passageiro pn staff',       'RG', '25.555.555-5', DATE '1981-04-16'),
        (v_po_resp_pers,  v_cong, 'Responsavel PO Ext',        'responsavel po ext',        'RG', '26.666.666-6', DATE '1982-05-17'),
        (v_po_ext_pers,   v_cong, 'Colo Externo PO',           'colo externo po',           'CERTIDAO', 'CN-283-O', DATE '2023-06-18');

    -- Veículo com v_pm_pers como capitão operacional
    INSERT INTO public.vehicles (
        id, event_id, name, physical_capacity, local_capacity,
        operational_captain_person_id, created_by
    ) VALUES (
        v_vehicle, v_event, 'Onibus 01 B283', 46, 46, v_pm_pers, v_admin
    );

    -- Staff com v_pn_pers como CAPTAIN_HELPER no evento
    INSERT INTO public.event_staff (event_id, person_id, role, assigned_vehicle_id)
    VALUES (v_event, v_pn_pers, 'CAPTAIN_HELPER', v_vehicle);

    -- Atribuições de acesso canônicas
    -- Coordenador em v_event
    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, created_by)
    VALUES (v_assign_coord, v_cong, v_coord, 'COORDINATOR', 'SPECIFIC_EVENT', v_admin);
    INSERT INTO public.access_assignment_events (assignment_id, event_id)
    VALUES (v_assign_coord, v_event);

    -- Coordenador apenas em v_other_event (não autorizado em v_event)
    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, created_by)
    VALUES (v_assign_other_coord, v_cong, v_other_coord, 'COORDINATOR', 'SPECIFIC_EVENT', v_admin);
    INSERT INTO public.access_assignment_events (assignment_id, event_id)
    VALUES (v_assign_other_coord, v_other_event);

    -- Ajudante com delete_passages em v_event
    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, created_by)
    VALUES (v_assign_del, v_cong, v_helper_del, 'COORDINATOR_HELPER', 'SPECIFIC_EVENT', v_admin);
    INSERT INTO public.access_assignment_events (assignment_id, event_id)
    VALUES (v_assign_del, v_event);
    INSERT INTO public.access_assignment_permissions (assignment_id, permission, is_granted)
    VALUES (v_assign_del, 'delete_passages', true);

    -- Ajudante apenas com edit_passages em v_event
    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, created_by)
    VALUES (v_assign_edit, v_cong, v_helper_edit, 'COORDINATOR_HELPER', 'SPECIFIC_EVENT', v_admin);
    INSERT INTO public.access_assignment_events (assignment_id, event_id)
    VALUES (v_assign_edit, v_event);
    INSERT INTO public.access_assignment_permissions (assignment_id, permission, is_granted)
    VALUES (v_assign_edit, 'edit_passages', true);

    -- Capitão e Ajudante de Capitão em v_event
    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, created_by)
    VALUES
        (v_assign_cap,        v_cong, v_captain,    'BUS_CAPTAIN',    'SPECIFIC_EVENT', v_admin),
        (v_assign_cap_helper, v_cong, v_cap_helper, 'CAPTAIN_HELPER', 'SPECIFIC_EVENT', v_admin);
    INSERT INTO public.access_assignment_events (assignment_id, event_id)
    VALUES
        (v_assign_cap,        v_event),
        (v_assign_cap_helper, v_event);
    INSERT INTO public.access_assignment_vehicles (assignment_id, vehicle_id)
    VALUES
        (v_assign_cap,        v_vehicle),
        (v_assign_cap_helper, v_vehicle);

    -- Participação de v_shared_person em v_other_event (deve permanecer intacta)
    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by)
    VALUES (v_other_pass, v_other_event, v_shared_person, 'Comprador Outro Evento', 'ACTIVE', v_admin);
    INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, category, status)
    VALUES (v_other_pax, v_other_event, v_shared_person, 'Pessoa Compartilhada B283', 'ADULT', 'ACTIVE');
    INSERT INTO public.passenger_days (id, event_passenger_id, event_day_id)
    VALUES (v_other_pd, v_other_pax, v_other_day);
    INSERT INTO public.passage_passengers (passage_id, event_passenger_id)
    VALUES (v_other_pass, v_other_pax);

    -- Passagem A: 3 passageiros (responsável + COLO + v_shared_person), sem pagamentos/operações
    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by)
    VALUES (v_pa_id, v_event, v_pa_resp_pers, 'Comprador PA', 'ACTIVE', v_admin);
    INSERT INTO public.event_passengers (
        id, event_id, person_id, full_name_snapshot, category,
        birth_date_snapshot, responsible_passenger_id, status
    ) VALUES
        (v_pa_resp_pax,   v_event, v_pa_resp_pers,  'Responsavel PA B283',       'ADULT', DATE '1988-02-02', NULL,          'ACTIVE'),
        (v_pa_colo_pax,   v_event, v_pa_colo_pers,  'Colo PA B283',              'COLO',  DATE '2023-03-03', v_pa_resp_pax, 'ACTIVE'),
        (v_pa_shared_pax, v_event, v_shared_person, 'Pessoa Compartilhada B283', 'ADULT', DATE '1990-01-01', NULL,          'ACTIVE');
    INSERT INTO public.passenger_days (event_passenger_id, event_day_id) VALUES
        (v_pa_resp_pax,   v_day1), (v_pa_resp_pax,   v_day2),
        (v_pa_colo_pax,   v_day1),
        (v_pa_shared_pax, v_day1), (v_pa_shared_pax, v_day2);
    INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES
        (v_pa_id, v_pa_resp_pax),
        (v_pa_id, v_pa_colo_pax),
        (v_pa_id, v_pa_shared_pax);

    -- Passagem B (para Coordenador excluir) e Passagem C (para Ajudante delete_passages excluir)
    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by) VALUES
        (v_pb_id, v_event, v_pb_pers, 'Comprador PB', 'ACTIVE', v_admin),
        (v_pc_id, v_event, v_pc_pers, 'Comprador PC', 'ACTIVE', v_admin);
    INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, category, status) VALUES
        (v_pb_pax, v_event, v_pb_pers, 'Passageiro PB B283', 'ADULT', 'ACTIVE'),
        (v_pc_pax, v_event, v_pc_pers, 'Passageiro PC B283', 'ADULT', 'ACTIVE');
    INSERT INTO public.passenger_days (event_passenger_id, event_day_id) VALUES
        (v_pb_pax, v_day1),
        (v_pc_pax, v_day1);
    INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES
        (v_pb_id, v_pb_pax),
        (v_pc_id, v_pc_pax);

    -- Passagem D (CANCELLED), E (evento ARCHIVED), F (evento COMPLETED)
    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by) VALUES
        (v_pd_canc_id, v_event,      v_pd_pers, 'Comprador PD', 'CANCELLED', v_admin),
        (v_pe_arch_id, v_arch_event, v_pe_pers, 'Comprador PE', 'ACTIVE',    v_admin),
        (v_pf_comp_id, v_comp_event, v_pf_pers, 'Comprador PF', 'ACTIVE',    v_admin);
    INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, category, status) VALUES
        (v_pd_pax, v_event,      v_pd_pers, 'Passageiro PD Canc', 'ADULT', 'ACTIVE'),
        (v_pe_pax, v_arch_event, v_pe_pers, 'Passageiro PE Arch', 'ADULT', 'ACTIVE'),
        (v_pf_pax, v_comp_event, v_pf_pers, 'Passageiro PF Comp', 'ADULT', 'ACTIVE');
    INSERT INTO public.passenger_days (event_passenger_id, event_day_id) VALUES
        (v_pd_pax, v_day1),
        (v_pe_pax, v_arch_day),
        (v_pf_pax, v_comp_day);
    INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES
        (v_pd_canc_id, v_pd_pax),
        (v_pe_arch_id, v_pe_pax),
        (v_pf_comp_id, v_pf_pax);

    -- Passagem G (com pagamento sem comprovante)
    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by)
    VALUES (v_pg_pay_id, v_event, v_pg_pers, 'Comprador PG', 'ACTIVE', v_admin);
    INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, category, status)
    VALUES (v_pg_pax, v_event, v_pg_pers, 'Passageiro PG Pay', 'ADULT', 'ACTIVE');
    INSERT INTO public.passenger_days (event_passenger_id, event_day_id)
    VALUES (v_pg_pax, v_day1);
    INSERT INTO public.passage_passengers (passage_id, event_passenger_id)
    VALUES (v_pg_pay_id, v_pg_pax);
    INSERT INTO public.payments (id, passage_id, amount_cents, payment_method, paid_at, registered_by)
    VALUES (v_pg_payment, v_pg_pay_id, 5000, 'PIX', now(), v_admin);

    -- Passagem H (com pagamento e comprovante)
    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by)
    VALUES (v_ph_rec_id, v_event, v_ph_pers, 'Comprador PH', 'ACTIVE', v_admin);
    INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, category, status)
    VALUES (v_ph_pax, v_event, v_ph_pers, 'Passageiro PH Rec', 'ADULT', 'ACTIVE');
    INSERT INTO public.passenger_days (event_passenger_id, event_day_id)
    VALUES (v_ph_pax, v_day1);
    INSERT INTO public.passage_passengers (passage_id, event_passenger_id)
    VALUES (v_ph_rec_id, v_ph_pax);
    INSERT INTO public.payments (id, passage_id, amount_cents, payment_method, paid_at, registered_by)
    VALUES (v_ph_payment, v_ph_rec_id, 5000, 'CASH', now(), v_admin);
    INSERT INTO public.payment_receipts (id, payment_id, storage_path, file_name, mime_type, uploaded_by)
    VALUES (v_ph_receipt, v_ph_payment, v_event::TEXT || '/' || v_ph_payment::TEXT || '/recibo.pdf', 'recibo.pdf', 'application/pdf', v_admin);

    -- Passagens I (alocação ativa), J (alocação histórica DESISTED), K (check-in), L (replacement_passenger_id)
    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by) VALUES
        (v_pi_act_id,  v_event, v_pi_pers, 'Comprador PI', 'ACTIVE', v_admin),
        (v_pj_hist_id, v_event, v_pj_pers, 'Comprador PJ', 'ACTIVE', v_admin),
        (v_pk_chk_id,  v_event, v_pk_pers, 'Comprador PK', 'ACTIVE', v_admin),
        (v_pl_rep_id,  v_event, v_pl_pers, 'Comprador PL', 'ACTIVE', v_admin);
    INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, category, status) VALUES
        (v_pi_pax, v_event, v_pi_pers, 'Passageiro PI Act',  'ADULT', 'ACTIVE'),
        (v_pj_pax, v_event, v_pj_pers, 'Passageiro PJ Hist', 'ADULT', 'ACTIVE'),
        (v_pk_pax, v_event, v_pk_pers, 'Passageiro PK Chk',  'ADULT', 'ACTIVE'),
        (v_pl_pax, v_event, v_pl_pers, 'Passageiro PL Rep',  'ADULT', 'ACTIVE');
    INSERT INTO public.passenger_days (id, event_passenger_id, event_day_id) VALUES
        (v_pi_pd, v_pi_pax, v_day1),
        (v_pj_pd, v_pj_pax, v_day1),
        (v_pk_pd, v_pk_pax, v_day1);
    INSERT INTO public.passenger_days (event_passenger_id, event_day_id)
    VALUES (v_pl_pax, v_day1);
    INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES
        (v_pi_act_id,  v_pi_pax),
        (v_pj_hist_id, v_pj_pax),
        (v_pk_chk_id,  v_pk_pax),
        (v_pl_rep_id,  v_pl_pax);

    INSERT INTO public.passenger_allocations (passenger_day_id, vehicle_id, position, status, assigned_by)
    VALUES (v_pi_pd, v_vehicle, 1, 'ACTIVE', v_admin);

    INSERT INTO public.passenger_allocations (
        id, passenger_day_id, vehicle_id, position, status, assigned_by,
        desisted_at, desisted_by, desisted_reason, replacement_passenger_id
    ) VALUES (
        v_pj_alloc, v_pj_pd, v_vehicle, 2, 'DESISTED', v_admin,
        now(), v_admin, 'Desistência prévia', v_pl_pax
    );

    INSERT INTO public.passenger_allocations (id, passenger_day_id, vehicle_id, position, status, assigned_by)
    VALUES (v_pk_alloc, v_pk_pd, v_vehicle, 3, 'ACTIVE', v_admin);

    INSERT INTO public.check_ins (event_day_id, passenger_allocation_id, passenger_id, vehicle_id, trip_direction, performed_by)
    VALUES (v_day1, v_pk_alloc, v_pk_pax, v_vehicle, 'OUTBOUND', v_admin);

    -- Passagens M (capitão em vehicles) e N (ajudante de capitão em event_staff)
    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by) VALUES
        (v_pm_cap_id,   v_event, v_pm_pers, 'Comprador PM', 'ACTIVE', v_admin),
        (v_pn_staff_id, v_event, v_pn_pers, 'Comprador PN', 'ACTIVE', v_admin);
    INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, category, status) VALUES
        (v_pm_pax, v_event, v_pm_pers, 'Passageiro PM Cap',   'ADULT', 'ACTIVE'),
        (v_pn_pax, v_event, v_pn_pers, 'Passageiro PN Staff', 'ADULT', 'ACTIVE');
    INSERT INTO public.passenger_days (event_passenger_id, event_day_id) VALUES
        (v_pm_pax, v_day1),
        (v_pn_pax, v_day1);
    INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES
        (v_pm_cap_id,   v_pm_pax),
        (v_pn_staff_id, v_pn_pax);

    -- Passagem O: responsável referenciado por COLO em outra passagem (cenário defensivo)
    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by) VALUES
        (v_po_resp_id,  v_event, v_po_resp_pers, 'Comprador PO Resp', 'ACTIVE', v_admin),
        (v_po_ext_pass, v_event, v_po_ext_pers,  'Comprador PO Ext',  'ACTIVE', v_admin);
    INSERT INTO public.event_passengers (
        id, event_id, person_id, full_name_snapshot, category,
        birth_date_snapshot, responsible_passenger_id, status
    ) VALUES
        (v_po_resp_pax, v_event, v_po_resp_pers, 'Responsavel PO Ext', 'ADULT', DATE '1982-05-17', NULL,          'ACTIVE'),
        (v_po_ext_colo, v_event, v_po_ext_pers,  'Colo Externo PO',    'COLO',  DATE '2023-06-18', v_po_resp_pax, 'ACTIVE');
    INSERT INTO public.passenger_days (event_passenger_id, event_day_id) VALUES
        (v_po_resp_pax, v_day1),
        (v_po_ext_colo, v_day1);
    INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES
        (v_po_resp_id,  v_po_resp_pax),
        (v_po_ext_pass, v_po_ext_colo);

    INSERT INTO _b283_ids (k, v) VALUES
        ('admin', v_admin), ('coord', v_coord), ('other_coord', v_other_coord),
        ('helper_del', v_helper_del), ('helper_edit', v_helper_edit),
        ('captain', v_captain), ('cap_helper', v_cap_helper), ('outsider', v_outsider),
        ('cong', v_cong), ('event', v_event), ('other_event', v_other_event),
        ('arch_event', v_arch_event), ('comp_event', v_comp_event),
        ('shared_person', v_shared_person), ('other_pass', v_other_pass),
        ('other_pax', v_other_pax), ('other_pd', v_other_pd),
        ('pa_id', v_pa_id), ('pa_resp_pers', v_pa_resp_pers), ('pa_resp_pax', v_pa_resp_pax),
        ('pa_colo_pers', v_pa_colo_pers), ('pa_colo_pax', v_pa_colo_pax), ('pa_shared_pax', v_pa_shared_pax),
        ('pb_id', v_pb_id), ('pb_pax', v_pb_pax),
        ('pc_id', v_pc_id), ('pc_pax', v_pc_pax),
        ('pd_canc_id', v_pd_canc_id), ('pe_arch_id', v_pe_arch_id), ('pf_comp_id', v_pf_comp_id),
        ('pg_pay_id', v_pg_pay_id), ('pg_pax', v_pg_pax), ('pg_payment', v_pg_payment),
        ('ph_rec_id', v_ph_rec_id), ('ph_pax', v_ph_pax), ('ph_payment', v_ph_payment), ('ph_receipt', v_ph_receipt),
        ('pi_act_id', v_pi_act_id), ('pi_pax', v_pi_pax),
        ('pj_hist_id', v_pj_hist_id), ('pj_pax', v_pj_pax),
        ('pk_chk_id', v_pk_chk_id), ('pk_pax', v_pk_pax),
        ('pl_rep_id', v_pl_rep_id), ('pl_pax', v_pl_pax),
        ('pm_cap_id', v_pm_cap_id), ('pm_pax', v_pm_pax),
        ('pn_staff_id', v_pn_staff_id), ('pn_pax', v_pn_pax),
        ('po_resp_id', v_po_resp_id), ('po_resp_pax', v_po_resp_pax);
END;
$$;

-- =====================================================================
-- 1. Metadados de segurança da RPC e Hardening de privilégios/policies
-- =====================================================================

SELECT ok(
    EXISTS (
        SELECT 1
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'delete_passage'
          AND p.prosecdef = true
          AND EXISTS (
              SELECT 1
              FROM unnest(p.proconfig) cfg
              WHERE cfg IN ('search_path=', 'search_path=""')
          )
    )
    AND NOT has_function_privilege('public', 'public.delete_passage(uuid)', 'EXECUTE')
    AND NOT has_function_privilege('anon', 'public.delete_passage(uuid)', 'EXECUTE')
    AND has_function_privilege('authenticated', 'public.delete_passage(uuid)', 'EXECUTE')
    AND has_function_privilege('service_role', 'public.delete_passage(uuid)', 'EXECUTE'),
    '1. RPC public.delete_passage é SECURITY DEFINER, search_path vazio, revogada de PUBLIC/anon e liberada apenas a authenticated/service_role'
);

SELECT ok(
    NOT has_table_privilege('public', 'public.payments', 'DELETE')
    AND NOT has_table_privilege('anon', 'public.payments', 'DELETE')
    AND NOT has_table_privilege('authenticated', 'public.payments', 'DELETE')
    AND NOT has_table_privilege('public', 'public.payment_receipts', 'DELETE')
    AND NOT has_table_privilege('anon', 'public.payment_receipts', 'DELETE')
    AND NOT has_table_privilege('authenticated', 'public.payment_receipts', 'DELETE')
    AND NOT EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public'
          AND tablename IN ('payments', 'payment_receipts')
          AND cmd = 'DELETE'
    ),
    '2. Hardening: DELETE direto revogado de PUBLIC/anon/authenticated e policies FOR DELETE removidas em payments e payment_receipts'
);

-- =====================================================================
-- 2. Autorização (não autenticado, sem permissão, outro evento, capitão/ajudante)
-- =====================================================================

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '', true);
SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pa_id')); $$,
    '%PERMISSION_DENIED%',
    '3. Usuário não autenticado (auth.uid NULL) recebe PERMISSION_DENIED'
);

-- Externo e Coordenador de outro evento
SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b283_ids WHERE k = 'outsider'), true);
SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pa_id')); $$,
    '%PERMISSION_DENIED%',
    '4a. Usuário sem acesso ao evento recebe PERMISSION_DENIED'
);

SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b283_ids WHERE k = 'other_coord'), true);
SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pa_id')); $$,
    '%PERMISSION_DENIED%',
    '4b. Coordenador de outro evento recebe PERMISSION_DENIED'
);

-- Ajudante sem delete_passages (apenas edit_passages)
SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b283_ids WHERE k = 'helper_edit'), true);
SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pa_id')); $$,
    '%PERMISSION_DENIED%',
    '5. COORDINATOR_HELPER sem flag delete_passages recebe PERMISSION_DENIED'
);

-- Capitão e Ajudante de Capitão
SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b283_ids WHERE k = 'captain'), true);
SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pa_id')); $$,
    '%PERMISSION_DENIED%',
    '6a. BUS_CAPTAIN recebe PERMISSION_DENIED'
);

SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b283_ids WHERE k = 'cap_helper'), true);
SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pa_id')); $$,
    '%PERMISSION_DENIED%',
    '6b. CAPTAIN_HELPER recebe PERMISSION_DENIED'
);

-- =====================================================================
-- 3. Integridade de passagem e estado do evento
-- =====================================================================

SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b283_ids WHERE k = 'admin'), true);

SELECT throws_like(
    $$ SELECT public.delete_passage('99999999-9999-4999-8999-999999999999'::UUID); $$,
    '%PASSAGE_NOT_FOUND%',
    '7. Passagem inexistente retorna PASSAGE_NOT_FOUND'
);

SELECT throws_like(
    $$ SELECT public.delete_passage(NULL::UUID); $$,
    '%PASSAGE_NOT_FOUND%',
    '8. Passagem NULL retorna PASSAGE_NOT_FOUND'
);

SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pd_canc_id')); $$,
    '%PASSAGE_NOT_ACTIVE%',
    '9. Passagem CANCELLED retorna PASSAGE_NOT_ACTIVE'
);

SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pe_arch_id')); $$,
    '%EVENT_NOT_ACCEPTING_OPERATIONS%',
    '10. Passagem em evento ARCHIVED retorna EVENT_NOT_ACCEPTING_OPERATIONS'
);

SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pf_comp_id')); $$,
    '%EVENT_NOT_ACCEPTING_OPERATIONS%',
    '11. Passagem em evento COMPLETED retorna EVENT_NOT_ACCEPTING_OPERATIONS'
);

-- =====================================================================
-- 4. Proteções financeiras e atomicidade
-- =====================================================================

SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pg_pay_id')); $$,
    '%PASSAGE_HAS_PAYMENTS%',
    '12. Passagem com pagamento bloqueada com PASSAGE_HAS_PAYMENTS'
);

SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'ph_rec_id')); $$,
    '%PASSAGE_HAS_PAYMENTS%',
    '13. Passagem com pagamento e comprovante bloqueada com PASSAGE_HAS_PAYMENTS'
);

RESET ROLE;
SELECT ok(
    EXISTS (SELECT 1 FROM public.passages WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pg_pay_id'))
    AND EXISTS (SELECT 1 FROM public.event_passengers WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pg_pax'))
    AND EXISTS (SELECT 1 FROM public.payments WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pg_payment'))
    AND EXISTS (SELECT 1 FROM public.passages WHERE id = (SELECT v FROM _b283_ids WHERE k = 'ph_rec_id'))
    AND EXISTS (SELECT 1 FROM public.event_passengers WHERE id = (SELECT v FROM _b283_ids WHERE k = 'ph_pax'))
    AND EXISTS (SELECT 1 FROM public.payments WHERE id = (SELECT v FROM _b283_ids WHERE k = 'ph_payment'))
    AND EXISTS (SELECT 1 FROM public.payment_receipts WHERE id = (SELECT v FROM _b283_ids WHERE k = 'ph_receipt')),
    '14. Atomicidade financeira: falhas por pagamento/comprovante preservam 100% de passages, event_passengers, payments e payment_receipts'
);

-- =====================================================================
-- 5. Proteções operacionais, equipe, COLO externo e atomicidade
-- =====================================================================

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b283_ids WHERE k = 'admin'), true);

SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pi_act_id')); $$,
    '%PASSAGE_HAS_OPERATIONAL_RECORDS%',
    '15. Passagem com alocação ativa bloqueada com PASSAGE_HAS_OPERATIONAL_RECORDS'
);

SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pj_hist_id')); $$,
    '%PASSAGE_HAS_OPERATIONAL_RECORDS%',
    '16. Passagem com alocação histórica (DESISTED) bloqueada com PASSAGE_HAS_OPERATIONAL_RECORDS'
);

SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pk_chk_id')); $$,
    '%PASSAGE_HAS_OPERATIONAL_RECORDS%',
    '17. Passagem com check-in bloqueada com PASSAGE_HAS_OPERATIONAL_RECORDS'
);

SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pl_rep_id')); $$,
    '%PASSAGE_HAS_OPERATIONAL_RECORDS%',
    '18. Passagem com passageiro em replacement_passenger_id bloqueada com PASSAGE_HAS_OPERATIONAL_RECORDS'
);

SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pm_cap_id')); $$,
    '%CANNOT_REMOVE_VEHICLE_STAFF_PASSENGER%',
    '19. Passagem com capitão designado em vehicles bloqueada com CANNOT_REMOVE_VEHICLE_STAFF_PASSENGER'
);

SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pn_staff_id')); $$,
    '%CANNOT_REMOVE_VEHICLE_STAFF_PASSENGER%',
    '20. Passagem com ajudante designado em event_staff bloqueada com CANNOT_REMOVE_VEHICLE_STAFF_PASSENGER'
);

SELECT throws_like(
    $$ SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'po_resp_id')); $$,
    '%CANNOT_REMOVE_COLO_RESPONSIBLE%',
    '21. Passagem cujo passageiro é responsável de COLO externo bloqueada com CANNOT_REMOVE_COLO_RESPONSIBLE'
);

RESET ROLE;
SELECT ok(
    EXISTS (SELECT 1 FROM public.passages WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pi_act_id'))
    AND EXISTS (SELECT 1 FROM public.event_passengers WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pi_pax'))
    AND EXISTS (SELECT 1 FROM public.passages WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pj_hist_id'))
    AND EXISTS (SELECT 1 FROM public.event_passengers WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pj_pax'))
    AND EXISTS (SELECT 1 FROM public.passages WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pk_chk_id'))
    AND EXISTS (SELECT 1 FROM public.event_passengers WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pk_pax'))
    AND EXISTS (SELECT 1 FROM public.passages WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pl_rep_id'))
    AND EXISTS (SELECT 1 FROM public.event_passengers WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pl_pax'))
    AND EXISTS (SELECT 1 FROM public.passages WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pm_cap_id'))
    AND EXISTS (SELECT 1 FROM public.passages WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pn_staff_id'))
    AND EXISTS (SELECT 1 FROM public.passages WHERE id = (SELECT v FROM _b283_ids WHERE k = 'po_resp_id')),
    '22. Atomicidade operacional: nenhuma remoção parcial ocorreu em nenhuma passagem bloqueada'
);

-- =====================================================================
-- 6. Exclusões válidas (Admin com COLO+responsável+outro evento, Coordenador, Ajudante delete_passages)
-- =====================================================================

-- 6a. Admin exclui Passagem A (responsável + COLO + passageiro em outro evento)
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b283_ids WHERE k = 'admin'), true);

SELECT ok(
    (
        WITH res AS (
            SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pa_id')) AS payload
        )
        SELECT (payload->>'success')::BOOLEAN = true
           AND (payload->>'passage_id')::UUID = (SELECT v FROM _b283_ids WHERE k = 'pa_id')
           AND (payload->>'event_id')::UUID = (SELECT v FROM _b283_ids WHERE k = 'event')
           AND (payload->>'removed_passengers_count')::INTEGER = 3
           AND (payload->>'removed_colo_count')::INTEGER = 1
        FROM res
    ),
    '23. Admin exclui passagem elegível com responsável + COLO + passageiro em outro evento na ordem segura'
);

-- 6b. Coordenador do evento exclui Passagem B
SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b283_ids WHERE k = 'coord'), true);
SELECT ok(
    (
        WITH res AS (
            SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pb_id')) AS payload
        )
        SELECT (payload->>'success')::BOOLEAN = true
           AND (payload->>'removed_passengers_count')::INTEGER = 1
        FROM res
    ),
    '24. Coordenador do evento (não-admin) exclui passagem elegível com sucesso'
);

-- 6c. COORDINATOR_HELPER com flag delete_passages exclui Passagem C
SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b283_ids WHERE k = 'helper_del'), true);
SELECT ok(
    (
        WITH res AS (
            SELECT public.delete_passage((SELECT v FROM _b283_ids WHERE k = 'pc_id')) AS payload
        )
        SELECT (payload->>'success')::BOOLEAN = true
           AND (payload->>'removed_passengers_count')::INTEGER = 1
        FROM res
    ),
    '25. COORDINATOR_HELPER com permissão explícita delete_passages exclui passagem elegível com sucesso'
);

-- Conferência pós-exclusão (remoção completa + preservação de people, outros eventos, pagamentos e auditoria)
RESET ROLE;

SELECT ok(
    NOT EXISTS (SELECT 1 FROM public.passages WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pa_id'))
    AND NOT EXISTS (SELECT 1 FROM public.passage_passengers WHERE passage_id = (SELECT v FROM _b283_ids WHERE k = 'pa_id'))
    AND NOT EXISTS (
        SELECT 1 FROM public.event_passengers
        WHERE id IN (
            (SELECT v FROM _b283_ids WHERE k = 'pa_resp_pax'),
            (SELECT v FROM _b283_ids WHERE k = 'pa_colo_pax'),
            (SELECT v FROM _b283_ids WHERE k = 'pa_shared_pax')
        )
    )
    AND NOT EXISTS (
        SELECT 1 FROM public.passenger_days
        WHERE event_passenger_id IN (
            (SELECT v FROM _b283_ids WHERE k = 'pa_resp_pax'),
            (SELECT v FROM _b283_ids WHERE k = 'pa_colo_pax'),
            (SELECT v FROM _b283_ids WHERE k = 'pa_shared_pax')
        )
    ),
    '26. Registros da passagem excluída (passages, passage_passengers, event_passengers e passenger_days) foram integralmente removidos'
);

SELECT ok(
    EXISTS (SELECT 1 FROM public.people WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pa_resp_pers'))
    AND EXISTS (SELECT 1 FROM public.people WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pa_colo_pers'))
    AND EXISTS (SELECT 1 FROM public.people WHERE id = (SELECT v FROM _b283_ids WHERE k = 'shared_person'))
    AND EXISTS (SELECT 1 FROM public.passages WHERE id = (SELECT v FROM _b283_ids WHERE k = 'other_pass'))
    AND EXISTS (SELECT 1 FROM public.event_passengers WHERE id = (SELECT v FROM _b283_ids WHERE k = 'other_pax'))
    AND EXISTS (SELECT 1 FROM public.passenger_days WHERE id = (SELECT v FROM _b283_ids WHERE k = 'other_pd'))
    AND EXISTS (SELECT 1 FROM public.payments WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pg_payment'))
    AND EXISTS (SELECT 1 FROM public.payments WHERE id = (SELECT v FROM _b283_ids WHERE k = 'ph_payment'))
    AND EXISTS (SELECT 1 FROM public.payment_receipts WHERE id = (SELECT v FROM _b283_ids WHERE k = 'ph_receipt')),
    '27. people, participação em outro evento e pagamentos/comprovantes de outras passagens permanecem 100% preservados'
);

SELECT ok(
    EXISTS (
        SELECT 1
        FROM public.audit_logs al
        WHERE al.action = 'DELETE_PASSAGE'
          AND al.entity_type = 'passages'
          AND al.entity_id = (SELECT v FROM _b283_ids WHERE k = 'pa_id')
          AND al.actor_user_id = (SELECT v FROM _b283_ids WHERE k = 'admin')
          AND al.event_id = (SELECT v FROM _b283_ids WHERE k = 'event')
          AND al.before_data->>'buyer_name_snapshot' = 'Comprador PA'
          AND jsonb_array_length(al.before_data->'passengers') = 3
          AND (al.metadata->>'removed_passengers_count')::INTEGER = 3
          AND (al.metadata->>'removed_colo_count')::INTEGER = 1
    ),
    '28. audit_logs registra DELETE_PASSAGE com before_data completo da passagem/passageiros e metadata'
);

-- =====================================================================
-- 7. Hardening financeiro na prática + preservação de fluxos legítimos
-- =====================================================================

-- Mesmo como Admin/Coordenador autenticado, DELETE direto em payments e payment_receipts falha
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b283_ids WHERE k = 'coord'), true);

SELECT throws_ok(
    $$ DELETE FROM public.payments WHERE id = (SELECT v FROM _b283_ids WHERE k = 'pg_payment'); $$,
    '42501',
    NULL,
    '29. Coordenador autenticado é bloqueado (42501) ao tentar DELETE direto em public.payments'
);

SELECT throws_ok(
    $$ DELETE FROM public.payment_receipts WHERE id = (SELECT v FROM _b283_ids WHERE k = 'ph_receipt'); $$,
    '42501',
    NULL,
    '30. Coordenador autenticado é bloqueado (42501) ao tentar DELETE direto em public.payment_receipts'
);

-- Operações legítimas preservadas: SELECT em payments/payment_receipts, INSERT em payment_receipts,
-- record_payment e validação do bucket payment-receipts (SELECT/INSERT)
SELECT ok(
    (SELECT count(*) FROM public.payments WHERE id = (SELECT v FROM _b283_ids WHERE k = 'ph_payment')) = 1
    AND (SELECT count(*) FROM public.payment_receipts WHERE id = (SELECT v FROM _b283_ids WHERE k = 'ph_receipt')) = 1
    AND public.can_access_receipt_storage_path(
        (SELECT v::TEXT FROM _b283_ids WHERE k = 'event') || '/' || (SELECT v::TEXT FROM _b283_ids WHERE k = 'ph_payment') || '/novo.pdf',
        'SELECT'
    ) = true
    AND public.can_access_receipt_storage_path(
        (SELECT v::TEXT FROM _b283_ids WHERE k = 'event') || '/' || (SELECT v::TEXT FROM _b283_ids WHERE k = 'ph_payment') || '/novo.pdf',
        'INSERT'
    ) = true
    AND (
        (public.record_payment((SELECT v FROM _b283_ids WHERE k = 'pg_pay_id'), 2500, 'PIX'::public.payment_method, 'Adicional'))->>'success'
    )::BOOLEAN = true,
    '31. Operações legítimas (leitura de payments/receipts, bucket payment-receipts SELECT/INSERT e record_payment) continuam funcionando'
);

SELECT ok(
    NOT public.can_access_receipt_storage_path(
      (SELECT v::TEXT FROM _b283_ids WHERE k='event') || '/' ||
      (SELECT v::TEXT FROM _b283_ids WHERE k='ph_payment') || '/novo.pdf',
      'DELETE'),
    'Coordenador não pode apagar objeto diretamente e comprometer comprovantes'
);

-- O vínculo de metadados exige objeto correspondente no bucket privado.
SELECT throws_ok(
    $receipt$ INSERT INTO public.payment_receipts (payment_id, storage_path, file_name, mime_type, uploaded_by)
       VALUES (
         (SELECT v FROM _b283_ids WHERE k = 'ph_payment'),
         (SELECT v::TEXT FROM _b283_ids WHERE k = 'event') || '/' || (SELECT v::TEXT FROM _b283_ids WHERE k = 'ph_payment') || '/extra.webp',
         'extra.webp', 'image/webp', (SELECT v FROM _b283_ids WHERE k = 'coord')
       ); $receipt$,
    '42501', NULL,
    'Metadados sem objeto correspondente no Storage são rejeitados'
);
-- Fixture transacional: simula o objeto que o Storage API grava antes dos
-- metadados. A integração HTTP verifica o upload real separadamente.
RESET ROLE;
INSERT INTO storage.objects (bucket_id, name)
VALUES ('payment-receipts',
    (SELECT v::TEXT FROM _b283_ids WHERE k = 'event') || '/' ||
    (SELECT v::TEXT FROM _b283_ids WHERE k = 'ph_payment') || '/extra.webp');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', (SELECT v::text FROM _b283_ids WHERE k = 'coord'), true);

-- Inserção legítima de metadados de comprovante + preservação de service_role
INSERT INTO public.payment_receipts (payment_id, storage_path, file_name, mime_type, uploaded_by)
VALUES (
    (SELECT v FROM _b283_ids WHERE k = 'ph_payment'),
    (SELECT v::TEXT FROM _b283_ids WHERE k = 'event') || '/' || (SELECT v::TEXT FROM _b283_ids WHERE k = 'ph_payment') || '/extra.webp',
    'extra.webp',
    'image/webp',
    (SELECT v FROM _b283_ids WHERE k = 'coord')
);

RESET ROLE;
SELECT ok(
    EXISTS (
        SELECT 1 FROM public.payment_receipts
        WHERE payment_id = (SELECT v FROM _b283_ids WHERE k = 'ph_payment')
          AND file_name = 'extra.webp'
    )
    AND has_table_privilege('service_role', 'public.payments', 'SELECT')
    AND has_table_privilege('service_role', 'public.payments', 'INSERT')
    AND has_table_privilege('service_role', 'public.payments', 'UPDATE')
    AND has_table_privilege('service_role', 'public.payments', 'DELETE')
    AND has_table_privilege('service_role', 'public.payment_receipts', 'SELECT')
    AND has_table_privilege('service_role', 'public.payment_receipts', 'INSERT')
    AND has_table_privilege('service_role', 'public.payment_receipts', 'DELETE'),
    '32. INSERT legítimo em payment_receipts funciona e privilégios administrativos de service_role permanecem preservados'
);

SELECT * FROM finish();
ROLLBACK;
