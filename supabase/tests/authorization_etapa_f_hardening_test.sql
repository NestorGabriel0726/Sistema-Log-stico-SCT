-- Etapa F: direção ≠ operação; perform_checkin sempre perform_checkin.
-- Executar após migrations A–F em ambiente local isolado.
-- NÃO executar contra projeto remoto de produção.

BEGIN;

SELECT plan(6);

SELECT is(
    (
        SELECT
            (
                prosrc LIKE '%perform_checkin%'
                OR (
                    prosrc LIKE '%set_checkin_outcome%'
                    AND EXISTS (
                        SELECT 1 FROM pg_proc p2
                        WHERE p2.proname = 'set_checkin_outcome'
                          AND p2.prosrc LIKE '%perform_checkin%'
                          AND p2.prosrc NOT LIKE '%IF p_trip_direction = ''RETURN'' THEN%v_operation := ''perform_checkout''%'
                    )
                )
            )
            AND prosrc NOT LIKE '%IF p_trip_direction = ''RETURN'' THEN%v_operation := ''perform_checkout''%'
        FROM pg_proc
        WHERE proname = 'perform_checkin'
        LIMIT 1
    ),
    true,
    'perform_checkin não mapeia RETURN → perform_checkout'
);

SELECT is(
    (SELECT prosrc LIKE '%perform_checkout%'
     FROM pg_proc WHERE proname = 'revert_checkin' LIMIT 1),
    true,
    'revert_checkin exige perform_checkout'
);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'can_operate_vehicle_check'),
    'can_operate_vehicle_check permanece disponível'
);

SELECT ok(
    EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'access_assignment_vehicles'),
    'access_assignment_vehicles preservada'
);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'has_entered_access_assignment_model')
    OR EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'has_active_access_assignments'),
    'marcador anti-fallback (has_entered_access_assignment_model / legado 130000)'
);

SELECT is(
    (
        SELECT COALESCE(
            (SELECT prosrc LIKE '%has_entered_access_assignment_model%'
             FROM pg_proc WHERE proname = 'has_event_permission' LIMIT 1),
            (SELECT prosrc LIKE '%has_active_access_assignments%'
             FROM pg_proc WHERE proname = 'has_event_permission' LIMIT 1),
            false
        )
    ),
    true,
    'has_event_permission bloqueia fallback event_staff após ingresso no modelo novo'
);

SELECT * FROM finish();
ROLLBACK;
