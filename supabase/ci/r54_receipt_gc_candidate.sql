-- R5.4-E2 disposable candidate. No migration, scheduler or production grant.
-- Storage bytes are removed only through the Storage API, never by SQL DELETE.
BEGIN;
CREATE SCHEMA sct_receipt_gc_private;
REVOKE ALL ON SCHEMA sct_receipt_gc_private FROM PUBLIC, anon, authenticated, service_role;
CREATE TABLE sct_receipt_gc_private.paths (
  path text PRIMARY KEY,
  ever_referenced boolean NOT NULL DEFAULT false,
  state text NOT NULL DEFAULT 'open' CHECK (state IN ('open','claimed','deleted')),
  object_id uuid,
  claimed_at timestamptz,
  deleted_at timestamptz,
  CHECK (state = 'open' OR (NOT ever_referenced AND object_id IS NOT NULL AND claimed_at IS NOT NULL)),
  CHECK ((state = 'deleted') = (deleted_at IS NOT NULL))
);
ALTER TABLE sct_receipt_gc_private.paths ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE sct_receipt_gc_private.paths FROM PUBLIC, anon, authenticated, service_role;
-- Installation is atomic with the backfill: no writer can slip between them.
LOCK TABLE public.payment_receipts IN SHARE ROW EXCLUSIVE MODE;
INSERT INTO sct_receipt_gc_private.paths(path,ever_referenced)
SELECT DISTINCT storage_path,true FROM public.payment_receipts;

-- The same unique row serializes reference writers and claims. The UPDATE
-- is intentional: it obtains a real row lock even for an existing open path.
CREATE FUNCTION sct_receipt_gc_private.touch(p_path text,p_reference boolean)
RETURNS boolean LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path='' AS $$
DECLARE v_path text;
BEGIN
  INSERT INTO sct_receipt_gc_private.paths AS f(path,ever_referenced)
  VALUES(p_path,p_reference)
  ON CONFLICT(path) DO UPDATE SET ever_referenced=f.ever_referenced OR excluded.ever_referenced
  WHERE f.state='open'
  RETURNING f.path INTO v_path;
  RETURN v_path IS NOT NULL;
END;
$$;
REVOKE ALL ON FUNCTION sct_receipt_gc_private.touch(text,boolean) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION sct_receipt_gc_private.reference_guard()
RETURNS trigger LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path='' AS $$
BEGIN
  IF NOT sct_receipt_gc_private.touch(NEW.storage_path,true) THEN
    RAISE EXCEPTION 'R54_RECEIPT_PATH_RETIRED';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION sct_receipt_gc_private.reference_guard() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER r54_receipt_reference_guard BEFORE INSERT OR UPDATE OF storage_path
ON public.payment_receipts FOR EACH ROW EXECUTE FUNCTION sct_receipt_gc_private.reference_guard();

-- Additional restrictive policy, never an additional authorization grant.
-- This also denies normal client re-use of a permanently retired path.
CREATE FUNCTION sct_receipt_gc_private.upload_guard(p_path text)
RETURNS boolean LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path='' AS $$
BEGIN
  IF auth.uid() IS NULL THEN RETURN false; END IF;
  RETURN sct_receipt_gc_private.touch(p_path,false);
END;
$$;
REVOKE ALL ON FUNCTION sct_receipt_gc_private.upload_guard(text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION sct_receipt_gc_private.upload_guard(text) TO authenticated;
CREATE POLICY r54_receipt_upload_fence ON storage.objects AS RESTRICTIVE FOR INSERT TO authenticated
WITH CHECK (CASE WHEN bucket_id='payment-receipts' THEN sct_receipt_gc_private.upload_guard(name) ELSE true END);

-- Candidate owner-only primitive. Production wrapper must fix the grace
-- period and expose only a narrowly authorized worker; zero age is CI-only.
CREATE FUNCTION sct_receipt_gc_private.claim(p_path text,p_age interval DEFAULT interval '24 hours')
RETURNS text LANGUAGE plpgsql VOLATILE SET search_path='' AS $$
DECLARE f sct_receipt_gc_private.paths%ROWTYPE;
DECLARE v_id uuid; v_created timestamptz; v_updated timestamptz;
BEGIN
  IF pg_catalog.current_setting('transaction_isolation') <> 'read committed'
     OR p_age IS NULL OR p_age < interval '0 seconds' THEN
    RAISE EXCEPTION 'R54_INVALID_CLAIM_CONTEXT';
  END IF;
  IF p_path IS NULL OR p_path !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(jpg|png|webp|pdf)$' THEN
    RETURN 'invalid';
  END IF;
  INSERT INTO sct_receipt_gc_private.paths AS x(path) VALUES(p_path)
    ON CONFLICT(path) DO UPDATE SET path=excluded.path RETURNING x.* INTO f;
  IF f.state <> 'open' THEN RETURN 'already_retired'; END IF;
  -- Global, no event, payer, status, RLS or pagination filter.
  IF f.ever_referenced OR EXISTS(SELECT 1 FROM public.payment_receipts WHERE storage_path=p_path) THEN
    RETURN 'referenced';
  END IF;
  SELECT id,created_at,updated_at INTO v_id,v_created,v_updated
    FROM storage.objects WHERE bucket_id='payment-receipts' AND name=p_path;
  IF NOT FOUND THEN RETURN 'missing'; END IF;
  IF v_created IS NULL OR v_updated IS NULL OR greatest(v_created,v_updated)>pg_catalog.clock_timestamp()-p_age THEN
    RETURN 'too_young';
  END IF;
  UPDATE sct_receipt_gc_private.paths SET state='claimed',object_id=v_id,claimed_at=pg_catalog.clock_timestamp()
  WHERE path=p_path;
  RETURN 'claimed';
END;
$$;
REVOKE ALL ON FUNCTION sct_receipt_gc_private.claim(text,interval) FROM PUBLIC,anon,authenticated,service_role;

-- A committed claim is permanent, even across response loss or worker crash.
-- Verify the original object identity before dispatching a single deletion.
CREATE FUNCTION sct_receipt_gc_private.ready(p_path text)
RETURNS boolean LANGUAGE sql VOLATILE SET search_path='' AS $$
SELECT EXISTS (
  SELECT 1 FROM sct_receipt_gc_private.paths f JOIN storage.objects o
    ON o.id=f.object_id AND o.bucket_id='payment-receipts' AND o.name=f.path
  WHERE f.path=p_path AND f.state='claimed' AND NOT f.ever_referenced
    AND NOT EXISTS(SELECT 1 FROM public.payment_receipts r WHERE r.storage_path=f.path)
);
$$;
REVOKE ALL ON FUNCTION sct_receipt_gc_private.ready(text) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION sct_receipt_gc_private.complete(p_path text)
RETURNS boolean LANGUAGE plpgsql VOLATILE SET search_path='' AS $$
BEGIN
  UPDATE sct_receipt_gc_private.paths f SET state='deleted',deleted_at=pg_catalog.clock_timestamp()
  WHERE f.path=p_path AND f.state='claimed' AND NOT f.ever_referenced
    AND NOT EXISTS(SELECT 1 FROM public.payment_receipts r WHERE r.storage_path=f.path)
    AND NOT EXISTS(SELECT 1 FROM storage.objects o WHERE o.bucket_id='payment-receipts' AND o.name=f.path);
  RETURN FOUND;
END;
$$;
REVOKE ALL ON FUNCTION sct_receipt_gc_private.complete(text) FROM PUBLIC,anon,authenticated,service_role;
COMMIT;
