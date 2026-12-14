-- Restores the historical receipt function body and removes the M84 gate.
-- CREATE OR REPLACE keeps the policy OID binding. Local disposable use only.

DO $guard$
DECLARE
  marker text;
BEGIN
  BEGIN
    marker := btrim(pg_catalog.pg_read_file('/tmp/sct-m84-disposable'));
  EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'REFUSING_WITHOUT_DISPOSABLE_MARKER';
  END;
  IF marker IS DISTINCT FROM 'disposable' THEN
    RAISE EXCEPTION 'REFUSING_WITHOUT_DISPOSABLE_MARKER';
  END IF;
END;
$guard$;

BEGIN;

CREATE OR REPLACE FUNCTION public.can_access_receipt_storage_path(p_object_name text, p_action text)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE v_parts text[]; v_event uuid; v_payment uuid; v_action text; v_status public.payment_status;
BEGIN
 IF auth.uid() IS NULL OR p_object_name IS NULL OR p_object_name LIKE '%..%' OR strpos(p_object_name,chr(92))>0
 THEN RETURN false; END IF;
 v_parts:=string_to_array(p_object_name,'/');
 IF cardinality(v_parts)<>3 OR btrim(v_parts[3])='' THEN RETURN false; END IF;
 v_event:=public.try_parse_uuid(v_parts[1]); v_payment:=public.try_parse_uuid(v_parts[2]);
 IF v_event IS NULL OR v_payment IS NULL THEN RETURN false; END IF;
 SELECT pay.status INTO v_status FROM public.payments pay JOIN public.passages p ON p.id=pay.passage_id
  WHERE pay.id=v_payment AND p.event_id=v_event;
 IF NOT FOUND THEN RETURN false; END IF;
 v_action:=upper(btrim(coalesce(p_action,'')));
 IF v_action='SELECT' THEN
  RETURN public.is_event_coordinator(v_event) OR public.has_event_permission(v_event,'view_receipts')
   OR public.has_event_permission(v_event,'view_financial_data');
 ELSIF v_action='INSERT' THEN
  RETURN v_status='ACTIVE' AND public.is_event_coordinator(v_event);
 ELSIF v_action='DELETE' THEN
  RETURN false;
 END IF;
 RETURN false;
END;
$$;

REVOKE ALL ON FUNCTION public.can_access_receipt_storage_path(text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_access_receipt_storage_path(text, text) TO authenticated, service_role;

DO $restore$
DECLARE
  prev text := '';
BEGIN
  BEGIN
    prev := btrim(pg_catalog.pg_read_file('/tmp/m84-pre-request.txt'));
  EXCEPTION
    WHEN OTHERS THEN
      prev := coalesce(trim(current_setting('sct.m84.prev_pre_request', true)), '');
  END;
  IF coalesce(prev, '') <> '' THEN
    EXECUTE format('ALTER ROLE authenticator SET pgrst.db_pre_request TO %L', prev);
  ELSE
    ALTER ROLE authenticator RESET pgrst.db_pre_request;
  END IF;
END;
$restore$;
DROP POLICY IF EXISTS r612_realtime_live_session ON realtime.messages;
DROP FUNCTION IF EXISTS public.sct_reject_revoked_session();
DROP FUNCTION IF EXISTS public.sct_session_is_live();
DROP FUNCTION IF EXISTS sct_session_private.session_is_live();

COMMIT;
