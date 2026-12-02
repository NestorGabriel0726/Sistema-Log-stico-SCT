-- Etapa F — shadowing por pg_temp vs SECURITY DEFINER (180000).
-- NÃO executar em remoto de produção.
-- Requer PostgreSQL isolado + papéis Supabase (ou equivalentes) + pgTAP.
--
-- Critério: CREATE TEMP TABLE com o mesmo nome de relações reais NÃO
-- desvia a resolução das funções SECURITY DEFINER (referências public.*).

BEGIN;
SELECT plan(16);

-- A. search_path vazio nas funções críticas pós-180000
-- Nota PostgreSQL 17: SET search_path = '' armazena 'search_path=""' em pg_proc.proconfig.
SELECT ok(
    (
        SELECT prosecdef
          AND (
              array_to_string(COALESCE(proconfig, ARRAY[]::text[]), ',')
                  ~ 'search_path=([[:space:]]*)?(''''|"")'
              OR array_to_string(COALESCE(proconfig, ARRAY[]::text[]), ',')
                  ILIKE '%search_path=""%'
          )
          AND array_to_string(COALESCE(proconfig, ARRAY[]::text[]), ',')
              NOT ILIKE '%pg_temp%'
        FROM pg_proc
        WHERE proname = 'has_event_permission'
        LIMIT 1
    ),
    '1. has_event_permission: DEFINER + search_path vazio'
);

SELECT ok(
    (
        SELECT prosecdef
          AND (
              array_to_string(COALESCE(proconfig, ARRAY[]::text[]), ',')
                  ~ 'search_path=([[:space:]]*)?(''''|"")'
              OR array_to_string(COALESCE(proconfig, ARRAY[]::text[]), ',')
                  ILIKE '%search_path=""%'
          )
        FROM pg_proc
        WHERE proname = 'create_environment_invitation'
        LIMIT 1
    ),
    '2. create_environment_invitation: search_path vazio'
);

SELECT ok(
    (
        SELECT prosecdef
          AND (
              array_to_string(COALESCE(proconfig, ARRAY[]::text[]), ',')
                  ~ 'search_path=([[:space:]]*)?(''''|"")'
              OR array_to_string(COALESCE(proconfig, ARRAY[]::text[]), ',')
                  ILIKE '%search_path=""%'
          )
        FROM pg_proc
        WHERE proname = 'perform_checkin'
          AND pg_get_function_identity_arguments(oid) ILIKE '%boolean%'
        LIMIT 1
    ),
    '3. perform_checkin (3 args): search_path vazio'
);

SELECT ok(
    (
        SELECT prosecdef
          AND (
              array_to_string(COALESCE(proconfig, ARRAY[]::text[]), ',')
                  ~ 'search_path=([[:space:]]*)?(''''|"")'
              OR array_to_string(COALESCE(proconfig, ARRAY[]::text[]), ',')
                  ILIKE '%search_path=""%'
          )
        FROM pg_proc
        WHERE proname = 'record_payment'
        LIMIT 1
    ),
    '4. record_payment: search_path vazio'
);

SELECT ok(
    (
        SELECT prosecdef
          AND (
              array_to_string(COALESCE(proconfig, ARRAY[]::text[]), ',')
                  ~ 'search_path=([[:space:]]*)?(''''|"")'
              OR array_to_string(COALESCE(proconfig, ARRAY[]::text[]), ',')
                  ILIKE '%search_path=""%'
          )
        FROM pg_proc
        WHERE proname = 'allocate_passenger'
        LIMIT 1
    ),
    '5. allocate_passenger: search_path vazio'
);

-- B. Schema CREATE (asserções estritas — sem OR true)
SELECT ok(
    EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'anon')
    AND NOT pg_catalog.has_schema_privilege('anon', 'public', 'CREATE'),
    '6. anon existe e não possui CREATE em public'
);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'authenticated')
    AND NOT pg_catalog.has_schema_privilege('authenticated', 'public', 'CREATE'),
    '7. authenticated existe e não possui CREATE em public'
);

SELECT ok(
    NOT pg_catalog.has_schema_privilege('public', 'public', 'CREATE'),
    '8. PUBLIC não possui CREATE em public'
);

-- C. Tentativa de shadowing: tabelas temporárias homônimas
--    (não altera o resultado das funções DEFINER que usam public.*)
CREATE TEMP TABLE events (
    id UUID PRIMARY KEY,
    congregation_id UUID,
    poisoned BOOLEAN DEFAULT true
);

CREATE TEMP TABLE profiles (
    id UUID PRIMARY KEY,
    email TEXT,
    poisoned BOOLEAN DEFAULT true
);

CREATE TEMP TABLE congregations (
    id UUID PRIMARY KEY,
    name TEXT,
    poisoned BOOLEAN DEFAULT true
);

CREATE TEMP TABLE passages (
    id UUID PRIMARY KEY,
    poisoned BOOLEAN DEFAULT true
);

CREATE TEMP TABLE payments (
    id UUID PRIMARY KEY,
    poisoned BOOLEAN DEFAULT true
);

CREATE TEMP TABLE access_assignments (
    id UUID PRIMARY KEY,
    poisoned BOOLEAN DEFAULT true
);

CREATE TEMP TABLE passenger_allocations (
    id UUID PRIMARY KEY,
    poisoned BOOLEAN DEFAULT true
);

-- Unqualified SELECT na sessão do cliente VERIA a temp (prova do risco).
SELECT ok(
    (
        (SELECT pg_catalog.count(*) FROM events) = 0
        AND EXISTS (
            SELECT 1
            FROM information_schema.tables
            WHERE table_name = 'events'
              AND table_type = 'LOCAL TEMPORARY'
        )
    ),
    '9. TEMP events existe na sessão e sombreia referência não qualificada'
);

-- Funções DEFINER devem continuar apontando para public.* no corpo.
SELECT ok(
    (
        SELECT prosrc ILIKE '%public.events%'
        FROM pg_proc
        WHERE proname = 'is_event_coordinator'
        LIMIT 1
    ),
    '10. is_event_coordinator referencia public.events (não events ambíguo)'
);

SELECT ok(
    (
        SELECT prosrc ILIKE '%public.access_assignments%'
        FROM pg_proc
        WHERE proname = 'has_entered_access_assignment_model'
        LIMIT 1
    ),
    '11. marcador referencia public.access_assignments'
);

SELECT ok(
    (
        SELECT prosrc ILIKE '%public.passages%'
           OR prosrc ILIKE '%public.passenger_allocations%'
           OR (
               prosrc ILIKE '%public.set_checkin_outcome%'
               AND EXISTS (
                   SELECT 1 FROM pg_proc p2
                   WHERE p2.proname = 'set_checkin_outcome'
                     AND p2.prosrc ILIKE '%public.passenger_allocations%'
               )
           )
        FROM pg_proc
        WHERE proname = 'perform_checkin'
          AND pg_get_function_identity_arguments(oid) ILIKE '%boolean%'
        LIMIT 1
    ),
    '12. perform_checkin / set_checkin_outcome referenciam public.passenger_allocations'
);

SELECT ok(
    (
        SELECT prosrc ~ '(extensions|public)\.gen_random_bytes\('
           AND prosrc !~ '(^|[^a-zA-Z0-9_\.])gen_random_bytes\('
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'create_environment_invitation'
        LIMIT 1
    ),
    '13. create_environment_invitation usa gen_random_bytes estritamente schema-qualificado'
);

SELECT ok(
    (
        SELECT prosrc ~ '(extensions|public)\.gen_random_bytes\('
           AND prosrc !~ '(^|[^a-zA-Z0-9_\.])gen_random_bytes\('
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'rotate_environment_invitation_token'
        LIMIT 1
    ),
    '14. rotate_environment_invitation_token usa gen_random_bytes estritamente schema-qualificado'
);

-- Testes executáveis com TEMP TABLE envenenada em pg_temp + role authenticated:
INSERT INTO pg_temp.events (id, congregation_id, poisoned)
VALUES ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', true);

INSERT INTO pg_temp.access_assignments (id, poisoned)
VALUES ('dddddddd-dddd-dddd-dddd-dddddddddddd', true);

SELECT is(
    (
        SELECT public.is_event_member('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee'::uuid)
    ),
    false,
    '15. is_event_member ignora TEMP TABLE events poisoned em pg_temp'
);

SELECT is(
    (
        SELECT public.has_entered_access_assignment_model('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid)
    ),
    false,
    '16. has_entered_access_assignment_model ignora TEMP TABLE access_assignments poisoned'
);

SELECT * FROM finish();
ROLLBACK;
