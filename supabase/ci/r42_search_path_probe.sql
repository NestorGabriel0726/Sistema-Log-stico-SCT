-- Disposable-only regression. All shadow fixtures are rolled back.
BEGIN;
SET LOCAL search_path = pg_catalog, public;
DO $catalog$
BEGIN
  IF (SELECT count(*) FROM pg_catalog.pg_proc p
      WHERE p.oid IN ('public.calculate_age_on_date(date,date)'::regprocedure,
       'public.is_authenticated_user()'::regprocedure,'public.normalize_text(text)'::regprocedure,
       'public.trigger_normalize_people_name()'::regprocedure)
      AND NOT p.prosecdef AND p.proconfig=ARRAY['search_path=""']::text[])<>4
  THEN RAISE EXCEPTION 'R42_SEARCH_PATH_NOT_FIXED'; END IF;
END;
$catalog$;
CREATE SCHEMA r42_shadow_fixture;
CREATE FUNCTION r42_shadow_fixture.lower(text) RETURNS text LANGUAGE sql IMMUTABLE AS $$SELECT 'poison'::text$$;
CREATE FUNCTION r42_shadow_fixture.translate(text,text,text) RETURNS text LANGUAGE sql IMMUTABLE AS $$SELECT 'poison'::text$$;
CREATE FUNCTION r42_shadow_fixture.age(timestamp,timestamp) RETURNS interval LANGUAGE sql IMMUTABLE AS $$SELECT interval '99 years'$$;
CREATE FUNCTION r42_shadow_fixture.age(date,date) RETURNS interval LANGUAGE sql IMMUTABLE AS $$SELECT interval '99 years'$$;
CREATE FUNCTION r42_shadow_fixture.date_part(text,interval) RETURNS double precision LANGUAGE sql IMMUTABLE AS $$SELECT 99::double precision$$;
CREATE FUNCTION r42_shadow_fixture.normalize_text(text) RETURNS text LANGUAGE sql IMMUTABLE AS $$SELECT 'poison'::text$$;
CREATE TEMP TABLE r42_people_fixture(full_name text,normalized_name text);
CREATE TRIGGER r42_people_normalize BEFORE INSERT OR UPDATE OF full_name ON r42_people_fixture
FOR EACH ROW EXECUTE FUNCTION public.trigger_normalize_people_name();
SET LOCAL search_path = r42_shadow_fixture, pg_catalog, public;
DO $parity$
BEGIN
  IF lower('ABC') <> 'poison' OR date_part('year',interval '6 years') <> 99
  THEN RAISE EXCEPTION 'R42_SHADOW_POSITIVE_CONTROL'; END IF;
  IF public.calculate_age_on_date(date '2020-12-09',date '2026-12-08') IS DISTINCT FROM 5
    OR public.calculate_age_on_date(date '2020-12-09',date '2026-12-09') IS DISTINCT FROM 6
    OR public.calculate_age_on_date(date '2020-02-29',date '2026-02-28') IS DISTINCT FROM 5
    OR public.calculate_age_on_date(NULL,date '2026-12-09') IS NOT NULL
    OR public.calculate_age_on_date(date '2020-01-01',NULL) IS NOT NULL
    OR public.normalize_text('ÁÉÍÓÚ ÇÑ João') IS DISTINCT FROM 'aeiou cn joao'
    OR public.normalize_text(NULL) IS DISTINCT FROM ''
    OR public.normalize_text('') IS DISTINCT FROM ''
    OR public.normalize_text('ABC 123') IS DISTINCT FROM 'abc 123'
  THEN RAISE EXCEPTION 'R42_SEARCH_PATH_BEHAVIOR'; END IF;
  PERFORM pg_catalog.set_config('request.jwt.claim.sub','',true);
  PERFORM pg_catalog.set_config('request.jwt.claims','{}',true);
  IF public.is_authenticated_user() IS DISTINCT FROM false
  THEN RAISE EXCEPTION 'R42_SEARCH_PATH_ANON'; END IF;
  PERFORM pg_catalog.set_config('request.jwt.claim.sub','e4990000-0000-4000-8000-000000000001',true);
  PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"e4990000-0000-4000-8000-000000000001","role":"authenticated"}',true);
  IF public.is_authenticated_user() IS DISTINCT FROM true
  THEN RAISE EXCEPTION 'R42_SEARCH_PATH_AUTH'; END IF;
  INSERT INTO pg_temp.r42_people_fixture VALUES ('Álvaro', 'wrong');
  IF (SELECT normalized_name FROM pg_temp.r42_people_fixture) IS DISTINCT FROM 'alvaro'
  THEN RAISE EXCEPTION 'R42_SEARCH_PATH_TRIGGER_INSERT'; END IF;
  UPDATE pg_temp.r42_people_fixture SET full_name='João';
  IF (SELECT normalized_name FROM pg_temp.r42_people_fixture) IS DISTINCT FROM 'joao'
  THEN RAISE EXCEPTION 'R42_SEARCH_PATH_TRIGGER_UPDATE'; END IF;
END;
$parity$;
ROLLBACK;
\echo PASS: R4.2-C2K fixed search path age boundary null normalization identity and trigger shadow resistance
