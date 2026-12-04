-- =====================================================================
-- TESTE pgTAP — FASE 1 & 1.1: Saneamento estrutural, segurança, RLS,
-- leitura financeira obrigatória do Ajudante do Coordenador e compatibilidade.
-- Executar exclusivamente em PostgreSQL LOCAL/CI isolado (NUNCA em remoto).
-- Compatível com `supabase test db` (pg_prove) sobre `supabase db reset --no-seed`.
-- =====================================================================

BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap;

SELECT plan(51);

-- ---------------------------------------------------------------------
-- BLOCO 1 (Testes 1..10): Assinaturas, sobrecargas, views, ACLs, COLO, UUID
-- ---------------------------------------------------------------------

SELECT is(
    (
        SELECT count(*)::INTEGER
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'assign_vehicle_staff'
          AND pg_catalog.pg_get_function_identity_arguments(p.oid) =
              'p_event_id uuid, p_vehicle_id uuid, p_captain_user_id uuid, p_helper_user_id uuid, p_captain_person_id uuid, p_helper_person_id uuid'
    ),
    1,
    '1. assign_vehicle_staff possui exatamente 1 assinatura canônica de 6 UUIDs'
);

SELECT is(
    (
        SELECT count(*)::INTEGER
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND (
              (p.proname = 'allocate_passenger' AND pg_catalog.pg_get_function_identity_arguments(p.oid) ~ '^[^,]+,[^,]+$')
              OR (p.proname = 'relocate_passenger' AND pg_catalog.pg_get_function_identity_arguments(p.oid) ~ '^[^,]+,[^,]+$')
              OR (p.proname = 'perform_checkin' AND pg_catalog.pg_get_function_identity_arguments(p.oid) ~ '^[^,]+,[^,]+$')
          )
    ),
    0,
    '2. Nenhuma sobrecarga legada de 2 parâmetros permanece disponível'
);

SELECT is(
    (
        SELECT count(*)::INTEGER
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relkind = 'v'
          AND c.relname IN (
              'passage_financial_summary',
              'vehicle_daily_capacity_summary',
              'passenger_operational_list'
          )
          AND 'security_invoker=true' = ANY(COALESCE(c.reloptions, ARRAY[]::TEXT[]))
    ),
    3,
    '3. As 3 views SQL possuem security_invoker=true'
);

SELECT ok(
    NOT has_table_privilege('anon', 'public.passage_financial_summary', 'SELECT')
    AND NOT has_table_privilege('anon', 'public.vehicle_daily_capacity_summary', 'SELECT')
    AND NOT has_table_privilege('anon', 'public.passenger_operational_list', 'SELECT')
    AND NOT has_table_privilege('anon', 'public.profiles', 'SELECT')
    AND NOT has_table_privilege('anon', 'public.people', 'SELECT')
    AND NOT has_table_privilege('anon', 'public.passages', 'SELECT')
    AND NOT has_table_privilege('anon', 'public.payments', 'SELECT')
    AND NOT has_table_privilege('anon', 'public.payment_receipts', 'SELECT')
    AND NOT has_table_privilege('anon', 'public.audit_logs', 'SELECT'),
    '4. Role anon sem SELECT nas 3 views e nas tabelas sensíveis'
);

SELECT ok(
    (
        NOT EXISTS (
            SELECT 1
            FROM pg_catalog.pg_proc p
            JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
            WHERE n.nspname = 'public'
              AND p.prosecdef = true
              AND array_to_string(COALESCE(p.proconfig, ARRAY[]::TEXT[]), ',') ILIKE '%pg_temp%'
        )
    )
    AND (
        NOT EXISTS (
            SELECT 1
            FROM pg_catalog.pg_proc p
            JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
            WHERE n.nspname = 'public' AND p.proname = 'rls_auto_enable'
        )
        OR (
            NOT has_function_privilege('anon', 'public.rls_auto_enable()', 'EXECUTE')
            AND NOT has_function_privilege('authenticated', 'public.rls_auto_enable()', 'EXECUTE')
        )
    ),
    '5. Zero SECURITY DEFINER com pg_temp e rls_auto_enable sem EXECUTE para anon/authenticated'
);

SELECT ok(
    NOT has_function_privilege('authenticated', 'public.trg_fill_audit_log_congregation()', 'EXECUTE')
    AND NOT has_function_privilege('authenticated', 'public._coordinator_covers_full_assignment(uuid)', 'EXECUTE')
    AND NOT has_function_privilege('authenticated', 'public._hash_invitation_token(text)', 'EXECUTE')
    AND NOT has_function_privilege('authenticated', 'public._active_access_roles_for_event(uuid)', 'EXECUTE'),
    '6. Helpers internos e triggers sem EXECUTE para authenticated'
);

SELECT ok(
    public.is_colo_fare_exempt(DATE '2021-12-01', DATE '2026-11-20', 6) = true
    AND public.is_paying_passenger('COLO'::public.passenger_category, DATE '2021-12-01', DATE '2026-11-20', 6) = false
    AND public.passenger_occupies_seat('COLO'::public.passenger_category) = false,
    '7. COLO abaixo da idade mínima é isento e não ocupa assento'
);

SELECT ok(
    public.is_colo_fare_exempt(DATE '2020-11-20', DATE '2026-11-20', 6) = false
    AND public.is_paying_passenger('COLO'::public.passenger_category, DATE '2020-11-20', DATE '2026-11-20', 6) = true
    AND public.is_paying_passenger('COLO'::public.passenger_category, NULL, DATE '2026-11-20', 6) = true
    AND public.passenger_occupies_seat('COLO'::public.passenger_category) = false,
    '8. COLO na/acima da idade mínima ou sem nascimento paga e continua sem ocupar assento'
);

SELECT ok(
    public.is_paying_passenger('MINOR'::public.passenger_category, DATE '2021-12-01', DATE '2026-11-20', 6) = true
    AND public.passenger_occupies_seat('MINOR'::public.passenger_category) = true
    AND public.is_paying_passenger('EXEMPT'::public.passenger_category, DATE '1990-01-01', DATE '2026-11-20', 6) = false,
    '9. MINOR sempre paga e ocupa assento; EXEMPT legado mantém leitura explícita'
);

SELECT ok(
    public.try_parse_uuid('not-a-uuid') IS NULL
    AND public.try_parse_uuid('../etc/passwd') IS NULL
    AND public.try_parse_uuid('11111111-1111-1111-1111-111111111111') = '11111111-1111-1111-1111-111111111111'::UUID,
    '10. try_parse_uuid rejeita caminhos malformados sem exceção 22P02'
);

-- ---------------------------------------------------------------------
-- SETUP DE FIXTURES REAIS (transacional, ROLLBACK ao final)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pg_temp._set_jwt(p_uid UUID, p_email TEXT)
RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
    PERFORM set_config(
        'request.jwt.claims',
        json_build_object('sub', p_uid::TEXT, 'email', p_email, 'role', 'authenticated')::TEXT,
        true
    );
    PERFORM set_config('request.jwt.claim.sub', p_uid::TEXT, true);
END;
$$;
GRANT EXECUTE ON FUNCTION pg_temp._set_jwt(UUID, TEXT) TO authenticated;

DO $$
DECLARE
    u_admin_a UUID := '10000000-0000-4000-8000-000000000001';
    u_coord_a1 UUID := '10000000-0000-4000-8000-000000000002';
    u_coord_helper_0 UUID := '10000000-0000-4000-8000-000000000003';
    u_captain_v1 UUID := '10000000-0000-4000-8000-000000000004';
    u_cap_helper_v1 UUID := '10000000-0000-4000-8000-000000000005';
    u_member_a UUID := '10000000-0000-4000-8000-000000000006';
    u_admin_b UUID := '10000000-0000-4000-8000-000000000007';
    u_helper_global UUID := '10000000-0000-4000-8000-000000000008';

    cong_a UUID := '20000000-0000-4000-8000-000000000001';
    cong_b UUID := '20000000-0000-4000-8000-000000000002';

    ev_a1 UUID := '30000000-0000-4000-8000-000000000001';
    ev_a2 UUID := '30000000-0000-4000-8000-000000000002';
    ev_b1 UUID := '30000000-0000-4000-8000-000000000003';

    day_a1 UUID := '31000000-0000-4000-8000-000000000001';
    day_a2 UUID := '31000000-0000-4000-8000-000000000002';

    veh_1 UUID := '40000000-0000-4000-8000-000000000001';
    veh_2 UUID := '40000000-0000-4000-8000-000000000002';

    stop_v1_a UUID := '41000000-0000-4000-8000-000000000001';
    stop_v1_b UUID := '41000000-0000-4000-8000-000000000002';
    stop_v2_a UUID := '41000000-0000-4000-8000-000000000003';

    person_payer_a1 UUID := '50000000-0000-4000-8000-000000000001';
    person_pax_a1 UUID := '50000000-0000-4000-8000-000000000002';
    person_resp_a1 UUID := '50000000-0000-4000-8000-000000000003';
    person_colo_a1 UUID := '50000000-0000-4000-8000-000000000004';
    person_other_ev_a2 UUID := '50000000-0000-4000-8000-000000000005';
    person_cong_b UUID := '50000000-0000-4000-8000-000000000006';
    person_pax_v2 UUID := '50000000-0000-4000-8000-000000000007';

    ep_adult_a1 UUID := '51000000-0000-4000-8000-000000000001';
    ep_colo_a1 UUID := '51000000-0000-4000-8000-000000000002';
    ep_other_a2 UUID := '51000000-0000-4000-8000-000000000003';
    ep_v2 UUID := '51000000-0000-4000-8000-000000000004';

    pd_adult_a1 UUID := '52000000-0000-4000-8000-000000000001';
    pd_colo_a1 UUID := '52000000-0000-4000-8000-000000000002';
    pd_v2 UUID := '52000000-0000-4000-8000-000000000004';

    passage_a1 UUID := '60000000-0000-4000-8000-000000000001';
    payment_a1 UUID := '61000000-0000-4000-8000-000000000001';
    receipt_a1 UUID := '62000000-0000-4000-8000-000000000001';

    alloc_adult_v1 UUID := '70000000-0000-4000-8000-000000000001';
    alloc_v2 UUID := '70000000-0000-4000-8000-000000000002';

    aa_coord_a1 UUID := '80000000-0000-4000-8000-000000000001';
    aa_helper_0 UUID := '80000000-0000-4000-8000-000000000002';
    aa_captain_v1 UUID := '80000000-0000-4000-8000-000000000003';
    aa_cap_helper_v1 UUID := '80000000-0000-4000-8000-000000000004';
    aa_all_events UUID := '80000000-0000-4000-8000-000000000005';
    aa_multi_events UUID := '80000000-0000-4000-8000-000000000006';

    -- set_checkin_outcome bloqueia (EARLY_CHECKIN_BLOCKED) eventos posteriores à data
    -- local de events.timezone (padrão 'America/Bahia'); CURRENT_DATE do contêiner é UTC.
    v_event_today DATE := (pg_catalog.now() AT TIME ZONE 'America/Bahia')::DATE;
BEGIN
    INSERT INTO auth.users (id, email, aud, role, encrypted_password, email_confirmed_at, created_at, updated_at)
    VALUES
        (u_admin_a, 'f1.admin.a@sct.test', 'authenticated', 'authenticated', '', now(), now(), now()),
        (u_coord_a1, 'f1.coord.a1@sct.test', 'authenticated', 'authenticated', '', now(), now(), now()),
        (u_coord_helper_0, 'f1.helper0.a1@sct.test', 'authenticated', 'authenticated', '', now(), now(), now()),
        (u_captain_v1, 'f1.capt.v1@sct.test', 'authenticated', 'authenticated', '', now(), now(), now()),
        (u_cap_helper_v1, 'f1.caphelp.v1@sct.test', 'authenticated', 'authenticated', '', now(), now(), now()),
        (u_member_a, 'f1.member.a@sct.test', 'authenticated', 'authenticated', '', now(), now(), now()),
        (u_admin_b, 'f1.admin.b@sct.test', 'authenticated', 'authenticated', '', now(), now(), now()),
        (u_helper_global, 'f1.global.a@sct.test', 'authenticated', 'authenticated', '', now(), now(), now())
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.profiles (id, email, full_name)
    VALUES
        (u_admin_a, 'f1.admin.a@sct.test', 'Admin A'),
        (u_coord_a1, 'f1.coord.a1@sct.test', 'Coordenador A1'),
        (u_coord_helper_0, 'f1.helper0.a1@sct.test', 'Ajudante Coord 0 Flags'),
        (u_captain_v1, 'f1.capt.v1@sct.test', 'Capitão V1'),
        (u_cap_helper_v1, 'f1.caphelp.v1@sct.test', 'Ajudante Cap V1'),
        (u_member_a, 'f1.member.a@sct.test', 'Membro Básico A'),
        (u_admin_b, 'f1.admin.b@sct.test', 'Admin B'),
        (u_helper_global, 'f1.global.a@sct.test', 'Ajudante Global A')
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.congregations (id, name, code, city, state)
    VALUES
        (cong_a, 'Ambiente A', 'F1-CONG-A', 'Salvador', 'BA'),
        (cong_b, 'Ambiente B', 'F1-CONG-B', 'Recife', 'PE');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status)
    VALUES
        (cong_a, u_admin_a, 'ADMIN', 'ACTIVE'),
        (cong_a, u_coord_a1, 'MEMBER', 'ACTIVE'),
        (cong_a, u_coord_helper_0, 'MEMBER', 'ACTIVE'),
        (cong_a, u_captain_v1, 'MEMBER', 'ACTIVE'),
        (cong_a, u_cap_helper_v1, 'MEMBER', 'ACTIVE'),
        (cong_a, u_member_a, 'MEMBER', 'ACTIVE'),
        (cong_a, u_helper_global, 'MEMBER', 'ACTIVE'),
        (cong_b, u_admin_b, 'ADMIN', 'ACTIVE');

    INSERT INTO public.events (
        id, congregation_id, type, theme, start_date, end_date,
        daily_fare_cents, minimum_paying_age, status,
        captain_checkin_enabled, helper_checkin_enabled, created_by
    ) VALUES
        (ev_a1, cong_a, 'CIRCUIT_ASSEMBLY', 'Assembleia A1', v_event_today, v_event_today, 5000, 6, 'OPEN', true, false, u_admin_a),
        (ev_a2, cong_a, 'REGIONAL_CONVENTION', 'Congresso A2', CURRENT_DATE, CURRENT_DATE, 6000, 6, 'OPEN', true, false, u_admin_a),
        (ev_b1, cong_b, 'CIRCUIT_ASSEMBLY', 'Assembleia B1', CURRENT_DATE, CURRENT_DATE, 5000, 6, 'OPEN', true, false, u_admin_b);

    INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order)
    VALUES
        (day_a1, ev_a1, v_event_today, 'Dia 1 A1', 1),
        (day_a2, ev_a2, CURRENT_DATE, 'Dia 1 A2', 1);

    INSERT INTO public.vehicles (id, event_id, name, type, physical_capacity, local_capacity, created_by)
    VALUES
        (veh_1, ev_a1, 'Ônibus 1', 'BUS', 45, 1, u_admin_a),
        (veh_2, ev_a1, 'Ônibus 2', 'BUS', 45, 10, u_admin_a);

    INSERT INTO public.vehicle_stops (id, vehicle_id, name, sequence)
    VALUES
        (stop_v1_a, veh_1, 'Parada Centro', 1),
        (stop_v1_b, veh_1, 'Parada Terminal', 2),
        (stop_v2_a, veh_2, 'Parada V2', 1);

    INSERT INTO public.people (id, congregation_id, full_name, document_type, document_number, birth_date)
    VALUES
        (person_payer_a1, cong_a, 'Pagador A1', 'CPF', '111.111.111-11', DATE '1980-01-01'),
        (person_pax_a1, cong_a, 'Passageiro Adulto A1', 'CPF', '222.222.222-22', DATE '1990-05-10'),
        (person_resp_a1, cong_a, 'Responsável A1', 'RG', '33333333', DATE '1985-03-15'),
        (person_colo_a1, cong_a, 'Bebê Colo A1', 'RG', '44444444', (CURRENT_DATE - INTERVAL '2 years')::DATE),
        (person_other_ev_a2, cong_a, 'Pessoa Exclusiva A2', 'CPF', '555.555.555-55', DATE '1992-07-20'),
        (person_cong_b, cong_b, 'Pessoa Cong B', 'CPF', '666.666.666-66', DATE '1991-08-25'),
        (person_pax_v2, cong_a, 'Passageiro V2', 'CPF', '777.777.777-77', DATE '1990-05-11');

    INSERT INTO public.event_passengers (
        id, event_id, person_id, full_name_snapshot, document_type_snapshot,
        document_number_snapshot, birth_date_snapshot, category, responsible_person_id
    ) VALUES
        (ep_adult_a1, ev_a1, person_pax_a1, 'Passageiro Adulto A1', 'CPF', '222.222.222-22', DATE '1990-05-10', 'ADULT', NULL),
        (ep_colo_a1, ev_a1, person_colo_a1, 'Bebê Colo A1', 'RG', '44444444', (CURRENT_DATE - INTERVAL '2 years')::DATE, 'COLO', person_resp_a1),
        (ep_v2, ev_a1, person_pax_v2, 'Passageiro V2', 'CPF', '777.777.777-77', DATE '1990-05-11', 'ADULT', NULL),
        (ep_other_a2, ev_a2, person_other_ev_a2, 'Pessoa Exclusiva A2', 'CPF', '555.555.555-55', DATE '1992-07-20', 'ADULT', NULL);

    INSERT INTO public.passenger_days (id, event_passenger_id, event_day_id)
    VALUES
        (pd_adult_a1, ep_adult_a1, day_a1),
        (pd_colo_a1, ep_colo_a1, day_a1),
        (pd_v2, ep_v2, day_a1);

    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, created_by)
    VALUES (passage_a1, ev_a1, person_payer_a1, 'Pagador A1', u_admin_a);

    INSERT INTO public.passage_passengers (passage_id, event_passenger_id)
    VALUES
        (passage_a1, ep_adult_a1),
        (passage_a1, ep_colo_a1);

    INSERT INTO public.payments (id, passage_id, amount_cents, payment_method, registered_by)
    VALUES (payment_a1, passage_a1, 5000, 'PIX', u_admin_a);

    INSERT INTO public.payment_receipts (id, payment_id, storage_path, file_name, mime_type, uploaded_by)
    VALUES (
        receipt_a1,
        payment_a1,
        ev_a1::TEXT || '/' || payment_a1::TEXT || '/comprovante.pdf',
        'comprovante.pdf',
        'application/pdf',
        u_admin_a
    );

    INSERT INTO public.passenger_allocations (id, passenger_day_id, vehicle_id, position, stop_id, status, assigned_by)
    VALUES
        (alloc_adult_v1, pd_adult_a1, veh_1, 1, stop_v1_a, 'ACTIVE', u_admin_a),
        (alloc_v2, pd_v2, veh_2, 1, stop_v2_a, 'ACTIVE', u_admin_a);

    -- Logs globais: 1 de cong_a, 1 de cong_b, 1 órfão sem congregation_id
    INSERT INTO public.audit_logs (congregation_id, event_id, actor_user_id, actor_role, action, entity_type)
    VALUES
        (cong_a, NULL, u_admin_a, 'ADMIN', 'GLOBAL_ACTION_A', 'congregations'),
        (cong_b, NULL, u_admin_b, 'ADMIN', 'GLOBAL_ACTION_B', 'congregations'),
        (NULL, NULL, NULL, 'SYSTEM', 'ORPHAN_GLOBAL_LOG', 'system');

    -- Atribuições de acesso
    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, check_in_authorized, check_out_authorized, created_by)
    VALUES
        (aa_coord_a1, cong_a, u_coord_a1, 'COORDINATOR', 'SELECTED_EVENTS', false, false, u_admin_a),
        (aa_helper_0, cong_a, u_coord_helper_0, 'COORDINATOR_HELPER', 'SELECTED_EVENTS', false, false, u_admin_a),
        (aa_captain_v1, cong_a, u_captain_v1, 'BUS_CAPTAIN', 'SELECTED_EVENTS', true, true, u_admin_a),
        (aa_cap_helper_v1, cong_a, u_cap_helper_v1, 'CAPTAIN_HELPER', 'SELECTED_EVENTS', false, false, u_admin_a),
        (aa_all_events, cong_a, u_helper_global, 'COORDINATOR_HELPER', 'ALL_EVENTS', false, false, u_admin_a),
        (aa_multi_events, cong_a, u_helper_global, 'COORDINATOR_HELPER', 'SELECTED_EVENTS', false, false, u_admin_a);

    INSERT INTO public.access_assignment_events (assignment_id, event_id)
    VALUES
        (aa_coord_a1, ev_a1),
        (aa_helper_0, ev_a1),
        (aa_captain_v1, ev_a1),
        (aa_cap_helper_v1, ev_a1),
        (aa_multi_events, ev_a1),
        (aa_multi_events, ev_a2);

    -- Todas as 10 permissões operacionais explicitamente DESABILITADAS (false) para u_coord_helper_0
    INSERT INTO public.access_assignment_permissions (assignment_id, permission, is_granted)
    VALUES
        (aa_helper_0, 'register_passages', false),
        (aa_helper_0, 'edit_passages', false),
        (aa_helper_0, 'delete_passages', false),
        (aa_helper_0, 'create_vehicles', false),
        (aa_helper_0, 'allocate_passengers', false),
        (aa_helper_0, 'export_data', false),
        (aa_helper_0, 'perform_checkin', false),
        (aa_helper_0, 'perform_checkout', false),
        (aa_helper_0, 'designate_captain', false),
        (aa_helper_0, 'designate_helper', false);

    -- Vínculo de veículo para Capitão e Ajudante do Capitão (flags default false em access_assignments)
    INSERT INTO public.access_assignment_vehicles (assignment_id, vehicle_id)
    VALUES
        (aa_captain_v1, veh_1),
        (aa_cap_helper_v1, veh_1);

    -- Registro legado em event_staff para testar que após revogação u_coord_helper_0 NÃO recupera legado
    INSERT INTO public.event_staff (event_id, user_id, role)
    VALUES (ev_a1, u_coord_helper_0, 'COORDINATOR')
    ON CONFLICT DO NOTHING;
END;
$$;

-- ---------------------------------------------------------------------
-- BLOCO 2 (Testes 11..16): profiles e audit_logs
-- ---------------------------------------------------------------------

SET LOCAL ROLE authenticated;
SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000006'::UUID, 'f1.member.a@sct.test');

SELECT is(
    (SELECT count(*)::INTEGER FROM public.profiles),
    1,
    '11. profiles RLS permite ao membro ler exclusivamente o próprio perfil'
);

SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000001'::UUID, 'f1.admin.a@sct.test');

SELECT is(
    (
        SELECT count(*)::INTEGER
        FROM public.list_environment_members('20000000-0000-4000-8000-000000000001'::UUID) AS member
        WHERE member.user_id = '10000000-0000-4000-8000-000000000007'::UUID
    ),
    0,
    '12. list_environment_members de cong_a não vaza membros de cong_b'
);

SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000007'::UUID, 'f1.admin.b@sct.test');

SELECT throws_like(
    $$ SELECT public.list_environment_members('20000000-0000-4000-8000-000000000001'::UUID) $$,
    '%PERMISSION_DENIED%',
    '13. Admin de cong_b recebe PERMISSION_DENIED ao listar membros de cong_a'
);

SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000006'::UUID, 'f1.member.a@sct.test');

SELECT is(
    (SELECT count(*)::INTEGER FROM public.audit_logs),
    0,
    '14. Membro comum não visualiza audit_logs (nem event_id IS NULL nem órfãos)'
);

SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000001'::UUID, 'f1.admin.a@sct.test');

SELECT ok(
    EXISTS (SELECT 1 FROM public.audit_logs WHERE action = 'GLOBAL_ACTION_A')
    AND NOT EXISTS (SELECT 1 FROM public.audit_logs WHERE action = 'GLOBAL_ACTION_B')
    AND NOT EXISTS (SELECT 1 FROM public.audit_logs WHERE action = 'ORPHAN_GLOBAL_LOG'),
    '15. Admin de cong_a vê log global de cong_a, mas não de cong_b nem órfãos sem ambiente'
);

SELECT ok(
    (
        SELECT (public.create_environment_invitation(
            'convidado.privado@sct.test',
            '20000000-0000-4000-8000-000000000001'::UUID,
            7,
            NULL
        )->>'success')::BOOLEAN
    )
    AND NOT EXISTS (
        SELECT 1
        FROM public.audit_logs
        WHERE action = 'CREATE_ENVIRONMENT_INVITATION'
          AND after_data::TEXT ILIKE '%convidado.privado@sct.test%'
    ),
    '16. create_environment_invitation não grava e-mail em texto livre em audit_logs.after_data'
);

-- ---------------------------------------------------------------------
-- BLOCO 3 (Testes 17..22): events e people (isolamento e escrita)
-- ---------------------------------------------------------------------

SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000006'::UUID, 'f1.member.a@sct.test');

SELECT throws_ok(
    $$
    INSERT INTO public.events (congregation_id, type, theme, start_date, end_date, daily_fare_cents)
    VALUES ('20000000-0000-4000-8000-000000000001'::UUID, 'CIRCUIT_ASSEMBLY', 'Hack', CURRENT_DATE, CURRENT_DATE, 1000)
    $$,
    '42501',
    NULL,
    '17. Membro básico não pode inserir em public.events'
);

WITH upd AS (
    UPDATE public.events
    SET theme = 'Alterado por membro'
    WHERE id = '30000000-0000-4000-8000-000000000001'::UUID
    RETURNING id
)
SELECT is(
    (SELECT count(*)::INTEGER FROM upd),
    0,
    '18. Membro básico não consegue atualizar public.events (0 linhas afetadas)'
);

SELECT is(
    (SELECT count(*)::INTEGER FROM public.people),
    0,
    '19. Membro básico não visualiza CPF/RG/dados pessoais em public.people'
);

SELECT throws_ok(
    $$
    INSERT INTO public.people (congregation_id, full_name)
    VALUES ('20000000-0000-4000-8000-000000000001'::UUID, 'Pessoa Hack')
    $$,
    '42501',
    NULL,
    '20. Membro básico não pode inserir em public.people'
);

SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000007'::UUID, 'f1.admin.b@sct.test');

SELECT is(
    (
        SELECT count(*)::INTEGER
        FROM public.people
        WHERE congregation_id = '20000000-0000-4000-8000-000000000001'::UUID
    ),
    0,
    '21. Admin de cong_b não visualiza pessoas de cong_a (isolamento cross-tenant)'
);

SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000002'::UUID, 'f1.coord.a1@sct.test');

-- UPDATE and DELETE must execute separately, in that order, under the
-- same authenticated role. A single multi-DML CTE could target the same row.
WITH upd AS (
    UPDATE public.events
    SET theme = 'Assembleia A1 Revisada'
    WHERE id = '30000000-0000-4000-8000-000000000001'::UUID
    RETURNING id
)
SELECT count(*) AS f1_t22_updated FROM upd
\gset

WITH del AS (
    DELETE FROM public.events
    WHERE id = '30000000-0000-4000-8000-000000000001'::UUID
    RETURNING id
)
SELECT ok(
    :f1_t22_updated = 1
    AND (SELECT count(*) = 0 FROM del),
    '22. Coordenador atualiza seu evento mas não pode excluí-lo (DELETE exclusivo ADMIN)'
);

-- ---------------------------------------------------------------------
-- BLOCO 4 (Testes 23..33): AJUDANTE DO COORDENADOR COM 0/10 FLAGS (Fase 1.1)
-- ---------------------------------------------------------------------

SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000003'::UUID, 'f1.helper0.a1@sct.test');

SELECT is(
    (
        SELECT count(*)::INTEGER
        FROM public.people
        WHERE id IN (
            '50000000-0000-4000-8000-000000000001'::UUID, -- Pagador A1
            '50000000-0000-4000-8000-000000000002'::UUID, -- Passageiro Adulto A1
            '50000000-0000-4000-8000-000000000003'::UUID, -- Responsável A1
            '50000000-0000-4000-8000-000000000004'::UUID  -- Bebê Colo A1
        )
    ),
    4,
    '23. Ajudante do Coordenador (0/10 flags) lê pagador, passageiros e responsável em public.people do evento autorizado'
);

SELECT is(
    (
        SELECT count(*)::INTEGER
        FROM public.people
        WHERE id IN (
            '50000000-0000-4000-8000-000000000005'::UUID, -- Pessoa Exclusiva A2
            '50000000-0000-4000-8000-000000000006'::UUID  -- Pessoa Cong B
        )
    ),
    0,
    '24. Ajudante do Coordenador (0/10 flags) NÃO lê pessoas de outro evento (A2) nem de outra congregação (B)'
);

SELECT ok(
    (SELECT count(*) FROM public.event_passengers WHERE event_id = '30000000-0000-4000-8000-000000000001'::UUID) >= 2
    AND (SELECT count(*) FROM public.passenger_days) >= 2,
    '25. Ajudante do Coordenador (0/10 flags) lê event_passengers e passenger_days do evento autorizado'
);

SELECT ok(
    (SELECT count(*) FROM public.passages WHERE id = '60000000-0000-4000-8000-000000000001'::UUID) = 1
    AND (SELECT count(*) FROM public.passage_passengers WHERE passage_id = '60000000-0000-4000-8000-000000000001'::UUID) = 2,
    '26. Ajudante do Coordenador (0/10 flags) lê passages e passage_passengers do evento autorizado'
);

SELECT is(
    (
        SELECT sum(amount_cents)::INTEGER
        FROM public.payments
        WHERE passage_id = '60000000-0000-4000-8000-000000000001'::UUID
    ),
    5000,
    '27. Ajudante do Coordenador (0/10 flags) lê valores, datas e formas de pagamento em public.payments'
);

SELECT ok(
    (SELECT count(*) FROM public.payment_receipts WHERE id = '62000000-0000-4000-8000-000000000001'::UUID) = 1
    AND public.can_access_receipt_storage_path(
        '30000000-0000-4000-8000-000000000001/61000000-0000-4000-8000-000000000001/comprovante.pdf',
        'SELECT'
    ) = true,
    '28. Ajudante do Coordenador (0/10 flags) visualiza payment_receipts e comprovante no Storage'
);

SELECT ok(
    EXISTS (
        SELECT 1
        FROM public.passage_financial_summary
        WHERE passage_id = '60000000-0000-4000-8000-000000000001'::UUID
          AND total_expected_cents = 5000
          AND total_paid_cents = 5000
          AND balance_cents = 0
    ),
    '29. Ajudante do Coordenador (0/10 flags) consulta passage_financial_summary com cálculo COLO isento correto'
);

SELECT throws_ok(
    $$
    INSERT INTO public.people (congregation_id, full_name)
    VALUES ('20000000-0000-4000-8000-000000000001'::UUID, 'Tentativa Escrita Helper 0')
    $$,
    '42501',
    NULL,
    '30. Ajudante do Coordenador (0/10 flags) NÃO pode inserir em public.people'
);

SELECT throws_ok(
    $$
    INSERT INTO public.payments (passage_id, amount_cents, payment_method)
    VALUES ('60000000-0000-4000-8000-000000000001'::UUID, 1000, 'PIX')
    $$,
    '42501',
    NULL,
    '31. Ajudante do Coordenador (0/10 flags) NÃO pode inserir em public.payments (escrita financeira bloqueada)'
);

WITH upd AS (
    UPDATE public.passages
    SET buyer_name_snapshot = 'Tentativa de alteração'
    WHERE id = '60000000-0000-4000-8000-000000000001'::UUID
    RETURNING id
)
SELECT ok(
    public.has_event_permission('30000000-0000-4000-8000-000000000001'::UUID, 'manage_payments') = false
    AND public.can_access_receipt_storage_path(
        '30000000-0000-4000-8000-000000000001/61000000-0000-4000-8000-000000000001/comprovante.pdf',
        'INSERT'
    ) = false
    AND (SELECT count(*) = 0 FROM upd),
    '32. Ajudante do Coordenador (0/10 flags) sem manage_payments, sem upload Storage e sem UPDATE em passages'
);

SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000004'::UUID, 'f1.capt.v1@sct.test');

SELECT ok(
    (SELECT count(*) FROM public.passages) = 0
    AND (SELECT count(*) FROM public.payments) = 0
    AND (SELECT count(*) FROM public.payment_receipts) = 0
    AND (SELECT count(*) FROM public.passage_financial_summary) = 0
    AND public.can_access_receipt_storage_path(
        '30000000-0000-4000-8000-000000000001/61000000-0000-4000-8000-000000000001/comprovante.pdf',
        'SELECT'
    ) = false,
    '33. Capitão tem bloqueio total em passages, payments, payment_receipts, passage_financial_summary e Storage'
);

-- ---------------------------------------------------------------------
-- BLOCO 5 (Testes 34..40): Check-in, Ausência, Parada, COLO e EXEMPT
-- ---------------------------------------------------------------------

SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000005'::UUID, 'f1.caphelp.v1@sct.test');

SELECT throws_like(
    $$ SELECT public.perform_checkin('70000000-0000-4000-8000-000000000001'::UUID, 'OUTBOUND'::public.trip_direction, false) $$,
    '%CHECKIN_DISABLED_FOR_HELPER%',
    '34. Ajudante do Capitão é efetivamente bloqueado quando helper_checkin_enabled = false'
);

RESET ROLE;
UPDATE public.events
SET helper_checkin_enabled = true
WHERE id = '30000000-0000-4000-8000-000000000001'::UUID;

UPDATE public.access_assignments
SET check_in_authorized = true, check_out_authorized = false
WHERE id = '80000000-0000-4000-8000-000000000004'::UUID;

SET LOCAL ROLE authenticated;
SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000005'::UUID, 'f1.caphelp.v1@sct.test');

SELECT is(
    (public.perform_checkin('70000000-0000-4000-8000-000000000001'::UUID, 'OUTBOUND'::public.trip_direction, false)->>'success')::BOOLEAN,
    true,
    '35a. Ajudante do Capitão com check_in_authorized=true consegue realizar check-in'
);

SELECT throws_like(
    $$ SELECT public.revert_checkin('70000000-0000-4000-8000-000000000001'::UUID, 'OUTBOUND'::public.trip_direction) $$,
    '%PERMISSION_DENIED%',
    '35b. Ajudante do Capitão com check_out_authorized=false é bloqueado em revert_checkin (flags independentes)'
);

SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000004'::UUID, 'f1.capt.v1@sct.test');

-- Executar cada direção em instrução independente e verificar o estado
-- resultante na tabela e na view operacional, com o mesmo JWT de capitão.
SELECT public.set_checkin_outcome(
    '70000000-0000-4000-8000-000000000001'::UUID,
    'OUTBOUND'::public.trip_direction,
    'ABSENT'::public.check_in_outcome,
    false
) AS f1_t36_outbound
\gset

SELECT public.set_checkin_outcome(
    '70000000-0000-4000-8000-000000000001'::UUID,
    'RETURN'::public.trip_direction,
    'ATTENDED'::public.check_in_outcome,
    false
) AS f1_t36_return
\gset

SELECT ok(
    (:'f1_t36_outbound'::JSONB->>'success')::BOOLEAN = true
    AND (:'f1_t36_outbound'::JSONB->>'outcome') = 'ABSENT'
    AND (:'f1_t36_return'::JSONB->>'success')::BOOLEAN = true
    AND (:'f1_t36_return'::JSONB->>'outcome') = 'ATTENDED'
    AND EXISTS (
        SELECT 1 FROM public.check_ins
        WHERE passenger_allocation_id = '70000000-0000-4000-8000-000000000001'::UUID
          AND trip_direction = 'OUTBOUND'::public.trip_direction
          AND outcome = 'ABSENT'::public.check_in_outcome
          AND id = (:'f1_t36_outbound'::JSONB->>'checkin_id')::UUID
    )
    AND EXISTS (
        SELECT 1 FROM public.check_ins
        WHERE passenger_allocation_id = '70000000-0000-4000-8000-000000000001'::UUID
          AND trip_direction = 'RETURN'::public.trip_direction
          AND outcome = 'ATTENDED'::public.check_in_outcome
          AND id = (:'f1_t36_return'::JSONB->>'checkin_id')::UUID
    )
    AND EXISTS (
        SELECT 1
        FROM public.passenger_operational_list
        WHERE allocation_id = '70000000-0000-4000-8000-000000000001'::UUID
          AND outbound_outcome = 'ABSENT'::public.check_in_outcome
          AND return_outcome = 'ATTENDED'::public.check_in_outcome
          AND outbound_checkin_done = false
          AND return_checkin_done = true
    ),
    '36. set_checkin_outcome preserva OUTBOUND=ABSENT e RETURN=ATTENDED independentemente na view operacional'
);

SELECT throws_like(
    $$ SELECT public.perform_checkin('70000000-0000-4000-8000-000000000002'::UUID, 'OUTBOUND'::public.trip_direction, false) $$,
    '%PERMISSION_DENIED%',
    '37. Capitão do Ônibus 1 é bloqueado ao tentar operar check-in no Ônibus 2'
);

SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000002'::UUID, 'f1.coord.a1@sct.test');

-- Capturar a alocação original e executar a RPC separadamente da leitura
-- final, sob o mesmo papel authenticated e JWT do coordenador.
SELECT COALESCE((
    SELECT pg_catalog.to_jsonb(pa) - 'stop_id'
    FROM public.passenger_allocations pa
    WHERE pa.id = '70000000-0000-4000-8000-000000000001'::UUID
      AND pa.stop_id = '41000000-0000-4000-8000-000000000001'::UUID
      AND pa.vehicle_id = '40000000-0000-4000-8000-000000000001'::UUID
      AND pa.passenger_day_id = '52000000-0000-4000-8000-000000000001'::UUID
      AND pa.status = 'ACTIVE'::public.allocation_status
), 'null'::JSONB) AS f1_t38_allocation_before
\gset

SELECT public.update_allocation_stop(
    '70000000-0000-4000-8000-000000000001'::UUID,
    '41000000-0000-4000-8000-000000000002'::UUID
) AS f1_t38_stop_result
\gset

SELECT ok(
    :'f1_t38_allocation_before'::JSONB <> 'null'::JSONB
    AND (:'f1_t38_stop_result'::JSONB->>'success')::BOOLEAN = true
    AND (:'f1_t38_stop_result'::JSONB->>'allocation_id')::UUID
        = '70000000-0000-4000-8000-000000000001'::UUID
    AND (:'f1_t38_stop_result'::JSONB->>'stop_id')::UUID
        = '41000000-0000-4000-8000-000000000002'::UUID
    AND EXISTS (
        SELECT 1
        FROM public.passenger_allocations pa
        JOIN public.vehicle_stops vs
          ON vs.id = pa.stop_id AND vs.vehicle_id = pa.vehicle_id
        JOIN public.passenger_days pd ON pd.id = pa.passenger_day_id
        WHERE pa.id = '70000000-0000-4000-8000-000000000001'::UUID
          AND pa.stop_id = '41000000-0000-4000-8000-000000000002'::UUID
          AND pd.event_day_id = '31000000-0000-4000-8000-000000000001'::UUID
          AND (pg_catalog.to_jsonb(pa) - 'stop_id') = :'f1_t38_allocation_before'::JSONB
    )
    AND (
        SELECT count(*) FROM public.passenger_allocations
        WHERE passenger_day_id = '52000000-0000-4000-8000-000000000001'::UUID
          AND status = 'ACTIVE'::public.allocation_status
    ) = 1,
    '38. update_allocation_stop atualiza stop_id de forma atômica para parada do mesmo veículo'
);

-- Confirmar lotação inicial e ausência de alocação ativa do COLO.
-- Capturar a alocação do adulto para verificar que permanece intacta.
SELECT EXISTS (
    SELECT 1 FROM public.vehicle_daily_capacity_summary
    WHERE vehicle_id = '40000000-0000-4000-8000-000000000001'::UUID
      AND event_day_id = '31000000-0000-4000-8000-000000000001'::UUID
      AND local_capacity = 1
      AND active_allocations_count = 1
      AND available_seats = 0
      AND is_full = true
      AND colo_allocations_count = 0
      AND total_people_count = 1
) AND NOT EXISTS (
    SELECT 1 FROM public.passenger_allocations
    WHERE passenger_day_id = '52000000-0000-4000-8000-000000000002'::UUID
      AND status = 'ACTIVE'::public.allocation_status
) AS f1_t39_full_before,
COALESCE((
    SELECT pg_catalog.to_jsonb(pa)
    FROM public.passenger_allocations pa
    WHERE pa.id = '70000000-0000-4000-8000-000000000001'::UUID
      AND pa.status = 'ACTIVE'::public.allocation_status
), 'null'::JSONB) AS f1_t39_adult_before
\gset

-- Executar a RPC uma única vez, sob o mesmo JWT do coordenador.
-- Consultar a alocação e a view em uma nova instrução SQL.
SELECT public.allocate_passenger(
    '52000000-0000-4000-8000-000000000002'::UUID,
    '40000000-0000-4000-8000-000000000001'::UUID,
    '41000000-0000-4000-8000-000000000002'::UUID
) AS f1_t39_colo_result
\gset

SELECT ok(
    :'f1_t39_full_before'::BOOLEAN
    AND :'f1_t39_adult_before'::JSONB <> 'null'::JSONB
    AND (:'f1_t39_colo_result'::JSONB->>'success')::BOOLEAN = true
    AND EXISTS (
        SELECT 1 FROM public.passenger_allocations pa
        JOIN public.passenger_days pd ON pd.id = pa.passenger_day_id
        JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
        WHERE pa.id = (:'f1_t39_colo_result'::JSONB->>'allocation_id')::UUID
          AND pa.passenger_day_id = '52000000-0000-4000-8000-000000000002'::UUID
          AND pd.event_day_id = '31000000-0000-4000-8000-000000000001'::UUID
          AND ep.category = 'COLO'::public.passenger_category
          AND pa.vehicle_id = '40000000-0000-4000-8000-000000000001'::UUID
          AND pa.stop_id = '41000000-0000-4000-8000-000000000002'::UUID
          AND pa.status = 'ACTIVE'::public.allocation_status
    )
    AND (
        SELECT count(*) FROM public.passenger_allocations
        WHERE passenger_day_id = '52000000-0000-4000-8000-000000000002'::UUID
          AND status = 'ACTIVE'::public.allocation_status
    ) = 1
    AND EXISTS (
        SELECT 1 FROM public.passenger_allocations pa
        WHERE pa.id = '70000000-0000-4000-8000-000000000001'::UUID
          AND pg_catalog.to_jsonb(pa) = :'f1_t39_adult_before'::JSONB
    )
    AND EXISTS (
        SELECT 1
        FROM public.vehicle_daily_capacity_summary
        WHERE vehicle_id = '40000000-0000-4000-8000-000000000001'::UUID
          AND event_day_id = '31000000-0000-4000-8000-000000000001'::UUID
          AND local_capacity = 1
          AND active_allocations_count = 1
          AND available_seats = 0
          AND is_full = true
          AND colo_allocations_count = 1
          AND total_people_count = 2
    ),
    '39. Passageiro COLO aloca em veículo com assentos cheios sem consumir assento na view de capacidade'
);

SELECT throws_like(
    $$
    SELECT public.create_passage_group(
        '30000000-0000-4000-8000-000000000001'::UUID,
        'Pagador Legado',
        0,
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'name', 'Legado Exempt',
                'category', 'EXEMPT',
                'day_ids', jsonb_build_array('31000000-0000-4000-8000-000000000001')
            )
        )
    )
    $$,
    '%DEPRECATED_CATEGORY_EXEMPT%',
    '40. create_passage_group rejeita novo cadastro com categoria legada EXEMPT'
);

-- ---------------------------------------------------------------------
-- BLOCO 6 (Testes 41..51): Permissões, ALL_EVENTS, Storage, Revogação, Hard Delete, anon
-- ---------------------------------------------------------------------

SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000001'::UUID, 'f1.admin.a@sct.test');

SELECT throws_like(
    $$
    SELECT public.set_access_assignment_permission(
        '80000000-0000-4000-8000-000000000002'::UUID,
        'super_admin_hack',
        true
    )
    $$,
    '%INVALID_PERMISSION_KEY%',
    '41. set_access_assignment_permission rejeita chave desconhecida (allowlist fechada)'
);

SELECT throws_like(
    $$
    SELECT public.set_access_assignment_permission(
        '80000000-0000-4000-8000-000000000002'::UUID,
        'view_financial_data',
        false
    )
    $$,
    '%VIEW_FINANCIAL_NOT_CONFIGURABLE%',
    '42. set_access_assignment_permission impede desabilitar leitura financeira obrigatória'
);

SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000002'::UUID, 'f1.coord.a1@sct.test');

SELECT throws_like(
    $$
    SELECT public.set_access_assignment_permission(
        '80000000-0000-4000-8000-000000000005'::UUID,
        'register_passages',
        true
    )
    $$,
    '%PERMISSION_DENIED%',
    '43. Coordenador é bloqueado ao tentar alterar atribuição com escopo ALL_EVENTS'
);

SELECT throws_like(
    $$
    SELECT public.set_access_assignment_permission(
        '80000000-0000-4000-8000-000000000006'::UUID,
        'register_passages',
        true
    )
    $$,
    '%PERMISSION_DENIED%',
    '44. Coordenador de A1 é bloqueado ao tentar alterar atribuição que inclui evento A2 fora do seu escopo'
);

SELECT throws_like(
    $$
    SELECT public.assign_event_access(
        '20000000-0000-4000-8000-000000000001'::UUID,
        '10000000-0000-4000-8000-000000000006'::UUID,
        'COORDINATOR'::public.invitation_role,
        'SELECTED_EVENTS',
        ARRAY['30000000-0000-4000-8000-000000000001'::UUID]
    )
    $$,
    '%PERMISSION_DENIED%',
    '45. Coordenador não pode conceder papel COORDINATOR via assign_event_access'
);

SELECT ok(
    public.can_access_receipt_storage_path('not-a-uuid/also-bad/file.jpg', 'SELECT') = false
    AND public.can_access_receipt_storage_path('../30000000-0000-4000-8000-000000000001/61000000-0000-4000-8000-000000000001/x.pdf', 'SELECT') = false,
    '46. Storage path com UUID inválido ou path traversal retorna false sem exceção 22P02'
);

-- Revogar atribuição de u_coord_helper_0 e confirmar que marcador impede retorno ao legado event_staff
SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000001'::UUID, 'f1.admin.a@sct.test');
DO $$
BEGIN
    PERFORM public.revoke_event_access('80000000-0000-4000-8000-000000000002'::UUID);
END;
$$;

SELECT pg_temp._set_jwt('10000000-0000-4000-8000-000000000003'::UUID, 'f1.helper0.a1@sct.test');

SELECT ok(
    public.has_entered_access_assignment_model('20000000-0000-4000-8000-000000000001'::UUID) = true
    AND public.is_event_coordinator('30000000-0000-4000-8000-000000000001'::UUID) = false
    AND public.has_event_permission('30000000-0000-4000-8000-000000000001'::UUID, 'view_financial_data') = false,
    '47. Após revogação, marcador has_entered_access_assignment_model permanece true e bloqueia retorno ao legado event_staff'
);

-- Testar bloqueio permanente de exclusão física (incluindo GUC antiga e cascata de profiles)
RESET ROLE;

SELECT throws_like(
    $$
    DO $hd$
    BEGIN
        PERFORM set_config('sct.allow_assignment_hard_delete', 'on', true);
        DELETE FROM public.access_assignments WHERE id = '80000000-0000-4000-8000-000000000002'::UUID;
    END;
    $hd$;
    $$,
    '%ACCESS_ASSIGNMENT_HARD_DELETE_FORBIDDEN%',
    '48. DELETE físico em access_assignments permanece bloqueado mesmo com GUC antiga ativada'
);

SELECT throws_like(
    $$
    DELETE FROM public.profiles WHERE id = '10000000-0000-4000-8000-000000000003'::UUID
    $$,
    '%ACCESS_ASSIGNMENT_HARD_DELETE_FORBIDDEN%',
    '49. DELETE em cascata a partir de public.profiles é bloqueado (fail-closed)'
);

SELECT throws_ok(
    $$
    DO $anon_chk$
    BEGIN
        SET LOCAL ROLE anon;
        PERFORM 1 FROM public.profiles LIMIT 1;
    END;
    $anon_chk$;
    $$,
    '42501',
    NULL,
    '50. Role anon é negada (42501) ao consultar public.profiles'
);

SELECT * FROM finish();
ROLLBACK;
