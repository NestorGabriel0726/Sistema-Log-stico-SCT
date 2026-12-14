-- Local repair for a disposable database that already ran the rejected rename.
-- Not part of the candidate. Refuses every host except the repro container.
DO $$
DECLARE
  marker text := btrim(pg_catalog.pg_read_file('/tmp/sct-m84-disposable'));
BEGIN
  IF marker IS DISTINCT FROM 'disposable' THEN
    RAISE EXCEPTION 'REFUSING_REPAIR_TARGET';
  END IF;
  IF to_regprocedure('public.can_access_receipt_storage_path_role(text,text)') IS NULL THEN
    RETURN;
  END IF;
  DROP FUNCTION IF EXISTS public.can_access_receipt_storage_path(text, text);
  ALTER FUNCTION public.can_access_receipt_storage_path_role(text, text)
    RENAME TO can_access_receipt_storage_path;
  GRANT EXECUTE ON FUNCTION public.can_access_receipt_storage_path(text, text)
    TO authenticated, service_role;
END $$;
