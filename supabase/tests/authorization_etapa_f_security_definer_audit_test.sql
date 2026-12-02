-- Etapa F — auditoria final SECURITY DEFINER / search_path / EXECUTE (170000+180000).
-- NÃO executar em remoto de produção.
-- PostgreSQL local + pgTAP quando disponível.
-- Após 180000: search_path='' nas DEFINER restantes (anti pg_temp).

BEGIN;
SELECT plan(21);

-- A. search_path controlado nos helpers críticos
SELECT ok(
    (
        SELECT prosecdef
          AND array_to_string(proconfig, ',') ILIKE '%search_path=%'
          AND array_to_string(proconfig, ',') NOT ILIKE '%pg_temp%'
        FROM pg_proc
        WHERE proname = 'has_entered_access_assignment_model'
        LIMIT 1
    ),
    '1. marcador: SECURITY DEFINER, search_path set, sem pg_temp'
);

SELECT ok(
    (
        SELECT array_to_string(proconfig, ',') ~ 'search_path=([[:space:]]*)?'''''
            OR array_to_string(proconfig, ',') ILIKE '%search_path=""%'
            OR position('search_path=' IN array_to_string(proconfig, ',')) > 0
        FROM pg_proc
        WHERE proname = 'is_environment_admin'
        LIMIT 1
    ),
    '2. is_environment_admin tem search_path configurado'
);

SELECT ok(
    (
        SELECT prosecdef
          AND array_to_string(proconfig, ',') NOT ILIKE '%pg_temp%'
        FROM pg_proc
        WHERE proname = 'trg_preserve_access_assignment_history'
        LIMIT 1
    ),
    '3. trigger DELETE: DEFINER sem pg_temp'
);

SELECT ok(
    (
        SELECT position('allow_assignment_hard_delete' IN prosrc) = 0
        FROM pg_proc
        WHERE proname = 'trg_preserve_access_assignment_history'
        LIMIT 1
    ),
    '4. trigger NÃO confia em GUC'
);

SELECT ok(
    (
        SELECT prosrc ILIKE '%ACCESS_ASSIGNMENT_HARD_DELETE_FORBIDDEN%'
        FROM pg_proc
        WHERE proname = 'trg_preserve_access_assignment_history'
        LIMIT 1
    ),
    '5. DELETE físico continua permanentemente proibido'
);

-- B. EXECUTE (asserções estritas — sem cláusula permissiva OR true)
SELECT ok(
    NOT has_function_privilege(
        'anon',
        'public.has_entered_access_assignment_model(uuid)',
        'EXECUTE'
    ),
    '6. anon sem EXECUTE no marcador has_entered_access_assignment_model'
);

SELECT ok(
    NOT has_function_privilege(
        'anon',
        'public.assign_event_access(uuid,uuid,public.invitation_role,text,uuid[],jsonb,uuid[],boolean,boolean)',
        'EXECUTE'
    ),
    '7. anon sem EXECUTE em assign_event_access'
);

SELECT ok(
    NOT has_function_privilege(
        'authenticated',
        'public.create_invitation(text,uuid,uuid,public.invitation_role,uuid,integer)',
        'EXECUTE'
    ),
    '8. authenticated sem EXECUTE em create_invitation legado'
);

SELECT ok(
    NOT has_function_privilege(
        'authenticated',
        'public._hash_invitation_token(text)',
        'EXECUTE'
    ),
    '9. authenticated sem EXECUTE em _hash_invitation_token'
);

SELECT ok(
    NOT has_function_privilege(
        'authenticated',
        'public._active_access_roles_for_event(uuid)',
        'EXECUTE'
    ),
    '10. authenticated sem EXECUTE em _active_access_roles_for_event'
);

-- C. Schema CREATE (asserções estritas — sem cláusula permissiva OR true)
SELECT ok(
    NOT has_schema_privilege('anon', 'public', 'CREATE'),
    '11. anon sem CREATE no schema public'
);

SELECT ok(
    NOT has_schema_privilege('authenticated', 'public', 'CREATE'),
    '12. authenticated sem CREATE no schema public'
);

-- D. Corpos com referências public. nos helpers reescritos
SELECT ok(
    (
        SELECT prosrc ILIKE '%public.access_assignments%'
        FROM pg_proc
        WHERE proname = 'has_entered_access_assignment_model'
        LIMIT 1
    ),
    '13. marcador referencia public.access_assignments'
);

SELECT ok(
    (
        SELECT prosrc ILIKE '%public.congregation_members%'
        FROM pg_proc
        WHERE proname = 'is_environment_admin'
        LIMIT 1
    ),
    '14. is_environment_admin referencia public.congregation_members'
);

SELECT ok(
    (
        SELECT prosrc ILIKE '%public.has_entered_access_assignment_model%'
        FROM pg_proc
        WHERE proname = 'is_event_coordinator'
        LIMIT 1
    ),
    '15. is_event_coordinator preserva gate do marcador'
);

SELECT ok(
    (
        SELECT prosrc ILIKE '%LEGACY_INVITATION_DISABLED%'
        FROM pg_proc
        WHERE proname = 'create_invitation'
        LIMIT 1
    ),
    '16. create_invitation legado permanece desabilitado'
);

-- E. perform_checkin / can_operate com search_path='' e sem pg_temp (fail-closed)
SELECT ok(
    COALESCE(
        (
            SELECT p.prosecdef
              AND EXISTS (
                  SELECT 1 FROM unnest(p.proconfig) AS cfg
                  WHERE cfg ~ '^search_path=(""|''''|)$'
              )
              AND array_to_string(p.proconfig, ',') NOT ILIKE '%pg_temp%'
            FROM pg_catalog.pg_proc p
            JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
            WHERE n.nspname = 'public'
              AND p.proname = 'can_operate_vehicle_check'
            LIMIT 1
        ),
        false
    ),
    '17. can_operate_vehicle_check é SECURITY DEFINER com search_path='''' e sem pg_temp'
);

SELECT ok(
    COALESCE(
        (
            SELECT p.prosecdef
              AND EXISTS (
                  SELECT 1 FROM unnest(p.proconfig) AS cfg
                  WHERE cfg ~ '^search_path=(""|''''|)$'
              )
              AND array_to_string(p.proconfig, ',') NOT ILIKE '%pg_temp%'
            FROM pg_catalog.pg_proc p
            JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
            WHERE n.nspname = 'public'
              AND p.proname = 'perform_checkin'
              AND pg_catalog.pg_get_function_identity_arguments(p.oid) ILIKE '%boolean%'
            LIMIT 1
        ),
        false
    ),
    '18. perform_checkin (3 args) é SECURITY DEFINER com search_path='''' e sem pg_temp'
);

SELECT ok(
    COALESCE(
        (
            SELECT p.prosecdef
              AND EXISTS (
                  SELECT 1 FROM unnest(p.proconfig) AS cfg
                  WHERE cfg ~ '^search_path=(""|''''|)$'
              )
              AND array_to_string(p.proconfig, ',') NOT ILIKE '%pg_temp%'
            FROM pg_catalog.pg_proc p
            JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
            WHERE n.nspname = 'public'
              AND p.proname = 'revoke_invitation'
              AND pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_invitation_id uuid'
        ),
        false
    ),
    '19. revoke_invitation legado é SECURITY DEFINER com search_path='''' (argumentos nomeados)'
);

SELECT ok(
    NOT has_function_privilege('anon', 'public.revoke_invitation(uuid)', 'EXECUTE')
    AND NOT has_function_privilege('authenticated', 'public.revoke_invitation(uuid)', 'EXECUTE')
    AND NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        CROSS JOIN LATERAL pg_catalog.aclexplode(p.proacl) a
        WHERE n.nspname = 'public'
          AND p.proname = 'revoke_invitation'
          AND a.grantee = 0
          AND a.privilege_type = 'EXECUTE'
    ),
    '20. revoke_invitation legado não concede EXECUTE a PUBLIC, anon nem authenticated'
);

SELECT is(
    (
        SELECT coalesce(string_agg(p.proname, ',' ORDER BY p.proname), '')
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.prosecdef
          AND has_function_privilege('anon', p.oid, 'EXECUTE')
    ),
    'peek_environment_invitation',
    '21. anon só executa peek_environment_invitation entre as funções SECURITY DEFINER'
);

SELECT * FROM finish();
ROLLBACK;
