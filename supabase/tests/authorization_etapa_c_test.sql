-- Etapa C — testes SQL documentais (executar em ambiente local/CI com pgTAP
-- ou revisão manual). NÃO aplicar migration remota automaticamente.
--
-- Cobertura esperada após 20261129200000_authorization_etapa_c.sql:
-- 1) is_environment_admin => has_event_permission true sem event_staff
-- 2) access_assignments ALL_EVENTS cobre evento criado depois
-- 3) COORDINATOR_HELPER: view_financial_data true com permissions vazias
-- 4) COORDINATOR_HELPER: manage_payments false sem grant explícito legado
-- 5) BUS_CAPTAIN: perform_checkin false via has_event_permission;
--    is_assigned_captain true só com access_assignment_vehicles
-- 6) assign_vehicle_staff NÃO insere event_staff
-- 7) create_invitation / accept_invitation => LEGACY_INVITATION_DISABLED
-- 8) assign_event_access: CANNOT_ASSIGN_SELF
-- 9) prevent_membership_privilege_escalation: CANNOT_MODIFY_OWN_MEMBERSHIP

BEGIN;

SELECT plan(9);

-- Placeholder assertions quando pgTAP estiver disponível no CI.
-- Em revisão local, validar manualmente as funções listadas no cabeçalho.

SELECT ok(
    EXISTS (
        SELECT 1 FROM pg_proc
        WHERE proname = 'assign_event_access'
    ),
    'RPC assign_event_access existe'
);

SELECT ok(
    EXISTS (
        SELECT 1 FROM pg_proc
        WHERE proname = 'assignment_covers_event'
    ),
    'Helper assignment_covers_event existe'
);

SELECT ok(
    EXISTS (
        SELECT 1 FROM information_schema.tables
        WHERE table_schema = 'public' AND table_name = 'access_assignments'
    ),
    'Tabela access_assignments existe'
);

SELECT ok(
    EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_name = 'vehicles'
          AND column_name = 'operational_captain_person_id'
    ),
    'Coluna operacional de capitão no veículo'
);

SELECT ok(
    EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_name = 'vehicles'
          AND column_name = 'operational_helper_person_id'
    ),
    'Coluna operacional de ajudante no veículo'
);

SELECT ok(
    pg_get_functiondef('public.has_event_permission(uuid, text)'::regprocedure)
        ILIKE '%COORDINATOR_HELPER%',
    'has_event_permission contempla COORDINATOR_HELPER'
);

SELECT ok(
    pg_get_functiondef('public.create_invitation(text, uuid, uuid, invitation_role, uuid, integer)'::regprocedure)
        ILIKE '%LEGACY_INVITATION_DISABLED%',
    'create_invitation legado desabilitado'
);

SELECT ok(
    pg_get_functiondef('public.accept_invitation(uuid)'::regprocedure)
        ILIKE '%LEGACY_INVITATION_DISABLED%',
    'accept_invitation legado desabilitado'
);

SELECT ok(
    pg_get_functiondef('public.assign_vehicle_staff(uuid, uuid, uuid, uuid, uuid, uuid)'::regprocedure)
        ILIKE '%event_staff_created%',
    'assign_vehicle_staff reporta event_staff_created'
);

SELECT * FROM finish();
ROLLBACK;
