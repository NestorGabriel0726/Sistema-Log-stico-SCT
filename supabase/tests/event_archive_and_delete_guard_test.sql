-- =====================================================================
-- Etapa C.2 — pgTAP: Arquivamento lógico seguro de eventos, proteção
-- contra exclusão física, RPC de impacto real e filtro de eventos
-- arquivados em `list_environment_event_summaries`.
-- =====================================================================

BEGIN;

SELECT plan(24);

-- ---------------------------------------------------------------------
-- Helper local de simulação JWT
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pg_temp._c2_set_jwt(p_uid UUID, p_email TEXT)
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

-- ---------------------------------------------------------------------
-- Fixture isolada (UUIDs dedicados c200... / c201...)
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_cong_a UUID := 'c2000000-0000-4000-8000-000000000001';
    v_cong_b UUID := 'c2000000-0000-4000-8000-000000000002';

    v_admin_a UUID := 'c2010000-0000-4000-8000-000000000001';
    v_coord_ev1 UUID := 'c2010000-0000-4000-8000-000000000002';
    v_coord_ev2 UUID := 'c2010000-0000-4000-8000-000000000003';
    v_helper_ev1 UUID := 'c2010000-0000-4000-8000-000000000004';
    v_captain_ev1 UUID := 'c2010000-0000-4000-8000-000000000005';
    v_admin_b UUID := 'c2010000-0000-4000-8000-000000000006';

    v_ev1 UUID := 'c2020000-0000-4000-8000-000000000001';
    v_ev2 UUID := 'c2020000-0000-4000-8000-000000000002';
    v_ev3_admin UUID := 'c2020000-0000-4000-8000-000000000003';

    v_day1 UUID := 'c2030000-0000-4000-8000-000000000001';
    v_day2 UUID := 'c2030000-0000-4000-8000-000000000002';
    v_veh1 UUID := 'c2040000-0000-4000-8000-000000000001';
    v_person1 UUID := 'c2050000-0000-4000-8000-000000000001';
    v_person2 UUID := 'c2050000-0000-4000-8000-000000000002';
    v_ep1 UUID := 'c2060000-0000-4000-8000-000000000001';
    v_ep2 UUID := 'c2060000-0000-4000-8000-000000000002';
    v_pd1 UUID := 'c2070000-0000-4000-8000-000000000001';
    v_pd2 UUID := 'c2070000-0000-4000-8000-000000000002';
    v_pas1 UUID := 'c2080000-0000-4000-8000-000000000001';
    v_pay1 UUID := 'c2090000-0000-4000-8000-000000000001';
    v_pay2 UUID := 'c2090000-0000-4000-8000-000000000002';
    v_rec1 UUID := 'c20a0000-0000-4000-8000-000000000001';
    v_alloc1 UUID := 'c20b0000-0000-4000-8000-000000000001';
    v_checkin1 UUID := 'c20c0000-0000-4000-8000-000000000001';

    v_asgn_coord1 UUID := 'c20d0000-0000-4000-8000-000000000001';
    v_asgn_coord2 UUID := 'c20d0000-0000-4000-8000-000000000002';
    v_asgn_helper1 UUID := 'c20d0000-0000-4000-8000-000000000003';
    v_asgn_captain1 UUID := 'c20d0000-0000-4000-8000-000000000004';
BEGIN
    INSERT INTO auth.users (id, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, aud, role, created_at, updated_at)
    VALUES
        (v_admin_a,   'c2.admin.a@sct.test',   'x', now(), '{}'::jsonb, '{"full_name":"Admin A"}'::jsonb,   'authenticated', 'authenticated', now(), now()),
        (v_coord_ev1, 'c2.coord.1@sct.test',   'x', now(), '{}'::jsonb, '{"full_name":"Coord Ev1"}'::jsonb, 'authenticated', 'authenticated', now(), now()),
        (v_coord_ev2, 'c2.coord.2@sct.test',   'x', now(), '{}'::jsonb, '{"full_name":"Coord Ev2"}'::jsonb, 'authenticated', 'authenticated', now(), now()),
        (v_helper_ev1,'c2.helper.1@sct.test',  'x', now(), '{}'::jsonb, '{"full_name":"Helper Ev1"}'::jsonb,'authenticated', 'authenticated', now(), now()),
        (v_captain_ev1,'c2.captain.1@sct.test','x', now(), '{}'::jsonb, '{"full_name":"Captain Ev1"}'::jsonb,'authenticated','authenticated', now(), now()),
        (v_admin_b,   'c2.admin.b@sct.test',   'x', now(), '{}'::jsonb, '{"full_name":"Admin B"}'::jsonb,   'authenticated', 'authenticated', now(), now())
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.profiles (id, full_name, email)
    VALUES
        (v_admin_a,    'Admin A',     'c2.admin.a@sct.test'),
        (v_coord_ev1,  'Coord Ev1',   'c2.coord.1@sct.test'),
        (v_coord_ev2,  'Coord Ev2',   'c2.coord.2@sct.test'),
        (v_helper_ev1, 'Helper Ev1',  'c2.helper.1@sct.test'),
        (v_captain_ev1,'Captain Ev1', 'c2.captain.1@sct.test'),
        (v_admin_b,    'Admin B',     'c2.admin.b@sct.test')
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.congregations (id, name, city, state)
    VALUES
        (v_cong_a, 'Congregacao C2 A', 'Salvador', 'BA'),
        (v_cong_b, 'Congregacao C2 B', 'Salvador', 'BA');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status)
    VALUES
        (v_cong_a, v_admin_a,    'ADMIN',      'ACTIVE'),
        (v_cong_a, v_coord_ev1,  'COORDINATOR','ACTIVE'),
        (v_cong_a, v_coord_ev2,  'COORDINATOR','ACTIVE'),
        (v_cong_a, v_helper_ev1, 'MEMBER',     'ACTIVE'),
        (v_cong_a, v_captain_ev1,'MEMBER',     'ACTIVE'),
        (v_cong_b, v_admin_b,    'ADMIN',      'ACTIVE');

    INSERT INTO public.events (id, congregation_id, type, theme, start_date, end_date, daily_fare_cents, minimum_paying_age, status, created_by)
    VALUES
        (v_ev1,       v_cong_a, 'REGIONAL_CONVENTION', 'Congresso C2 Evento 1', DATE '2027-07-09', DATE '2027-07-10', 5000, 6, 'OPEN', v_admin_a),
        (v_ev2,       v_cong_a, 'CIRCUIT_ASSEMBLY',    'Assembleia C2 Evento 2', DATE '2027-08-14', DATE '2027-08-14', 4000, 6, 'OPEN', v_admin_a),
        (v_ev3_admin, v_cong_a, 'OTHER',               'Evento C2 Admin',        DATE '2027-09-01', DATE '2027-09-01', 3500, 6, 'OPEN', v_admin_a);

    INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order)
    VALUES
        (v_day1, v_ev1, DATE '2027-07-09', 'Sexta', 1),
        (v_day2, v_ev1, DATE '2027-07-10', 'Sábado', 2);

    INSERT INTO public.vehicles (id, event_id, type, name, physical_capacity, local_capacity, status, created_by)
    VALUES
        (v_veh1, v_ev1, 'BUS', 'Ônibus C2-01', 46, 44, 'ACTIVE', v_admin_a);

    INSERT INTO public.people (id, congregation_id, full_name)
    VALUES
        (v_person1, v_cong_a, 'Passageiro Um C2'),
        (v_person2, v_cong_a, 'Passageiro Dois C2');

    INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, category, status)
    VALUES
        (v_ep1, v_ev1, v_person1, 'Passageiro Um C2', 'ADULT', 'ACTIVE'),
        (v_ep2, v_ev1, v_person2, 'Passageiro Dois C2', 'STUDENT', 'ACTIVE');

    INSERT INTO public.passenger_days (id, event_passenger_id, event_day_id)
    VALUES
        (v_pd1, v_ep1, v_day1),
        (v_pd2, v_ep2, v_day1);

    INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by)
    VALUES
        (v_pas1, v_ev1, v_person1, 'Passageiro Um C2', 'ACTIVE', v_coord_ev1);

    INSERT INTO public.passage_passengers (passage_id, event_passenger_id)
    VALUES
        (v_pas1, v_ep1),
        (v_pas1, v_ep2);

    INSERT INTO public.payments (id, passage_id, amount_cents, payment_method, registered_by)
    VALUES
        (v_pay1, v_pas1, 5000, 'PIX', v_coord_ev1),
        (v_pay2, v_pas1, 2500, 'CASH', v_coord_ev1);

    INSERT INTO public.payment_receipts (id, payment_id, storage_path, file_name, mime_type, uploaded_by)
    VALUES
        (v_rec1, v_pay1, 'c2/rec1.pdf', 'rec1.pdf', 'application/pdf', v_coord_ev1);

    INSERT INTO public.passenger_allocations (id, passenger_day_id, vehicle_id, position, status, assigned_by)
    VALUES
        (v_alloc1, v_pd1, v_veh1, 1, 'ACTIVE', v_coord_ev1);

    INSERT INTO public.check_ins (id, event_day_id, passenger_allocation_id, passenger_id, vehicle_id, trip_direction, performed_by)
    VALUES
        (v_checkin1, v_day1, v_alloc1, v_ep1, v_veh1, 'OUTBOUND', v_coord_ev1);

    -- Equipe via modelo canônico access_assignments:
    -- Coord1 -> ev1; Coord2 -> ev2; Helper1 -> ev1; Captain1 -> ev1 (3 membros ativos no ev1)
    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, created_by)
    VALUES
        (v_asgn_coord1,   v_cong_a, v_coord_ev1,  'COORDINATOR',        'SPECIFIC_EVENT', v_admin_a),
        (v_asgn_coord2,   v_cong_a, v_coord_ev2,  'COORDINATOR',        'SPECIFIC_EVENT', v_admin_a),
        (v_asgn_helper1,  v_cong_a, v_helper_ev1, 'COORDINATOR_HELPER', 'SPECIFIC_EVENT', v_admin_a),
        (v_asgn_captain1, v_cong_a, v_captain_ev1,'BUS_CAPTAIN',        'SPECIFIC_EVENT', v_admin_a);

    INSERT INTO public.access_assignment_events (assignment_id, event_id)
    VALUES
        (v_asgn_coord1,   v_ev1),
        (v_asgn_coord2,   v_ev2),
        (v_asgn_helper1,  v_ev1),
        (v_asgn_captain1, v_ev1);

    INSERT INTO public.access_assignment_vehicles (assignment_id, vehicle_id)
    VALUES
        (v_asgn_captain1, v_veh1);
END $$;

-- ---------------------------------------------------------------------
-- 1. Metadados de segurança e privilégios
-- ---------------------------------------------------------------------
SELECT ok(
    NOT has_table_privilege('authenticated', 'public.events', 'DELETE')
    AND NOT has_table_privilege('anon', 'public.events', 'DELETE'),
    '1. DELETE em public.events revogado para authenticated e anon'
);

SELECT ok(
    NOT EXISTS (
        SELECT 1
        FROM pg_policies
        WHERE schemaname = 'public'
          AND tablename = 'events'
          AND cmd = 'DELETE'
    ),
    '2. Nenhuma policy RLS FOR DELETE permanece em public.events'
);

SELECT ok(
    EXISTS (
        SELECT 1
        FROM pg_trigger t
        JOIN pg_class c ON c.oid = t.tgrelid
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname = 'events'
          AND t.tgname = 'trg_prevent_physical_event_delete'
          AND NOT t.tgisinternal
    ),
    '3. Trigger defensivo trg_prevent_physical_event_delete ativo em public.events'
);

SELECT ok(
    EXISTS (
        SELECT 1
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'archive_transport_event'
          AND p.prosecdef = true
          AND ('search_path=""' = ANY(COALESCE(p.proconfig, ARRAY[]::TEXT[]))
               OR 'search_path=' = ANY(COALESCE(p.proconfig, ARRAY[]::TEXT[])))
    )
    AND EXISTS (
        SELECT 1
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'get_event_deletion_impact'
          AND p.prosecdef = true
          AND ('search_path=""' = ANY(COALESCE(p.proconfig, ARRAY[]::TEXT[]))
               OR 'search_path=' = ANY(COALESCE(p.proconfig, ARRAY[]::TEXT[])))
    )
    AND EXISTS (
        SELECT 1
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'list_environment_event_summaries'
          AND p.prosecdef = true
          AND ('search_path=""' = ANY(COALESCE(p.proconfig, ARRAY[]::TEXT[]))
               OR 'search_path=' = ANY(COALESCE(p.proconfig, ARRAY[]::TEXT[])))
    )
    AND EXISTS (
        SELECT 1
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'prevent_physical_event_delete'
          AND p.prosecdef = true
          AND ('search_path=""' = ANY(COALESCE(p.proconfig, ARRAY[]::TEXT[]))
               OR 'search_path=' = ANY(COALESCE(p.proconfig, ARRAY[]::TEXT[])))
    ),
    '4. RPCs e trigger da C.2 são SECURITY DEFINER com SET search_path = vazio'
);

-- ---------------------------------------------------------------------
-- 2. Proteção contra exclusão física por Admin autenticado e por trigger
-- ---------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp._c2_set_jwt('c2010000-0000-4000-8000-000000000001'::UUID, 'c2.admin.a@sct.test');

SELECT throws_ok(
    $$DELETE FROM public.events WHERE id = 'c2020000-0000-4000-8000-000000000001'::UUID$$,
    '42501',
    NULL,
    '5. Administrador autenticado não consegue executar DELETE físico em public.events'
);

RESET ROLE;
SELECT set_config('request.jwt.claim.role', '', true);

SELECT throws_ok(
    $$DELETE FROM public.events WHERE id = 'c2020000-0000-4000-8000-000000000001'::UUID$$,
    'P0001',
    'EVENT_PHYSICAL_DELETE_FORBIDDEN',
    '6. Trigger bloqueia DELETE físico de evento com pagamentos/comprovantes/check-ins mesmo fora de authenticated'
);

-- ---------------------------------------------------------------------
-- 3. Consulta de impacto real (autorizados vs bloqueados)
-- ---------------------------------------------------------------------
SET LOCAL ROLE authenticated;

-- Admin A consulta impacto do ev1
SELECT pg_temp._c2_set_jwt('c2010000-0000-4000-8000-000000000001'::UUID, 'c2.admin.a@sct.test');

CREATE TEMP TABLE _c2_impact AS
SELECT public.get_event_deletion_impact('c2020000-0000-4000-8000-000000000001'::UUID) AS payload;

SELECT is(
    (SELECT (payload->>'passenger_count')::INTEGER FROM _c2_impact),
    2,
    '7. get_event_deletion_impact retorna passenger_count real (2)'
);

SELECT ok(
    (SELECT (payload->>'passage_count')::INTEGER = 1
        AND (payload->>'vehicle_count')::INTEGER = 1
        AND (payload->>'allocation_count')::INTEGER = 1
        AND (payload->>'checkin_count')::INTEGER = 1
        AND (payload->>'payment_count')::INTEGER = 2
        AND (payload->>'receipt_count')::INTEGER = 1
        AND (payload->>'staff_count')::INTEGER = 3
        AND (payload->>'paid_cents')::BIGINT = 7500
        AND (payload->>'has_financial_records')::BOOLEAN = true
     FROM _c2_impact),
    '8. get_event_deletion_impact retorna contagens reais (passagens, veículos, alocações, check-ins, pagamentos, comprovantes, equipe e paid_cents inteiro)'
);

-- Coordenador do ev1 também pode consultar impacto
SELECT pg_temp._c2_set_jwt('c2010000-0000-4000-8000-000000000002'::UUID, 'c2.coord.1@sct.test');

SELECT is(
    (public.get_event_deletion_impact('c2020000-0000-4000-8000-000000000001'::UUID)->>'paid_cents')::BIGINT,
    7500::BIGINT,
    '9. Coordenador autorizado do evento consegue consultar get_event_deletion_impact'
);

-- Usuários sem autorização são bloqueados na consulta de impacto
SELECT pg_temp._c2_set_jwt('c2010000-0000-4000-8000-000000000004'::UUID, 'c2.helper.1@sct.test');
SELECT throws_ok(
    $$SELECT public.get_event_deletion_impact('c2020000-0000-4000-8000-000000000001'::UUID)$$,
    'P0001',
    'PERMISSION_DENIED',
    '10. Ajudante não pode consultar get_event_deletion_impact'
);

SELECT pg_temp._c2_set_jwt('c2010000-0000-4000-8000-000000000005'::UUID, 'c2.captain.1@sct.test');
SELECT throws_ok(
    $$SELECT public.get_event_deletion_impact('c2020000-0000-4000-8000-000000000001'::UUID)$$,
    'P0001',
    'PERMISSION_DENIED',
    '11. Capitão não pode consultar get_event_deletion_impact'
);

SELECT pg_temp._c2_set_jwt('c2010000-0000-4000-8000-000000000003'::UUID, 'c2.coord.2@sct.test');
SELECT throws_ok(
    $$SELECT public.get_event_deletion_impact('c2020000-0000-4000-8000-000000000001'::UUID)$$,
    'P0001',
    'PERMISSION_DENIED',
    '12. Coordenador de outro evento não pode consultar get_event_deletion_impact'
);

-- ---------------------------------------------------------------------
-- 4. Autorização de archive_transport_event (bloqueios + inexistente)
-- ---------------------------------------------------------------------
SELECT pg_temp._c2_set_jwt('c2010000-0000-4000-8000-000000000004'::UUID, 'c2.helper.1@sct.test');
SELECT throws_ok(
    $$SELECT public.archive_transport_event('c2020000-0000-4000-8000-000000000001'::UUID)$$,
    'P0001',
    'PERMISSION_DENIED',
    '13. Ajudante bloqueado em archive_transport_event'
);

SELECT pg_temp._c2_set_jwt('c2010000-0000-4000-8000-000000000005'::UUID, 'c2.captain.1@sct.test');
SELECT throws_ok(
    $$SELECT public.archive_transport_event('c2020000-0000-4000-8000-000000000001'::UUID)$$,
    'P0001',
    'PERMISSION_DENIED',
    '14. Capitão bloqueado em archive_transport_event'
);

SELECT pg_temp._c2_set_jwt('c2010000-0000-4000-8000-000000000003'::UUID, 'c2.coord.2@sct.test');
SELECT throws_ok(
    $$SELECT public.archive_transport_event('c2020000-0000-4000-8000-000000000001'::UUID)$$,
    'P0001',
    'PERMISSION_DENIED',
    '15. Coordenador de outro evento bloqueado em archive_transport_event'
);

SELECT pg_temp._c2_set_jwt('c2010000-0000-4000-8000-000000000006'::UUID, 'c2.admin.b@sct.test');
SELECT throws_ok(
    $$SELECT public.archive_transport_event('c2020000-0000-4000-8000-000000000001'::UUID)$$,
    'P0001',
    'PERMISSION_DENIED',
    '16. Admin de outra congregação bloqueado em archive_transport_event'
);

SELECT pg_temp._c2_set_jwt('c2010000-0000-4000-8000-000000000001'::UUID, 'c2.admin.a@sct.test');
SELECT throws_ok(
    $$SELECT public.archive_transport_event('c2999999-0000-4000-8000-000000000999'::UUID)$$,
    'P0001',
    'EVENT_NOT_FOUND',
    '17. Evento inexistente retorna EVENT_NOT_FOUND'
);

-- ---------------------------------------------------------------------
-- 5. Coordenador autorizado arquiva ev1 + idempotência + preservação total
-- ---------------------------------------------------------------------
SELECT pg_temp._c2_set_jwt('c2010000-0000-4000-8000-000000000002'::UUID, 'c2.coord.1@sct.test');

CREATE TEMP TABLE _c2_arch_coord AS
SELECT public.archive_transport_event('c2020000-0000-4000-8000-000000000001'::UUID) AS res;

SELECT ok(
    (SELECT (res->>'success')::BOOLEAN = true
        AND (res->>'status') = 'ARCHIVED'
        AND (res->>'already_archived')::BOOLEAN = false
     FROM _c2_arch_coord),
    '18. Coordenador autorizado arquiva seu evento com retorno JSONB válido'
);

RESET ROLE;

CREATE TEMP TABLE _c2_ev1_ts AS
SELECT updated_at FROM public.events WHERE id = 'c2020000-0000-4000-8000-000000000001'::UUID;

-- Auditoria do arquivamento pelo Coordenador
SELECT ok(
    EXISTS (
        SELECT 1
        FROM public.audit_logs al
        WHERE al.event_id = 'c2020000-0000-4000-8000-000000000001'::UUID
          AND al.congregation_id = 'c2000000-0000-4000-8000-000000000001'::UUID
          AND al.actor_user_id = 'c2010000-0000-4000-8000-000000000002'::UUID
          AND al.actor_role = 'COORDINATOR'
          AND al.action = 'ARCHIVE_EVENT'
          AND al.before_data->>'status' = 'OPEN'
          AND al.after_data->>'status' = 'ARCHIVED'
    ),
    '19. Auditoria registra congregation_id, actor_role=COORDINATOR, before_data e after_data'
);

-- Chamada repetida (idempotente): não altera updated_at nem duplica auditoria
SET LOCAL ROLE authenticated;
SELECT pg_temp._c2_set_jwt('c2010000-0000-4000-8000-000000000002'::UUID, 'c2.coord.1@sct.test');

CREATE TEMP TABLE _c2_arch_repeat AS
SELECT public.archive_transport_event('c2020000-0000-4000-8000-000000000001'::UUID) AS res;

RESET ROLE;

SELECT ok(
    (SELECT (res->>'success')::BOOLEAN = true
        AND (res->>'already_archived')::BOOLEAN = true
     FROM _c2_arch_repeat)
    AND (SELECT e.updated_at = ts.updated_at
         FROM public.events e, _c2_ev1_ts ts
         WHERE e.id = 'c2020000-0000-4000-8000-000000000001'::UUID)
    AND (SELECT count(*) = 1
         FROM public.audit_logs
         WHERE event_id = 'c2020000-0000-4000-8000-000000000001'::UUID
           AND action = 'ARCHIVE_EVENT'),
    '20. Arquivar evento já arquivado é idempotente sem alterar updated_at nem duplicar auditoria'
);

-- Preservação integral de pagamentos, comprovantes, passageiros, passagens, alocações, check-ins e pessoas
SELECT ok(
    (SELECT count(*) = 2 FROM public.payments WHERE passage_id = 'c2080000-0000-4000-8000-000000000001'::UUID)
    AND (SELECT count(*) = 1 FROM public.payment_receipts WHERE payment_id = 'c2090000-0000-4000-8000-000000000001'::UUID)
    AND (SELECT count(*) = 2 FROM public.event_passengers WHERE event_id = 'c2020000-0000-4000-8000-000000000001'::UUID)
    AND (SELECT count(*) = 1 FROM public.passages WHERE event_id = 'c2020000-0000-4000-8000-000000000001'::UUID)
    AND (SELECT count(*) = 1 FROM public.passenger_allocations WHERE id = 'c20b0000-0000-4000-8000-000000000001'::UUID)
    AND (SELECT count(*) = 1 FROM public.check_ins WHERE id = 'c20c0000-0000-4000-8000-000000000001'::UUID)
    AND (SELECT count(*) = 2 FROM public.people WHERE congregation_id = 'c2000000-0000-4000-8000-000000000001'::UUID),
    '21. Pagamentos, comprovantes, passageiros, passagens, alocações, check-ins e pessoas permanecem íntegros após arquivamento'
);

-- ---------------------------------------------------------------------
-- 6. Administrador arquiva ev3_admin com actor_role = ADMIN
-- ---------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp._c2_set_jwt('c2010000-0000-4000-8000-000000000001'::UUID, 'c2.admin.a@sct.test');

CREATE TEMP TABLE _c2_arch_admin AS
SELECT public.archive_transport_event('c2020000-0000-4000-8000-000000000003'::UUID) AS res;

RESET ROLE;

SELECT ok(
    (SELECT (res->>'success')::BOOLEAN = true
        AND (res->>'already_archived')::BOOLEAN = false
     FROM _c2_arch_admin)
    AND EXISTS (
        SELECT 1
        FROM public.audit_logs al
        WHERE al.event_id = 'c2020000-0000-4000-8000-000000000003'::UUID
          AND al.congregation_id = 'c2000000-0000-4000-8000-000000000001'::UUID
          AND al.actor_user_id = 'c2010000-0000-4000-8000-000000000001'::UUID
          AND al.actor_role = 'ADMIN'
          AND al.action = 'ARCHIVE_EVENT'
          AND al.before_data->>'status' = 'OPEN'
          AND al.after_data->>'status' = 'ARCHIVED'
    ),
    '22. Administrador arquiva evento e auditoria registra actor_role=ADMIN'
);

-- ---------------------------------------------------------------------
-- 7. list_environment_event_summaries: exclui ARCHIVED por padrão,
--    inclui quando p_include_archived = true
-- ---------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp._c2_set_jwt('c2010000-0000-4000-8000-000000000001'::UUID, 'c2.admin.a@sct.test');

SELECT ok(
    (SELECT count(*) = 1
     FROM public.list_environment_event_summaries('c2000000-0000-4000-8000-000000000001'::UUID))
    AND EXISTS (
        SELECT 1
        FROM public.list_environment_event_summaries('c2000000-0000-4000-8000-000000000001'::UUID)
        WHERE event_id = 'c2020000-0000-4000-8000-000000000002'::UUID
    )
    AND NOT EXISTS (
        SELECT 1
        FROM public.list_environment_event_summaries('c2000000-0000-4000-8000-000000000001'::UUID)
        WHERE event_id IN (
            'c2020000-0000-4000-8000-000000000001'::UUID,
            'c2020000-0000-4000-8000-000000000003'::UUID
        )
    ),
    '23. list_environment_event_summaries exclui eventos ARCHIVED por padrão (listagem operacional)'
);

SELECT is(
    (SELECT count(*)::INTEGER
     FROM public.list_environment_event_summaries('c2000000-0000-4000-8000-000000000001'::UUID, true)),
    3,
    '24. list_environment_event_summaries(cong, true) preserva acesso histórico explícito aos arquivados'
);

RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
