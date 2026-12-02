-- Etapa F — durabilidade do marcador (definição + predicado).
-- NÃO executar em remoto de produção.
-- PostgreSQL local + pgTAP quando disponível.

BEGIN;
SELECT plan(8);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'has_entered_access_assignment_model'),
    'has_entered_access_assignment_model existe'
);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'trg_preserve_access_assignment_history'),
    'trigger function de preservação de histórico existe'
);

SELECT ok(
    EXISTS (
        SELECT 1 FROM pg_trigger
        WHERE tgname = 'trg_preserve_access_assignment_history'
    ),
    'trigger BEFORE DELETE em access_assignments instalado'
);

SELECT is(
    (
        SELECT position('revoked_at IS NULL' IN prosrc) = 0
        FROM pg_proc
        WHERE proname = 'has_entered_access_assignment_model'
        LIMIT 1
    ),
    true,
    'marcador não filtra revoked_at'
);

SELECT ok(
    (
        SELECT prosrc LIKE '%has_entered_access_assignment_model%'
        FROM pg_proc WHERE proname = 'is_event_coordinator' LIMIT 1
    ),
    'is_event_coordinator usa marcador de ingresso'
);

SELECT ok(
    (
        SELECT prosrc LIKE '%has_entered_access_assignment_model%'
        FROM pg_proc WHERE proname = 'is_event_member' LIMIT 1
    ),
    'is_event_member usa marcador de ingresso'
);

SELECT ok(
    (
        SELECT prosrc LIKE '%has_entered_access_assignment_model%'
        FROM pg_proc WHERE proname = 'has_event_permission' LIMIT 1
    ),
    'has_event_permission usa marcador de ingresso'
);

SELECT ok(
    (
        SELECT prosrc LIKE '%revoked_at IS NULL%'
        FROM pg_proc WHERE proname = 'has_active_access_assignments' LIMIT 1
    ),
    'has_active_access_assignments continua filtrando ativos'
);

-- Procedimento manual com fixtures:
-- 1) assign + revoke última → has_entered true; is_event_coordinator false se só staff legado
-- 2) DELETE FROM access_assignments WHERE id=... → ACCESS_ASSIGNMENT_HARD_DELETE_FORBIDDEN
-- 3) SET LOCAL sct.allow_assignment_hard_delete='on'; DELETE ... → permitido (purge)
-- 4) set_access_assignment_vehicles([]) não remove linha pai
-- 5) AA só em cong_b não altera has_entered(cong_a)

SELECT * FROM finish();
ROLLBACK;
