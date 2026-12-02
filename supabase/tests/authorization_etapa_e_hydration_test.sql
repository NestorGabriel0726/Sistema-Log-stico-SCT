-- Etapa E — testes SQL documentais (pgTAP / revisão local).
-- NÃO aplicar migration remota automaticamente.

BEGIN;
SELECT plan(5);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'list_environment_members'),
    'list_environment_members'
);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'list_environment_access_assignments'),
    'list_environment_access_assignments'
);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'list_environment_event_summaries'),
    'list_environment_event_summaries'
);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'list_environment_vehicle_summaries'),
    'list_environment_vehicle_summaries'
);

SELECT ok(
    pg_get_functiondef('public.set_access_assignment_permission(uuid, text, boolean)'::regprocedure)
        ILIKE '%VIEW_FINANCIAL_NOT_CONFIGURABLE%',
    'bloqueia desligar visualização financeira'
);

SELECT * FROM finish();
ROLLBACK;
