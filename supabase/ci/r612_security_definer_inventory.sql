-- Inventory SECURITY DEFINER routines callable by authenticated (and anon peek).
\set ON_ERROR_STOP on
\pset format unaligned
\pset tuples_only on
\pset fieldsep '|'

SELECT
  n.nspname AS schema,
  p.proname AS name,
  pg_get_function_identity_arguments(p.oid) AS args,
  r.rolname AS owner,
  p.prosecdef AS security_definer,
  coalesce(array_to_string(p.proacl::text[], ','), '') AS acl,
  coalesce(
    (
      SELECT string_agg(
        format('%I.%I(%s)', pn.nspname, pp.proname, pg_get_function_identity_arguments(pp.oid)),
        '; '
        ORDER BY pn.nspname, pp.proname
      )
      FROM pg_depend d
      JOIN pg_proc pp ON pp.oid = d.refobjid
      JOIN pg_namespace pn ON pn.oid = pp.pronamespace
      WHERE d.classid = 'pg_catalog.pg_proc'::regclass
        AND d.refclassid = 'pg_catalog.pg_proc'::regclass
        AND d.objid = p.oid
        AND d.deptype = 'n'
        AND pp.oid <> p.oid
    ),
    ''
  ) AS dependency_note,
  EXISTS (
    SELECT 1 FROM unnest(p.proconfig) AS cfg
    WHERE cfg ~ '^search_path=(""|''''|)$'
  ) AND NOT coalesce(array_to_string(p.proconfig, ',') ILIKE '%pg_temp%', false)
    AS strict_empty_search_path
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
JOIN pg_roles r ON r.oid = p.proowner
WHERE p.prosecdef
  AND n.nspname NOT IN ('pg_catalog', 'information_schema')
  AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
ORDER BY 1, 2, 3;

SELECT count(*)::text || ' authenticated_security_definer_executable_all_schemas'
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE p.prosecdef
  AND n.nspname NOT IN ('pg_catalog', 'information_schema')
  AND has_function_privilege('authenticated', p.oid, 'EXECUTE');

SELECT count(*)::text || ' authenticated_security_definer_executable_public'
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE p.prosecdef
  AND n.nspname = 'public'
  AND has_function_privilege('authenticated', p.oid, 'EXECUTE');

SELECT
  n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')' AS anon_executable_peek
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE p.prosecdef
  AND n.nspname NOT IN ('pg_catalog', 'information_schema')
  AND has_function_privilege('anon', p.oid, 'EXECUTE')
ORDER BY 1;