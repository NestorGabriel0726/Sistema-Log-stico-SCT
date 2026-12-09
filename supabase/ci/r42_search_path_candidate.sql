-- C2K: harden only the four preexisting invoker helpers. No new privileges.
BEGIN;
DO $guard$
BEGIN
  IF current_user <> 'postgres' OR current_database() <> 'postgres'
    OR NOT EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations WHERE version='20261209202749')
  THEN RAISE EXCEPTION 'R42_SEARCH_PATH_CONTEXT'; END IF;
  IF (SELECT count(*) FROM pg_catalog.pg_proc p
      WHERE p.oid IN ('public.calculate_age_on_date(date,date)'::regprocedure,
       'public.is_authenticated_user()'::regprocedure,'public.normalize_text(text)'::regprocedure,
       'public.trigger_normalize_people_name()'::regprocedure)
      AND NOT p.prosecdef AND p.proconfig IS NULL) <> 4
  THEN RAISE EXCEPTION 'R42_SEARCH_PATH_CATALOG_DRIFT'; END IF;
END;
$guard$;
ALTER FUNCTION public.calculate_age_on_date(date,date) SET search_path = '';
ALTER FUNCTION public.is_authenticated_user() SET search_path = '';
ALTER FUNCTION public.normalize_text(text) SET search_path = '';
ALTER FUNCTION public.trigger_normalize_people_name() SET search_path = '';
COMMIT;
