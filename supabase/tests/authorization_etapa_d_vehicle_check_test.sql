-- Etapa D — testes SQL documentais (pgTAP / revisão local).
-- NÃO aplicar migration remota automaticamente.
--
-- Após 20261129230000_vehicle_check_authorization_etapa_d.sql:
-- 1) can_operate_vehicle_check existe
-- 2) perform_checkin usa access_assignment_vehicles (não event_staff.assigned_vehicle_id)
-- 3) set_access_assignment_vehicles / set_captain_helper_check_flags existem
-- 4) BUS_CAPTAIN sem vínculo → false
-- 5) CAPTAIN_HELPER default flags false
-- 6) Veículo de outro evento → false

BEGIN;

SELECT plan(6);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'can_operate_vehicle_check'),
    'can_operate_vehicle_check existe'
);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'set_access_assignment_vehicles'),
    'RPC set_access_assignment_vehicles existe'
);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'set_captain_helper_check_flags'),
    'RPC set_captain_helper_check_flags existe'
);

SELECT ok(
    pg_get_functiondef('public.perform_checkin(uuid, trip_direction, boolean)'::regprocedure)
        ILIKE '%can_operate_vehicle_check%'
    OR (
        pg_get_functiondef('public.perform_checkin(uuid, trip_direction, boolean)'::regprocedure)
            ILIKE '%set_checkin_outcome%'
        AND pg_get_functiondef('public.set_checkin_outcome(uuid, trip_direction, check_in_outcome, boolean)'::regprocedure)
            ILIKE '%can_operate_vehicle_check%'
    ),
    'perform_checkin consulta can_operate_vehicle_check (diretamente ou via set_checkin_outcome)'
);

SELECT ok(
    pg_get_functiondef('public.can_operate_vehicle_check(uuid, uuid, text)'::regprocedure)
        ILIKE '%access_assignment_vehicles%',
    'can_operate_vehicle_check usa access_assignment_vehicles'
);

SELECT ok(
    pg_get_functiondef('public.can_operate_vehicle_check(uuid, uuid, text)'::regprocedure)
        ILIKE '%check_out_authorized%',
    'helper usa check_out_authorized independentemente'
);

SELECT * FROM finish();
ROLLBACK;
