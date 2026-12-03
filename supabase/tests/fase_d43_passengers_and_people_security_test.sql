-- =====================================================================
-- Etapa D.4.3 — pgTAP: Hardening de segurança de public.event_passengers
-- e public.people
--
-- Comprova:
-- A. Remoção das policies de escrita direta e revogação de INSERT/UPDATE/DELETE
--    para PUBLIC, anon e authenticated em event_passengers e people
--    (testado com 6 perfis em event_passengers e 4 perfis em people).
-- B. Preservação do SELECT autorizado e isolamento entre congregações.
-- C. Integridade de event_passengers: anti-autorresponsabilidade,
--    validação de congregação em INSERT e UPDATE (event_id e person_id),
--    e rejeição de evento inexistente.
-- D. Proteção BEFORE DELETE em public.people impedindo exclusão física
--    e apagamento silencioso por ON DELETE SET NULL para as 6 referências
--    operacionais (passageiro, responsável de COLO, comprador, capitão,
--    ajudante e event_staff).
-- E. Regressão completa das 7 RPCs SECURITY DEFINER sob role authenticated:
--    create_passage_group, update_passage_group, add_colo_passenger,
--    replace_passenger_days, assign_vehicle_staff,
--    remove_passenger_from_passage e delete_passage.
-- =====================================================================

BEGIN;

SELECT plan(60);

CREATE OR REPLACE FUNCTION pg_temp._d43_set_jwt(p_uid UUID, p_email TEXT)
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

CREATE TEMP TABLE _d43_ids (
    k TEXT PRIMARY KEY,
    v UUID NOT NULL
) ON COMMIT DROP;
GRANT SELECT, INSERT, UPDATE ON TABLE _d43_ids TO authenticated;

DO $$
DECLARE
    v_cong_a UUID := 'd4300000-0000-4000-8000-000000000001';
    v_cong_b UUID := 'd4300000-0000-4000-8000-000000000002';

    v_admin_a UUID := 'd4310000-0000-4000-8000-000000000001';
    v_coord_a UUID := 'd4310000-0000-4000-8000-000000000002';
    v_helper_reg UUID := 'd4310000-0000-4000-8000-000000000003';
    v_helper_edit UUID := 'd4310000-0000-4000-8000-000000000004';
    v_captain_a UUID := 'd4310000-0000-4000-8000-000000000005';
    v_basic_a UUID := 'd4310000-0000-4000-8000-000000000006';
    v_admin_b UUID := 'd4310000-0000-4000-8000-000000000007';

    v_ev_a UUID := 'd4320000-0000-4000-8000-000000000001';
    v_ev_b UUID := 'd4320000-0000-4000-8000-000000000002';

    v_day_a1 UUID := 'd4330000-0000-4000-8000-000000000001';
    v_day_a2 UUID := 'd4330000-0000-4000-8000-000000000002';

    v_veh_a UUID := 'd4340000-0000-4000-8000-000000000001';

    v_person_pax UUID := 'd4350000-0000-4000-8000-000000000001';
    v_person_resp_only UUID := 'd4350000-0000-4000-8000-000000000002';
    v_person_buyer_only UUID := 'd4350000-0000-4000-8000-000000000003';
    v_person_cap_only UUID := 'd4350000-0000-4000-8000-000000000004';
    v_person_hlp_only UUID := 'd4350000-0000-4000-8000-000000000005';
    v_person_staff_only UUID := 'd4350000-0000-4000-8000-000000000006';
    v_person_orphan UUID := 'd4350000-0000-4000-8000-000000000007';
    v_person_same_cong UUID := 'd4350000-0000-4000-8000-000000000008';
    v_person_b UUID := 'd4350000-0000-4000-8000-000000000009';
    v_person_minor UUID := 'd4350000-0000-4000-8000-000000000010';

    v_ep_a UUID := 'd4360000-0000-4000-8000-000000000001';
    v_ep_with_resp UUID := 'd4360000-0000-4000-8000-000000000002';
    v_pass_ref UUID := 'd4370000-0000-4000-8000-000000000001';
    v_staff_ref UUID := 'd4380000-0000-4000-8000-000000000001';
BEGIN
    INSERT INTO auth.users (id, email)
    VALUES
        (v_admin_a, 'd43-admin-a@example.test'),
        (v_coord_a, 'd43-coord-a@example.test'),
        (v_helper_reg, 'd43-hreg@example.test'),
        (v_helper_edit, 'd43-hedit@example.test'),
        (v_captain_a, 'd43-cap-a@example.test'),
        (v_basic_a, 'd43-basic-a@example.test'),
        (v_admin_b, 'd43-admin-b@example.test');

    INSERT INTO public.profiles (id, full_name, email)
    VALUES
        (v_admin_a, 'Admin A D43', 'd43-admin-a@example.test'),
        (v_coord_a, 'Coord A D43', 'd43-coord-a@example.test'),
        (v_helper_reg, 'Helper Reg D43', 'd43-hreg@example.test'),
        (v_helper_edit, 'Helper Edit D43', 'd43-hedit@example.test'),
        (v_captain_a, 'Captain A D43', 'd43-cap-a@example.test'),
        (v_basic_a, 'Basic A D43', 'd43-basic-a@example.test'),
        (v_admin_b, 'Admin B D43', 'd43-admin-b@example.test')
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.congregations (id, name, city, state)
    VALUES
        (v_cong_a, 'Cong A D43', 'São Paulo', 'SP'),
        (v_cong_b, 'Cong B D43', 'Campinas', 'SP');

    INSERT INTO public.congregation_members (congregation_id, user_id, role, status)
    VALUES
        (v_cong_a, v_admin_a, 'ADMIN', 'ACTIVE'),
        (v_cong_a, v_coord_a, 'COORDINATOR', 'ACTIVE'),
        (v_cong_a, v_helper_reg, 'MEMBER', 'ACTIVE'),
        (v_cong_a, v_helper_edit, 'MEMBER', 'ACTIVE'),
        (v_cong_a, v_captain_a, 'MEMBER', 'ACTIVE'),
        (v_cong_a, v_basic_a, 'MEMBER', 'ACTIVE'),
        (v_cong_b, v_admin_b, 'ADMIN', 'ACTIVE');

    INSERT INTO public.events (
        id, congregation_id, theme, type, start_date, end_date,
        daily_fare_cents, minimum_paying_age, status, created_by
    )
    VALUES
        (v_ev_a, v_cong_a, 'Evento A D43', 'CIRCUIT_ASSEMBLY', DATE '2026-12-12', DATE '2026-12-13', 3000, 6, 'OPEN', v_admin_a),
        (v_ev_b, v_cong_b, 'Evento B D43', 'CIRCUIT_ASSEMBLY', DATE '2026-12-12', DATE '2026-12-12', 3000, 6, 'OPEN', v_admin_b);

    INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order)
    VALUES
        (v_day_a1, v_ev_a, DATE '2026-12-12', 'Sábado 12/12', 1),
        (v_day_a2, v_ev_a, DATE '2026-12-13', 'Domingo 13/12', 2);

    INSERT INTO public.people (id, congregation_id, full_name, document_type, document_number, birth_date)
    VALUES
        (v_person_pax, v_cong_a, 'Pessoa Passageiro D43', 'CPF', '111.111.111-11', DATE '1990-01-10'),
        (v_person_resp_only, v_cong_a, 'Pessoa Responsavel Colo D43', 'CPF', '222.222.222-22', DATE '1988-02-10'),
        (v_person_buyer_only, v_cong_a, 'Pessoa Comprador D43', 'CPF', '333.333.333-33', DATE '1985-03-10'),
        (v_person_cap_only, v_cong_a, 'Pessoa Capitao Ref D43', 'RG', '44.444.444-4', DATE '1982-04-10'),
        (v_person_hlp_only, v_cong_a, 'Pessoa Ajudante Ref D43', 'RG', '55.555.555-5', DATE '1984-05-10'),
        (v_person_staff_only, v_cong_a, 'Pessoa Equipe Ref D43', 'RG', '66.666.666-6', DATE '1986-06-10'),
        (v_person_orphan, v_cong_a, 'Pessoa Sem Referencias D43', 'RG', '77.777.777-7', DATE '1992-07-10'),
        (v_person_same_cong, v_cong_a, 'Pessoa Mesma Cong D43', 'CPF', '888.888.888-88', DATE '1995-08-10'),
        (v_person_b, v_cong_b, 'Pessoa Cong B D43', 'CPF', '999.999.999-99', DATE '1991-09-10'),
        (v_person_minor, v_cong_a, 'Menor Ref Resp D43', 'RG', '10.101.010-1', DATE '2018-10-10');

    INSERT INTO public.vehicles (
        id, event_id, name, type, physical_capacity, local_capacity, status,
        operational_captain_person_id, operational_helper_person_id, created_by
    )
    VALUES (
        v_veh_a, v_ev_a, 'Ônibus D43', 'BUS', 46, 42, 'ACTIVE',
        v_person_cap_only, v_person_hlp_only, v_admin_a
    );

    INSERT INTO public.event_passengers (
        id, event_id, person_id, full_name_snapshot, category, status,
        responsible_person_id
    )
    VALUES
        (v_ep_a, v_ev_a, v_person_pax, 'Pessoa Passageiro D43', 'ADULT', 'ACTIVE', NULL),
        (v_ep_with_resp, v_ev_a, v_person_minor, 'Menor Ref Resp D43', 'MINOR', 'ACTIVE', v_person_resp_only);

    INSERT INTO public.passages (
        id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by
    )
    VALUES (
        v_pass_ref, v_ev_a, v_person_buyer_only, 'Pessoa Comprador D43',
        'ACTIVE', v_admin_a
    );

    INSERT INTO public.event_staff (id, event_id, user_id, person_id, role)
    VALUES
        (v_staff_ref, v_ev_a, v_coord_a, v_person_staff_only, 'COORDINATOR');

    -- Atribuições de acesso (access_assignments)
    INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, created_by)
    VALUES
        ('d4390000-0000-4000-8000-000000000001', v_cong_a, v_coord_a, 'COORDINATOR', 'SPECIFIC_EVENT', v_admin_a),
        ('d4390000-0000-4000-8000-000000000002', v_cong_a, v_helper_reg, 'COORDINATOR_HELPER', 'SPECIFIC_EVENT', v_admin_a),
        ('d4390000-0000-4000-8000-000000000003', v_cong_a, v_helper_edit, 'COORDINATOR_HELPER', 'SPECIFIC_EVENT', v_admin_a),
        ('d4390000-0000-4000-8000-000000000004', v_cong_a, v_captain_a, 'BUS_CAPTAIN', 'SPECIFIC_EVENT', v_admin_a);

    INSERT INTO public.access_assignment_events (assignment_id, event_id)
    VALUES
        ('d4390000-0000-4000-8000-000000000001', v_ev_a),
        ('d4390000-0000-4000-8000-000000000002', v_ev_a),
        ('d4390000-0000-4000-8000-000000000003', v_ev_a),
        ('d4390000-0000-4000-8000-000000000004', v_ev_a);

    INSERT INTO public.access_assignment_permissions (assignment_id, permission, is_granted)
    VALUES
        ('d4390000-0000-4000-8000-000000000002', 'register_passages', true),
        ('d4390000-0000-4000-8000-000000000003', 'edit_passages', true);

    INSERT INTO public.access_assignment_vehicles (assignment_id, vehicle_id)
    VALUES
        ('d4390000-0000-4000-8000-000000000004', v_veh_a);

    INSERT INTO _d43_ids (k, v) VALUES
        ('cong_a', v_cong_a),
        ('cong_b', v_cong_b),
        ('admin_a', v_admin_a),
        ('coord_a', v_coord_a),
        ('helper_reg', v_helper_reg),
        ('helper_edit', v_helper_edit),
        ('captain_a', v_captain_a),
        ('basic_a', v_basic_a),
        ('admin_b', v_admin_b),
        ('ev_a', v_ev_a),
        ('ev_b', v_ev_b),
        ('day_a1', v_day_a1),
        ('day_a2', v_day_a2),
        ('veh_a', v_veh_a),
        ('person_pax', v_person_pax),
        ('person_resp_only', v_person_resp_only),
        ('person_buyer_only', v_person_buyer_only),
        ('person_cap_only', v_person_cap_only),
        ('person_hlp_only', v_person_hlp_only),
        ('person_staff_only', v_person_staff_only),
        ('person_orphan', v_person_orphan),
        ('person_same_cong', v_person_same_cong),
        ('person_b', v_person_b),
        ('ep_a', v_ep_a),
        ('ep_with_resp', v_ep_with_resp),
        ('pass_ref', v_pass_ref),
        ('staff_ref', v_staff_ref);
END;
$$;

-- =====================================================================
-- 0. Metadados: policies removidas, SELECT preservado e grants revogados
-- =====================================================================

SELECT is(
    (
        SELECT count(*)::INTEGER
        FROM pg_policies
        WHERE schemaname = 'public'
          AND tablename IN ('event_passengers', 'people')
          AND policyname IN (
              'event_passengers_insert_authorized',
              'event_passengers_update_authorized',
              'people_insert_authorized',
              'people_update_authorized',
              'people_delete_admin_only'
          )
    ),
    0,
    '1. Policies permissivas de escrita direta em event_passengers e people foram removidas'
);

SELECT is(
    (
        SELECT count(*)::INTEGER
        FROM pg_policies
        WHERE schemaname = 'public'
          AND (
              (tablename = 'event_passengers' AND policyname = 'Event staff can view event passengers' AND cmd = 'SELECT')
              OR (tablename = 'people' AND policyname = 'people_select_authorized' AND cmd = 'SELECT')
          )
    ),
    2,
    '2. Policies de SELECT em event_passengers e people permanecem ativas'
);

SELECT ok(
    NOT has_table_privilege('authenticated', 'public.event_passengers', 'INSERT')
    AND NOT has_table_privilege('authenticated', 'public.event_passengers', 'UPDATE')
    AND NOT has_table_privilege('authenticated', 'public.event_passengers', 'DELETE')
    AND has_table_privilege('authenticated', 'public.event_passengers', 'SELECT')
    AND NOT has_table_privilege('anon', 'public.event_passengers', 'INSERT')
    AND NOT has_table_privilege('anon', 'public.event_passengers', 'UPDATE')
    AND NOT has_table_privilege('anon', 'public.event_passengers', 'DELETE'),
    '3. Privilégios diretos INSERT/UPDATE/DELETE em event_passengers revogados (SELECT preservado)'
);

SELECT ok(
    NOT has_table_privilege('authenticated', 'public.people', 'INSERT')
    AND NOT has_table_privilege('authenticated', 'public.people', 'UPDATE')
    AND NOT has_table_privilege('authenticated', 'public.people', 'DELETE')
    AND has_table_privilege('authenticated', 'public.people', 'SELECT')
    AND NOT has_table_privilege('anon', 'public.people', 'INSERT')
    AND NOT has_table_privilege('anon', 'public.people', 'UPDATE')
    AND NOT has_table_privilege('anon', 'public.people', 'DELETE'),
    '4. Privilégios diretos INSERT/UPDATE/DELETE em people revogados (SELECT preservado)'
);

-- =====================================================================
-- A. Escrita direta bloqueada em public.event_passengers (6 perfis)
-- =====================================================================

SET LOCAL ROLE authenticated;

-- Perfil 1: Administrador
SELECT pg_temp._d43_set_jwt((SELECT v FROM _d43_ids WHERE k = 'admin_a'), 'd43-admin-a@example.test');
SELECT throws_ok(
    $$INSERT INTO public.event_passengers (event_id, person_id, full_name_snapshot, category) VALUES ((SELECT v FROM _d43_ids WHERE k = 'ev_a'), (SELECT v FROM _d43_ids WHERE k = 'person_same_cong'), 'Hack Admin', 'ADULT')$$,
    '42501', NULL,
    '5. Admin não pode executar INSERT direto em event_passengers'
);
SELECT throws_ok(
    $$UPDATE public.event_passengers SET full_name_snapshot = 'Hack Admin' WHERE id = (SELECT v FROM _d43_ids WHERE k = 'ep_a')$$,
    '42501', NULL,
    '6. Admin não pode executar UPDATE direto em event_passengers'
);
SELECT throws_ok(
    $$DELETE FROM public.event_passengers WHERE id = (SELECT v FROM _d43_ids WHERE k = 'ep_a')$$,
    '42501', NULL,
    '7. Admin não pode executar DELETE direto em event_passengers'
);

-- Perfil 2: Coordenador
SELECT pg_temp._d43_set_jwt((SELECT v FROM _d43_ids WHERE k = 'coord_a'), 'd43-coord-a@example.test');
SELECT throws_ok(
    $$INSERT INTO public.event_passengers (event_id, person_id, full_name_snapshot, category) VALUES ((SELECT v FROM _d43_ids WHERE k = 'ev_a'), (SELECT v FROM _d43_ids WHERE k = 'person_same_cong'), 'Hack Coord', 'ADULT')$$,
    '42501', NULL,
    '8. Coordenador não pode executar INSERT direto em event_passengers'
);
SELECT throws_ok(
    $$UPDATE public.event_passengers SET full_name_snapshot = 'Hack Coord' WHERE id = (SELECT v FROM _d43_ids WHERE k = 'ep_a')$$,
    '42501', NULL,
    '9. Coordenador não pode executar UPDATE direto em event_passengers'
);
SELECT throws_ok(
    $$DELETE FROM public.event_passengers WHERE id = (SELECT v FROM _d43_ids WHERE k = 'ep_a')$$,
    '42501', NULL,
    '10. Coordenador não pode executar DELETE direto em event_passengers'
);

-- Perfil 3: Ajudante com register_passages
SELECT pg_temp._d43_set_jwt((SELECT v FROM _d43_ids WHERE k = 'helper_reg'), 'd43-hreg@example.test');
SELECT throws_ok(
    $$INSERT INTO public.event_passengers (event_id, person_id, full_name_snapshot, category) VALUES ((SELECT v FROM _d43_ids WHERE k = 'ev_a'), (SELECT v FROM _d43_ids WHERE k = 'person_same_cong'), 'Hack HReg', 'ADULT')$$,
    '42501', NULL,
    '11. Ajudante com register_passages não pode executar INSERT direto em event_passengers'
);
SELECT throws_ok(
    $$UPDATE public.event_passengers SET full_name_snapshot = 'Hack HReg' WHERE id = (SELECT v FROM _d43_ids WHERE k = 'ep_a')$$,
    '42501', NULL,
    '12. Ajudante com register_passages não pode executar UPDATE direto em event_passengers'
);
SELECT throws_ok(
    $$DELETE FROM public.event_passengers WHERE id = (SELECT v FROM _d43_ids WHERE k = 'ep_a')$$,
    '42501', NULL,
    '13. Ajudante com register_passages não pode executar DELETE direto em event_passengers'
);

-- Perfil 4: Ajudante com edit_passages
SELECT pg_temp._d43_set_jwt((SELECT v FROM _d43_ids WHERE k = 'helper_edit'), 'd43-hedit@example.test');
SELECT throws_ok(
    $$INSERT INTO public.event_passengers (event_id, person_id, full_name_snapshot, category) VALUES ((SELECT v FROM _d43_ids WHERE k = 'ev_a'), (SELECT v FROM _d43_ids WHERE k = 'person_same_cong'), 'Hack HEdit', 'ADULT')$$,
    '42501', NULL,
    '14. Ajudante com edit_passages não pode executar INSERT direto em event_passengers'
);
SELECT throws_ok(
    $$UPDATE public.event_passengers SET full_name_snapshot = 'Hack HEdit' WHERE id = (SELECT v FROM _d43_ids WHERE k = 'ep_a')$$,
    '42501', NULL,
    '15. Ajudante com edit_passages não pode executar UPDATE direto em event_passengers'
);
SELECT throws_ok(
    $$DELETE FROM public.event_passengers WHERE id = (SELECT v FROM _d43_ids WHERE k = 'ep_a')$$,
    '42501', NULL,
    '16. Ajudante com edit_passages não pode executar DELETE direto em event_passengers'
);

-- Perfil 5: Capitão
SELECT pg_temp._d43_set_jwt((SELECT v FROM _d43_ids WHERE k = 'captain_a'), 'd43-cap-a@example.test');
SELECT throws_ok(
    $$INSERT INTO public.event_passengers (event_id, person_id, full_name_snapshot, category) VALUES ((SELECT v FROM _d43_ids WHERE k = 'ev_a'), (SELECT v FROM _d43_ids WHERE k = 'person_same_cong'), 'Hack Cap', 'ADULT')$$,
    '42501', NULL,
    '17. Capitão não pode executar INSERT direto em event_passengers'
);
SELECT throws_ok(
    $$UPDATE public.event_passengers SET full_name_snapshot = 'Hack Cap' WHERE id = (SELECT v FROM _d43_ids WHERE k = 'ep_a')$$,
    '42501', NULL,
    '18. Capitão não pode executar UPDATE direto em event_passengers'
);
SELECT throws_ok(
    $$DELETE FROM public.event_passengers WHERE id = (SELECT v FROM _d43_ids WHERE k = 'ep_a')$$,
    '42501', NULL,
    '19. Capitão não pode executar DELETE direto em event_passengers'
);

-- Perfil 6: Usuário básico
SELECT pg_temp._d43_set_jwt((SELECT v FROM _d43_ids WHERE k = 'basic_a'), 'd43-basic-a@example.test');
SELECT throws_ok(
    $$INSERT INTO public.event_passengers (event_id, person_id, full_name_snapshot, category) VALUES ((SELECT v FROM _d43_ids WHERE k = 'ev_a'), (SELECT v FROM _d43_ids WHERE k = 'person_same_cong'), 'Hack Basic', 'ADULT')$$,
    '42501', NULL,
    '20. Usuário básico não pode executar INSERT direto em event_passengers'
);
SELECT throws_ok(
    $$UPDATE public.event_passengers SET full_name_snapshot = 'Hack Basic' WHERE id = (SELECT v FROM _d43_ids WHERE k = 'ep_a')$$,
    '42501', NULL,
    '21. Usuário básico não pode executar UPDATE direto em event_passengers'
);
SELECT throws_ok(
    $$DELETE FROM public.event_passengers WHERE id = (SELECT v FROM _d43_ids WHERE k = 'ep_a')$$,
    '42501', NULL,
    '22. Usuário básico não pode executar DELETE direto em event_passengers'
);

-- =====================================================================
-- B. Escrita direta bloqueada em public.people
-- =====================================================================

-- Administrador
SELECT pg_temp._d43_set_jwt((SELECT v FROM _d43_ids WHERE k = 'admin_a'), 'd43-admin-a@example.test');
SELECT throws_ok(
    $$INSERT INTO public.people (congregation_id, full_name) VALUES ((SELECT v FROM _d43_ids WHERE k = 'cong_a'), 'Hack People Admin')$$,
    '42501', NULL,
    '23. Admin não pode executar INSERT direto em people'
);
SELECT throws_ok(
    $$UPDATE public.people SET full_name = 'Hack People Admin' WHERE id = (SELECT v FROM _d43_ids WHERE k = 'person_orphan')$$,
    '42501', NULL,
    '24. Admin não pode executar UPDATE direto em people'
);
SELECT throws_ok(
    $$DELETE FROM public.people WHERE id = (SELECT v FROM _d43_ids WHERE k = 'person_orphan')$$,
    '42501', NULL,
    '25. Admin não pode executar DELETE direto em people'
);

-- Coordenador
SELECT pg_temp._d43_set_jwt((SELECT v FROM _d43_ids WHERE k = 'coord_a'), 'd43-coord-a@example.test');
SELECT throws_ok(
    $$INSERT INTO public.people (congregation_id, full_name) VALUES ((SELECT v FROM _d43_ids WHERE k = 'cong_a'), 'Hack People Coord')$$,
    '42501', NULL,
    '26. Coordenador não pode executar INSERT direto em people'
);
SELECT throws_ok(
    $$UPDATE public.people SET full_name = 'Hack People Coord' WHERE id = (SELECT v FROM _d43_ids WHERE k = 'person_orphan')$$,
    '42501', NULL,
    '27. Coordenador não pode executar UPDATE direto em people'
);
SELECT throws_ok(
    $$DELETE FROM public.people WHERE id = (SELECT v FROM _d43_ids WHERE k = 'person_orphan')$$,
    '42501', NULL,
    '28. Coordenador não pode executar DELETE direto em people'
);

-- Ajudante com register_passages
SELECT pg_temp._d43_set_jwt((SELECT v FROM _d43_ids WHERE k = 'helper_reg'), 'd43-hreg@example.test');
SELECT throws_ok(
    $$INSERT INTO public.people (congregation_id, full_name) VALUES ((SELECT v FROM _d43_ids WHERE k = 'cong_a'), 'Hack People HReg')$$,
    '42501', NULL,
    '29. Ajudante com register_passages não pode executar INSERT direto em people'
);
SELECT throws_ok(
    $$UPDATE public.people SET full_name = 'Hack People HReg' WHERE id = (SELECT v FROM _d43_ids WHERE k = 'person_orphan')$$,
    '42501', NULL,
    '30. Ajudante com register_passages não pode executar UPDATE direto em people'
);
SELECT throws_ok(
    $$DELETE FROM public.people WHERE id = (SELECT v FROM _d43_ids WHERE k = 'person_orphan')$$,
    '42501', NULL,
    '31. Ajudante com register_passages não pode executar DELETE direto em people'
);

-- Usuário básico
SELECT pg_temp._d43_set_jwt((SELECT v FROM _d43_ids WHERE k = 'basic_a'), 'd43-basic-a@example.test');
SELECT throws_ok(
    $$INSERT INTO public.people (congregation_id, full_name) VALUES ((SELECT v FROM _d43_ids WHERE k = 'cong_a'), 'Hack People Basic')$$,
    '42501', NULL,
    '32. Usuário básico não pode executar INSERT direto em people'
);
SELECT throws_ok(
    $$UPDATE public.people SET full_name = 'Hack People Basic' WHERE id = (SELECT v FROM _d43_ids WHERE k = 'person_orphan')$$,
    '42501', NULL,
    '33. Usuário básico não pode executar UPDATE direto em people'
);
SELECT throws_ok(
    $$DELETE FROM public.people WHERE id = (SELECT v FROM _d43_ids WHERE k = 'person_orphan')$$,
    '42501', NULL,
    '34. Usuário básico não pode executar DELETE direto em people'
);

-- =====================================================================
-- C. SELECT preservado e isolamento entre congregações
-- =====================================================================

SELECT pg_temp._d43_set_jwt((SELECT v FROM _d43_ids WHERE k = 'admin_a'), 'd43-admin-a@example.test');
SELECT ok(
    (SELECT count(*) FROM public.event_passengers WHERE event_id = (SELECT v FROM _d43_ids WHERE k = 'ev_a')) >= 2,
    '35. Admin A mantém SELECT autorizado em event_passengers do evento A'
);
SELECT ok(
    (SELECT count(*) FROM public.people WHERE congregation_id = (SELECT v FROM _d43_ids WHERE k = 'cong_a')) >= 7,
    '36. Admin A mantém SELECT autorizado em people da congregação A'
);

SELECT pg_temp._d43_set_jwt((SELECT v FROM _d43_ids WHERE k = 'coord_a'), 'd43-coord-a@example.test');
SELECT ok(
    (SELECT count(*) FROM public.event_passengers WHERE event_id = (SELECT v FROM _d43_ids WHERE k = 'ev_a')) >= 2
    AND (SELECT count(*) FROM public.people WHERE congregation_id = (SELECT v FROM _d43_ids WHERE k = 'cong_a')) >= 1,
    '37. Coordenador A mantém SELECT autorizado em event_passengers e people da congregação A'
);

SELECT pg_temp._d43_set_jwt((SELECT v FROM _d43_ids WHERE k = 'admin_b'), 'd43-admin-b@example.test');
SELECT is(
    (SELECT count(*)::INTEGER FROM public.event_passengers WHERE event_id = (SELECT v FROM _d43_ids WHERE k = 'ev_a')),
    0,
    '38. Admin B não visualiza event_passengers do evento A (isolamento cross-tenant)'
);
SELECT is(
    (SELECT count(*)::INTEGER FROM public.people WHERE congregation_id = (SELECT v FROM _d43_ids WHERE k = 'cong_a')),
    0,
    '39. Admin B não visualiza people da congregação A (isolamento cross-tenant)'
);

-- =====================================================================
-- D. Integridade de public.event_passengers (constraint e trigger)
-- =====================================================================

RESET ROLE;

SELECT throws_ok(
    $$UPDATE public.event_passengers SET responsible_passenger_id = id WHERE id = (SELECT v FROM _d43_ids WHERE k = 'ep_a')$$,
    '23514', NULL,
    '40. Autorresponsabilidade em event_passengers é bloqueada por constraint'
);

SELECT throws_ok(
    $$INSERT INTO public.event_passengers (event_id, person_id, full_name_snapshot, category) VALUES ((SELECT v FROM _d43_ids WHERE k = 'ev_a'), (SELECT v FROM _d43_ids WHERE k = 'person_b'), 'Cross Cong', 'ADULT')$$,
    '23514',
    'PERSON_CONGREGATION_MISMATCH: Person does not belong to the event congregation.',
    '41. INSERT em event_passengers com pessoa de outra congregação é rejeitado'
);

SELECT lives_ok(
    $$INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, category) VALUES ('d4360000-0000-4000-8000-000000000099'::UUID, (SELECT v FROM _d43_ids WHERE k = 'ev_a'), (SELECT v FROM _d43_ids WHERE k = 'person_same_cong'), 'Mesma Cong OK', 'ADULT')$$,
    '42. INSERT em event_passengers com pessoa da mesma congregação é aceito'
);

SELECT throws_ok(
    $$UPDATE public.event_passengers SET event_id = (SELECT v FROM _d43_ids WHERE k = 'ev_b') WHERE id = 'd4360000-0000-4000-8000-000000000099'::UUID$$,
    '23514',
    'PERSON_CONGREGATION_MISMATCH: Person does not belong to the event congregation.',
    '43. UPDATE alterando event_id para evento de outra congregação é rejeitado'
);

SELECT throws_ok(
    $$UPDATE public.event_passengers SET person_id = (SELECT v FROM _d43_ids WHERE k = 'person_b') WHERE id = 'd4360000-0000-4000-8000-000000000099'::UUID$$,
    '23514',
    'PERSON_CONGREGATION_MISMATCH: Person does not belong to the event congregation.',
    '44. UPDATE alterando person_id para pessoa de outra congregação é rejeitado'
);

SELECT throws_ok(
    $$INSERT INTO public.event_passengers (event_id, person_id, full_name_snapshot, category) VALUES ('d43fffff-ffff-4fff-8fff-ffffffffffff'::UUID, (SELECT v FROM _d43_ids WHERE k = 'person_orphan'), 'Evento Inexistente', 'ADULT')$$,
    '23503',
    'EVENT_NOT_FOUND: Event does not exist for passenger.',
    '45. INSERT em event_passengers com evento inexistente é rejeitado pelo trigger'
);

-- Remove registro auxiliar criado no teste 42 para manter fixture limpa
DELETE FROM public.event_passengers WHERE id = 'd4360000-0000-4000-8000-000000000099'::UUID;

-- =====================================================================
-- E. Proteção BEFORE DELETE em public.people (sem zerar referências)
-- =====================================================================

SELECT throws_ok(
    $$DELETE FROM public.people WHERE id = (SELECT v FROM _d43_ids WHERE k = 'person_pax')$$,
    '23503',
    'PERSON_IN_USE: Cannot delete person referenced as event passenger.',
    '46. DELETE em people bloqueado quando referenciada como passageiro (event_passengers.person_id)'
);

SELECT throws_ok(
    $$DELETE FROM public.people WHERE id = (SELECT v FROM _d43_ids WHERE k = 'person_resp_only')$$,
    '23503',
    'PERSON_IN_USE: Cannot delete person referenced as passenger responsible.',
    '47. DELETE em people bloqueado quando referenciada como responsável (event_passengers.responsible_person_id)'
);

SELECT throws_ok(
    $$DELETE FROM public.people WHERE id = (SELECT v FROM _d43_ids WHERE k = 'person_buyer_only')$$,
    '23503',
    'PERSON_IN_USE: Cannot delete person referenced as passage buyer.',
    '48. DELETE em people bloqueado quando referenciada como comprador (passages.buyer_person_id)'
);

SELECT throws_ok(
    $$DELETE FROM public.people WHERE id = (SELECT v FROM _d43_ids WHERE k = 'person_cap_only')$$,
    '23503',
    'PERSON_IN_USE: Cannot delete person referenced as vehicle captain.',
    '49. DELETE em people bloqueado quando referenciada como capitão (vehicles.operational_captain_person_id)'
);

SELECT throws_ok(
    $$DELETE FROM public.people WHERE id = (SELECT v FROM _d43_ids WHERE k = 'person_hlp_only')$$,
    '23503',
    'PERSON_IN_USE: Cannot delete person referenced as vehicle helper.',
    '50. DELETE em people bloqueado quando referenciada como ajudante (vehicles.operational_helper_person_id)'
);

SELECT throws_ok(
    $$DELETE FROM public.people WHERE id = (SELECT v FROM _d43_ids WHERE k = 'person_staff_only')$$,
    '23503',
    'PERSON_IN_USE: Cannot delete person referenced in event staff.',
    '51. DELETE em people bloqueado quando referenciada em event_staff.person_id'
);

SELECT ok(
    EXISTS (
        SELECT 1 FROM public.event_passengers
        WHERE id = (SELECT v FROM _d43_ids WHERE k = 'ep_a')
          AND person_id = (SELECT v FROM _d43_ids WHERE k = 'person_pax')
    )
    AND EXISTS (
        SELECT 1 FROM public.event_passengers
        WHERE id = (SELECT v FROM _d43_ids WHERE k = 'ep_with_resp')
          AND responsible_person_id = (SELECT v FROM _d43_ids WHERE k = 'person_resp_only')
    )
    AND EXISTS (
        SELECT 1 FROM public.passages
        WHERE id = (SELECT v FROM _d43_ids WHERE k = 'pass_ref')
          AND buyer_person_id = (SELECT v FROM _d43_ids WHERE k = 'person_buyer_only')
    )
    AND EXISTS (
        SELECT 1 FROM public.vehicles
        WHERE id = (SELECT v FROM _d43_ids WHERE k = 'veh_a')
          AND operational_captain_person_id = (SELECT v FROM _d43_ids WHERE k = 'person_cap_only')
          AND operational_helper_person_id = (SELECT v FROM _d43_ids WHERE k = 'person_hlp_only')
    )
    AND EXISTS (
        SELECT 1 FROM public.event_staff
        WHERE id = (SELECT v FROM _d43_ids WHERE k = 'staff_ref')
          AND person_id = (SELECT v FROM _d43_ids WHERE k = 'person_staff_only')
    ),
    '52. Tentativas bloqueadas de DELETE em people não provocaram apagamento silencioso de nenhuma referência'
);

SELECT lives_ok(
    $$DELETE FROM public.people WHERE id = (SELECT v FROM _d43_ids WHERE k = 'person_orphan')$$,
    '53. Pessoa sem referências operacionais pode ser excluída normalmente'
);

-- =====================================================================
-- F. Regressão das 7 RPCs SECURITY DEFINER sob role authenticated
-- =====================================================================

SET LOCAL ROLE authenticated;
SELECT pg_temp._d43_set_jwt((SELECT v FROM _d43_ids WHERE k = 'admin_a'), 'd43-admin-a@example.test');

-- 54. create_passage_group
SELECT lives_ok(
    $$
    DO $rpc$
    DECLARE
        v_res JSONB;
        v_pass_id UUID;
        v_ep1 UUID;
        v_ep2 UUID;
        v_person1 UUID;
        v_person2 UUID;
    BEGIN
        v_res := public.create_passage_group(
            (SELECT v FROM _d43_ids WHERE k = 'ev_a'),
            'Comprador RPC D43',
            0,
            'PIX'::public.payment_method,
            jsonb_build_array(
                jsonb_build_object(
                    'id', 'draft_1',
                    'name', 'Adulto Um RPC D43',
                    'category', 'ADULT',
                    'document_type', 'CPF',
                    'document_number', '101.101.101-01',
                    'day_ids', jsonb_build_array(
                        (SELECT v::TEXT FROM _d43_ids WHERE k = 'day_a1'),
                        (SELECT v::TEXT FROM _d43_ids WHERE k = 'day_a2')
                    )
                ),
                jsonb_build_object(
                    'id', 'draft_2',
                    'name', 'Adulto Dois RPC D43',
                    'category', 'ADULT',
                    'document_type', 'RG',
                    'document_number', '20.202.202-2',
                    'day_ids', jsonb_build_array(
                        (SELECT v::TEXT FROM _d43_ids WHERE k = 'day_a1')
                    )
                )
            )
        );

        v_pass_id := (v_res ->> 'passage_id')::UUID;
        SELECT ep.id, ep.person_id INTO v_ep1, v_person1
          FROM public.event_passengers ep
         WHERE ep.event_id = (SELECT v FROM _d43_ids WHERE k = 'ev_a')
           AND ep.full_name_snapshot = 'Adulto Um RPC D43';
        SELECT ep.id, ep.person_id INTO v_ep2, v_person2
          FROM public.event_passengers ep
         WHERE ep.event_id = (SELECT v FROM _d43_ids WHERE k = 'ev_a')
           AND ep.full_name_snapshot = 'Adulto Dois RPC D43';

        IF v_pass_id IS NULL OR v_ep1 IS NULL OR v_ep2 IS NULL THEN
            RAISE EXCEPTION 'CREATE_PASSAGE_GROUP_INCOMPLETE';
        END IF;

        INSERT INTO _d43_ids (k, v) VALUES
            ('rpc_pass', v_pass_id),
            ('rpc_ep1', v_ep1),
            ('rpc_ep2', v_ep2),
            ('rpc_person1', v_person1),
            ('rpc_person2', v_person2);
    END;
    $rpc$;
    $$,
    '54. create_passage_group continua funcionando via authenticated com escrita direta revogada'
);

-- 55. update_passage_group
SELECT lives_ok(
    $$
    SELECT public.update_passage_group(
        (SELECT v FROM _d43_ids WHERE k = 'rpc_pass'),
        (SELECT v FROM _d43_ids WHERE k = 'ev_a'),
        'Comprador RPC D43 Editado',
        'PIX'::public.payment_method,
        jsonb_build_array(
            jsonb_build_object(
                'id', (SELECT v::TEXT FROM _d43_ids WHERE k = 'rpc_ep1'),
                'name', 'Adulto Um RPC D43 Editado',
                'category', 'ADULT',
                'document_type', 'CPF',
                'document_number', '101.101.101-01',
                'day_ids', jsonb_build_array(
                    (SELECT v::TEXT FROM _d43_ids WHERE k = 'day_a1'),
                    (SELECT v::TEXT FROM _d43_ids WHERE k = 'day_a2')
                )
            ),
            jsonb_build_object(
                'id', (SELECT v::TEXT FROM _d43_ids WHERE k = 'rpc_ep2'),
                'name', 'Adulto Dois RPC D43',
                'category', 'ADULT',
                'document_type', 'RG',
                'document_number', '20.202.202-2',
                'day_ids', jsonb_build_array(
                    (SELECT v::TEXT FROM _d43_ids WHERE k = 'day_a1')
                )
            )
        )
    )
    $$,
    '55. update_passage_group continua funcionando via authenticated com escrita direta revogada'
);

-- 56. add_colo_passenger
SELECT lives_ok(
    $$
    DO $rpc$
    DECLARE
        v_res JSONB;
        v_colo_id UUID;
    BEGIN
        v_res := public.add_colo_passenger(
            (SELECT v FROM _d43_ids WHERE k = 'rpc_pass'),
            'Bebe Colo RPC D43',
            'CERTIDAO',
            'CERT-D43-1',
            DATE '2024-06-01',
            (SELECT v FROM _d43_ids WHERE k = 'rpc_ep1'),
            ARRAY[(SELECT v FROM _d43_ids WHERE k = 'day_a1')]
        );
        v_colo_id := (v_res ->> 'event_passenger_id')::UUID;
        IF v_colo_id IS NULL THEN
            RAISE EXCEPTION 'ADD_COLO_INCOMPLETE: %', v_res;
        END IF;
        INSERT INTO _d43_ids (k, v) VALUES ('rpc_colo', v_colo_id);
    END;
    $rpc$;
    $$,
    '56. add_colo_passenger continua funcionando via authenticated com escrita direta revogada'
);

-- 57. replace_passenger_days
SELECT lives_ok(
    $$
    SELECT public.replace_passenger_days(
        (SELECT v FROM _d43_ids WHERE k = 'rpc_ep2'),
        ARRAY[
            (SELECT v FROM _d43_ids WHERE k = 'day_a1'),
            (SELECT v FROM _d43_ids WHERE k = 'day_a2')
        ]
    )
    $$,
    '57. replace_passenger_days continua funcionando via authenticated com escrita direta revogada'
);

-- 58. assign_vehicle_staff
SELECT lives_ok(
    $$
    SELECT public.assign_vehicle_staff(
        (SELECT v FROM _d43_ids WHERE k = 'ev_a'),
        (SELECT v FROM _d43_ids WHERE k = 'veh_a'),
        NULL,
        NULL,
        (SELECT v FROM _d43_ids WHERE k = 'rpc_person1'),
        (SELECT v FROM _d43_ids WHERE k = 'rpc_person2')
    )
    $$,
    '58. assign_vehicle_staff continua funcionando via authenticated com escrita direta revogada'
);

-- 59. remove_passenger_from_passage
SELECT lives_ok(
    $$
    SELECT public.remove_passenger_from_passage(
        (SELECT v FROM _d43_ids WHERE k = 'rpc_pass'),
        (SELECT v FROM _d43_ids WHERE k = 'rpc_colo')
    )
    $$,
    '59. remove_passenger_from_passage continua funcionando via authenticated com escrita direta revogada'
);

-- 60. delete_passage (cria passagem auxiliar sem equipe de veículo e exclui)
SELECT lives_ok(
    $$
    DO $rpc$
    DECLARE
        v_res JSONB;
        v_del_pass_id UUID;
    BEGIN
        v_res := public.create_passage_group(
            (SELECT v FROM _d43_ids WHERE k = 'ev_a'),
            'Comprador Exclusao D43',
            0,
            'PIX'::public.payment_method,
            jsonb_build_array(
                jsonb_build_object(
                    'id', 'draft_del',
                    'name', 'Passageiro Exclusao D43',
                    'category', 'ADULT',
                    'document_type', 'CPF',
                    'document_number', '303.303.303-03',
                    'day_ids', jsonb_build_array(
                        (SELECT v::TEXT FROM _d43_ids WHERE k = 'day_a1')
                    )
                )
            )
        );
        v_del_pass_id := (v_res ->> 'passage_id')::UUID;
        PERFORM public.delete_passage(v_del_pass_id);
    END;
    $rpc$;
    $$,
    '60. delete_passage continua funcionando via authenticated com escrita direta revogada'
);

SELECT * FROM finish();
ROLLBACK;
