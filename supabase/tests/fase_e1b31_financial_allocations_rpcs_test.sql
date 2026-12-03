-- =====================================================================
-- Fase E.1B.3.1 — pgTAP: RPCs financeiras essenciais
--   - public.record_payment(...)
--   - public.reconcile_payment_allocations(UUID, JSONB)
--   - public.void_payment(UUID, TEXT)
--
-- Cobre integralmente:
-- 1. Governança SECURITY DEFINER, search_path = '', assinatura única de
--    `record_payment`, permissões explícitas de EXECUTE e manutenção de
--    `allocate_passenger` / `relocate_passenger` revogadas de `authenticated`.
-- 2. Permissões dos perfis: Admin e Coordenador autorizados; Ajudante do
--    Coordenador com leitura financeira integral mas sem escrita; Capitão,
--    Ajudante de veículo, Admin externo e anônimo/sem JWT bloqueados.
-- 3. Pagamento parcial, integral e compartilhado (`record_payment` atômico) e
--    contabilização única de `payments.amount_cents` em `passage_financial_summary`.
-- 4. Rateio conhecido vazio (`allocations_known = true`, `[]`) e pagamento
--    legado (`allocations_known = false`, inclusive chamada de 4 argumentos).
-- 5. Validações de passagem, evento, pagador, passageiro pagante, vínculo com
--    `passenger_day`, duplicidade, super-rateio e ausência de valores
--    financeiros em mensagens de erro operacional.
-- 6. Atomicidade em caso de falha em `record_payment` e
--    `reconcile_payment_allocations`.
-- 7. Reconciliação válida (legado -> explícito, redistribuição com redução +
--    aumento na mesma chamada) e inválida (omissão de destinação existente,
--    super-rateio, pagamento `VOIDED`).
-- 8. Estorno lógico (`void_payment`), exclusão da receita e da cobertura ativa,
--    preservação integral de pagamentos, rateios e comprovantes (`payment_receipts`).
-- 9. Proteção da cobertura financeira das alocações ativas de veículos
--    (`passenger_allocations.status = 'ACTIVE'`) para rateios explícitos,
--    pagamentos legados e `COLO` isento.
-- 10. Regressões das invariantes estruturais aprovadas na E.1B.2.
-- =====================================================================

BEGIN;

SELECT plan(58);

CREATE OR REPLACE FUNCTION pg_temp._e1b31_set_jwt(p_uid UUID, p_email TEXT)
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

CREATE OR REPLACE FUNCTION pg_temp._e1b31_clear_jwt()
RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
    PERFORM set_config('request.jwt.claims', '{}', true);
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claim.role', 'anon', true);
END;
$$;

CREATE TEMP TABLE _e1b31_ids (
    k TEXT PRIMARY KEY,
    v UUID NOT NULL
) ON COMMIT DROP;
GRANT SELECT, INSERT, UPDATE ON TABLE _e1b31_ids TO authenticated, service_role;

DO $$
DECLARE
    v_cong UUID := 'e1b31000-0000-4000-8000-000000000001';
    v_cong_other UUID := 'e1b31000-0000-4000-8000-000000000002';

    v_admin UUID := 'e1b31100-0000-4000-8000-000000000001';
    v_coord UUID := 'e1b31100-0000-4000-8000-000000000002';
    v_helper UUID := 'e1b31100-0000-4000-8000-000000000003';
    v_captain UUID := 'e1b31100-0000-4000-8000-000000000004';
    v_cap_helper UUID := 'e1b31100-0000-4000-8000-000000000005';
    v_other_admin UUID := 'e1b31100-0000-4000-8000-000000000006';

    v_ev UUID := 'e1b31200-0000-4000-8000-000000000001';
    v_ev_completed UUID := 'e1b31200-0000-4000-8000-000000000002';

    v_day_1 UUID := 'e1b31300-0000-4000-8000-000000000001';
    v_day_2 UUID := 'e1b31300-0000-4000-8000-000000000002';
    v_day_comp UUID := 'e1b31300-0000-4000-8000-000000000003';

    v_veh UUID := 'e1b31400-0000-4000-8000-000000000001';

    v_pe_buyer UUID := 'e1b31500-0000-4000-8000-000000000001';
    v_pe_ana UUID := 'e1b31500-0000-4000-8000-000000000002';
    v_pe_bruno UUID := 'e1b31500-0000-4000-8000-000000000003';
    v_pe_colo_exempt UUID := 'e1b31500-0000-4000-8000-000000000004';
    v_pe_colo_paying UUID := 'e1b31500-0000-4000-8000-000000000005';
    v_pe_canc UUID := 'e1b31500-0000-4000-8000-000000000006';
    v_pe_other_pass UUID := 'e1b31500-0000-4000-8000-000000000007';
    v_pe_other_cong UUID := 'e1b31500-0000-4000-8000-000000000008';
    v_pe_cov_exp UUID := 'e1b31500-0000-4000-8000-000000000009';
    v_pe_cov_leg UUID := 'e1b31500-0000-4000-8000-000000000010';
    v_pe_payer_friend UUID := 'e1b31500-0000-4000-8000-000000000011';
    v_pe_colo_baby_2 UUID := 'e1b31500-0000-4000-8000-000000000012';

    v_pass_main UUID := 'e1b31600-0000-4000-8000-000000000001';
    v_pass_other UUID := 'e1b31600-0000-4000-8000-000000000002';
    v_pass_canc UUID := 'e1b31600-0000-4000-8000-000000000003';
    v_pass_comp UUID := 'e1b31600-0000-4000-8000-000000000004';
    v_pass_cov_exp UUID := 'e1b31600-0000-4000-8000-000000000005';
    v_pass_cov_leg UUID := 'e1b31600-0000-4000-8000-000000000006';
    v_pass_cov_colo UUID := 'e1b31600-0000-4000-8000-000000000007';

    v_ep_ana UUID := 'e1b31700-0000-4000-8000-000000000001';
    v_ep_bruno UUID := 'e1b31700-0000-4000-8000-000000000002';
    v_ep_colo_exempt UUID := 'e1b31700-0000-4000-8000-000000000003';
    v_ep_colo_paying UUID := 'e1b31700-0000-4000-8000-000000000004';
    v_ep_canc UUID := 'e1b31700-0000-4000-8000-000000000005';
    v_ep_other_pass UUID := 'e1b31700-0000-4000-8000-000000000006';
    v_ep_comp UUID := 'e1b31700-0000-4000-8000-000000000007';
    v_ep_cov_exp UUID := 'e1b31700-0000-4000-8000-000000000008';
    v_ep_cov_leg UUID := 'e1b31700-0000-4000-8000-000000000009';
    v_ep_cov_colo_adult UUID := 'e1b31700-0000-4000-8000-000000000010';
    v_ep_cov_colo_baby UUID := 'e1b31700-0000-4000-8000-000000000011';

    v_pd_ana_d1 UUID := 'e1b31800-0000-4000-8000-000000000001';
    v_pd_ana_d2 UUID := 'e1b31800-0000-4000-8000-000000000002';
    v_pd_bruno_d1 UUID := 'e1b31800-0000-4000-8000-000000000003';
    v_pd_bruno_d2 UUID := 'e1b31800-0000-4000-8000-000000000004';
    v_pd_colo_exempt_d1 UUID := 'e1b31800-0000-4000-8000-000000000005';
    v_pd_colo_paying_d1 UUID := 'e1b31800-0000-4000-8000-000000000006';
    v_pd_canc_d1 UUID := 'e1b31800-0000-4000-8000-000000000007';
    v_pd_other_pass_d1 UUID := 'e1b31800-0000-4000-8000-000000000008';
    v_pd_comp_d1 UUID := 'e1b31800-0000-4000-8000-000000000009';
    v_pd_cov_exp_d1 UUID := 'e1b31800-0000-4000-8000-000000000010';
    v_pd_cov_exp_d2 UUID := 'e1b31800-0000-4000-8000-000000000011';
    v_pd_cov_leg_d1 UUID := 'e1b31800-0000-4000-8000-000000000012';
    v_pd_cov_colo_adult_d1 UUID := 'e1b31800-0000-4000-8000-000000000013';
    v_pd_cov_colo_baby_d1 UUID := 'e1b31800-0000-4000-8000-000000000014';
BEGIN
    INSERT INTO auth.users (id, email) VALUES
        (v_admin, 'e1b31-admin@example.test'),
        (v_coord, 'e1b31-coord@example.test'),
        (v_helper, 'e1b31-helper@example.test'),
        (v_captain, 'e1b31-captain@example.test'),
        (v_cap_helper, 'e1b31-cap-helper@example.test'),
        (v_other_admin, 'e1b31-other-admin@example.test');

    INSERT INTO public.profiles (id, full_name, email) VALUES
        (v_admin, 'Admin E1B31', 'e1b31-admin@example.test'),
        (v_coord, 'Coord E1B31', 'e1b31-coord@example.test'),
        (v_helper, 'Helper E1B31', 'e1b31-helper@example.test'),
        (v_captain, 'Captain E1B31', 'e1b31-captain@example.test'),
        (v_cap_helper, 'CapHelper E1B31', 'e1b31-cap-helper@example.test'),
        (v_other_admin, 'OtherAdmin E1B31', 'e1b31-other-admin@example.test')
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.congregations (id, name, city, state) VALUES
        (v_cong, 'Cong E1B31', 'São Paulo', 'SP'),
        (v_cong_other, 'Cong Outra E1B31', 'Campinas', 'SP');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status) VALUES
        (v_cong, v_admin, 'ADMIN', 'ACTIVE'),
        (v_cong, v_coord, 'COORDINATOR', 'ACTIVE'),
        (v_cong, v_helper, 'MEMBER', 'ACTIVE'),
        (v_cong, v_captain, 'MEMBER', 'ACTIVE'),
        (v_cong, v_cap_helper, 'MEMBER', 'ACTIVE'),
        (v_cong_other, v_other_admin, 'ADMIN', 'ACTIVE');

    INSERT INTO public.events (
        id, congregation_id, theme, type, start_date, end_date,
        daily_fare_cents, minimum_paying_age, status, created_by
    ) VALUES
        (v_ev, v_cong, 'Congresso E1B31', 'REGIONAL_CONVENTION', '2027-07-10', '2027-07-11', 10000, 6, 'OPEN', v_admin),
        (v_ev_completed, v_cong, 'Congresso Encerrado E1B31', 'CIRCUIT_ASSEMBLY', '2027-05-01', '2027-05-01', 10000, 6, 'OPEN', v_admin);

    INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order) VALUES
        (v_day_1, v_ev, '2027-07-10', 'Dia 1 (10/07)', 1),
        (v_day_2, v_ev, '2027-07-11', 'Dia 2 (11/07)', 2),
        (v_day_comp, v_ev_completed, '2027-05-01', 'Dia Único', 1);

    INSERT INTO public.vehicles (
        id, event_id, name, type, physical_capacity, local_capacity, status
    ) VALUES
        (v_veh, v_ev, 'Ônibus E1B31', 'BUS', 46, 44, 'ACTIVE');

    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, created_by) VALUES
        ('e1b31a00-0000-4000-8000-000000000001', v_cong, v_coord, 'COORDINATOR', 'SPECIFIC_EVENT', v_admin),
        ('e1b31a00-0000-4000-8000-000000000002', v_cong, v_helper, 'COORDINATOR_HELPER', 'SPECIFIC_EVENT', v_admin),
        ('e1b31a00-0000-4000-8000-000000000003', v_cong, v_captain, 'BUS_CAPTAIN', 'SPECIFIC_EVENT', v_admin),
        ('e1b31a00-0000-4000-8000-000000000004', v_cong, v_cap_helper, 'CAPTAIN_HELPER', 'SPECIFIC_EVENT', v_admin);

    INSERT INTO public.access_assignment_events (assignment_id, event_id) VALUES
        ('e1b31a00-0000-4000-8000-000000000001', v_ev),
        ('e1b31a00-0000-4000-8000-000000000002', v_ev),
        ('e1b31a00-0000-4000-8000-000000000003', v_ev),
        ('e1b31a00-0000-4000-8000-000000000004', v_ev);

    INSERT INTO public.access_assignment_vehicles (assignment_id, vehicle_id) VALUES
        ('e1b31a00-0000-4000-8000-000000000003', v_veh),
        ('e1b31a00-0000-4000-8000-000000000004', v_veh);

    INSERT INTO public.access_assignment_permissions (assignment_id, permission, is_granted) VALUES
        ('e1b31a00-0000-4000-8000-000000000002', 'edit_passages', true);

    INSERT INTO public.people (id, congregation_id, full_name, normalized_name, birth_date) VALUES
        (v_pe_buyer, v_cong, 'Comprador Família E1B31', 'comprador familia e1b31', '1985-03-10'),
        (v_pe_ana, v_cong, 'Ana Pagante E1B31', 'ana pagante e1b31', '1990-05-15'),
        (v_pe_bruno, v_cong, 'Bruno Pagante E1B31', 'bruno pagante e1b31', '1988-11-20'),
        (v_pe_colo_exempt, v_cong, 'Bebê Colo Isento E1B31', 'bebe colo isento e1b31', '2025-01-10'),
        (v_pe_colo_paying, v_cong, 'Criança Colo Pagante E1B31', 'crianca colo pagante e1b31', '2021-07-05'),
        (v_pe_canc, v_cong, 'Passageiro Cancelado E1B31', 'passageiro cancelado e1b31', '1992-02-02'),
        (v_pe_other_pass, v_cong, 'Carlos Outra Passagem E1B31', 'carlos outra passagem e1b31', '1980-08-08'),
        (v_pe_other_cong, v_cong_other, 'Pagador Outra Cong E1B31', 'pagador outra cong e1b31', '1979-09-09'),
        (v_pe_cov_exp, v_cong, 'Elena Cobertura Explícita', 'elena cobertura explicita', '1991-04-04'),
        (v_pe_cov_leg, v_cong, 'Fábio Cobertura Legada', 'fabio cobertura legada', '1987-06-06'),
        (v_pe_payer_friend, v_cong, 'Amigo Pagador Oficial', 'amigo pagador oficial', '1982-12-12'),
        (v_pe_colo_baby_2, v_cong, 'Bebê Colo Veículo E1B31', 'bebe colo veiculo e1b31', '2025-03-15');

    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by) VALUES
        (v_pass_main, v_ev, v_pe_buyer, 'Comprador Família E1B31', 'ACTIVE', v_admin),
        (v_pass_other, v_ev, v_pe_other_pass, 'Carlos Outra Passagem E1B31', 'ACTIVE', v_admin),
        (v_pass_canc, v_ev, v_pe_buyer, 'Passagem Cancelada E1B31', 'CANCELLED', v_admin),
        (v_pass_comp, v_ev_completed, v_pe_buyer, 'Passagem Evento Encerrado', 'ACTIVE', v_admin),
        (v_pass_cov_exp, v_ev, v_pe_cov_exp, 'Elena Cobertura Explícita', 'ACTIVE', v_admin),
        (v_pass_cov_leg, v_ev, v_pe_cov_leg, 'Fábio Cobertura Legada', 'ACTIVE', v_admin),
        (v_pass_cov_colo, v_ev, v_pe_buyer, 'Passagem Colo Veículo', 'ACTIVE', v_admin);

    INSERT INTO public.event_passengers (
        id, event_id, person_id, full_name_snapshot, birth_date_snapshot,
        category, responsible_passenger_id, status
    ) VALUES
        (v_ep_ana, v_ev, v_pe_ana, 'Ana Pagante E1B31', '1990-05-15', 'ADULT', NULL, 'ACTIVE'),
        (v_ep_bruno, v_ev, v_pe_bruno, 'Bruno Pagante E1B31', '1988-11-20', 'ADULT', NULL, 'ACTIVE'),
        (v_ep_colo_exempt, v_ev, v_pe_colo_exempt, 'Bebê Colo Isento E1B31', '2025-01-10', 'COLO', v_ep_ana, 'ACTIVE'),
        (v_ep_colo_paying, v_ev, v_pe_colo_paying, 'Criança Colo Pagante E1B31', '2021-07-05', 'COLO', v_ep_ana, 'ACTIVE'),
        (v_ep_canc, v_ev, v_pe_canc, 'Passageiro Cancelado E1B31', '1992-02-02', 'ADULT', NULL, 'CANCELLED'),
        (v_ep_other_pass, v_ev, v_pe_other_pass, 'Carlos Outra Passagem E1B31', '1980-08-08', 'ADULT', NULL, 'ACTIVE'),
        (v_ep_comp, v_ev_completed, v_pe_ana, 'Ana Evento Encerrado', '1990-05-15', 'ADULT', NULL, 'ACTIVE'),
        (v_ep_cov_exp, v_ev, v_pe_cov_exp, 'Elena Cobertura Explícita', '1991-04-04', 'ADULT', NULL, 'ACTIVE'),
        (v_ep_cov_leg, v_ev, v_pe_cov_leg, 'Fábio Cobertura Legada', '1987-06-06', 'ADULT', NULL, 'ACTIVE'),
        (v_ep_cov_colo_adult, v_ev, v_pe_buyer, 'Comprador Família E1B31', '1985-03-10', 'ADULT', NULL, 'ACTIVE'),
        (v_ep_cov_colo_baby, v_ev, v_pe_colo_baby_2, 'Bebê Colo Veículo E1B31', '2025-03-15', 'COLO', v_ep_cov_colo_adult, 'ACTIVE');

    INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES
        (v_pass_main, v_ep_ana),
        (v_pass_main, v_ep_bruno),
        (v_pass_main, v_ep_colo_exempt),
        (v_pass_main, v_ep_colo_paying),
        (v_pass_main, v_ep_canc),
        (v_pass_other, v_ep_other_pass),
        (v_pass_comp, v_ep_comp),
        (v_pass_cov_exp, v_ep_cov_exp),
        (v_pass_cov_leg, v_ep_cov_leg),
        (v_pass_cov_colo, v_ep_cov_colo_adult),
        (v_pass_cov_colo, v_ep_cov_colo_baby);

    INSERT INTO public.passenger_days (id, event_passenger_id, event_day_id) VALUES
        (v_pd_ana_d1, v_ep_ana, v_day_1),
        (v_pd_ana_d2, v_ep_ana, v_day_2),
        (v_pd_bruno_d1, v_ep_bruno, v_day_1),
        (v_pd_bruno_d2, v_ep_bruno, v_day_2),
        (v_pd_colo_exempt_d1, v_ep_colo_exempt, v_day_1),
        (v_pd_colo_paying_d1, v_ep_colo_paying, v_day_1),
        (v_pd_canc_d1, v_ep_canc, v_day_1),
        (v_pd_other_pass_d1, v_ep_other_pass, v_day_1),
        (v_pd_comp_d1, v_ep_comp, v_day_comp),
        (v_pd_cov_exp_d1, v_ep_cov_exp, v_day_1),
        (v_pd_cov_exp_d2, v_ep_cov_exp, v_day_2),
        (v_pd_cov_leg_d1, v_ep_cov_leg, v_day_1),
        (v_pd_cov_colo_adult_d1, v_ep_cov_colo_adult, v_day_1),
        (v_pd_cov_colo_baby_d1, v_ep_cov_colo_baby, v_day_1);

    -- Encerrar evento secundário após criar passagem para testar bloqueio em evento COMPLETED
    UPDATE public.events SET status = 'COMPLETED' WHERE id = v_ev_completed;

    INSERT INTO _e1b31_ids (k, v) VALUES
        ('admin', v_admin),
        ('coord', v_coord),
        ('helper', v_helper),
        ('captain', v_captain),
        ('cap_helper', v_cap_helper),
        ('other_admin', v_other_admin),
        ('ev', v_ev),
        ('day_1', v_day_1),
        ('day_2', v_day_2),
        ('veh', v_veh),
        ('pe_other_cong', v_pe_other_cong),
        ('pe_payer_friend', v_pe_payer_friend),
        ('pass_main', v_pass_main),
        ('pass_other', v_pass_other),
        ('pass_canc', v_pass_canc),
        ('pass_comp', v_pass_comp),
        ('pass_cov_exp', v_pass_cov_exp),
        ('pass_cov_leg', v_pass_cov_leg),
        ('pass_cov_colo', v_pass_cov_colo),
        ('ep_ana', v_ep_ana),
        ('ep_bruno', v_ep_bruno),
        ('ep_colo_exempt', v_ep_colo_exempt),
        ('ep_colo_paying', v_ep_colo_paying),
        ('pd_ana_d1', v_pd_ana_d1),
        ('pd_ana_d2', v_pd_ana_d2),
        ('pd_bruno_d1', v_pd_bruno_d1),
        ('pd_bruno_d2', v_pd_bruno_d2),
        ('pd_colo_exempt_d1', v_pd_colo_exempt_d1),
        ('pd_colo_paying_d1', v_pd_colo_paying_d1),
        ('pd_canc_d1', v_pd_canc_d1),
        ('pd_other_pass_d1', v_pd_other_pass_d1),
        ('pd_cov_exp_d1', v_pd_cov_exp_d1),
        ('pd_cov_exp_d2', v_pd_cov_exp_d2),
        ('pd_cov_leg_d1', v_pd_cov_leg_d1),
        ('pd_cov_colo_adult_d1', v_pd_cov_colo_adult_d1),
        ('pd_cov_colo_baby_d1', v_pd_cov_colo_baby_d1);
END;
$$;

-- =====================================================================
-- BLOCO 1: Governança SECURITY DEFINER, search_path = '' e EXECUTE
-- =====================================================================

-- T01: `record_payment` tem assinatura única, SECURITY DEFINER e search_path = ''
SELECT is(
    (
        SELECT count(*)::INT
          FROM pg_proc p
          JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND p.proname = 'record_payment'
           AND p.prosecdef = true
           AND 'search_path=""' = ANY(COALESCE(p.proconfig, ARRAY[]::TEXT[]))
    ),
    1,
    'record_payment deve existir com assinatura única em public, SECURITY DEFINER e search_path = '''''
);

-- T02: `reconcile_payment_allocations` e `void_payment` têm SECURITY DEFINER e search_path = ''
SELECT is(
    (
        SELECT count(*)::INT
          FROM pg_proc p
          JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND p.proname IN ('reconcile_payment_allocations', 'void_payment')
           AND p.prosecdef = true
           AND 'search_path=""' = ANY(COALESCE(p.proconfig, ARRAY[]::TEXT[]))
    ),
    2,
    'reconcile_payment_allocations e void_payment devem usar SECURITY DEFINER e search_path = '''''
);

-- T03: `anon` não tem EXECUTE nas 3 RPCs financeiras; `authenticated` tem
SELECT is(
    (
        SELECT format(
            '%s:%s:%s:%s:%s:%s',
            has_function_privilege('anon', 'public.record_payment(uuid, integer, public.payment_method, text, date, uuid, text, boolean, jsonb)', 'EXECUTE')::TEXT,
            has_function_privilege('anon', 'public.reconcile_payment_allocations(uuid, jsonb)', 'EXECUTE')::TEXT,
            has_function_privilege('anon', 'public.void_payment(uuid, text)', 'EXECUTE')::TEXT,
            has_function_privilege('authenticated', 'public.record_payment(uuid, integer, public.payment_method, text, date, uuid, text, boolean, jsonb)', 'EXECUTE')::TEXT,
            has_function_privilege('authenticated', 'public.reconcile_payment_allocations(uuid, jsonb)', 'EXECUTE')::TEXT,
            has_function_privilege('authenticated', 'public.void_payment(uuid, text)', 'EXECUTE')::TEXT
        )
    ),
    'false:false:false:true:true:true',
    'EXECUTE das 3 RPCs deve estar revogado de anon e concedido a authenticated'
);

-- T04: `allocate_passenger` e `relocate_passenger` permanecem revogadas de `authenticated`
SELECT is(
    (
        SELECT count(*)::INT
          FROM pg_proc p
          JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND p.proname IN ('allocate_passenger', 'relocate_passenger')
           AND (
               has_function_privilege('authenticated', p.oid, 'EXECUTE')
               OR has_function_privilege('anon', p.oid, 'EXECUTE')
           )
    ),
    0,
    'allocate_passenger e relocate_passenger não devem ser liberadas para authenticated/anon nesta etapa'
);

-- =====================================================================
-- BLOCO 2: Pagamento parcial, integral, compartilhado e receita única
-- =====================================================================

SET LOCAL ROLE authenticated;
SELECT pg_temp._e1b31_set_jwt(
    (SELECT v FROM _e1b31_ids WHERE k = 'admin'),
    'e1b31-admin@example.test'
);

DO $$
DECLARE
    v_res JSONB;
    v_pay_id UUID;
BEGIN
    -- Admin registra pagamento parcial (6000 de 10000) em Ana Dia 1 com pagador pessoa oficial (snapshot derivado no servidor)
    v_res := public.record_payment(
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'),
        6000,
        'PIX',
        'Entrada parcial Ana D1',
        '2027-06-01'::DATE,
        (SELECT v FROM _e1b31_ids WHERE k = 'pe_payer_friend'),
        NULL,
        true,
        jsonb_build_array(
            jsonb_build_object(
                'passenger_day_id', (SELECT v FROM _e1b31_ids WHERE k = 'pd_ana_d1'),
                'amount_cents', 6000
            )
        )
    );
    v_pay_id := (v_res ->> 'payment_id')::UUID;
    INSERT INTO _e1b31_ids (k, v) VALUES ('pay_partial_1', v_pay_id);
END;
$$;

-- T05: Pagamento parcial grava pagamento, snapshot oficial do pagador, rateio e auditoria
SELECT is(
    (
        SELECT format(
            '%s:%s:%s:%s:%s:%s',
            py.amount_cents,
            py.allocations_known::TEXT,
            py.status,
            py.payment_date,
            py.payer_name_snapshot,
            (SELECT COALESCE(SUM(pa.amount_cents), 0) FROM public.payment_allocations pa WHERE pa.payment_id = py.id)
        )
          FROM public.payments py
         WHERE py.id = (SELECT v FROM _e1b31_ids WHERE k = 'pay_partial_1')
    ),
    '6000:true:ACTIVE:2027-06-01:Amigo Pagador Oficial:6000',
    'record_payment parcial deve gravar atomicamente pagamento, snapshot oficial do pagador e destinação'
);

-- T06: Coordenador do evento completa o pagamento de Ana Dia 1 (+4000 = 10000)
SELECT pg_temp._e1b31_set_jwt(
    (SELECT v FROM _e1b31_ids WHERE k = 'coord'),
    'e1b31-coord@example.test'
);

DO $$
DECLARE
    v_res JSONB;
BEGIN
    v_res := public.record_payment(
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'),
        4000,
        'CASH',
        'Complemento Ana D1',
        '2027-06-02'::DATE,
        NULL,
        'Pagador Avulso Dinheiro',
        true,
        jsonb_build_array(
            jsonb_build_object(
                'passenger_day_id', (SELECT v FROM _e1b31_ids WHERE k = 'pd_ana_d1'),
                'amount_cents', 4000
            )
        )
    );
    INSERT INTO _e1b31_ids (k, v) VALUES ('pay_partial_2', (v_res ->> 'payment_id')::UUID);
END;
$$;

SELECT is(
    (
        SELECT COALESCE(SUM(pa.amount_cents), 0)::INT
          FROM public.payment_allocations pa
          JOIN public.payments py ON py.id = pa.payment_id
         WHERE pa.passenger_day_id = (SELECT v FROM _e1b31_ids WHERE k = 'pd_ana_d1')
           AND py.status = 'ACTIVE'
    ),
    10000,
    'Dois pagamentos parciais compartilhando o mesmo passenger_day_id devem somar exatamente a tarifa diária'
);

-- T07: Pagamento compartilhado entre múltiplos passageiros/dias (usando passenger_day_id e par passenger_id+day_id)
DO $$
DECLARE
    v_res JSONB;
BEGIN
    v_res := public.record_payment(
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'),
        25000,
        'PIX',
        'Pagamento familiar compartilhado',
        '2027-06-03'::DATE,
        NULL,
        NULL,
        true,
        jsonb_build_array(
            jsonb_build_object(
                'passenger_id', (SELECT v FROM _e1b31_ids WHERE k = 'ep_ana'),
                'day_id', (SELECT v FROM _e1b31_ids WHERE k = 'day_2'),
                'amount_cents', 10000
            ),
            jsonb_build_object(
                'passenger_day_id', (SELECT v FROM _e1b31_ids WHERE k = 'pd_bruno_d1'),
                'amount_cents', 10000
            ),
            jsonb_build_object(
                'event_passenger_id', (SELECT v FROM _e1b31_ids WHERE k = 'ep_colo_paying'),
                'event_day_id', (SELECT v FROM _e1b31_ids WHERE k = 'day_1'),
                'amount_cents', 5000
            )
        )
    );
    INSERT INTO _e1b31_ids (k, v) VALUES ('pay_shared', (v_res ->> 'payment_id')::UUID);
END;
$$;

SELECT is(
    (
        SELECT format(
            '%s:%s:%s:%s',
            (SELECT count(*)::INT FROM public.payment_allocations WHERE payment_id = (SELECT v FROM _e1b31_ids WHERE k = 'pay_shared')),
            (SELECT COALESCE(payer_name_snapshot, 'NULL') FROM public.payments WHERE id = (SELECT v FROM _e1b31_ids WHERE k = 'pay_shared')),
            (SELECT payer_name_snapshot FROM public.payments WHERE id = (SELECT v FROM _e1b31_ids WHERE k = 'pay_partial_2')),
            (SELECT total_paid_cents::INT FROM public.passage_financial_summary WHERE passage_id = (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'))
        )
    ),
    '3:NULL:Pagador Avulso Dinheiro:35000',
    'Pagamento compartilhado deve criar 3 destinações, preservar pagador nulo/avulso conforme informado e somar receita uma única vez (35000)'
);

-- =====================================================================
-- BLOCO 3: Rateio conhecido vazio (`[]`) e pagamento legado (`false`)
-- =====================================================================

-- T08: Rateio conhecido vazio (`allocations_known = true`, `p_allocations = '[]'`)
DO $$
DECLARE
    v_res JSONB;
BEGIN
    v_res := public.record_payment(
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'),
        5000,
        'PIX',
        'Sinal com rateio conhecido vazio',
        '2027-06-04'::DATE,
        NULL,
        NULL,
        true,
        '[]'::JSONB
    );
    INSERT INTO _e1b31_ids (k, v) VALUES ('pay_known_empty', (v_res ->> 'payment_id')::UUID);
END;
$$;

SELECT is(
    (
        SELECT format(
            '%s:%s',
            py.allocations_known::TEXT,
            (SELECT count(*)::INT FROM public.payment_allocations pa WHERE pa.payment_id = py.id)
        )
          FROM public.payments py
         WHERE py.id = (SELECT v FROM _e1b31_ids WHERE k = 'pay_known_empty')
    ),
    'true:0',
    'Pagamento com allocations_known = true e lista vazia deve gravar allocations_known = true e 0 destinações'
);

-- T09: Pagamento legado via chamada de 4 argumentos (`allocations_known = false`)
DO $$
DECLARE
    v_res JSONB;
BEGIN
    v_res := public.record_payment(
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'),
        3000,
        'CASH',
        'Pagamento legado 4 argumentos'
    );
    INSERT INTO _e1b31_ids (k, v) VALUES ('pay_legacy', (v_res ->> 'payment_id')::UUID);
END;
$$;

SELECT is(
    (
        SELECT format(
            '%s:%s:%s',
            py.allocations_known::TEXT,
            (SELECT count(*)::INT FROM public.payment_allocations pa WHERE pa.payment_id = py.id),
            (SELECT total_paid_cents::INT FROM public.passage_financial_summary WHERE passage_id = py.passage_id)
        )
          FROM public.payments py
         WHERE py.id = (SELECT v FROM _e1b31_ids WHERE k = 'pay_legacy')
    ),
    'false:0:43000',
    'Chamada legada de 4 argumentos deve gravar allocations_known = false, 0 destinações e somar na receita da passagem'
);

-- T10: `allocations_known = false` com destinações não vazias deve falhar
SELECT throws_ok(
    format(
        $sql$
        SELECT public.record_payment(
            %L::UUID, 2000, 'PIX', NULL, NULL, NULL, NULL, false,
            jsonb_build_array(jsonb_build_object('passenger_day_id', %L::UUID, 'amount_cents', 2000))
        )
        $sql$,
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'),
        (SELECT v FROM _e1b31_ids WHERE k = 'pd_bruno_d2')
    ),
    'P0001',
    'LEGACY_PAYMENT_CANNOT_HAVE_ALLOCATIONS',
    'allocations_known = false não pode aceitar destinações'
);

-- =====================================================================
-- BLOCO 4: Permissões dos perfis (Helper, Capitão, CapHelper, Externo, Sem JWT)
-- =====================================================================

-- T11: Ajudante do Coordenador lê integralmente pagamentos, rateios e resumo financeiro
SELECT pg_temp._e1b31_set_jwt(
    (SELECT v FROM _e1b31_ids WHERE k = 'helper'),
    'e1b31-helper@example.test'
);

SELECT is(
    (
        SELECT format(
            '%s:%s:%s',
            (SELECT count(*)::INT FROM public.payments WHERE passage_id = (SELECT v FROM _e1b31_ids WHERE k = 'pass_main')),
            (
                SELECT count(*)::INT
                  FROM public.payment_allocations pa
                  JOIN public.payments py ON py.id = pa.payment_id
                 WHERE py.passage_id = (SELECT v FROM _e1b31_ids WHERE k = 'pass_main')
            ),
            (SELECT total_paid_cents::INT FROM public.passage_financial_summary WHERE passage_id = (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'))
        )
    ),
    '5:5:43000',
    'Ajudante do Coordenador deve manter leitura financeira integral sobre payments, payment_allocations e resumo'
);

-- T12: Ajudante do Coordenador NÃO ganha escrita em `record_payment` (nem com payload inválido -> fail-closed)
SELECT throws_ok(
    format(
        'SELECT public.record_payment(%L::UUID, -100, ''PIX'', ''Tentativa Helper'')',
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main')
    ),
    'P0001',
    'PERMISSION_DENIED',
    'Ajudante do Coordenador não pode registrar pagamento (fail-closed com PERMISSION_DENIED)'
);

-- T13: Ajudante do Coordenador NÃO ganha escrita em `reconcile_payment_allocations`
SELECT throws_ok(
    format(
        'SELECT public.reconcile_payment_allocations(%L::UUID, ''[]''::JSONB)',
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_legacy')
    ),
    'P0001',
    'PERMISSION_DENIED',
    'Ajudante do Coordenador não pode reconciliar destinações'
);

-- T14: Ajudante do Coordenador NÃO ganha escrita em `void_payment`
SELECT throws_ok(
    format(
        'SELECT public.void_payment(%L::UUID, '''')',
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_legacy')
    ),
    'P0001',
    'PERMISSION_DENIED',
    'Ajudante do Coordenador não pode estornar pagamentos'
);

-- T15: Capitão não tem leitura financeira nem escrita nas 3 RPCs
SELECT pg_temp._e1b31_set_jwt(
    (SELECT v FROM _e1b31_ids WHERE k = 'captain'),
    'e1b31-captain@example.test'
);

SELECT is(
    (
        SELECT format(
            '%s:%s',
            (SELECT count(*)::INT FROM public.payments WHERE passage_id = (SELECT v FROM _e1b31_ids WHERE k = 'pass_main')),
            (
                SELECT count(*)::INT
                  FROM public.payment_allocations pa
                  JOIN public.payments py ON py.id = pa.payment_id
                 WHERE py.passage_id = (SELECT v FROM _e1b31_ids WHERE k = 'pass_main')
            )
        )
    ),
    '0:0',
    'Capitão de ônibus não recebe acesso de leitura a payments nem payment_allocations'
);

-- T16: Capitão bloqueado em `record_payment`, `reconcile_payment_allocations` e `void_payment`
SELECT throws_ok(
    format(
        'SELECT public.record_payment(%L::UUID, 1000, ''PIX'', ''Tentativa Capitão'')',
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main')
    ),
    'P0001',
    'PERMISSION_DENIED',
    'Capitão não pode executar record_payment'
);

SELECT throws_ok(
    format(
        'SELECT public.reconcile_payment_allocations(%L::UUID, ''[]''::JSONB)',
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_legacy')
    ),
    'P0001',
    'PERMISSION_DENIED',
    'Capitão não pode executar reconcile_payment_allocations'
);

SELECT throws_ok(
    format(
        'SELECT public.void_payment(%L::UUID, ''Motivo Capitão'')',
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_legacy')
    ),
    'P0001',
    'PERMISSION_DENIED',
    'Capitão não pode executar void_payment'
);

-- T19: Ajudante de veículo bloqueado em leitura e escrita financeira
SELECT pg_temp._e1b31_set_jwt(
    (SELECT v FROM _e1b31_ids WHERE k = 'cap_helper'),
    'e1b31-cap-helper@example.test'
);

SELECT is(
    (SELECT count(*)::INT FROM public.payments WHERE passage_id = (SELECT v FROM _e1b31_ids WHERE k = 'pass_main')),
    0,
    'Ajudante de veículo não recebe acesso financeiro de leitura'
);

SELECT throws_ok(
    format(
        'SELECT public.void_payment(%L::UUID, ''Motivo CapHelper'')',
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_legacy')
    ),
    'P0001',
    'PERMISSION_DENIED',
    'Ajudante de veículo não pode executar void_payment'
);

-- T21: Admin de outra congregação bloqueado
SELECT pg_temp._e1b31_set_jwt(
    (SELECT v FROM _e1b31_ids WHERE k = 'other_admin'),
    'e1b31-other-admin@example.test'
);

SELECT throws_ok(
    format(
        'SELECT public.record_payment(%L::UUID, 1000, ''PIX'', ''Tentativa Outra Cong'')',
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main')
    ),
    'P0001',
    'PERMISSION_DENIED',
    'Admin de outra congregação não pode registrar pagamento em evento alheio'
);

-- T22: Sem JWT (`auth.uid() IS NULL`) bloqueado
SELECT pg_temp._e1b31_clear_jwt();

SELECT throws_ok(
    format(
        'SELECT public.record_payment(%L::UUID, 1000, ''PIX'', ''Sem JWT'')',
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main')
    ),
    'P0001',
    'PERMISSION_DENIED',
    'Chamada sem auth.uid() deve falhar com PERMISSION_DENIED'
);

-- Restaurar Admin para os testes de regras financeiras
SELECT pg_temp._e1b31_set_jwt(
    (SELECT v FROM _e1b31_ids WHERE k = 'admin'),
    'e1b31-admin@example.test'
);

-- =====================================================================
-- BLOCO 5: Validações de duplicidade, super-rateio, vínculos e erros sem valores
-- =====================================================================

-- T23: Duplicidade de destino no mesmo payload (mesmo dia informado por passenger_day_id e por par passenger_id+day_id)
SELECT throws_ok(
    format(
        $sql$
        SELECT public.record_payment(
            %L::UUID, 4000, 'PIX', NULL, NULL, NULL, NULL, true,
            jsonb_build_array(
                jsonb_build_object('passenger_day_id', %L::UUID, 'amount_cents', 2000),
                jsonb_build_object('passenger_id', %L::UUID, 'day_id', %L::UUID, 'amount_cents', 2000)
            )
        )
        $sql$,
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'),
        (SELECT v FROM _e1b31_ids WHERE k = 'pd_bruno_d2'),
        (SELECT v FROM _e1b31_ids WHERE k = 'ep_bruno'),
        (SELECT v FROM _e1b31_ids WHERE k = 'day_2')
    ),
    'P0001',
    'DUPLICATE_ALLOCATION_TARGET',
    'Destinações duplicadas para o mesmo passenger_day no payload devem ser bloqueadas'
);

-- T24: Super-rateio acima do valor do pagamento (e sem expor valores financeiros no erro)
DO $$
DECLARE
    v_msg TEXT;
BEGIN
    BEGIN
        PERFORM public.record_payment(
            (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'),
            3000, 'PIX', NULL, NULL, NULL, NULL, true,
            jsonb_build_array(
                jsonb_build_object('passenger_day_id', (SELECT v FROM _e1b31_ids WHERE k = 'pd_bruno_d2'), 'amount_cents', 5000)
            )
        );
        RAISE EXCEPTION 'UNEXPECTED_SUCCESS';
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
    END;

    IF v_msg <> 'PAYMENT_ALLOCATION_EXCEEDS_PAYMENT_AMOUNT' OR v_msg ~ '[0-9]' THEN
        RAISE EXCEPTION 'Mensagem inesperada ou vazamento numérico: %', v_msg;
    END IF;
END;
$$;
SELECT pass('Super-rateio acima do valor do pagamento falha com PAYMENT_ALLOCATION_EXCEEDS_PAYMENT_AMOUNT sem expor valores');

-- T25: Super-rateio acima da tarifa diária (Ana D1 já tem 10000 pagos; tentar +1 centavo) sem expor valores no erro
DO $$
DECLARE
    v_msg TEXT;
BEGIN
    BEGIN
        PERFORM public.record_payment(
            (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'),
            1000, 'PIX', NULL, NULL, NULL, NULL, true,
            jsonb_build_array(
                jsonb_build_object('passenger_day_id', (SELECT v FROM _e1b31_ids WHERE k = 'pd_ana_d1'), 'amount_cents', 1)
            )
        );
        RAISE EXCEPTION 'UNEXPECTED_SUCCESS';
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
    END;

    IF v_msg <> 'PASSENGER_DAY_ALLOCATION_EXCEEDS_DAILY_FARE' OR v_msg ~ '[0-9]' THEN
        RAISE EXCEPTION 'Mensagem inesperada ou vazamento numérico: %', v_msg;
    END IF;
END;
$$;
SELECT pass('Super-rateio acima da tarifa diária falha com PASSENGER_DAY_ALLOCATION_EXCEEDS_DAILY_FARE sem expor valores');

-- T26: Destinação para COLO isento falha
SELECT throws_ok(
    format(
        $sql$
        SELECT public.record_payment(
            %L::UUID, 2000, 'PIX', NULL, NULL, NULL, NULL, true,
            jsonb_build_array(jsonb_build_object('passenger_day_id', %L::UUID, 'amount_cents', 2000))
        )
        $sql$,
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'),
        (SELECT v FROM _e1b31_ids WHERE k = 'pd_colo_exempt_d1')
    ),
    'P0001',
    'NON_PAYING_PASSENGER_CANNOT_RECEIVE_ALLOCATION',
    'COLO isento não pode receber destinação financeira'
);

-- T27: Destinação para passageiro CANCELLED falha
SELECT throws_ok(
    format(
        $sql$
        SELECT public.record_payment(
            %L::UUID, 2000, 'PIX', NULL, NULL, NULL, NULL, true,
            jsonb_build_array(jsonb_build_object('passenger_day_id', %L::UUID, 'amount_cents', 2000))
        )
        $sql$,
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'),
        (SELECT v FROM _e1b31_ids WHERE k = 'pd_canc_d1')
    ),
    'P0001',
    'PASSENGER_INACTIVE',
    'Passageiro CANCELLED não pode receber destinação financeira'
);

-- T28: Destinação para passenger_day de outra passagem falha
SELECT throws_ok(
    format(
        $sql$
        SELECT public.record_payment(
            %L::UUID, 2000, 'PIX', NULL, NULL, NULL, NULL, true,
            jsonb_build_array(jsonb_build_object('passenger_day_id', %L::UUID, 'amount_cents', 2000))
        )
        $sql$,
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'),
        (SELECT v FROM _e1b31_ids WHERE k = 'pd_other_pass_d1')
    ),
    'P0001',
    'PAYMENT_ALLOCATION_PASSAGE_MISMATCH',
    'Destinação não pode apontar para passenger_day vinculado a outra passagem'
);

-- T29: Pagador de outra congregação ou com snapshot divergente falha
SELECT throws_ok(
    format(
        'SELECT public.record_payment(%L::UUID, 2000, ''PIX'', NULL, NULL, %L::UUID, NULL, true, ''[]''::JSONB)',
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'),
        (SELECT v FROM _e1b31_ids WHERE k = 'pe_other_cong')
    ),
    'P0001',
    'PAYER_CONGREGATION_MISMATCH',
    'Pagador pessoa vinculada a outra congregação deve ser rejeitado'
);

SELECT throws_ok(
    format(
        'SELECT public.record_payment(%L::UUID, 2000, ''PIX'', NULL, NULL, %L::UUID, ''Nome Forjado'', true, ''[]''::JSONB)',
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'),
        (SELECT v FROM _e1b31_ids WHERE k = 'pe_payer_friend')
    ),
    'P0001',
    'SNAPSHOT_PAYER_NAME_MISMATCH',
    'Snapshot de nome do pagador divergente do cadastro oficial deve ser rejeitado'
);

-- T30: Passagem cancelada e evento encerrado bloqueiam operações financeiras
SELECT throws_ok(
    format(
        'SELECT public.record_payment(%L::UUID, 2000, ''PIX'', NULL, NULL, NULL, NULL, true, ''[]''::JSONB)',
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_canc')
    ),
    'P0001',
    'PASSAGE_NOT_ACTIVE',
    'Passagem CANCELLED não aceita novos pagamentos'
);

SELECT throws_ok(
    format(
        'SELECT public.record_payment(%L::UUID, 2000, ''PIX'', NULL, NULL, NULL, NULL, true, ''[]''::JSONB)',
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_comp')
    ),
    'P0001',
    'EVENT_NOT_ACCEPTING_OPERATIONS',
    'Evento COMPLETED não aceita novos pagamentos'
);

-- T32: Valor fracionário/não inteiro em `amount_cents` da destinação falha
SELECT throws_ok(
    format(
        $sql$
        SELECT public.record_payment(
            %L::UUID, 2000, 'PIX', NULL, NULL, NULL, NULL, true,
            '[{"passenger_day_id": "%s", "amount_cents": "100.50"}]'::JSONB
        )
        $sql$,
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'),
        (SELECT v FROM _e1b31_ids WHERE k = 'pd_bruno_d2')
    ),
    'P0001',
    'INVALID_ALLOCATION_AMOUNT',
    'amount_cents fracionário ou string inválida deve ser rejeitado com INVALID_ALLOCATION_AMOUNT'
);

-- =====================================================================
-- BLOCO 6: Atomicidade em caso de falha (`record_payment` e `reconcile_payment_allocations`)
-- =====================================================================

-- T33: Falha no 2º item de `record_payment` não persiste pagamento nem 1º rateio
DO $$
DECLARE
    v_before_pay INT;
    v_before_alloc INT;
    v_after_pay INT;
    v_after_alloc INT;
BEGIN
    SELECT count(*)::INT INTO v_before_pay FROM public.payments WHERE passage_id = (SELECT v FROM _e1b31_ids WHERE k = 'pass_main');
    SELECT count(*)::INT INTO v_before_alloc
      FROM public.payment_allocations pa
      JOIN public.payments py ON py.id = pa.payment_id
     WHERE py.passage_id = (SELECT v FROM _e1b31_ids WHERE k = 'pass_main');

    BEGIN
        PERFORM public.record_payment(
            (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'),
            8000, 'PIX', 'Deve reverter por inteiro', NULL, NULL, NULL, true,
            jsonb_build_array(
                -- 1º item válido (Bruno D2 tem 0 pago, tarifa 10000)
                jsonb_build_object('passenger_day_id', (SELECT v FROM _e1b31_ids WHERE k = 'pd_bruno_d2'), 'amount_cents', 4000),
                -- 2º item inválido (Criança COLO Pagante D1 já tem 5000 + 6000 = 11000 > 10000)
                jsonb_build_object('passenger_day_id', (SELECT v FROM _e1b31_ids WHERE k = 'pd_colo_paying_d1'), 'amount_cents', 6000)
            )
        );
        RAISE EXCEPTION 'UNEXPECTED_SUCCESS';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM <> 'PASSENGER_DAY_ALLOCATION_EXCEEDS_DAILY_FARE' THEN
            RAISE;
        END IF;
    END;

    SELECT count(*)::INT INTO v_after_pay FROM public.payments WHERE passage_id = (SELECT v FROM _e1b31_ids WHERE k = 'pass_main');
    SELECT count(*)::INT INTO v_after_alloc
      FROM public.payment_allocations pa
      JOIN public.payments py ON py.id = pa.payment_id
     WHERE py.passage_id = (SELECT v FROM _e1b31_ids WHERE k = 'pass_main');

    IF v_before_pay <> v_after_pay OR v_before_alloc <> v_after_alloc THEN
        RAISE EXCEPTION 'Atomicidade violada em record_payment: %/% vs %/%', v_before_pay, v_before_alloc, v_after_pay, v_after_alloc;
    END IF;
END;
$$;
SELECT pass('Atomicidade: falha no segundo item de record_payment reverte integralmente pagamento e destinações');

-- =====================================================================
-- BLOCO 7: Reconciliação válida e inválida (`reconcile_payment_allocations`)
-- =====================================================================

-- T34: Reconciliação válida de pagamento legado (`allocations_known = false -> true`) com lista vazia
SELECT lives_ok(
    format(
        'SELECT public.reconcile_payment_allocations(%L::UUID, ''[]''::JSONB)',
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_legacy')
    ),
    'Pagamento legado sem veículos dependentes pode ser reconciliado para allocations_known = true com lista vazia'
);

SELECT is(
    (SELECT allocations_known FROM public.payments WHERE id = (SELECT v FROM _e1b31_ids WHERE k = 'pay_legacy')),
    true,
    'reconcile_payment_allocations deve promover allocations_known para true'
);

-- T36: Reconciliação válida atribuindo destinação inicial e depois redistribuindo (redução + inserção na mesma chamada)
SELECT lives_ok(
    format(
        $sql$
        SELECT public.reconcile_payment_allocations(
            %L::UUID,
            jsonb_build_array(
                jsonb_build_object('passenger_day_id', %L::UUID, 'amount_cents', 5000)
            )
        )
        $sql$,
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_known_empty'),
        (SELECT v FROM _e1b31_ids WHERE k = 'pd_bruno_d2')
    ),
    'Pagamento com allocations_known = true vazio deve aceitar atribuição inicial de 5000 em Bruno D2'
);

SELECT lives_ok(
    format(
        $sql$
        SELECT public.reconcile_payment_allocations(
            %L::UUID,
            jsonb_build_array(
                jsonb_build_object('passenger_day_id', %L::UUID, 'amount_cents', 3000),
                jsonb_build_object('passenger_day_id', %L::UUID, 'amount_cents', 2000)
            )
        )
        $sql$,
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_known_empty'),
        (SELECT v FROM _e1b31_ids WHERE k = 'pd_bruno_d2'),
        (SELECT v FROM _e1b31_ids WHERE k = 'pd_colo_paying_d1')
    ),
    'reconcile_payment_allocations deve redistribuir destinações reduzindo uma existente (5000->3000) e criando outra (2000) sem falso positivo de teto'
);

SELECT is(
    (
        SELECT format(
            '%s:%s',
            (SELECT amount_cents FROM public.payment_allocations WHERE payment_id = (SELECT v FROM _e1b31_ids WHERE k = 'pay_known_empty') AND passenger_day_id = (SELECT v FROM _e1b31_ids WHERE k = 'pd_bruno_d2')),
            (SELECT amount_cents FROM public.payment_allocations WHERE payment_id = (SELECT v FROM _e1b31_ids WHERE k = 'pay_known_empty') AND passenger_day_id = (SELECT v FROM _e1b31_ids WHERE k = 'pd_colo_paying_d1'))
        )
    ),
    '3000:2000',
    'Valores redistribuídos em reconcile_payment_allocations devem refletir 3000 e 2000'
);

-- T39: Reconciliação inválida omitindo destinação existente falha (respeitando I1 sem DELETE físico)
SELECT throws_ok(
    format(
        $sql$
        SELECT public.reconcile_payment_allocations(
            %L::UUID,
            jsonb_build_array(
                jsonb_build_object('passenger_day_id', %L::UUID, 'amount_cents', 3000)
            )
        )
        $sql$,
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_known_empty'),
        (SELECT v FROM _e1b31_ids WHERE k = 'pd_bruno_d2')
    ),
    'P0001',
    'CANNOT_REMOVE_EXISTING_PAYMENT_ALLOCATION',
    'reconcile_payment_allocations deve impedir omissão/remoção de destinação histórica já registrada'
);

-- T40: Atomicidade em `reconcile_payment_allocations` quando 2º item falha
DO $$
DECLARE
    v_amt_before INT;
    v_amt_after INT;
BEGIN
    SELECT amount_cents INTO v_amt_before
      FROM public.payment_allocations
     WHERE payment_id = (SELECT v FROM _e1b31_ids WHERE k = 'pay_known_empty')
       AND passenger_day_id = (SELECT v FROM _e1b31_ids WHERE k = 'pd_bruno_d2');

    BEGIN
        PERFORM public.reconcile_payment_allocations(
            (SELECT v FROM _e1b31_ids WHERE k = 'pay_known_empty'),
            jsonb_build_array(
                jsonb_build_object('passenger_day_id', (SELECT v FROM _e1b31_ids WHERE k = 'pd_bruno_d2'), 'amount_cents', 1000),
                jsonb_build_object('passenger_day_id', (SELECT v FROM _e1b31_ids WHERE k = 'pd_colo_paying_d1'), 'amount_cents', 2000),
                jsonb_build_object('passenger_day_id', (SELECT v FROM _e1b31_ids WHERE k = 'pd_colo_exempt_d1'), 'amount_cents', 1000)
            )
        );
        RAISE EXCEPTION 'UNEXPECTED_SUCCESS';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM <> 'NON_PAYING_PASSENGER_CANNOT_RECEIVE_ALLOCATION' THEN
            RAISE;
        END IF;
    END;

    SELECT amount_cents INTO v_amt_after
      FROM public.payment_allocations
     WHERE payment_id = (SELECT v FROM _e1b31_ids WHERE k = 'pay_known_empty')
       AND passenger_day_id = (SELECT v FROM _e1b31_ids WHERE k = 'pd_bruno_d2');

    IF v_amt_before <> v_amt_after THEN
        RAISE EXCEPTION 'Atomicidade violada em reconcile_payment_allocations: % vs %', v_amt_before, v_amt_after;
    END IF;
END;
$$;
SELECT pass('Atomicidade: falha parcial em reconcile_payment_allocations mantém valores anteriores intactos');

-- =====================================================================
-- BLOCO 8: Estorno lógico (`void_payment`), comprovantes e receita/cobertura
-- =====================================================================

-- Anexar 2 comprovantes ao pagamento `pay_partial_2` antes do estorno (via role postgres para simular upload prévio)
RESET ROLE;
INSERT INTO public.payment_receipts (id, payment_id, storage_path, file_name, mime_type, uploaded_by) VALUES
    ('e1b31900-0000-4000-8000-000000000001', (SELECT v FROM _e1b31_ids WHERE k = 'pay_partial_2'), 'receipts/e1b31/rec1.pdf', 'rec1.pdf', 'application/pdf', (SELECT v FROM _e1b31_ids WHERE k = 'coord')),
    ('e1b31900-0000-4000-8000-000000000002', (SELECT v FROM _e1b31_ids WHERE k = 'pay_partial_2'), 'receipts/e1b31/rec2.jpg', 'rec2.jpg', 'image/jpeg', (SELECT v FROM _e1b31_ids WHERE k = 'coord'));

SET LOCAL ROLE authenticated;
SELECT pg_temp._e1b31_set_jwt(
    (SELECT v FROM _e1b31_ids WHERE k = 'coord'),
    'e1b31-coord@example.test'
);

-- T41: `void_payment` exige motivo preenchido
SELECT throws_ok(
    format(
        'SELECT public.void_payment(%L::UUID, ''   '')',
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_partial_2')
    ),
    'P0001',
    'VOID_REASON_REQUIRED',
    'void_payment deve exigir motivo não vazio'
);

-- T42: `void_payment` realiza estorno lógico preservando pagamento, rateios e comprovantes
SELECT lives_ok(
    format(
        'SELECT public.void_payment(%L::UUID, ''Estorno por duplicidade de cartão'')',
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_partial_2')
    ),
    'void_payment deve estornar logicamente pagamento sem veículos dependentes'
);

SELECT is(
    (
        SELECT format(
            '%s:%s:%s:%s:%s:%s',
            py.status,
            (py.voided_by = (SELECT v FROM _e1b31_ids WHERE k = 'coord'))::TEXT,
            py.void_reason,
            (SELECT count(*)::INT FROM public.payment_allocations pa WHERE pa.payment_id = py.id),
            (SELECT count(*)::INT FROM public.payment_receipts pr WHERE pr.payment_id = py.id),
            (SELECT total_paid_cents::INT FROM public.passage_financial_summary WHERE passage_id = py.passage_id)
        )
          FROM public.payments py
         WHERE py.id = (SELECT v FROM _e1b31_ids WHERE k = 'pay_partial_2')
    ),
    'VOIDED:true:Estorno por duplicidade de cartão:1:2:39000',
    'Pagamento VOIDED deve preservar rateio histórico (1) e comprovantes (2) e sair da receita (43000 -> 39000)'
);

-- T44: Pagamento VOIDED não conta mais na cobertura de Ana D1 -> novo pagamento de 4000 volta a ser aceito!
SELECT lives_ok(
    format(
        $sql$
        SELECT public.record_payment(
            %L::UUID, 4000, 'PIX', 'Substituição do cartão estornado', NULL, NULL, NULL, true,
            jsonb_build_array(
                jsonb_build_object('passenger_day_id', %L::UUID, 'amount_cents', 4000)
            )
        )
        $sql$,
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_main'),
        (SELECT v FROM _e1b31_ids WHERE k = 'pd_ana_d1')
    ),
    'Pagamento VOIDED não deve bloquear novo pagamento substitutivo para cobrir os 4000 restantes de Ana D1'
);

-- T45: Pagamento VOIDED rejeita segundo estorno e rejeita novas destinações
SELECT throws_ok(
    format(
        'SELECT public.void_payment(%L::UUID, ''Segundo estorno'')',
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_partial_2')
    ),
    'P0001',
    'PAYMENT_ALREADY_VOIDED',
    'Pagamento já VOIDED não pode ser estornado novamente'
);

SELECT throws_ok(
    format(
        'SELECT public.reconcile_payment_allocations(%L::UUID, ''[]''::JSONB)',
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_partial_2')
    ),
    'P0001',
    'VOIDED_PAYMENT_CANNOT_RECEIVE_ALLOCATIONS',
    'Pagamento VOIDED não pode receber novas destinações em reconcile_payment_allocations'
);

-- =====================================================================
-- BLOCO 9: Cobertura financeira das alocações ativas de veículos (`passenger_allocations`)
-- =====================================================================

-- Preparar 3 cenários de veículo ativo:
-- (A) `pass_cov_exp`: Elena D1 + D2 paga 20000 com rateio explícito (10000 D1 + 10000 D2) e Elena D1 alocada no ônibus
-- (B) `pass_cov_leg`: Fábio D1 paga 10000 legado (`allocations_known = false`) e Fábio D1 alocado no ônibus
-- (C) `pass_cov_colo`: pagamento avulso conhecido vazio (5000) e SOMENTE Bebê COLO Isento alocado no ônibus
DO $$
DECLARE
    v_res JSONB;
BEGIN
    v_res := public.record_payment(
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_cov_exp'),
        20000, 'PIX', 'Cobertura explícita Elena D1+D2', NULL, NULL, NULL, true,
        jsonb_build_array(
            jsonb_build_object('passenger_day_id', (SELECT v FROM _e1b31_ids WHERE k = 'pd_cov_exp_d1'), 'amount_cents', 10000),
            jsonb_build_object('passenger_day_id', (SELECT v FROM _e1b31_ids WHERE k = 'pd_cov_exp_d2'), 'amount_cents', 10000)
        )
    );
    INSERT INTO _e1b31_ids (k, v) VALUES ('pay_cov_exp', (v_res ->> 'payment_id')::UUID);

    v_res := public.record_payment(
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_cov_leg'),
        10000, 'CASH', 'Cobertura legada Fábio D1'
    );
    INSERT INTO _e1b31_ids (k, v) VALUES ('pay_cov_leg', (v_res ->> 'payment_id')::UUID);

    v_res := public.record_payment(
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_cov_colo'),
        5000, 'PIX', 'Sinal passagem com bebê no veículo', NULL, NULL, NULL, true, '[]'::JSONB
    );
    INSERT INTO _e1b31_ids (k, v) VALUES ('pay_cov_colo', (v_res ->> 'payment_id')::UUID);
END;
$$;

RESET ROLE;
INSERT INTO public.passenger_allocations (id, passenger_day_id, vehicle_id, position, status, assigned_by) VALUES
    ('e1b31950-0000-4000-8000-000000000001', (SELECT v FROM _e1b31_ids WHERE k = 'pd_cov_exp_d1'), (SELECT v FROM _e1b31_ids WHERE k = 'veh'), 1, 'ACTIVE', (SELECT v FROM _e1b31_ids WHERE k = 'admin')),
    ('e1b31950-0000-4000-8000-000000000002', (SELECT v FROM _e1b31_ids WHERE k = 'pd_cov_leg_d1'), (SELECT v FROM _e1b31_ids WHERE k = 'veh'), 2, 'ACTIVE', (SELECT v FROM _e1b31_ids WHERE k = 'admin')),
    ('e1b31950-0000-4000-8000-000000000003', (SELECT v FROM _e1b31_ids WHERE k = 'pd_cov_colo_baby_d1'), (SELECT v FROM _e1b31_ids WHERE k = 'veh'), 3, 'ACTIVE', (SELECT v FROM _e1b31_ids WHERE k = 'admin'));

SET LOCAL ROLE authenticated;
SELECT pg_temp._e1b31_set_jwt(
    (SELECT v FROM _e1b31_ids WHERE k = 'admin'),
    'e1b31-admin@example.test'
);

-- T47: `void_payment` bloqueado quando deixa alocação ativa de veículo sem cobertura explícita
SELECT throws_ok(
    format(
        'SELECT public.void_payment(%L::UUID, ''Tentativa estorno com assento ativo'')',
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_cov_exp')
    ),
    'P0001',
    'ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE',
    'void_payment deve impedir estorno que deixe alocação ativa de veículo sem cobertura financeira explícita'
);

-- T48: `reconcile_payment_allocations` bloqueado quando reduz cobertura explícita de dia com veículo ativo
SELECT throws_ok(
    format(
        $sql$
        SELECT public.reconcile_payment_allocations(
            %L::UUID,
            jsonb_build_array(
                jsonb_build_object('passenger_day_id', %L::UUID, 'amount_cents', 9999),
                jsonb_build_object('passenger_day_id', %L::UUID, 'amount_cents', 10000)
            )
        )
        $sql$,
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_cov_exp'),
        (SELECT v FROM _e1b31_ids WHERE k = 'pd_cov_exp_d1'),
        (SELECT v FROM _e1b31_ids WHERE k = 'pd_cov_exp_d2')
    ),
    'P0001',
    'ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE',
    'reconcile_payment_allocations não pode reduzir destinação de dia com veículo ativo abaixo da tarifa diária'
);

-- T49: Pagamento legado sustentando veículo ativo bloqueia `void_payment` e reconciliação vazia, mas aceita reconciliação cobrindo o dia!
SELECT throws_ok(
    format(
        'SELECT public.void_payment(%L::UUID, ''Tentativa estorno legado com assento ativo'')',
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_cov_leg')
    ),
    'P0001',
    'ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE',
    'void_payment deve impedir estorno de pagamento legado que sustenta alocação ativa de veículo'
);

SELECT throws_ok(
    format(
        'SELECT public.reconcile_payment_allocations(%L::UUID, ''[]''::JSONB)',
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_cov_leg')
    ),
    'P0001',
    'ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE',
    'reconcile_payment_allocations não pode converter pagamento legado em [] deixando veículo ativo descoberto'
);

SELECT lives_ok(
    format(
        $sql$
        SELECT public.reconcile_payment_allocations(
            %L::UUID,
            jsonb_build_array(
                jsonb_build_object('passenger_day_id', %L::UUID, 'amount_cents', 10000)
            )
        )
        $sql$,
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_cov_leg'),
        (SELECT v FROM _e1b31_ids WHERE k = 'pd_cov_leg_d1')
    ),
    'reconcile_payment_allocations deve permitir formalizar cobertura explícita integral de pagamento legado com veículo ativo'
);

-- T51: Alocação ativa de COLO isento não bloqueia estorno; e desocupar assento de Elena libera estorno!
SELECT lives_ok(
    format(
        'SELECT public.void_payment(%L::UUID, ''Estorno permitido pois só COLO isento está alocado'')',
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_cov_colo')
    ),
    'Alocação ativa de COLO isento não exige cobertura financeira e não bloqueia void_payment'
);

RESET ROLE;
UPDATE public.passenger_allocations
   SET status = 'DESISTED', desisted_at = now(), desisted_reason = 'Liberou assento antes do estorno'
 WHERE id = 'e1b31950-0000-4000-8000-000000000001';

SET LOCAL ROLE authenticated;
SELECT pg_temp._e1b31_set_jwt(
    (SELECT v FROM _e1b31_ids WHERE k = 'admin'),
    'e1b31-admin@example.test'
);

-- =====================================================================
-- BLOCO 10: Regressões das invariantes aprovadas na E.1B.2
-- =====================================================================

-- T52: Estorno liberado após desistência do assento + invariantes globais da E.1B.2 intactas (`0:0:0:0`) e DELETE físico proibido
SELECT lives_ok(
    format(
        'SELECT public.void_payment(%L::UUID, ''Estorno após liberação do assento no ônibus'')',
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_cov_exp')
    ),
    'Após liberação da alocação ativa do veículo, void_payment deve ser permitido'
);

RESET ROLE;

-- Regressão E.1B.2 #1: DELETE físico em `payment_allocations` continua proibido mesmo como superuser/postgres
SELECT throws_ok(
    format(
        'DELETE FROM public.payment_allocations WHERE payment_id = %L::UUID',
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_cov_exp')
    ),
    'P0001',
    'PAYMENT_ALLOCATION_DELETE_FORBIDDEN',
    'Regressão E.1B.2: DELETE físico em payment_allocations permanece proibido'
);

-- Regressão E.1B.2 #2: Exclusão de passagem com pagamento criado via RPC continua bloqueada por ON DELETE RESTRICT
SELECT throws_ok(
    format(
        'DELETE FROM public.passages WHERE id = %L::UUID',
        (SELECT v FROM _e1b31_ids WHERE k = 'pass_cov_colo')
    ),
    '23503',
    NULL,
    'Regressão E.1B.2: Passagem com pagamento (mesmo VOIDED e sem rateio) permanece protegida contra DELETE físico'
);

-- Regressão E.1B.2 #3: Auditoria global das invariantes estruturais (`0:0:0:0`)
SELECT is(
    (
        SELECT format(
            '%s:%s:%s:%s',
            (
                SELECT count(*)::INT
                  FROM public.payments py
                 WHERE (SELECT COALESCE(SUM(pa.amount_cents), 0) FROM public.payment_allocations pa WHERE pa.payment_id = py.id) > py.amount_cents
            ),
            (
                SELECT count(*)::INT
                  FROM (
                      SELECT pa.passenger_day_id, SUM(pa.amount_cents) AS s, e.daily_fare_cents
                        FROM public.payment_allocations pa
                        JOIN public.payments py ON py.id = pa.payment_id AND py.status = 'ACTIVE'
                        JOIN public.passenger_days pd ON pd.id = pa.passenger_day_id
                        JOIN public.event_days ed ON ed.id = pd.event_day_id
                        JOIN public.events e ON e.id = ed.event_id
                       GROUP BY pa.passenger_day_id, e.daily_fare_cents
                  ) q
                 WHERE q.s > q.daily_fare_cents
            ),
            (
                SELECT count(*)::INT
                  FROM public.payments py
                 WHERE py.allocations_known = false
                   AND EXISTS (SELECT 1 FROM public.payment_allocations pa WHERE pa.payment_id = py.id)
            ),
            (
                SELECT count(*)::INT
                  FROM public.payment_allocations pa
                  JOIN public.passenger_days pd ON pd.id = pa.passenger_day_id
                  JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
                  JOIN public.event_days ed ON ed.id = pd.event_day_id
                 WHERE pa.passenger_name_snapshot <> pg_catalog.btrim(ep.full_name_snapshot)
                    OR pa.event_date_snapshot <> ed.event_date
            )
        )
    ),
    '0:0:0:0',
    'Regressão E.1B.2: Invariantes estruturais permanecem 0:0:0:0 após operações das RPCs da E.1B.3.1'
);

-- Regressão E.1B.2 #4: DML direto por `authenticated` em `payment_allocations` permanece revogado (`42501`)
SET LOCAL ROLE authenticated;
SELECT throws_ok(
    format(
        'UPDATE public.payment_allocations SET amount_cents = 1 WHERE payment_id = %L::UUID',
        (SELECT v FROM _e1b31_ids WHERE k = 'pay_cov_exp')
    ),
    '42501',
    NULL,
    'Regressão E.1B.2: DML direto em payment_allocations permanece revogado para authenticated'
);

SELECT * FROM finish();
ROLLBACK;
