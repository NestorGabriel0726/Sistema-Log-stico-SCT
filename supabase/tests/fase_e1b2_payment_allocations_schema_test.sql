-- =====================================================================
-- Fase E.1B.2 — pgTAP: Schema e proteção estrutural do financeiro remoto
--
-- Cobre integralmente (testes sequenciais de schema, triggers, FKs e RLS):
-- 1. Estrutura de `payment_allocations`, evolução de `payments`, enum
--    `payment_status`, constraints (`UNIQUE`, `CHECK`, `ON DELETE RESTRICT`
--    incluindo `payments.passage_id`) e índices.
-- 2. Tri-estado de `allocations_known` (`false` legado, `true` sem linhas,
--    `true` com linhas) e snapshots preenchidos/validados no servidor.
-- 3. `INSERT`, `UPDATE` (dentro do teto sem contar OLD+NEW e acima do teto),
--    imutabilidade de `id` e de `(payment_id, passenger_day_id)`, e
--    bloqueio `BEFORE DELETE` de rateios históricos (ativos e `VOIDED`).
-- 4. Super-rateio por pagamento e por `passenger_day_id` entre pagamentos
--    distintos; passagem diferente; passageiro `CANCELLED`; passagem
--    `CANCELLED`; `COLO` isento vs `COLO` pagante.
-- 5. Proteções estruturais contra mutações indiretas:
--    - `event_passengers`: bloqueio de mudança para `COLO` isento (direto e
--      via `update_passage_group`) e para `CANCELLED` quando há rateio ativo,
--      preservando edições cadastrais legítimas;
--    - `events`: bloqueio de redução de `daily_fare_cents`, elevação de
--      `minimum_paying_age` e mudança de `start_date` que invalidem rateios
--      ativos (direto e via `update_transport_event`);
--    - `passages` e `passage_passengers`: bloqueio de exclusão de passagem
--      com pagamento legado sem rateio/comprovante (`23503`), bloqueio de
--      cancelamento de passagem com pagamento ativo e bloqueio de
--      desvinculação/reatribuição inconsistente em `passage_passengers`.
-- 6. Estorno auditado (`VOIDED`), preservação de comprovantes e unicidade de
--    receita em `passage_financial_summary`.
-- 7. Bloqueio de DML direto (`42501`), manutenção de `allocate_passenger` /
--    `relocate_passenger` revogadas e RLS para os perfis relevantes.
--
-- Nota: testes sequenciais não provam concorrência multi-sessão; os cenários
-- concorrentes reais com duas conexões paralelas independentes são validados
-- separadamente pelo verificador multi-sessão da E.1B.2.
-- =====================================================================

BEGIN;

SELECT plan(66);

CREATE OR REPLACE FUNCTION pg_temp._e1b2_set_jwt(p_uid UUID, p_email TEXT)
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

CREATE TEMP TABLE _e1b2_ids (
    k TEXT PRIMARY KEY,
    v UUID NOT NULL
) ON COMMIT DROP;
GRANT SELECT, INSERT, UPDATE ON TABLE _e1b2_ids TO authenticated, service_role;

DO $$
DECLARE
    v_cong UUID := 'e1b20000-0000-4000-8000-000000000001';
    v_cong_other UUID := 'e1b20000-0000-4000-8000-000000000002';

    v_admin UUID := 'e1b21000-0000-4000-8000-000000000001';
    v_coord UUID := 'e1b21000-0000-4000-8000-000000000002';
    v_helper UUID := 'e1b21000-0000-4000-8000-000000000003';
    v_captain UUID := 'e1b21000-0000-4000-8000-000000000004';
    v_cap_helper UUID := 'e1b21000-0000-4000-8000-000000000005';
    v_other_admin UUID := 'e1b21000-0000-4000-8000-000000000006';

    v_ev UUID := 'e1b22000-0000-4000-8000-000000000001';
    v_ev_other UUID := 'e1b22000-0000-4000-8000-000000000002';

    v_day_1 UUID := 'e1b23000-0000-4000-8000-000000000001';
    v_day_2 UUID := 'e1b23000-0000-4000-8000-000000000002';
    v_day_other UUID := 'e1b23000-0000-4000-8000-000000000003';

    v_veh UUID := 'e1b24000-0000-4000-8000-000000000001';

    v_pe_buyer UUID := 'e1b25000-0000-4000-8000-000000000001';
    v_pe_adult_1 UUID := 'e1b25000-0000-4000-8000-000000000002';
    v_pe_adult_2 UUID := 'e1b25000-0000-4000-8000-000000000003';
    v_pe_colo_exempt UUID := 'e1b25000-0000-4000-8000-000000000004';
    v_pe_colo_paying UUID := 'e1b25000-0000-4000-8000-000000000005';
    v_pe_canc UUID := 'e1b25000-0000-4000-8000-000000000006';
    v_pe_other_pass UUID := 'e1b25000-0000-4000-8000-000000000007';
    v_pe_other_cong UUID := 'e1b25000-0000-4000-8000-000000000008';
    v_pe_legacy_only UUID := 'e1b25000-0000-4000-8000-000000000009';

    v_pass_main UUID := 'e1b26000-0000-4000-8000-000000000001';
    v_pass_other UUID := 'e1b26000-0000-4000-8000-000000000002';
    v_pass_canc UUID := 'e1b26000-0000-4000-8000-000000000003';
    v_pass_legacy_only UUID := 'e1b26000-0000-4000-8000-000000000004';

    v_ep_1 UUID := 'e1b27000-0000-4000-8000-000000000001';
    v_ep_2 UUID := 'e1b27000-0000-4000-8000-000000000002';
    v_ep_colo_exempt UUID := 'e1b27000-0000-4000-8000-000000000003';
    v_ep_colo_paying UUID := 'e1b27000-0000-4000-8000-000000000004';
    v_ep_canc UUID := 'e1b27000-0000-4000-8000-000000000005';
    v_ep_other_pass UUID := 'e1b27000-0000-4000-8000-000000000006';
    v_ep_pass_canc UUID := 'e1b27000-0000-4000-8000-000000000007';
    v_ep_legacy_only UUID := 'e1b27000-0000-4000-8000-000000000008';

    v_pd_1_d1 UUID := 'e1b28000-0000-4000-8000-000000000001';
    v_pd_1_d2 UUID := 'e1b28000-0000-4000-8000-000000000002';
    v_pd_2_d1 UUID := 'e1b28000-0000-4000-8000-000000000003';
    v_pd_colo_exempt_d1 UUID := 'e1b28000-0000-4000-8000-000000000004';
    v_pd_colo_paying_d1 UUID := 'e1b28000-0000-4000-8000-000000000005';
    v_pd_canc_d1 UUID := 'e1b28000-0000-4000-8000-000000000006';
    v_pd_other_pass_d1 UUID := 'e1b28000-0000-4000-8000-000000000007';
    v_pd_pass_canc_d1 UUID := 'e1b28000-0000-4000-8000-000000000008';
    v_pd_legacy_only_d1 UUID := 'e1b28000-0000-4000-8000-000000000009';

    v_pay_legacy UUID := 'e1b29000-0000-4000-8000-000000000001';
    v_pay_empty_known UUID := 'e1b29000-0000-4000-8000-000000000002';
    v_pay_known_1 UUID := 'e1b29000-0000-4000-8000-000000000003';
    v_pay_known_2 UUID := 'e1b29000-0000-4000-8000-000000000004';
    v_pay_pass_canc UUID := 'e1b29000-0000-4000-8000-000000000005';
    v_pay_legacy_only UUID := 'e1b29000-0000-4000-8000-000000000006';

    v_rec_1 UUID := 'e1b29100-0000-4000-8000-000000000001';
    v_rec_2 UUID := 'e1b29100-0000-4000-8000-000000000002';
BEGIN
    INSERT INTO auth.users (id, email) VALUES
        (v_admin, 'e1b2-admin@example.test'),
        (v_coord, 'e1b2-coord@example.test'),
        (v_helper, 'e1b2-helper@example.test'),
        (v_captain, 'e1b2-captain@example.test'),
        (v_cap_helper, 'e1b2-cap-helper@example.test'),
        (v_other_admin, 'e1b2-other-admin@example.test');

    INSERT INTO public.profiles (id, full_name, email) VALUES
        (v_admin, 'Admin E1B2', 'e1b2-admin@example.test'),
        (v_coord, 'Coord E1B2', 'e1b2-coord@example.test'),
        (v_helper, 'Helper E1B2', 'e1b2-helper@example.test'),
        (v_captain, 'Captain E1B2', 'e1b2-captain@example.test'),
        (v_cap_helper, 'CapHelper E1B2', 'e1b2-cap-helper@example.test'),
        (v_other_admin, 'OtherAdmin E1B2', 'e1b2-other-admin@example.test')
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.congregations (id, name, city, state) VALUES
        (v_cong, 'Cong E1B2', 'São Paulo', 'SP'),
        (v_cong_other, 'Cong Outra E1B2', 'Campinas', 'SP');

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
        (v_ev, v_cong, 'Congresso E1B2', 'REGIONAL_CONVENTION', '2027-07-10', '2027-07-11', 10000, 6, 'OPEN', v_admin),
        (v_ev_other, v_cong_other, 'Congresso Outro', 'CIRCUIT_ASSEMBLY', '2027-08-01', '2027-08-01', 8000, 6, 'OPEN', v_other_admin);

    INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order) VALUES
        (v_day_1, v_ev, '2027-07-10', 'Dia 1 (10/07)', 1),
        (v_day_2, v_ev, '2027-07-11', 'Dia 2 (11/07)', 2),
        (v_day_other, v_ev_other, '2027-08-01', 'Dia 1 (01/08)', 1);

    INSERT INTO public.vehicles (
        id, event_id, name, type, physical_capacity, local_capacity, status
    ) VALUES
        (v_veh, v_ev, 'Ônibus 01', 'BUS', 46, 44, 'ACTIVE');

    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, created_by) VALUES
        ('e1b2a000-0000-4000-8000-000000000001', v_cong, v_coord, 'COORDINATOR', 'SPECIFIC_EVENT', v_admin),
        ('e1b2a000-0000-4000-8000-000000000002', v_cong, v_helper, 'COORDINATOR_HELPER', 'SPECIFIC_EVENT', v_admin),
        ('e1b2a000-0000-4000-8000-000000000003', v_cong, v_captain, 'BUS_CAPTAIN', 'SPECIFIC_EVENT', v_admin),
        ('e1b2a000-0000-4000-8000-000000000004', v_cong, v_cap_helper, 'CAPTAIN_HELPER', 'SPECIFIC_EVENT', v_admin);

    INSERT INTO public.access_assignment_events (assignment_id, event_id) VALUES
        ('e1b2a000-0000-4000-8000-000000000001', v_ev),
        ('e1b2a000-0000-4000-8000-000000000002', v_ev),
        ('e1b2a000-0000-4000-8000-000000000003', v_ev),
        ('e1b2a000-0000-4000-8000-000000000004', v_ev);

    INSERT INTO public.access_assignment_vehicles (assignment_id, vehicle_id) VALUES
        ('e1b2a000-0000-4000-8000-000000000003', v_veh),
        ('e1b2a000-0000-4000-8000-000000000004', v_veh);

    INSERT INTO public.access_assignment_permissions (assignment_id, permission, is_granted) VALUES
        ('e1b2a000-0000-4000-8000-000000000002', 'edit_passages', true);

    -- Criança COLO pagante nasce em 2021-07-05:
    --   Em 2027-07-10 tem 6 anos completos (>= minimum_paying_age 6 -> PAGANTE).
    --   Se minimum_paying_age subir para 7, ou se start_date recuar para 2027-07-01 (5 anos),
    --   ela deixaria de ser pagante!
    INSERT INTO public.people (id, congregation_id, full_name, normalized_name, birth_date) VALUES
        (v_pe_buyer, v_cong, 'Comprador Principal', 'comprador principal', '1985-03-10'),
        (v_pe_adult_1, v_cong, 'Ana Pagante', 'ana pagante', '1990-05-15'),
        (v_pe_adult_2, v_cong, 'Bruno Pagante', 'bruno pagante', '1988-11-20'),
        (v_pe_colo_exempt, v_cong, 'Bebê Colo Isento', 'bebe colo isento', '2024-01-10'),
        (v_pe_colo_paying, v_cong, 'Criança Colo Pagante', 'crianca colo pagante', '2021-07-05'),
        (v_pe_canc, v_cong, 'Passageiro Cancelado', 'passageiro cancelado', '1992-02-02'),
        (v_pe_other_pass, v_cong, 'Carlos Outra Passagem', 'carlos outra passagem', '1980-08-08'),
        (v_pe_other_cong, v_cong_other, 'Pagador Outra Cong', 'pagador outra cong', '1979-09-09'),
        (v_pe_legacy_only, v_cong, 'Davi Passagem Legada', 'davi passagem legada', '1984-04-04');

    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by) VALUES
        (v_pass_main, v_ev, v_pe_buyer, 'Comprador Principal', 'ACTIVE', v_admin),
        (v_pass_other, v_ev, v_pe_other_pass, 'Carlos Outra Passagem', 'ACTIVE', v_admin),
        (v_pass_canc, v_ev, v_pe_buyer, 'Passagem Cancelada', 'ACTIVE', v_admin),
        (v_pass_legacy_only, v_ev, v_pe_legacy_only, 'Davi Passagem Legada', 'ACTIVE', v_admin);

    INSERT INTO public.event_passengers (
        id, event_id, person_id, full_name_snapshot, birth_date_snapshot,
        category, responsible_passenger_id, status
    ) VALUES
        (v_ep_1, v_ev, v_pe_adult_1, 'Ana Pagante', '1990-05-15', 'ADULT', NULL, 'ACTIVE'),
        (v_ep_2, v_ev, v_pe_adult_2, 'Bruno Pagante', '1988-11-20', 'ADULT', NULL, 'ACTIVE'),
        (v_ep_colo_exempt, v_ev, v_pe_colo_exempt, 'Bebê Colo Isento', '2024-01-10', 'COLO', v_ep_1, 'ACTIVE'),
        (v_ep_colo_paying, v_ev, v_pe_colo_paying, 'Criança Colo Pagante', '2021-07-05', 'COLO', v_ep_1, 'ACTIVE'),
        (v_ep_canc, v_ev, v_pe_canc, 'Passageiro Cancelado', '1992-02-02', 'ADULT', NULL, 'CANCELLED'),
        (v_ep_other_pass, v_ev, v_pe_other_pass, 'Carlos Outra Passagem', '1980-08-08', 'ADULT', NULL, 'ACTIVE'),
        (v_ep_pass_canc, v_ev, v_pe_buyer, 'Comprador Principal', '1985-03-10', 'ADULT', NULL, 'ACTIVE'),
        (v_ep_legacy_only, v_ev, v_pe_legacy_only, 'Davi Passagem Legada', '1984-04-04', 'ADULT', NULL, 'ACTIVE');

    INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES
        (v_pass_main, v_ep_1),
        (v_pass_main, v_ep_2),
        (v_pass_main, v_ep_colo_exempt),
        (v_pass_main, v_ep_colo_paying),
        (v_pass_main, v_ep_canc),
        (v_pass_other, v_ep_other_pass),
        (v_pass_canc, v_ep_pass_canc),
        (v_pass_legacy_only, v_ep_legacy_only);

    INSERT INTO public.passenger_days (id, event_passenger_id, event_day_id) VALUES
        (v_pd_1_d1, v_ep_1, v_day_1),
        (v_pd_1_d2, v_ep_1, v_day_2),
        (v_pd_2_d1, v_ep_2, v_day_1),
        (v_pd_colo_exempt_d1, v_ep_colo_exempt, v_day_1),
        (v_pd_colo_paying_d1, v_ep_colo_paying, v_day_1),
        (v_pd_canc_d1, v_ep_canc, v_day_1),
        (v_pd_other_pass_d1, v_ep_other_pass, v_day_1),
        (v_pd_pass_canc_d1, v_ep_pass_canc, v_day_1),
        (v_pd_legacy_only_d1, v_ep_legacy_only, v_day_1);

    -- Pagamento 1: legado (default allocations_known = false, ACTIVE, 5000)
    INSERT INTO public.payments (id, passage_id, amount_cents, payment_method, registered_by)
    VALUES (v_pay_legacy, v_pass_main, 5000, 'PIX', v_admin);

    -- Pagamento 2: novo explicitamente sem destinação (allocations_known = true, sem linhas, 3000)
    INSERT INTO public.payments (
        id, passage_id, amount_cents, payment_method, registered_by,
        allocations_known, payment_date, payer_person_id, payer_name_snapshot
    ) VALUES (
        v_pay_empty_known, v_pass_main, 3000, 'CASH', v_admin,
        true, '2027-06-01', v_pe_buyer, 'Comprador Principal'
    );

    -- Pagamento 3: novo com destinação conhecida (allocations_known = true, 16000)
    INSERT INTO public.payments (
        id, passage_id, amount_cents, payment_method, registered_by,
        allocations_known, payment_date, payer_person_id, payer_name_snapshot
    ) VALUES (
        v_pay_known_1, v_pass_main, 16000, 'PIX', v_admin,
        true, '2027-06-02', v_pe_buyer, 'Comprador Principal'
    );

    -- Pagamento 4: segundo pagamento com destinação conhecida (allocations_known = true, 15000)
    INSERT INTO public.payments (
        id, passage_id, amount_cents, payment_method, registered_by,
        allocations_known, payment_date, payer_person_id, payer_name_snapshot
    ) VALUES (
        v_pay_known_2, v_pass_main, 15000, 'PIX', v_admin,
        true, '2027-06-03', v_pe_buyer, 'Comprador Principal'
    );

    -- Passagem cancelada: possui pagamento estornado e foi cancelada
    INSERT INTO public.payments (
        id, passage_id, amount_cents, payment_method, registered_by,
        allocations_known, status, voided_by, void_reason
    ) VALUES (
        v_pay_pass_canc, v_pass_canc, 10000, 'PIX', v_admin,
        true, 'VOIDED', v_admin, 'Cancelamento antes do rateio'
    );
    UPDATE public.passages
       SET status = 'CANCELLED'::public.passage_status
     WHERE id = v_pass_canc;

    -- Passagem com APENAS pagamento legado sem rateio e SEM comprovante (testa I2 ON DELETE RESTRICT)
    INSERT INTO public.payments (
        id, passage_id, amount_cents, payment_method, registered_by
    ) VALUES (
        v_pay_legacy_only, v_pass_legacy_only, 10000, 'CASH', v_admin
    );

    -- Dois comprovantes no mesmo pagamento v_pay_known_1
    INSERT INTO public.payment_receipts (id, payment_id, storage_path, file_name, mime_type, uploaded_by) VALUES
        (v_rec_1, v_pay_known_1, v_ev::TEXT || '/' || v_pay_known_1::TEXT || '/rec1.pdf', 'rec1.pdf', 'application/pdf', v_admin),
        (v_rec_2, v_pay_known_1, v_ev::TEXT || '/' || v_pay_known_1::TEXT || '/rec2.png', 'rec2.png', 'image/png', v_admin);

    INSERT INTO _e1b2_ids (k, v) VALUES
        ('admin', v_admin),
        ('coord', v_coord),
        ('helper', v_helper),
        ('captain', v_captain),
        ('cap_helper', v_cap_helper),
        ('other_admin', v_other_admin),
        ('ev', v_ev),
        ('day_1', v_day_1),
        ('day_2', v_day_2),
        ('day_other', v_day_other),
        ('veh', v_veh),
        ('pe_buyer', v_pe_buyer),
        ('pe_other_cong', v_pe_other_cong),
        ('pass_main', v_pass_main),
        ('pass_other', v_pass_other),
        ('pass_canc', v_pass_canc),
        ('pass_legacy_only', v_pass_legacy_only),
        ('ep_1', v_ep_1),
        ('ep_2', v_ep_2),
        ('ep_colo_exempt', v_ep_colo_exempt),
        ('ep_colo_paying', v_ep_colo_paying),
        ('ep_legacy_only', v_ep_legacy_only),
        ('pd_1_d1', v_pd_1_d1),
        ('pd_1_d2', v_pd_1_d2),
        ('pd_2_d1', v_pd_2_d1),
        ('pd_colo_exempt_d1', v_pd_colo_exempt_d1),
        ('pd_colo_paying_d1', v_pd_colo_paying_d1),
        ('pd_canc_d1', v_pd_canc_d1),
        ('pd_other_pass_d1', v_pd_other_pass_d1),
        ('pd_pass_canc_d1', v_pd_pass_canc_d1),
        ('pay_legacy', v_pay_legacy),
        ('pay_empty_known', v_pay_empty_known),
        ('pay_known_1', v_pay_known_1),
        ('pay_known_2', v_pay_known_2),
        ('pay_pass_canc', v_pay_pass_canc),
        ('pay_legacy_only', v_pay_legacy_only),
        ('rec_1', v_rec_1);
END;
$$;

-- =====================================================================
-- 1. Estrutura, colunas, constraints, FKs ON DELETE RESTRICT e índices
-- =====================================================================
SELECT ok(
    EXISTS (
        SELECT 1
          FROM information_schema.tables
         WHERE table_schema = 'public'
           AND table_name = 'payment_allocations'
    )
    AND NOT EXISTS (
        SELECT 1
          FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'payment_allocations'
           AND column_name IN ('event_passenger_id', 'event_day_id')
    ),
    '1. Tabela public.payment_allocations existe e não possui FKs redundantes (event_passenger_id/event_day_id)'
);

SELECT ok(
    (
        SELECT count(*) = 8
          FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'payment_allocations'
           AND column_name IN (
               'id', 'payment_id', 'passenger_day_id', 'amount_cents',
               'passenger_name_snapshot', 'event_date_snapshot',
               'created_by', 'created_at'
           )
    )
    AND (
        SELECT count(*) = 8
          FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'payments'
           AND column_name IN (
               'allocations_known', 'payment_date', 'payer_person_id',
               'payer_name_snapshot', 'status', 'voided_at',
               'voided_by', 'void_reason'
           )
    ),
    '2. Colunas obrigatórias de payment_allocations e campos complementares/estorno de payments presentes'
);

SELECT ok(
    EXISTS (
        SELECT 1
          FROM pg_constraint
         WHERE conrelid = 'public.payment_allocations'::regclass
           AND conname = 'unique_payment_passenger_day'
           AND contype = 'u'
    )
    AND EXISTS (
        SELECT 1
          FROM pg_indexes
         WHERE schemaname = 'public'
           AND tablename = 'payment_allocations'
           AND indexname = 'idx_payment_allocations_passenger_day'
    )
    AND EXISTS (
        SELECT 1
          FROM pg_indexes
         WHERE schemaname = 'public'
           AND tablename = 'payments'
           AND indexname = 'idx_payments_passage_active'
    )
    AND EXISTS (
        SELECT 1
          FROM pg_indexes
         WHERE schemaname = 'public'
           AND tablename = 'payment_receipts'
           AND indexname = 'idx_payment_receipts_payment_id'
    ),
    '3. UNIQUE(payment_id, passenger_day_id) e índices operacionais criados'
);

SELECT ok(
    (
        SELECT confdeltype = 'r'
          FROM pg_constraint
         WHERE conrelid = 'public.payment_allocations'::regclass
           AND conname = 'payment_allocations_payment_id_fkey'
    )
    AND (
        SELECT confdeltype = 'r'
          FROM pg_constraint
         WHERE conrelid = 'public.payment_allocations'::regclass
           AND conname = 'payment_allocations_passenger_day_id_fkey'
    )
    AND (
        SELECT confdeltype = 'r'
          FROM pg_constraint
         WHERE conrelid = 'public.payment_receipts'::regclass
           AND conname = 'payment_receipts_payment_id_fkey'
    )
    AND (
        SELECT confdeltype = 'r'
          FROM pg_constraint
         WHERE conrelid = 'public.payments'::regclass
           AND conname = 'payments_payer_person_id_fkey'
    )
    AND (
        SELECT confdeltype = 'r'
          FROM pg_constraint
         WHERE conrelid = 'public.payments'::regclass
           AND conname = 'payments_passage_id_fkey'
    ),
    '4. FKs de payment_allocations, payment_receipts.payment_id, payments.payer_person_id e payments.passage_id usam ON DELETE RESTRICT'
);

-- =====================================================================
-- 2. Tri-estado de allocations_known e snapshots preenchidos no servidor
-- =====================================================================
SELECT ok(
    (
        SELECT allocations_known = false AND status = 'ACTIVE'::public.payment_status
          FROM public.payments
         WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_legacy')
    )
    AND (
        SELECT allocations_known = true
               AND status = 'ACTIVE'::public.payment_status
               AND NOT EXISTS (
                   SELECT 1 FROM public.payment_allocations pa WHERE pa.payment_id = py.id
               )
          FROM public.payments py
         WHERE py.id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_empty_known')
    ),
    '5. Pagamento histórico permanece allocations_known=false/ACTIVE e pagamento novo sem rateio permanece allocations_known=true sem linhas'
);

SELECT throws_ok(
    $$
    INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents)
    VALUES (
        (SELECT v FROM _e1b2_ids WHERE k = 'pay_legacy'),
        (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d1'),
        5000
    )
    $$,
    'P0001',
    'LEGACY_PAYMENT_CANNOT_HAVE_ALLOCATIONS',
    '6. Pagamento legado (allocations_known = false) rejeita inserção de destinações'
);

-- Inserimos inicialmente 4000 (abaixo de 6000) para testar UPDATE subindo dentro do limite!
INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents, created_by)
VALUES (
    (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1'),
    (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d1'),
    4000,
    (SELECT v FROM _e1b2_ids WHERE k = 'admin')
);

SELECT ok(
    EXISTS (
        SELECT 1
          FROM public.payment_allocations
         WHERE payment_id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1')
           AND passenger_day_id = (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d1')
           AND amount_cents = 4000
           AND passenger_name_snapshot = 'Ana Pagante'
           AND event_date_snapshot = DATE '2027-07-10'
    ),
    '7. Trigger preenche automaticamente passenger_name_snapshot e event_date_snapshot a partir dos dados oficiais'
);

SELECT throws_ok(
    $$
    INSERT INTO public.payment_allocations (
        payment_id, passenger_day_id, amount_cents, passenger_name_snapshot, event_date_snapshot
    ) VALUES (
        (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1'),
        (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d2'),
        5000,
        'Nome Falsificado Pelo Cliente',
        DATE '2027-07-11'
    )
    $$,
    'P0001',
    'SNAPSHOT_PASSENGER_NAME_MISMATCH',
    '8. Trigger rejeita passenger_name_snapshot divergente do nome oficial do passageiro'
);

SELECT throws_ok(
    $$
    INSERT INTO public.payment_allocations (
        payment_id, passenger_day_id, amount_cents, passenger_name_snapshot, event_date_snapshot
    ) VALUES (
        (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1'),
        (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d2'),
        5000,
        'Ana Pagante',
        DATE '2099-12-31'
    )
    $$,
    'P0001',
    'SNAPSHOT_EVENT_DATE_MISMATCH',
    '9. Trigger rejeita event_date_snapshot divergente da data oficial do dia do evento'
);

-- =====================================================================
-- 3. INSERT, UPDATE (dentro/acima do limite, sem somar OLD+NEW) e ID imutável
-- =====================================================================
SELECT throws_ok(
    $$
    INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents)
    VALUES (
        (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1'),
        (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d2'),
        0
    )
    $$,
    'P0001',
    'INVALID_ALLOCATION_AMOUNT',
    '10. Destinação com valor zero ou negativo é rejeitada'
);

SELECT throws_ok(
    $$
    INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents)
    VALUES (
        (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1'),
        (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d1'),
        1000
    )
    $$,
    '23505',
    NULL,
    '11. Duplicidade (payment_id, passenger_day_id) bloqueada com 23505'
);

-- UPDATE de rateio aumentando valor dentro do limite:
-- pd_1_d1 sobe de 4000 para 6000 (se contasse OLD+NEW daria 4000+6000 = 10000, e se subirmos de 6000 para 6000 ou 4000->7000->6000:
-- melhor: subimos de 4000 para 7000 numa diária de 10000 -> se contasse OLD+NEW daria 4000+7000 = 11000 > 10000 e falharia!
-- Passar 4000 -> 7000 PROVA matematicamente que OLD e NEW NÃO são somados juntos!)
UPDATE public.payment_allocations
   SET amount_cents = 7000
 WHERE payment_id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1')
   AND passenger_day_id = (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d1');

SELECT is(
    (
        SELECT amount_cents
          FROM public.payment_allocations
         WHERE payment_id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1')
           AND passenger_day_id = (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d1')
    ),
    7000,
    '12. UPDATE de rateio (4000 -> 7000 em diária de 10000) funciona sem contabilizar OLD + NEW simultaneamente'
);

-- Ajustar de 7000 para 6000 para compor exatamente 6000 + 10000 = 16000 em pay_known_1
UPDATE public.payment_allocations
   SET amount_cents = 6000
 WHERE payment_id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1')
   AND passenger_day_id = (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d1');

-- UPDATE de rateio ultrapassando tarifa diária (6000 -> 10001)
SELECT throws_ok(
    $$
    UPDATE public.payment_allocations
       SET amount_cents = 10001
     WHERE payment_id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1')
       AND passenger_day_id = (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d1')
    $$,
    'P0001',
    'PASSENGER_DAY_ALLOCATION_EXCEEDS_DAILY_FARE',
    '13. UPDATE de rateio ultrapassando daily_fare_cents é bloqueado'
);

-- Multi-row INSERT ultrapassando payments.amount_cents (6000 + 10000 + 1 = 16001 > 16000)
SELECT throws_ok(
    $$
    INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents)
    VALUES (
        (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1'),
        (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d2'),
        10000
    ), (
        (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1'),
        (SELECT v FROM _e1b2_ids WHERE k = 'pd_2_d1'),
        1
    )
    $$,
    'P0001',
    'PAYMENT_ALLOCATION_EXCEEDS_PAYMENT_AMOUNT',
    '14. Super-rateio acima de payments.amount_cents em INSERT é bloqueado'
);

-- pd_1_d1 já tem 6000 de pay_known_1; diária é 10000. Tentar destinar 4001 via pay_known_2 falha
SELECT throws_ok(
    $$
    INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents)
    VALUES (
        (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_2'),
        (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d1'),
        4001
    )
    $$,
    'P0001',
    'PASSENGER_DAY_ALLOCATION_EXCEEDS_DAILY_FARE',
    '15. Super-rateio por passenger_day_id somando pagamentos ativos distintos acima de daily_fare_cents é bloqueado'
);

INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents)
VALUES (
    (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_2'),
    (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d1'),
    4000
);

SELECT is(
    (
        SELECT COALESCE(sum(pa.amount_cents), 0)::INTEGER
          FROM public.payment_allocations pa
          JOIN public.payments py ON py.id = pa.payment_id
         WHERE pa.passenger_day_id = (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d1')
           AND py.status = 'ACTIVE'::public.payment_status
    ),
    10000,
    '16. Dois pagamentos ativos complementares quitam exatamente os 10000 centavos de um passenger_day_id'
);

-- =====================================================================
-- 4. Passagem diferente, passageiro cancelado, passagem cancelada e COLO
-- =====================================================================
SELECT throws_ok(
    $$
    INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents)
    VALUES (
        (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1'),
        (SELECT v FROM _e1b2_ids WHERE k = 'pd_other_pass_d1'),
        5000
    )
    $$,
    'P0001',
    'PAYMENT_ALLOCATION_PASSAGE_MISMATCH',
    '17. Destinação para passageiro de passagem diferente é bloqueada'
);

SELECT throws_ok(
    $$
    INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents)
    VALUES (
        (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1'),
        (SELECT v FROM _e1b2_ids WHERE k = 'pd_canc_d1'),
        5000
    )
    $$,
    'P0001',
    'PASSENGER_INACTIVE',
    '18. Destinação para passageiro CANCELLED é bloqueada'
);

SELECT throws_ok(
    $$
    INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents)
    VALUES (
        (SELECT v FROM _e1b2_ids WHERE k = 'pay_pass_canc'),
        (SELECT v FROM _e1b2_ids WHERE k = 'pd_pass_canc_d1'),
        5000
    )
    $$,
    'P0001',
    'PASSAGE_NOT_ACTIVE',
    '19. Destinação em passagem CANCELLED é bloqueada'
);

SELECT throws_ok(
    $$
    INSERT INTO public.payments (passage_id, amount_cents, payment_method, allocations_known)
    VALUES ((SELECT v FROM _e1b2_ids WHERE k = 'pass_canc'), 5000, 'PIX', true)
    $$,
    'P0001',
    'PASSAGE_NOT_ACTIVE',
    '20. Novo pagamento ACTIVE em passagem CANCELLED é bloqueado'
);

SELECT throws_ok(
    $$
    INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents)
    VALUES (
        (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1'),
        (SELECT v FROM _e1b2_ids WHERE k = 'pd_colo_exempt_d1'),
        5000
    )
    $$,
    'P0001',
    'NON_PAYING_PASSENGER_CANNOT_RECEIVE_ALLOCATION',
    '21. COLO isento (idade < minimum_paying_age) não pode receber destinação financeira'
);

-- COLO pagante (6 anos completos >= minimum_paying_age 6) recebe 10000 em pay_known_1 (6000 + 10000 = 16000)
INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents)
VALUES (
    (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1'),
    (SELECT v FROM _e1b2_ids WHERE k = 'pd_colo_paying_d1'),
    10000
);

SELECT ok(
    EXISTS (
        SELECT 1
          FROM public.payment_allocations
         WHERE payment_id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1')
           AND passenger_day_id = (SELECT v FROM _e1b2_ids WHERE k = 'pd_colo_paying_d1')
           AND amount_cents = 10000
    ),
    '22. COLO pagante (idade >= minimum_paying_age) recebe destinação financeira válida'
);

-- Agora que pay_known_1 tem 6000 + 10000 = 16000, tentar UPDATE de 6000 -> 6001 excede o pagamento (mas não a diária de 10000 se pd_1_d1 estivesse livre; vamos testar em pd_colo_paying_d1? Não, em pay_known_1: se baixarmos pd_colo_paying_d1 para 9000 e subirmos pd_1_d1? Em pd_1_d1 a diária já tem 6000+4000=10000. Vamos testar UPDATE acima do pagamento em pd_2_d1 usando pay_known_2!)
INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents)
VALUES (
    (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_2'),
    (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d2'),
    9000
);

-- pay_known_2 tem 15000, já alocou 4000 (pd_1_d1) + 9000 (pd_1_d2) = 13000; subir pd_1_d2 de 9000 para 11001? Diária é 10000; então adicionar 2000 em pd_2_d1 (total 15000) e tentar subir pd_1_d2 de 9000 para 9500 (< 10000 diária, mas 4000+9500+2000 = 15500 > 15000 pagamento)!
INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents)
VALUES (
    (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_2'),
    (SELECT v FROM _e1b2_ids WHERE k = 'pd_2_d1'),
    2000
);

SELECT throws_ok(
    $$
    UPDATE public.payment_allocations
       SET amount_cents = 9500
     WHERE payment_id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_2')
       AND passenger_day_id = (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d2')
    $$,
    'P0001',
    'PAYMENT_ALLOCATION_EXCEEDS_PAYMENT_AMOUNT',
    '23. UPDATE de rateio ultrapassando payments.amount_cents (mesmo abaixo da diária) é bloqueado'
);

SELECT throws_ok(
    $$
    UPDATE public.payment_allocations
       SET id = gen_random_uuid()
     WHERE payment_id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_2')
       AND passenger_day_id = (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d1')
    $$,
    'P0001',
    'PAYMENT_ALLOCATION_ID_IMMUTABLE',
    '24. I1: payment_allocations.id é imutável em UPDATE'
);

SELECT throws_ok(
    $$
    UPDATE public.payment_allocations
       SET passenger_day_id = (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d2')
     WHERE payment_id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1')
       AND passenger_day_id = (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d1')
    $$,
    'P0001',
    'PAYMENT_ALLOCATION_TARGET_IMMUTABLE',
    '25. Alteração de passenger_day_id ou payment_id em linha existente é bloqueada'
);

SELECT throws_ok(
    $$
    DELETE FROM public.payment_allocations
     WHERE payment_id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1')
       AND passenger_day_id = (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d1')
    $$,
    'P0001',
    'PAYMENT_ALLOCATION_DELETE_FORBIDDEN',
    '26. I1: DELETE físico de rateio em pagamento ACTIVE é proibido (inclusive sob superuser/service_role)'
);

-- =====================================================================
-- 5. Proteções B2 (event_passengers), B3 (events) e I2 (passages / links)
-- =====================================================================

-- B2: Transformar pagante com rateio ativo em COLO isento é bloqueado
SELECT throws_ok(
    $$
    UPDATE public.event_passengers
       SET category = 'COLO'::public.passenger_category,
           birth_date_snapshot = DATE '2025-01-01',
           responsible_passenger_id = (SELECT v FROM _e1b2_ids WHERE k = 'ep_1')
     WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'ep_2')
    $$,
    'P0001',
    'PASSENGER_WITH_ACTIVE_ALLOCATIONS_MUST_REMAIN_PAYING',
    '27. B2: Transformar passageiro com rateio ativo em COLO isento é bloqueado'
);

-- B2: Cancelar passageiro com rateio ativo é bloqueado
SELECT throws_ok(
    $$
    UPDATE public.event_passengers
       SET status = 'CANCELLED'::public.passenger_status
     WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'ep_2')
    $$,
    'P0001',
    'PASSENGER_HAS_ACTIVE_PAYMENT_ALLOCATIONS',
    '28. B2: Alterar passageiro com rateio ativo para CANCELLED é bloqueado'
);

-- B2: Alteração cadastral legítima (documento) em passageiro com rateio ativo continua permitida
UPDATE public.event_passengers
   SET document_type_snapshot = 'CPF',
       document_number_snapshot = '12345678900'
 WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'ep_2');

SELECT is(
    (SELECT document_number_snapshot FROM public.event_passengers WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'ep_2')),
    '12345678900',
    '29. B2: Alteração cadastral que preserva condição pagante permanece permitida'
);

-- B3: Reduzir tarifa diária do evento abaixo de rateio ativo (pd_1_d1 e pd_colo_paying_d1 têm 10000) é bloqueado
SELECT throws_ok(
    $$
    UPDATE public.events
       SET daily_fare_cents = 9999
     WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'ev')
    $$,
    'P0001',
    'EVENT_DAILY_FARE_BELOW_ACTIVE_ALLOCATIONS',
    '30. B3: Reduzir daily_fare_cents do evento abaixo de destinação ativa é bloqueado'
);

-- B3: Subir minimum_paying_age de 6 para 7 invalida Criança Colo Pagante (6 anos com rateio ativo de 10000) -> bloqueado!
SELECT throws_ok(
    $$
    UPDATE public.events
       SET minimum_paying_age = 7
     WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'ev')
    $$,
    'P0001',
    'EVENT_CHANGE_INVALIDATES_ACTIVE_ALLOCATIONS',
    '31. B3: Subir minimum_paying_age tornando isento passageiro com rateio ativo é bloqueado'
);

-- B3: Recuar start_date de 2027-07-10 para 2027-07-01 faz Criança Colo Pagante (nascida 2021-07-05) ter 5 anos -> bloqueado!
SELECT throws_ok(
    $$
    UPDATE public.events
       SET start_date = DATE '2027-07-01'
     WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'ev')
    $$,
    'P0001',
    'EVENT_CHANGE_INVALIDATES_ACTIVE_ALLOCATIONS',
    '32. B3: Alterar start_date do evento invalidando condição pagante de rateio ativo é bloqueado'
);

-- I2: Passagem com apenas pagamento legado sem rateio e sem comprovante NÃO pode ser deletada em cascata
SELECT throws_ok(
    $$
    DELETE FROM public.passages
     WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'pass_legacy_only')
    $$,
    '23503',
    NULL,
    '33. I2: Exclusão de passagem com pagamento histórico sem rateio e sem comprovante é bloqueada por ON DELETE RESTRICT (23503)'
);

SELECT ok(
    EXISTS (
        SELECT 1
          FROM public.payments
         WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_legacy_only')
           AND amount_cents = 10000
           AND allocations_known = false
    ),
    '34. I2: Pagamento histórico sem rateio permanece íntegro após tentativa bloqueada de exclusão da passagem'
);

-- I2: Cancelar passagem com pagamentos ACTIVE é bloqueado
SELECT throws_ok(
    $$
    UPDATE public.passages
       SET status = 'CANCELLED'::public.passage_status
     WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'pass_legacy_only')
    $$,
    'P0001',
    'PASSAGE_HAS_ACTIVE_PAYMENTS',
    '35. I2: Cancelar passagem que possui pagamentos ACTIVE é bloqueado'
);

-- I2: Alterar vínculo em passage_passengers ou desvincular passageiro com rateio / pagamento legado é bloqueado
SELECT throws_ok(
    $$
    UPDATE public.passage_passengers
       SET passage_id = (SELECT v FROM _e1b2_ids WHERE k = 'pass_other')
     WHERE passage_id = (SELECT v FROM _e1b2_ids WHERE k = 'pass_main')
       AND event_passenger_id = (SELECT v FROM _e1b2_ids WHERE k = 'ep_2')
    $$,
    'P0001',
    'PASSAGE_PASSENGER_LINK_IMMUTABLE',
    '36. I2: Alterar passage_id/event_passenger_id em passage_passengers é bloqueado'
);

SELECT throws_ok(
    $$
    DELETE FROM public.passage_passengers
     WHERE passage_id = (SELECT v FROM _e1b2_ids WHERE k = 'pass_main')
       AND event_passenger_id = (SELECT v FROM _e1b2_ids WHERE k = 'ep_2')
    $$,
    'P0001',
    'PASSENGER_HAS_PAYMENT_ALLOCATIONS',
    '37. I2: Desvincular passageiro que possui rateio registrado em passage_passengers é bloqueado'
);

SELECT throws_ok(
    $$
    DELETE FROM public.passage_passengers
     WHERE passage_id = (SELECT v FROM _e1b2_ids WHERE k = 'pass_legacy_only')
       AND event_passenger_id = (SELECT v FROM _e1b2_ids WHERE k = 'ep_legacy_only')
    $$,
    'P0001',
    'CANNOT_UNLINK_PAYING_PASSENGER_WITH_LEGACY_PAYMENTS',
    '38. I2: Desvincular passageiro pagante de passagem com pagamento legado ativo é bloqueado'
);

-- =====================================================================
-- 6. Proteções diretas em payments, passenger_days e comprovantes
-- =====================================================================
SELECT throws_ok(
    $$
    INSERT INTO public.payments (
        passage_id, amount_cents, payment_method, allocations_known, payer_person_id
    ) VALUES (
        (SELECT v FROM _e1b2_ids WHERE k = 'pass_main'),
        1000,
        'PIX',
        true,
        (SELECT v FROM _e1b2_ids WHERE k = 'pe_other_cong')
    )
    $$,
    'P0001',
    'PAYER_CONGREGATION_MISMATCH',
    '39. Pagamento com payer_person_id de outra congregação é bloqueado'
);

SELECT throws_ok(
    $$
    UPDATE public.payments
       SET amount_cents = 15999
     WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1')
    $$,
    'P0001',
    'PAYMENT_AMOUNT_BELOW_ALLOCATED_SUM',
    '40. Reduzir payments.amount_cents abaixo da soma já destinada é bloqueado'
);

SELECT throws_ok(
    $$
    UPDATE public.payments
       SET allocations_known = false
     WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1')
    $$,
    'P0001',
    'LEGACY_PAYMENT_CANNOT_HAVE_ALLOCATIONS',
    '41. Regredir allocations_known para false quando existem destinações é bloqueado'
);

SELECT throws_ok(
    $$
    UPDATE public.payments
       SET passage_id = (SELECT v FROM _e1b2_ids WHERE k = 'pass_other')
     WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1')
    $$,
    'P0001',
    'PAYMENT_PASSAGE_IMMUTABLE',
    '42. Alterar payments.passage_id após criação é bloqueado'
);

SELECT throws_ok(
    $$
    DELETE FROM public.passenger_days
     WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d1')
    $$,
    '23503',
    NULL,
    '43. Exclusão direta de passenger_days com destinação financeira é bloqueada por ON DELETE RESTRICT (23503)'
);

SELECT throws_ok(
    $$
    DELETE FROM public.payments
     WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_2')
    $$,
    '23503',
    NULL,
    '44. Exclusão direta de payments com destinações em payment_allocations é bloqueada por ON DELETE RESTRICT (23503)'
);

DO $$
DECLARE
    v_pay_rec_only UUID := 'e1b29900-0000-4000-8000-000000000001';
BEGIN
    INSERT INTO public.payments (id, passage_id, amount_cents, payment_method, allocations_known)
    VALUES (v_pay_rec_only, (SELECT v FROM _e1b2_ids WHERE k = 'pass_other'), 2000, 'PIX', true);

    INSERT INTO public.payment_receipts (payment_id, storage_path, file_name, mime_type)
    VALUES (
        v_pay_rec_only,
        (SELECT v FROM _e1b2_ids WHERE k = 'ev')::TEXT || '/' || v_pay_rec_only::TEXT || '/only.pdf',
        'only.pdf',
        'application/pdf'
    );

    INSERT INTO _e1b2_ids (k, v) VALUES ('pay_rec_only', v_pay_rec_only);
END;
$$;

SELECT throws_ok(
    $$
    DELETE FROM public.payments
     WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_rec_only')
    $$,
    '23503',
    NULL,
    '45. Exclusão de payments que possui payment_receipts é bloqueada por ON DELETE RESTRICT (23503)'
);

SELECT ok(
    (SELECT count(*) = 2 FROM public.payment_receipts WHERE payment_id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1'))
    AND (SELECT count(*) = 1 FROM public.payment_receipts WHERE payment_id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_rec_only')),
    '46. Comprovantes permanecem íntegros após tentativas bloqueadas de exclusão de pagamentos'
);

-- =====================================================================
-- 7. Receita sem duplicação e estorno auditado (VOIDED)
-- =====================================================================
SELECT is(
    (
        SELECT total_paid_cents
          FROM public.passage_financial_summary
         WHERE passage_id = (SELECT v FROM _e1b2_ids WHERE k = 'pass_main')
    ),
    39000,
    '47. passage_financial_summary contabiliza exclusivamente payments.amount_cents (39000), sem duplicar por múltiplos rateios ou comprovantes'
);

UPDATE public.payments
   SET status = 'VOIDED'::public.payment_status,
       voided_by = (SELECT v FROM _e1b2_ids WHERE k = 'admin'),
       void_reason = 'Estorno de lançamento em duplicidade'
 WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_2');

SELECT ok(
    (
        SELECT status = 'VOIDED'::public.payment_status
               AND voided_at IS NOT NULL
               AND void_reason = 'Estorno de lançamento em duplicidade'
          FROM public.payments
         WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_2')
    )
    AND (
        SELECT count(*) = 3
          FROM public.payment_allocations
         WHERE payment_id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_2')
    )
    AND (
        SELECT total_paid_cents = 24000
          FROM public.passage_financial_summary
         WHERE passage_id = (SELECT v FROM _e1b2_ids WHERE k = 'pass_main')
    ),
    '48. Estorno (VOIDED) preserva registro histórico e seus 3 rateios, preenche voided_at e deduz exatamente 15000 de total_paid_cents (39000 -> 24000)'
);

SELECT throws_ok(
    $$
    DELETE FROM public.payment_allocations
     WHERE payment_id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_2')
    $$,
    'P0001',
    'PAYMENT_ALLOCATION_DELETE_FORBIDDEN',
    '49. I1: DELETE físico de rateios históricos de pagamento VOIDED é bloqueado'
);

SELECT throws_ok(
    $$
    INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents)
    VALUES (
        (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_2'),
        (SELECT v FROM _e1b2_ids WHERE k = 'pd_colo_paying_d1'),
        1000
    )
    $$,
    'P0001',
    'VOIDED_PAYMENT_CANNOT_RECEIVE_ALLOCATIONS',
    '50. Pagamento estornado (VOIDED) rejeita novas destinações'
);

SELECT throws_ok(
    $$
    UPDATE public.payments
       SET status = 'ACTIVE'::public.payment_status,
           voided_at = NULL,
           voided_by = NULL,
           void_reason = NULL
     WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_2')
    $$,
    'P0001',
    'VOIDED_PAYMENT_CANNOT_BE_REACTIVATED',
    '51. Pagamento estornado (VOIDED) não pode ser reativado'
);

SELECT throws_ok(
    $$
    UPDATE public.payments
       SET amount_cents = 1000
     WHERE id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_2')
    $$,
    'P0001',
    'VOIDED_PAYMENT_IMMUTABLE',
    '52. Valor e dados financeiros de pagamento VOIDED são imutáveis'
);

DO $$
DECLARE
    v_pay_replacement UUID := 'e1b29900-0000-4000-8000-000000000002';
BEGIN
    INSERT INTO public.payments (
        id, passage_id, amount_cents, payment_method, registered_by, allocations_known
    ) VALUES (
        v_pay_replacement,
        (SELECT v FROM _e1b2_ids WHERE k = 'pass_main'),
        5000,
        'CASH',
        (SELECT v FROM _e1b2_ids WHERE k = 'admin'),
        true
    );

    INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents)
    VALUES (
        v_pay_replacement,
        (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d1'),
        4000
    ), (
        v_pay_replacement,
        (SELECT v FROM _e1b2_ids WHERE k = 'pd_2_d1'),
        1000
    );
END;
$$;

SELECT is(
    (
        SELECT COALESCE(sum(pa.amount_cents), 0)::INTEGER
          FROM public.payment_allocations pa
          JOIN public.payments py ON py.id = pa.payment_id
         WHERE pa.passenger_day_id = (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d1')
           AND py.status = 'ACTIVE'::public.payment_status
    ),
    10000,
    '53. Novo pagamento ACTIVE recompõe os 10000 centavos de pd_1_d1 após estorno do anterior'
);

-- =====================================================================
-- 8. Privilégios, DML direto, RPCs autenticadas (B2/B3) e RLS
-- =====================================================================
SELECT ok(
    NOT has_table_privilege('anon', 'public.payments', 'SELECT')
    AND NOT has_table_privilege('anon', 'public.payments', 'INSERT')
    AND NOT has_table_privilege('anon', 'public.payments', 'UPDATE')
    AND NOT has_table_privilege('anon', 'public.payments', 'DELETE')
    AND NOT has_table_privilege('anon', 'public.payment_allocations', 'SELECT')
    AND NOT has_table_privilege('anon', 'public.payment_allocations', 'INSERT')
    AND NOT has_table_privilege('anon', 'public.payment_allocations', 'UPDATE')
    AND NOT has_table_privilege('anon', 'public.payment_allocations', 'DELETE')
    AND has_table_privilege('authenticated', 'public.payments', 'SELECT')
    AND NOT has_table_privilege('authenticated', 'public.payments', 'INSERT')
    AND NOT has_table_privilege('authenticated', 'public.payments', 'UPDATE')
    AND NOT has_table_privilege('authenticated', 'public.payments', 'DELETE')
    AND has_table_privilege('authenticated', 'public.payment_allocations', 'SELECT')
    AND NOT has_table_privilege('authenticated', 'public.payment_allocations', 'INSERT')
    AND NOT has_table_privilege('authenticated', 'public.payment_allocations', 'UPDATE')
    AND NOT has_table_privilege('authenticated', 'public.payment_allocations', 'DELETE')
    AND has_table_privilege('service_role', 'public.payment_allocations', 'INSERT'),
    '54. DML direto (INSERT/UPDATE/DELETE) revogado de PUBLIC/anon/authenticated em payments e payment_allocations'
);

SELECT ok(
    NOT has_function_privilege(
        'authenticated',
        'public.allocate_passenger(uuid, uuid, uuid)',
        'EXECUTE'
    )
    AND NOT has_function_privilege(
        'authenticated',
        'public.relocate_passenger(uuid, uuid, uuid)',
        'EXECUTE'
    ),
    '55. allocate_passenger e relocate_passenger permanecem bloqueadas para authenticated'
);

SET LOCAL ROLE authenticated;
SELECT pg_temp._e1b2_set_jwt(
    (SELECT v FROM _e1b2_ids WHERE k = 'admin'),
    'e1b2-admin@example.test'
);

SELECT is(
    (SELECT count(*)::INTEGER FROM public.payment_allocations),
    7,
    '56. RLS: Administrador lê todas as 7 linhas de payment_allocations da congregação (4 ativas + 3 históricas estornadas)'
);

SELECT throws_ok(
    $$
    INSERT INTO public.payments (passage_id, amount_cents, payment_method)
    VALUES ((SELECT v FROM _e1b2_ids WHERE k = 'pass_main'), 1000, 'PIX')
    $$,
    '42501',
    NULL,
    '57. DML direto: mesmo Administrador autenticado recebe 42501 em INSERT direto em public.payments'
);

SELECT throws_ok(
    $$
    INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents)
    VALUES (
        (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1'),
        (SELECT v FROM _e1b2_ids WHERE k = 'pd_1_d2'),
        1000
    )
    $$,
    '42501',
    NULL,
    '58. DML direto: mesmo Administrador autenticado recebe 42501 em INSERT direto em public.payment_allocations'
);

-- B3 via RPC update_transport_event (SECURITY DEFINER): reduzir tarifa abaixo do rateio ativo é barrado pelo trigger!
SELECT throws_ok(
    $$
    SELECT public.update_transport_event(
        (SELECT v FROM _e1b2_ids WHERE k = 'ev'),
        'Congresso E1B2',
        'REGIONAL_CONVENTION'::public.event_type,
        DATE '2027-07-10',
        DATE '2027-07-11',
        8000,
        6,
        NULL,
        NULL,
        NULL,
        false,
        false,
        'OPEN'::public.event_status
    )
    $$,
    'P0001',
    'EVENT_DAILY_FARE_BELOW_ACTIVE_ALLOCATIONS',
    '59. B3 via RPC update_transport_event: reduzir daily_fare_cents abaixo de rateio ativo é bloqueado'
);

SELECT throws_ok(
    $$
    SELECT public.replace_passenger_days(
        (SELECT v FROM _e1b2_ids WHERE k = 'ep_2'),
        ARRAY[(SELECT v FROM _e1b2_ids WHERE k = 'day_2')]
    )
    $$,
    '23503',
    NULL,
    '60. Integridade estrutural: replace_passenger_days não consegue excluir dia que possui payment_allocations (23503)'
);

-- B2 via RPC update_passage_group (SECURITY DEFINER): mesmo mantendo expected >= received na passagem,
-- transformar passageiro com rateio ativo em COLO isento é bloqueado pelo trigger estrutural!
RESET ROLE;
DO $$
DECLARE
    v_pass_b2 UUID := 'e1b26000-0000-4000-8000-000000000099';
    v_pe_b2_r UUID := 'e1b25000-0000-4000-8000-000000000098';
    v_pe_b2_c UUID := 'e1b25000-0000-4000-8000-000000000099';
    v_ep_b2_r UUID := 'e1b27000-0000-4000-8000-000000000098';
    v_ep_b2_c UUID := 'e1b27000-0000-4000-8000-000000000099';
    v_pd_b2_c UUID := 'e1b28000-0000-4000-8000-000000000099';
    v_pay_b2 UUID := 'e1b29000-0000-4000-8000-000000000099';
BEGIN
    INSERT INTO public.people (id, congregation_id, full_name, normalized_name, birth_date) VALUES
        (v_pe_b2_r, 'e1b20000-0000-4000-8000-000000000001', 'Resp B2 RPC', 'resp b2 rpc', '1986-01-01'),
        (v_pe_b2_c, 'e1b20000-0000-4000-8000-000000000001', 'Child B2 RPC', 'child b2 rpc', '2018-01-01');

    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by)
    VALUES (v_pass_b2, (SELECT v FROM _e1b2_ids WHERE k = 'ev'), v_pe_b2_r, 'Resp B2 RPC', 'ACTIVE', (SELECT v FROM _e1b2_ids WHERE k = 'admin'));

    INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, birth_date_snapshot, category, status) VALUES
        (v_ep_b2_r, (SELECT v FROM _e1b2_ids WHERE k = 'ev'), v_pe_b2_r, 'Resp B2 RPC', '1986-01-01', 'ADULT', 'ACTIVE'),
        (v_ep_b2_c, (SELECT v FROM _e1b2_ids WHERE k = 'ev'), v_pe_b2_c, 'Child B2 RPC', '2018-01-01', 'ADULT', 'ACTIVE');

    INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES
        (v_pass_b2, v_ep_b2_r),
        (v_pass_b2, v_ep_b2_c);

    INSERT INTO public.passenger_days (event_passenger_id, event_day_id) VALUES
        (v_ep_b2_r, (SELECT v FROM _e1b2_ids WHERE k = 'day_1')),
        (v_ep_b2_r, (SELECT v FROM _e1b2_ids WHERE k = 'day_2'));

    INSERT INTO public.passenger_days (id, event_passenger_id, event_day_id)
    VALUES (v_pd_b2_c, v_ep_b2_c, (SELECT v FROM _e1b2_ids WHERE k = 'day_1'));

    INSERT INTO public.payments (id, passage_id, amount_cents, payment_method, allocations_known)
    VALUES (v_pay_b2, v_pass_b2, 10000, 'PIX', true);

    INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents)
    VALUES (v_pay_b2, v_pd_b2_c, 10000);

    INSERT INTO _e1b2_ids (k, v) VALUES
        ('pass_b2', v_pass_b2),
        ('ep_b2_r', v_ep_b2_r),
        ('ep_b2_c', v_ep_b2_c);
END;
$$;

SET LOCAL ROLE authenticated;
SELECT pg_temp._e1b2_set_jwt(
    (SELECT v FROM _e1b2_ids WHERE k = 'admin'),
    'e1b2-admin@example.test'
);

SELECT throws_ok(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _e1b2_ids WHERE k = 'pass_b2'),
        (SELECT v FROM _e1b2_ids WHERE k = 'ev'),
        'Resp B2 RPC',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v FROM _e1b2_ids WHERE k = 'ep_b2_r')::TEXT,
                'name', 'Resp B2 RPC',
                'birth_date', '1986-01-01',
                'category', 'ADULT',
                'day_ids', jsonb_build_array(
                    (SELECT v FROM _e1b2_ids WHERE k = 'day_1')::TEXT,
                    (SELECT v FROM _e1b2_ids WHERE k = 'day_2')::TEXT
                )
            ),
            jsonb_build_object(
                'id', (SELECT v FROM _e1b2_ids WHERE k = 'ep_b2_c')::TEXT,
                'name', 'Child B2 RPC',
                'document_type', 'CERTIDAO',
                'document_number', '999888',
                'birth_date', '2025-01-01',
                'category', 'COLO',
                'responsible_passenger_id', (SELECT v FROM _e1b2_ids WHERE k = 'ep_b2_r')::TEXT,
                'day_ids', jsonb_build_array(
                    (SELECT v FROM _e1b2_ids WHERE k = 'day_1')::TEXT
                )
            )
        )
    )
    $$,
    'P0001',
    'PASSENGER_WITH_ACTIVE_ALLOCATIONS_MUST_REMAIN_PAYING',
    '61. B2 via RPC update_passage_group: transformar passageiro com rateio ativo em COLO isento é bloqueado'
);

-- RLS para Coordenador, Ajudante do Coordenador, Capitão, Ajudante do Capitão e outra congregação
SELECT pg_temp._e1b2_set_jwt(
    (SELECT v FROM _e1b2_ids WHERE k = 'coord'),
    'e1b2-coord@example.test'
);

SELECT ok(
    (SELECT count(*)::INTEGER FROM public.payment_allocations) = 8
    AND (SELECT count(*)::INTEGER FROM public.payment_receipts WHERE payment_id = (SELECT v FROM _e1b2_ids WHERE k = 'pay_known_1')) = 2
    AND (SELECT total_paid_cents FROM public.passage_financial_summary WHERE passage_id = (SELECT v FROM _e1b2_ids WHERE k = 'pass_main')) = 29000,
    '62. RLS: Coordenador lê todas as 8 linhas de payment_allocations, comprovantes e passage_financial_summary'
);

SELECT pg_temp._e1b2_set_jwt(
    (SELECT v FROM _e1b2_ids WHERE k = 'helper'),
    'e1b2-helper@example.test'
);

SELECT ok(
    (SELECT count(*)::INTEGER FROM public.payment_allocations) = 8
    AND public.has_event_permission((SELECT v FROM _e1b2_ids WHERE k = 'ev'), 'view_financial_data') = true
    AND public.has_event_permission((SELECT v FROM _e1b2_ids WHERE k = 'ev'), 'manage_payments') = false,
    '63. RLS: Ajudante do Coordenador mantém leitura integral em payment_allocations sem receber manage_payments'
);

SELECT pg_temp._e1b2_set_jwt(
    (SELECT v FROM _e1b2_ids WHERE k = 'captain'),
    'e1b2-captain@example.test'
);

SELECT ok(
    (SELECT count(*)::INTEGER FROM public.payment_allocations) = 0
    AND (SELECT count(*)::INTEGER FROM public.payments) = 0
    AND (SELECT count(*)::INTEGER FROM public.payment_receipts) = 0
    AND (SELECT count(*)::INTEGER FROM public.passage_financial_summary) = 0,
    '64. RLS: Capitão tem visibilidade ZERO em payment_allocations, payments, payment_receipts e passage_financial_summary'
);

SELECT pg_temp._e1b2_set_jwt(
    (SELECT v FROM _e1b2_ids WHERE k = 'cap_helper'),
    'e1b2-cap-helper@example.test'
);

SELECT ok(
    (SELECT count(*)::INTEGER FROM public.payment_allocations) = 0
    AND (SELECT count(*)::INTEGER FROM public.payments) = 0
    AND (SELECT count(*)::INTEGER FROM public.payment_receipts) = 0
    AND (SELECT count(*)::INTEGER FROM public.passage_financial_summary) = 0,
    '65. RLS: Ajudante do Capitão tem visibilidade ZERO em payment_allocations, payments, payment_receipts e passage_financial_summary'
);

SELECT pg_temp._e1b2_set_jwt(
    (SELECT v FROM _e1b2_ids WHERE k = 'other_admin'),
    'e1b2-other-admin@example.test'
);

SELECT is(
    (SELECT count(*)::INTEGER FROM public.payment_allocations),
    0,
    '66. RLS: Admin de outra congregação vê ZERO linhas das destinações financeiras do evento'
);

RESET ROLE;

SELECT * FROM finish();

ROLLBACK;
