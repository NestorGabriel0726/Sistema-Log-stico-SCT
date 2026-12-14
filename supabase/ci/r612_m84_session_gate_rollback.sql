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

DO $restore$
DECLARE original_definition text;
DECLARE rel text;
BEGIN
  SELECT receipt_definition INTO STRICT original_definition
    FROM sct_session_private.rollback_state WHERE singleton;
  EXECUTE original_definition;
  ALTER ROLE authenticator RESET pgrst.db_pre_request;
  IF to_regclass('realtime.messages') IS NOT NULL THEN
    DROP POLICY IF EXISTS r612_realtime_live_session ON realtime.messages;
  END IF;
  FOREACH rel IN ARRAY ARRAY['check_ins','event_days','event_passengers','events','notifications',
    'passages','passenger_allocations','payments','vehicle_stops','vehicles'] LOOP
    EXECUTE format('DROP POLICY r612_cdc_live_session ON public.%I',rel);
  END LOOP;
END;
$restore$;
DROP FUNCTION public.sct_reject_revoked_session();
DROP FUNCTION public.sct_session_is_live();
DROP FUNCTION sct_session_private.session_is_live();
DROP TABLE sct_session_private.rollback_state;
DROP SCHEMA sct_session_private;
NOTIFY pgrst, 'reload config';
COMMIT;
