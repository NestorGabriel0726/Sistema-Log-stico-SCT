-- M84 candidate. Not a historical migration and not authorized on São Paulo.
-- CREATE OR REPLACE keeps the OID of can_access_receipt_storage_path, so the
-- three existing policies stay bound to the same function.

DO $guard$
DECLARE
  marker text;
  history bigint;
  tip text;
BEGIN
  BEGIN
    marker := btrim(pg_catalog.pg_read_file('/tmp/sct-m84-disposable'));
  EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'REFUSING_WITHOUT_DISPOSABLE_MARKER';
  END;
  IF marker IS DISTINCT FROM 'disposable' THEN
    RAISE EXCEPTION 'REFUSING_WITHOUT_DISPOSABLE_MARKER';
  END IF;
  SELECT count(*), max(version) INTO history, tip FROM supabase_migrations.schema_migrations;
  IF history <> 83 OR tip IS DISTINCT FROM '20261213005021' THEN
    RAISE EXCEPTION 'REFUSING_UNEXPECTED_HISTORY';
  END IF;
END;
$guard$;

BEGIN;

-- Refuse an unrelated hook or preexisting candidate objects. Preserve the
-- original receipt function definition instead of reconstructing its body.
DO $baseline$
BEGIN
  IF to_regnamespace('sct_session_private') IS NOT NULL
    OR to_regprocedure('public.sct_reject_revoked_session()') IS NOT NULL
    OR to_regprocedure('public.sct_session_is_live()') IS NOT NULL
    OR EXISTS (SELECT 1 FROM pg_policy WHERE polname IN ('r612_realtime_live_session','r612_cdc_live_session'))
  THEN RAISE EXCEPTION 'M84_PREEXISTING_OBJECTS'; END IF;
  IF EXISTS (
    SELECT 1 FROM pg_db_role_setting s
    CROSS JOIN LATERAL unnest(s.setconfig) cfg
    WHERE s.setrole IN (0, (SELECT oid FROM pg_roles WHERE rolname='authenticator'))
      AND s.setdatabase IN (0, (SELECT oid FROM pg_database WHERE datname=current_database()))
      AND cfg LIKE 'pgrst.db_pre_request=%'
  ) THEN RAISE EXCEPTION 'M84_PREEXISTING_PRE_REQUEST_REFUSED'; END IF;
END;
$baseline$;
CREATE SCHEMA sct_session_private;
REVOKE ALL ON SCHEMA sct_session_private FROM PUBLIC, anon, authenticated, service_role;
CREATE TABLE sct_session_private.rollback_state (
  singleton boolean PRIMARY KEY CHECK (singleton),
  receipt_definition text NOT NULL
);
REVOKE ALL ON TABLE sct_session_private.rollback_state FROM PUBLIC, anon, authenticated, service_role;
INSERT INTO sct_session_private.rollback_state VALUES
  (true, pg_get_functiondef('public.can_access_receipt_storage_path(text,text)'::regprocedure));

CREATE OR REPLACE FUNCTION sct_session_private.session_is_live() RETURNS boolean
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $live$
DECLARE
  sid text := auth.jwt()->>'session_id';
  uid uuid := auth.uid();
BEGIN
  IF pg_catalog.current_setting('transaction_isolation') <> 'read committed'
    OR uid IS NULL
    OR (auth.jwt()->>'sub') IS DISTINCT FROM uid::text
    OR (auth.jwt()->>'role') IS DISTINCT FROM 'authenticated'
    OR (auth.jwt()->>'is_anonymous') = 'true'
    OR ((auth.jwt()->>'aud') IS NOT NULL AND (auth.jwt()->>'aud') IS DISTINCT FROM 'authenticated')
    OR sid IS NULL
    OR NOT pg_catalog.pg_input_is_valid(sid, 'uuid')
  THEN
    RETURN false;
  END IF;
  RETURN EXISTS (
    SELECT 1
    FROM auth.sessions a
    JOIN auth.users u ON u.id = a.user_id
    WHERE a.id = sid::uuid
      AND a.user_id = uid
      AND (a.not_after IS NULL OR a.not_after > pg_catalog.clock_timestamp())
      AND (u.banned_until IS NULL OR u.banned_until <= pg_catalog.clock_timestamp())
      AND u.deleted_at IS NULL
  );
END;
$live$;
REVOKE ALL ON FUNCTION sct_session_private.session_is_live() FROM PUBLIC, anon, authenticated, service_role;

-- Historical can_access_receipt_storage_path stays owned by its original role
-- (typically postgres) under CREATE OR REPLACE. That SECURITY DEFINER body must
-- EXECUTE the private helper; anon/authenticated stay without EXECUTE.
-- Resolve via to_regprocedure — do not filter on pg_get_function_identity_arguments
-- string equality (named historical args do not match 'text, text').
DO $acl$
DECLARE
  receipt_oid oid;
  owner_name text;
BEGIN
  receipt_oid := to_regprocedure('public.can_access_receipt_storage_path(text,text)');
  IF receipt_oid IS NULL THEN
    RAISE EXCEPTION 'M84_RECEIPT_FUNCTION_MISSING';
  END IF;
  SELECT r.rolname INTO owner_name
  FROM pg_catalog.pg_proc p
  JOIN pg_catalog.pg_roles r ON r.oid = p.proowner
  WHERE p.oid = receipt_oid;
  IF owner_name IS NULL THEN
    RAISE EXCEPTION 'M84_RECEIPT_FUNCTION_MISSING';
  END IF;
  EXECUTE format('GRANT USAGE ON SCHEMA sct_session_private TO %I', owner_name);
  EXECUTE format(
    'GRANT EXECUTE ON FUNCTION sct_session_private.session_is_live() TO %I',
    owner_name
  );
END;
$acl$;

CREATE OR REPLACE FUNCTION public.sct_session_is_live() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
  SELECT sct_session_private.session_is_live()
$$;
REVOKE ALL ON FUNCTION public.sct_session_is_live() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.sct_session_is_live() TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.sct_reject_revoked_session() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $gate$
DECLARE
  jwt_role text := coalesce(auth.jwt()->>'role', '');
BEGIN
  IF jwt_role IN ('anon', 'service_role') THEN
    RETURN;
  END IF;
  IF jwt_role IS DISTINCT FROM 'authenticated' OR NOT sct_session_private.session_is_live() THEN
    RAISE EXCEPTION 'SESSION_REVOKED' USING ERRCODE = '28000';
  END IF;
END;
$gate$;
REVOKE ALL ON FUNCTION public.sct_reject_revoked_session() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.sct_reject_revoked_session() TO anon, authenticated, service_role;

DO $oid$
DECLARE
  old_oid oid;
  new_oid oid;
BEGIN
  IF to_regprocedure('public.can_access_receipt_storage_path_role(text,text)') IS NOT NULL THEN
    RAISE EXCEPTION 'M84_RENAME_STILL_PRESENT';
  END IF;
  SELECT p.oid INTO old_oid
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'can_access_receipt_storage_path';
  IF old_oid IS NULL THEN
    RAISE EXCEPTION 'M84_RECEIPT_FUNCTION_MISSING';
  END IF;

  EXECUTE $fn$
    CREATE OR REPLACE FUNCTION public.can_access_receipt_storage_path(p_object_name text, p_action text)
    RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $body$
    DECLARE v_parts text[]; v_event uuid; v_payment uuid; v_action text; v_status public.payment_status;
    BEGIN
      IF coalesce(auth.jwt()->>'role', '') IS DISTINCT FROM 'authenticated'
        OR NOT sct_session_private.session_is_live()
      THEN
        RETURN false;
      END IF;
      IF auth.uid() IS NULL OR p_object_name IS NULL OR p_object_name LIKE '%..%' OR strpos(p_object_name, chr(92)) > 0
      THEN RETURN false; END IF;
      v_parts := string_to_array(p_object_name, '/');
      IF cardinality(v_parts) <> 3 OR btrim(v_parts[3]) = '' THEN RETURN false; END IF;
      v_event := public.try_parse_uuid(v_parts[1]);
      v_payment := public.try_parse_uuid(v_parts[2]);
      IF v_event IS NULL OR v_payment IS NULL THEN RETURN false; END IF;
      SELECT pay.status INTO v_status
      FROM public.payments pay
      JOIN public.passages p ON p.id = pay.passage_id
      WHERE pay.id = v_payment AND p.event_id = v_event;
      IF NOT FOUND THEN RETURN false; END IF;
      v_action := upper(btrim(coalesce(p_action, '')));
      IF v_action = 'SELECT' THEN
        RETURN public.is_event_coordinator(v_event)
          OR public.has_event_permission(v_event, 'view_receipts')
          OR public.has_event_permission(v_event, 'view_financial_data');
      ELSIF v_action = 'INSERT' THEN
        RETURN v_status = 'ACTIVE' AND public.is_event_coordinator(v_event);
      ELSIF v_action = 'DELETE' THEN
        RETURN false;
      END IF;
      RETURN false;
    END;
    $body$
  $fn$;

  SELECT p.oid INTO new_oid
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'can_access_receipt_storage_path';
  IF new_oid IS DISTINCT FROM old_oid THEN
    RAISE EXCEPTION 'M84_OID_CHANGED';
  END IF;
END;
$oid$;

-- CREATE OR REPLACE retains the historical owner and ACL.

ALTER ROLE authenticator SET pgrst.db_pre_request = 'public.sct_reject_revoked_session';
NOTIFY pgrst, 'reload config';

DO $realtime$
BEGIN
  IF to_regclass('realtime.messages') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS r612_realtime_live_session ON realtime.messages';
    EXECUTE $policy$
      CREATE POLICY r612_realtime_live_session ON realtime.messages
      AS RESTRICTIVE FOR ALL TO authenticated
      USING ((SELECT public.sct_session_is_live()))
      WITH CHECK ((SELECT public.sct_session_is_live()))
    $policy$;
  END IF;
END;
$realtime$;

-- The admission policy above only gates channel authorization. Postgres
-- Changes authorizes each INSERT/UPDATE against the source table SELECT
-- policy. Fence the exact existing R21 publication without replacing any
-- historical policy, changing its publication or granting additional access.
DO $cdc$
DECLARE
  expected constant text[] := ARRAY['check_ins','event_days','event_passengers','events','notifications',
    'passages','passenger_allocations','payments','vehicle_stops','vehicles'];
  actual text[];
  rel text;
BEGIN
  SELECT array_agg(tablename::text ORDER BY tablename::text) INTO actual
    FROM pg_catalog.pg_publication_tables
    WHERE pubname='supabase_realtime' AND schemaname='public';
  IF actual IS DISTINCT FROM expected
    OR (SELECT count(*) FROM pg_catalog.pg_publication_tables
        WHERE pubname='supabase_realtime') <> 10
    OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_publication
      WHERE pubname='supabase_realtime' AND pubinsert AND pubupdate
        AND NOT pubdelete AND NOT pubtruncate AND NOT puballtables)
  THEN RAISE EXCEPTION 'M84_CDC_PUBLICATION_DRIFT'; END IF;
  FOREACH rel IN ARRAY expected LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_class c
      WHERE c.oid=pg_catalog.to_regclass('public.' || rel) AND c.relrowsecurity)
    THEN RAISE EXCEPTION 'M84_CDC_SOURCE_RLS_REQUIRED'; END IF;
    EXECUTE format(
      'CREATE POLICY r612_cdc_live_session ON public.%I AS RESTRICTIVE FOR SELECT TO authenticated USING ((SELECT public.sct_session_is_live()))',
      rel);
  END LOOP;
  RAISE NOTICE 'M84 CDC restricted SELECT gates installed for all ten original publication tables';
END;
$cdc$;

DO $abort$
BEGIN
  IF coalesce(trim(current_setting('sct.m84.induced_abort', true)), '') = '1' THEN
    RAISE EXCEPTION 'M84_INDUCED_ABORT';
  END IF;
END;
$abort$;

COMMIT;
