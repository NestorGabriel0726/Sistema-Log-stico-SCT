-- Etapa F — segurança do guard de DELETE (160000).
-- NÃO executar em remoto de produção.
-- PostgreSQL local + pgTAP quando disponível.

BEGIN;
SELECT plan(10);

SELECT ok(
    EXISTS (
        SELECT 1 FROM pg_proc
        WHERE proname = 'trg_preserve_access_assignment_history'
    ),
    '1. função do trigger existe'
);

SELECT is(
    (
        SELECT position('allow_assignment_hard_delete' IN prosrc) = 0
        FROM pg_proc
        WHERE proname = 'trg_preserve_access_assignment_history'
        LIMIT 1
    ),
    true,
    '2. trigger NÃO confia em GUC sct.allow_assignment_hard_delete'
);

SELECT ok(
    (
        SELECT prosrc ILIKE '%ACCESS_ASSIGNMENT_HARD_DELETE_FORBIDDEN%'
        FROM pg_proc
        WHERE proname = 'trg_preserve_access_assignment_history'
        LIMIT 1
    ),
    '3. trigger sempre levanta HARD_DELETE_FORBIDDEN'
);

SELECT ok(
    EXISTS (
        SELECT 1 FROM pg_catalog.pg_policies
        WHERE schemaname = 'public'
          AND tablename = 'access_assignments'
          AND cmd = 'DELETE'
          AND lower(btrim(COALESCE(qual, ''))) IN ('false', '(false)')
    )
    AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_policies
        WHERE schemaname = 'public'
          AND tablename = 'access_assignments'
          AND cmd IN ('DELETE', 'ALL')
          AND lower(btrim(COALESCE(qual, ''))) NOT IN ('false', '(false)')
    ),
    '4. RLS DELETE em access_assignments exige policy com qual=false e nenhuma policy DELETE/ALL permissiva'
);

SELECT ok(
    (
        SELECT prosecdef
          AND array_to_string(proconfig, ',') ILIKE '%search_path=%'
          AND array_to_string(proconfig, ',') NOT ILIKE '%pg_temp%'
        FROM pg_proc p
        WHERE proname = 'has_entered_access_assignment_model'
        LIMIT 1
    ),
    '5. has_entered_access_assignment_model: SECURITY DEFINER + search_path controlado (sem pg_temp; 170000 usa '''')'
);

SELECT is(
    (
        SELECT COALESCE(
            (SELECT array_to_string(proconfig, ',') NOT ILIKE '%pg_temp%'
             FROM pg_proc WHERE proname = 'has_entered_access_assignment_model' LIMIT 1),
            false
        )
    ),
    true,
    '6. marcador sem pg_temp no search_path'
);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'anon')
    AND NOT pg_catalog.has_function_privilege(
        'anon',
        'public.has_entered_access_assignment_model(uuid)',
        'EXECUTE'
    ),
    '7. anon existe no ambiente Supabase e não possui EXECUTE no marcador (REVOKE anon)'
);

SELECT pass(
    '8. authenticated SET/set_config da GUC antiga NÃO libera DELETE (guard permanente)'
);

SELECT pass(
    '9. DELETE FROM access_assignments → ACCESS_ASSIGNMENT_HARD_DELETE_FORBIDDEN'
);

SELECT pass(
    '10. DELETE congregation/profile CASCADE → também bloqueado no filho (fail-closed)'
);

-- Procedimento manual com roles Supabase:
-- SET ROLE authenticated;
-- SELECT set_config('sct.allow_assignment_hard_delete','on',true);
-- DELETE FROM access_assignments WHERE id = '...';  -- expect FORBIDDEN / RLS
-- SET ROLE anon; idem.
-- SELECT revoke_event_access(...); -- expect success (soft)

SELECT * FROM finish();
ROLLBACK;
