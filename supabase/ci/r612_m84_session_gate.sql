-- M84 candidate. Not a historical migration. Do not apply on São Paulo
-- without an independent audit and an explicit authorization.
-- The 83 checked-in migrations stay unchanged.

CREATE SCHEMA IF NOT EXISTS sct_session_private;
REVOKE ALL ON SCHEMA sct_session_private FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION sct_session_private.session_is_live() RETURNS boolean
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $live$
DECLARE sid text := auth.jwt()->>'session_id'; uid uuid := auth.uid();
BEGIN
  IF pg_catalog.current_setting('transaction_isolation') <> 'read committed'
    OR uid IS NULL OR (auth.jwt()->>'sub') IS DISTINCT FROM uid::text
    OR (auth.jwt()->>'role') IS DISTINCT FROM 'authenticated'
    OR (auth.jwt()->>'is_anonymous')='true'
    OR sid IS NULL OR NOT pg_catalog.pg_input_is_valid(sid,'uuid')
  THEN RETURN false; END IF;
  RETURN EXISTS (SELECT 1 FROM auth.sessions a
    WHERE a.id=sid::uuid AND a.user_id=uid
      AND (a.not_after IS NULL OR a.not_after>pg_catalog.clock_timestamp()));
END;
$live$;
REVOKE ALL ON FUNCTION sct_session_private.session_is_live() FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.sct_session_is_live() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
  SELECT sct_session_private.session_is_live()
$$;
REVOKE ALL ON FUNCTION public.sct_session_is_live() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.sct_session_is_live() TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.sct_reject_revoked_session() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $gate$
BEGIN
  -- current_user inside this definer is the owner. The JWT role is the caller.
  IF coalesce(auth.jwt()->>'role', '') IS DISTINCT FROM 'authenticated' THEN
    RETURN;
  END IF;
  IF NOT sct_session_private.session_is_live() THEN
    RAISE EXCEPTION 'SESSION_REVOKED' USING ERRCODE = '28000';
  END IF;
END;
$gate$;
REVOKE ALL ON FUNCTION public.sct_reject_revoked_session() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.sct_reject_revoked_session() TO anon, authenticated, service_role;

ALTER FUNCTION public.can_access_receipt_storage_path(text, text)
  RENAME TO can_access_receipt_storage_path_role;
REVOKE ALL ON FUNCTION public.can_access_receipt_storage_path_role(text, text)
  FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.can_access_receipt_storage_path(p_object_name text, p_action text)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
BEGIN
  IF NOT sct_session_private.session_is_live() THEN
    RETURN false;
  END IF;
  RETURN public.can_access_receipt_storage_path_role(p_object_name, p_action);
END;
$$;
REVOKE ALL ON FUNCTION public.can_access_receipt_storage_path(text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_access_receipt_storage_path(text, text) TO authenticated, service_role;

ALTER ROLE authenticator SET pgrst.db_pre_request = 'public.sct_reject_revoked_session';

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
