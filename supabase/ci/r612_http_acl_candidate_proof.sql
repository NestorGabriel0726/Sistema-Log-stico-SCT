-- Disposable CI proof only; no managed-service configuration or migration.
-- Never fire a trigger, issue HTTP or mutate net queues.
\set ON_ERROR_STOP on
\pset tuples_only on
\pset format unaligned
BEGIN READ ONLY;
DO $guard$
DECLARE target oid := to_regprocedure('supabase_functions.http_request()');
BEGIN
  IF current_user <> 'supabase_admin' OR current_database() <> 'postgres'
     OR inet_server_addr() IS NOT NULL
     OR (SELECT count(*) FROM supabase_migrations.schema_migrations) <> 83
     OR (SELECT max(version) FROM supabase_migrations.schema_migrations) <> '20261213005021'
     OR to_regnamespace('sct_session_private') IS NOT NULL
     OR target IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM pg_proc p JOIN pg_roles r ON r.oid=p.proowner
       WHERE p.oid=target AND r.rolname='supabase_functions_admin'
         AND p.prosecdef AND p.prorettype='trigger'::regtype
         AND encode(sha256(convert_to(pg_get_functiondef(p.oid),'UTF8')),'hex')
           ='8570e46a666231f46ccfc59c162a32bd84bc17f9ca2cf799e6194d7c1c44c918'
     )
     OR EXISTS (SELECT 1 FROM pg_trigger WHERE tgfoid=target)
     OR NOT has_function_privilege('anon',target,'EXECUTE')
     OR NOT has_function_privilege('authenticated',target,'EXECUTE')
  THEN RAISE EXCEPTION 'R612_HTTP_CANDIDATE_CONTEXT_DRIFT'; END IF;
END;
$guard$;
SELECT encode(sha256(convert_to(to_jsonb(p)::text,'UTF8')),'hex') AS before_fp
FROM pg_proc p WHERE p.oid='supabase_functions.http_request()'::regprocedure \gset
ROLLBACK;

BEGIN;
SET LOCAL statement_timeout='8s';
CREATE TEMP TABLE r612_http_acl_before ON COMMIT DROP AS
SELECT to_jsonb(p) - 'proacl' AS metadata,
       has_function_privilege('service_role',p.oid,'EXECUTE') AS service_execute,
       has_function_privilege('supabase_functions_admin',p.oid,'EXECUTE') AS owner_execute,
       coalesce((SELECT jsonb_agg(to_jsonb(a) ORDER BY a.grantor,a.grantee,a.privilege_type,a.is_grantable)
         FROM aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
         WHERE a.grantee NOT IN (0,(SELECT oid FROM pg_roles WHERE rolname='anon'),
           (SELECT oid FROM pg_roles WHERE rolname='authenticated'))),'[]'::jsonb) AS retained_acl
FROM pg_proc p WHERE p.oid='supabase_functions.http_request()'::regprocedure;

REVOKE EXECUTE ON FUNCTION supabase_functions.http_request() FROM PUBLIC, anon, authenticated;

DO $assert$
DECLARE target oid := 'supabase_functions.http_request()'::regprocedure;
BEGIN
  IF has_function_privilege('anon',target,'EXECUTE')
     OR has_function_privilege('authenticated',target,'EXECUTE')
     OR EXISTS (
       SELECT 1 FROM pg_proc p CROSS JOIN pg_temp.r612_http_acl_before b
       WHERE p.oid=target AND (
         (to_jsonb(p)-'proacl') IS DISTINCT FROM b.metadata
         OR has_function_privilege('service_role',p.oid,'EXECUTE') IS DISTINCT FROM b.service_execute
         OR has_function_privilege('supabase_functions_admin',p.oid,'EXECUTE') IS DISTINCT FROM b.owner_execute
         OR coalesce((SELECT jsonb_agg(to_jsonb(a) ORDER BY a.grantor,a.grantee,a.privilege_type,a.is_grantable)
           FROM aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
           WHERE a.grantee NOT IN (0,(SELECT oid FROM pg_roles WHERE rolname='anon'),
             (SELECT oid FROM pg_roles WHERE rolname='authenticated'))),'[]'::jsonb) IS DISTINCT FROM b.retained_acl
       )
     )
  THEN RAISE EXCEPTION 'R612_HTTP_CANDIDATE_ACL_DRIFT'; END IF;
  RAISE NOTICE 'R612_HTTP_CANDIDATE effective_client_execute=false owner_service_and_other_acl_unchanged=true';
END;
$assert$;
SET LOCAL ROLE anon;
DO $attach$
BEGIN
  CREATE TEMP TABLE r612_http_denied_anon(id integer) ON COMMIT DROP;
  BEGIN
    CREATE TRIGGER r612_http_denied AFTER INSERT ON pg_temp.r612_http_denied_anon
      FOR EACH ROW EXECUTE FUNCTION supabase_functions.http_request();
    RAISE EXCEPTION 'R612_HTTP_CANDIDATE_UNEXPECTED_ATTACHMENT';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'R612_HTTP_CANDIDATE_ATTACH role=% outcome=denied sqlstate=42501',current_user;
  END;
END;
$attach$;
RESET ROLE;

SET LOCAL ROLE authenticated;
DO $attach$
BEGIN
  CREATE TEMP TABLE r612_http_denied_authenticated(id integer) ON COMMIT DROP;
  BEGIN
    CREATE TRIGGER r612_http_denied AFTER INSERT ON pg_temp.r612_http_denied_authenticated
      FOR EACH ROW EXECUTE FUNCTION supabase_functions.http_request();
    RAISE EXCEPTION 'R612_HTTP_CANDIDATE_UNEXPECTED_ATTACHMENT';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'R612_HTTP_CANDIDATE_ATTACH role=% outcome=denied sqlstate=42501',current_user;
  END;
END;
$attach$;
RESET ROLE;

ROLLBACK;
SELECT encode(sha256(convert_to(to_jsonb(p)::text,'UTF8')),'hex') = :'before_fp' AS exact_rollback
FROM pg_proc p WHERE p.oid='supabase_functions.http_request()'::regprocedure \gset
\if :exact_rollback
SELECT 'PASS: R612 HTTP ACL candidate exact rollback no trigger fired';
\else
DO $$ BEGIN RAISE EXCEPTION 'R612_HTTP_CANDIDATE_ROLLBACK_DRIFT'; END $$;
\endif
