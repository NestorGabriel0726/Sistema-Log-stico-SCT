-- R5.4-F release candidate; explicit transaction required for LOCK TABLE.
-- No scheduler, login, credential, or real worker activation.
-- Storage bytes are removed only through the Storage API.
BEGIN;
DO $guard$
BEGIN
 IF current_user<>'postgres' OR current_database()<>'postgres'
   OR pg_catalog.current_setting('server_version_num')::int/10000<>17
   OR (SELECT count(*) FROM supabase_migrations.schema_migrations)<>80
   OR NOT EXISTS(SELECT 1 FROM supabase_migrations.schema_migrations WHERE version='20261212065635')
   OR to_regnamespace('sct_receipt_gc_private') IS NOT NULL
   OR EXISTS(SELECT 1 FROM pg_roles WHERE rolname='sct_receipt_gc_executor')
   OR NOT EXISTS(SELECT 1 FROM storage.buckets WHERE id='payment-receipts' AND NOT public)
 THEN RAISE EXCEPTION 'R54_M81_INSTALL_CONTEXT'; END IF;
END;
$guard$;
CREATE SCHEMA sct_receipt_gc_private;
REVOKE ALL ON SCHEMA sct_receipt_gc_private FROM PUBLIC, anon, authenticated, service_role;
CREATE TABLE sct_receipt_gc_private.paths (
  path text PRIMARY KEY,
  ever_referenced boolean NOT NULL DEFAULT false,
  legacy_protected boolean NOT NULL DEFAULT false,
  state text NOT NULL DEFAULT 'open' CHECK (state IN ('open','claimed','deleted')),
  object_id uuid,
  object_version text,
  dispatched_at timestamptz,
  claimed_at timestamptz,
  deleted_at timestamptz,
  CHECK (state = 'open' OR (NOT ever_referenced AND NOT legacy_protected AND object_id IS NOT NULL AND claimed_at IS NOT NULL)),
  CHECK ((state = 'deleted') = (deleted_at IS NOT NULL))
);
ALTER TABLE sct_receipt_gc_private.paths ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE sct_receipt_gc_private.paths FROM PUBLIC, anon, authenticated, service_role;
-- Installation is atomic with the backfill: no writer can slip between them.
LOCK TABLE public.payment_receipts, storage.objects IN SHARE ROW EXCLUSIVE MODE;
INSERT INTO sct_receipt_gc_private.paths(path,ever_referenced)
SELECT DISTINCT storage_path,true FROM public.payment_receipts;
-- Unknown pre-install history is never treated as proof of orphanhood.
INSERT INTO sct_receipt_gc_private.paths(path,legacy_protected)
SELECT name,true FROM storage.objects WHERE bucket_id='payment-receipts'
ON CONFLICT(path) DO UPDATE SET legacy_protected=true;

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

-- Owner-only primitive; the restricted executor fixes the 24h grace.
-- Zero-age calls are solely disposable test operations.
CREATE FUNCTION sct_receipt_gc_private.claim(p_path text,p_age interval DEFAULT interval '24 hours')
RETURNS text LANGUAGE plpgsql VOLATILE SET search_path='' AS $$
DECLARE f sct_receipt_gc_private.paths%ROWTYPE;
DECLARE v_id uuid; v_version text; v_created timestamptz; v_updated timestamptz;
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
  IF f.legacy_protected THEN RETURN 'legacy_protected'; END IF;
  SELECT id,version,created_at,updated_at INTO v_id,v_version,v_created,v_updated
    FROM storage.objects WHERE bucket_id='payment-receipts' AND name=p_path;
  IF NOT FOUND THEN RETURN 'missing'; END IF;
  IF v_created IS NULL OR v_updated IS NULL OR greatest(v_created,v_updated)>pg_catalog.clock_timestamp()-p_age THEN
    RETURN 'too_young';
  END IF;
  UPDATE sct_receipt_gc_private.paths SET state='claimed',object_id=v_id,object_version=v_version,claimed_at=pg_catalog.clock_timestamp()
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
    AND o.version IS NOT DISTINCT FROM f.object_version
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
-- E3 candidate: explicit identity binding, default-off and dispatch fencing.
CREATE TABLE sct_receipt_gc_private.worker_identity (
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
 user_id uuid UNIQUE REFERENCES auth.users(id) ON DELETE RESTRICT,
 enabled boolean NOT NULL DEFAULT false,
 native_expiry_verified boolean NOT NULL DEFAULT false,
 CHECK (NOT enabled OR (user_id IS NOT NULL AND native_expiry_verified))
);
ALTER TABLE sct_receipt_gc_private.worker_identity ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE sct_receipt_gc_private.worker_identity FROM PUBLIC,anon,authenticated,service_role;
INSERT INTO sct_receipt_gc_private.worker_identity(singleton) VALUES(true);

CREATE FUNCTION sct_receipt_gc_private.is_worker()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT EXISTS(SELECT 1 FROM sct_receipt_gc_private.worker_identity w WHERE w.user_id=auth.uid())
$$;
REVOKE ALL ON FUNCTION sct_receipt_gc_private.is_worker() FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION sct_receipt_gc_private.is_worker() TO authenticated;

CREATE FUNCTION sct_receipt_gc_private.worker_can_remove(p_bucket text,p_path text,p_id uuid,p_version text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT p_bucket='payment-receipts' AND EXISTS (
   SELECT 1 FROM sct_receipt_gc_private.worker_identity w
   JOIN auth.sessions s ON s.user_id=w.user_id
   WHERE w.enabled AND w.user_id=auth.uid() AND s.id::text=auth.jwt()->>'session_id'
 ) AND EXISTS(
   SELECT 1 FROM sct_receipt_gc_private.paths f
   WHERE f.path=p_path AND f.state='claimed' AND f.dispatched_at IS NOT NULL
     AND f.object_id=p_id AND f.object_version IS NOT DISTINCT FROM p_version AND NOT f.ever_referenced
     AND NOT EXISTS(SELECT 1 FROM public.payment_receipts r WHERE r.storage_path=f.path)
 )
$$;
REVOKE ALL ON FUNCTION sct_receipt_gc_private.worker_can_remove(text,text,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION sct_receipt_gc_private.worker_can_remove(text,text,uuid,text) TO authenticated;
CREATE POLICY r54_worker_select ON storage.objects FOR SELECT TO authenticated
USING(sct_receipt_gc_private.worker_can_remove(bucket_id,name,id,version));
CREATE POLICY r54_worker_delete ON storage.objects FOR DELETE TO authenticated
USING(sct_receipt_gc_private.worker_can_remove(bucket_id,name,id,version));
CREATE POLICY r54_worker_select_fence ON storage.objects AS RESTRICTIVE FOR SELECT TO authenticated
USING(NOT sct_receipt_gc_private.is_worker() OR sct_receipt_gc_private.worker_can_remove(bucket_id,name,id,version));
CREATE POLICY r54_worker_delete_fence ON storage.objects AS RESTRICTIVE FOR DELETE TO authenticated
USING(NOT sct_receipt_gc_private.is_worker() OR sct_receipt_gc_private.worker_can_remove(bucket_id,name,id,version));
CREATE POLICY r54_worker_insert_fence ON storage.objects AS RESTRICTIVE FOR INSERT TO authenticated
WITH CHECK(NOT sct_receipt_gc_private.is_worker());
CREATE POLICY r54_worker_update_fence ON storage.objects AS RESTRICTIVE FOR UPDATE TO authenticated
USING(NOT sct_receipt_gc_private.is_worker()) WITH CHECK(NOT sct_receipt_gc_private.is_worker());

-- Owner-only controls; restricted executor exposes only the three wrappers.
CREATE FUNCTION sct_receipt_gc_private.claim_mature(p_path text)
RETURNS text LANGUAGE sql VOLATILE SET search_path='' AS $$
 SELECT sct_receipt_gc_private.claim(p_path,interval '24 hours')
$$;
REVOKE ALL ON FUNCTION sct_receipt_gc_private.claim_mature(text) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION sct_receipt_gc_private.begin_dispatch(p_path text)
RETURNS boolean LANGUAGE plpgsql VOLATILE SET search_path='' AS $$
BEGIN
 UPDATE sct_receipt_gc_private.paths f SET dispatched_at=pg_catalog.clock_timestamp()
 WHERE f.path=p_path AND f.dispatched_at IS NULL AND f.state='claimed'
   AND sct_receipt_gc_private.ready(p_path)
   AND EXISTS(SELECT 1 FROM sct_receipt_gc_private.worker_identity w WHERE w.enabled);
 RETURN FOUND;
END;
$$;
REVOKE ALL ON FUNCTION sct_receipt_gc_private.begin_dispatch(text) FROM PUBLIC,anon,authenticated,service_role;
-- A surviving object after uncertain dispatch remains quarantined.
CREATE FUNCTION sct_receipt_gc_private.recover(p_path text)
RETURNS text LANGUAGE plpgsql VOLATILE SET search_path='' AS $$
DECLARE f sct_receipt_gc_private.paths%ROWTYPE;
BEGIN
 SELECT * INTO f FROM sct_receipt_gc_private.paths WHERE path=p_path FOR UPDATE;
 IF NOT FOUND OR f.state='open' THEN RETURN 'not_claimed'; END IF;
 IF f.state='deleted' THEN RETURN 'deleted'; END IF;
 IF f.dispatched_at IS NULL THEN
   IF sct_receipt_gc_private.ready(p_path) THEN RETURN 'awaiting_dispatch'; END IF;
   RETURN 'quarantined';
 END IF;
 IF sct_receipt_gc_private.complete(p_path) THEN RETURN 'deleted'; END IF;
 RETURN 'quarantined';
END;
$$;
REVOKE ALL ON FUNCTION sct_receipt_gc_private.recover(text) FROM PUBLIC,anon,authenticated,service_role;

-- E4: final-write fence for signed/resumable superuser routes. Scoped
-- to receipt objects, no direct application DML against storage.objects.
CREATE FUNCTION sct_receipt_gc_private.object_write_guard()
RETURNS trigger LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF TG_OP='UPDATE' THEN
   IF OLD.bucket_id='payment-receipts' AND
      (NEW.bucket_id,NEW.name,NEW.version) IS DISTINCT FROM (OLD.bucket_id,OLD.name,OLD.version) THEN
     RETURN NULL;
   END IF;
 END IF;
 IF NEW.bucket_id='payment-receipts' THEN
   IF NOT sct_receipt_gc_private.touch(NEW.name,false) THEN
     -- Storage v1.96.0 explicitly handles a suppressed write as AccessDenied
     -- and removes the unpublished version. Do not throw an unclassified
     -- PostgreSQL exception through the Storage transport.
     RETURN NULL;
   END IF;
 END IF;
 RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION sct_receipt_gc_private.object_write_guard() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER r54_receipt_object_write_guard BEFORE INSERT OR UPDATE OF bucket_id,name,version
ON storage.objects FOR EACH ROW EXECUTE FUNCTION sct_receipt_gc_private.object_write_guard();

-- Separate SQL role: no login, no bypass, no application-role membership.
CREATE ROLE sct_receipt_gc_executor NOLOGIN NOINHERIT NOBYPASSRLS NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION;
GRANT USAGE ON SCHEMA sct_receipt_gc_private TO sct_receipt_gc_executor;
CREATE FUNCTION sct_receipt_gc_private.executor_claim(p_path text)
RETURNS text LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM sct_receipt_gc_private.worker_identity WHERE enabled) THEN
   RETURN 'disabled';
 END IF;
 RETURN sct_receipt_gc_private.claim_mature(p_path);
END;
$$;
CREATE FUNCTION sct_receipt_gc_private.executor_dispatch(p_path text)
RETURNS boolean LANGUAGE sql VOLATILE SECURITY DEFINER SET search_path='' AS $$
 SELECT sct_receipt_gc_private.begin_dispatch(p_path)
$$;
CREATE FUNCTION sct_receipt_gc_private.executor_recover(p_path text)
RETURNS text LANGUAGE sql VOLATILE SECURITY DEFINER SET search_path='' AS $$
 SELECT sct_receipt_gc_private.recover(p_path)
$$;
REVOKE ALL ON FUNCTION sct_receipt_gc_private.executor_claim(text),sct_receipt_gc_private.executor_dispatch(text),sct_receipt_gc_private.executor_recover(text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION sct_receipt_gc_private.executor_claim(text),sct_receipt_gc_private.executor_dispatch(text),sct_receipt_gc_private.executor_recover(text) TO sct_receipt_gc_executor;
-- Administrative custody only. No application membership or runtime login.
GRANT sct_receipt_gc_executor TO postgres WITH INHERIT FALSE, SET TRUE;
COMMIT;
