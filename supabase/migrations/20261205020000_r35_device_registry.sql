-- R3.5: no provider SDK, dispatch, publication or hosted deployment.
-- Legacy tokens have no trustworthy session/environment provenance.
DROP POLICY IF EXISTS "Users can manage their own notification devices" ON public.notification_devices;
REVOKE ALL ON public.notification_devices FROM PUBLIC, anon, authenticated, service_role;

CREATE SCHEMA sct_device_private;
REVOKE ALL ON SCHEMA sct_device_private FROM PUBLIC, anon, authenticated, service_role;
CREATE TABLE sct_device_private.bindings (
  session_id uuid PRIMARY KEY REFERENCES auth.sessions(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  congregation_id uuid REFERENCES public.congregations(id) ON DELETE CASCADE,
  device_id uuid NOT NULL DEFAULT pg_catalog.gen_random_uuid(),
  generation bigint NOT NULL DEFAULT 1 CHECK (generation > 0),
  revision bigint NOT NULL DEFAULT 0 CHECK (revision >= 0),
  closed boolean NOT NULL DEFAULT false,
  platform text CHECK (platform IN ('ANDROID','IOS','WEB','WINDOWS','MACOS')),
  token text,
  token_hash bytea UNIQUE CHECK (token_hash IS NULL OR pg_catalog.octet_length(token_hash)=32),
  expires_at timestamptz,
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  CHECK ((token IS NULL AND token_hash IS NULL AND expires_at IS NULL AND platform IS NULL)
      OR (token IS NOT NULL AND token_hash IS NOT NULL AND expires_at IS NOT NULL AND platform IS NOT NULL
          AND congregation_id IS NOT NULL AND NOT closed))
);
ALTER TABLE sct_device_private.bindings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON sct_device_private.bindings FROM PUBLIC, anon, authenticated, service_role;
CREATE INDEX r35_binding_membership ON sct_device_private.bindings(user_id,congregation_id);

-- The JWT session identifier must correspond to a live server-side session.
-- No account or session identifier is accepted as an RPC argument.
CREATE FUNCTION sct_device_private.require_session()
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid;
BEGIN
 IF auth.uid() IS NULL OR coalesce(auth.jwt()->>'session_id','') !~
   '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
 THEN RAISE EXCEPTION 'DEVICE_SESSION_REQUIRED' USING ERRCODE='42501'; END IF;
 sid := (auth.jwt()->>'session_id')::uuid;
 PERFORM 1 FROM auth.sessions s WHERE s.id=sid AND s.user_id=auth.uid()
    AND (s.not_after IS NULL OR s.not_after>pg_catalog.clock_timestamp()) FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'DEVICE_SESSION_REQUIRED' USING ERRCODE='42501'; END IF;
 RETURN sid;
END;
$$;
REVOKE ALL ON FUNCTION sct_device_private.require_session() FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION sct_device_private.require_member(p_congregation_id uuid)
RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
 PERFORM 1 FROM public.congregation_members m WHERE m.user_id=auth.uid()
   AND m.congregation_id=p_congregation_id AND m.status='ACTIVE' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'DEVICE_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION sct_device_private.require_member(uuid) FROM PUBLIC,anon,authenticated,service_role;

-- One logical installation binding per authenticated SDK session. The
-- server-generated opaque device ID is not a hardware identifier or a grant.
CREATE FUNCTION public.open_notification_device_context(p_congregation_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid; b sct_device_private.bindings%ROWTYPE;
BEGIN
 sid:=sct_device_private.require_session();
 PERFORM sct_device_private.require_member(p_congregation_id);
 PERFORM pg_catalog.pg_advisory_xact_lock(351005::bigint);
 INSERT INTO sct_device_private.bindings(session_id,user_id,congregation_id)
 VALUES(sid,auth.uid(),p_congregation_id) ON CONFLICT(session_id) DO NOTHING;
 SELECT * INTO STRICT b FROM sct_device_private.bindings WHERE session_id=sid FOR UPDATE;
 IF b.closed OR b.user_id<>auth.uid() THEN RAISE EXCEPTION 'DEVICE_SESSION_CLOSED' USING ERRCODE='42501'; END IF;
 IF b.congregation_id IS DISTINCT FROM p_congregation_id THEN
   UPDATE sct_device_private.bindings SET congregation_id=p_congregation_id,
     generation=generation+1, revision=0, token=NULL,token_hash=NULL, platform=NULL, expires_at=NULL,
     updated_at=pg_catalog.clock_timestamp() WHERE session_id=sid RETURNING * INTO b;
 END IF;
 RETURN pg_catalog.jsonb_build_object('device_id',b.device_id,'generation',b.generation,
   'revision',b.revision,'active',b.token IS NOT NULL AND b.expires_at>pg_catalog.clock_timestamp());
END;
$$;

-- Compare-and-swap prevents delayed rotation from replacing a newer token.
-- Token uniqueness is global; no cross-session takeover of a live token.
CREATE FUNCTION public.register_notification_device(p_congregation_id uuid,p_generation bigint,
 p_revision bigint,p_platform text,p_token text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid; b sct_device_private.bindings%ROWTYPE;
BEGIN
 sid:=sct_device_private.require_session();
 PERFORM sct_device_private.require_member(p_congregation_id);
 IF p_generation IS NULL OR p_revision IS NULL OR p_platform IS NULL OR
    p_platform NOT IN ('ANDROID','IOS','WEB','WINDOWS','MACOS') OR p_token IS NULL OR
    pg_catalog.length(p_token)<16 OR pg_catalog.length(p_token)>4096 OR p_token ~ '[[:space:][:cntrl:]]'
 THEN RAISE EXCEPTION 'INVALID_DEVICE_REGISTRATION' USING ERRCODE='22023'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(351005::bigint);
 SELECT * INTO b FROM sct_device_private.bindings WHERE session_id=sid FOR UPDATE;
 IF NOT FOUND OR b.closed OR b.user_id<>auth.uid() OR b.congregation_id IS DISTINCT FROM p_congregation_id
   OR b.generation<>p_generation OR b.revision<>p_revision
 THEN RAISE EXCEPTION 'STALE_DEVICE_CONTEXT' USING ERRCODE='42501'; END IF;
 -- An expired binding cannot keep a token reserved. Retain revision history.
 UPDATE sct_device_private.bindings SET token=NULL,token_hash=NULL,platform=NULL,expires_at=NULL,
   revision=revision+1,updated_at=pg_catalog.clock_timestamp()
 WHERE session_id<>sid AND token_hash=pg_catalog.sha256(pg_catalog.convert_to(p_token,'UTF8')) AND expires_at<=pg_catalog.clock_timestamp();
 BEGIN
   UPDATE sct_device_private.bindings SET token=p_token,token_hash=pg_catalog.sha256(pg_catalog.convert_to(p_token,'UTF8')),platform=p_platform,
     revision=revision+1,expires_at=pg_catalog.clock_timestamp()+interval '7 days',
     updated_at=pg_catalog.clock_timestamp() WHERE session_id=sid RETURNING revision INTO b.revision;
 EXCEPTION WHEN unique_violation THEN
   RAISE EXCEPTION 'DEVICE_TOKEN_UNAVAILABLE' USING ERRCODE='42501';
 END;
 RETURN b.revision;
END;
$$;

CREATE FUNCTION public.unregister_notification_device(p_congregation_id uuid,p_generation bigint,p_revision bigint)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid; n integer;
BEGIN
 sid:=sct_device_private.require_session();
 PERFORM pg_catalog.pg_advisory_xact_lock(351005::bigint);
 UPDATE sct_device_private.bindings SET token=NULL,token_hash=NULL,platform=NULL,expires_at=NULL,
   revision=revision+1,updated_at=pg_catalog.clock_timestamp()
 WHERE session_id=sid AND user_id=auth.uid() AND congregation_id=p_congregation_id
   AND NOT closed AND generation=p_generation AND revision=p_revision;
 GET DIAGNOSTICS n=ROW_COUNT;
 RETURN n=1;
END;
$$;

-- Explicit environment departure retires the old generation; no membership
-- permission required for releasing one's own device.
CREATE FUNCTION public.clear_notification_device_context(p_congregation_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid;
BEGIN
 sid:=sct_device_private.require_session();
 PERFORM pg_catalog.pg_advisory_xact_lock(351005::bigint);
 UPDATE sct_device_private.bindings SET congregation_id=NULL,generation=generation+1,
  revision=0,token=NULL,token_hash=NULL,platform=NULL,expires_at=NULL,updated_at=pg_catalog.clock_timestamp()
 WHERE session_id=sid AND user_id=auth.uid() AND congregation_id=p_congregation_id AND NOT closed;
END;
$$;

-- Tombstone prevents re-opening this session after explicit logout even if
-- its JWT is still cryptographically valid. Auth session deletion cascades.
CREATE FUNCTION public.close_notification_device_session()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid;
BEGIN
 sid:=sct_device_private.require_session();
 PERFORM pg_catalog.pg_advisory_xact_lock(351005::bigint);
 INSERT INTO sct_device_private.bindings(session_id,user_id,closed)
 VALUES(sid,auth.uid(),true) ON CONFLICT(session_id) DO UPDATE SET
   closed=true,congregation_id=NULL,generation=bindings.generation+1,revision=0,
   token=NULL,token_hash=NULL,platform=NULL,expires_at=NULL,updated_at=pg_catalog.clock_timestamp();
END;
$$;

REVOKE ALL ON FUNCTION public.open_notification_device_context(uuid),
 public.register_notification_device(uuid,bigint,bigint,text,text),
 public.unregister_notification_device(uuid,bigint,bigint),
 public.clear_notification_device_context(uuid),public.close_notification_device_session()
 FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.open_notification_device_context(uuid),
 public.register_notification_device(uuid,bigint,bigint,text,text),
 public.unregister_notification_device(uuid,bigint,bigint),
 public.clear_notification_device_context(uuid),public.close_notification_device_session() TO authenticated;

-- Membership removal and inactive status retire the binding in the same
-- transaction. Event permission changes do not grant notification eligibility;
-- R3.6 must recheck R3.2 recipient eligibility at delivery.
CREATE FUNCTION sct_device_private.retire_membership()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF TG_OP='DELETE' OR NEW.status<>'ACTIVE' OR NEW.user_id IS DISTINCT FROM OLD.user_id
   OR NEW.congregation_id IS DISTINCT FROM OLD.congregation_id THEN
   UPDATE sct_device_private.bindings SET congregation_id=NULL,generation=generation+1,
     revision=0,token=NULL,token_hash=NULL,platform=NULL,expires_at=NULL,updated_at=pg_catalog.clock_timestamp()
   WHERE user_id=OLD.user_id AND congregation_id=OLD.congregation_id AND NOT closed;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF;
 RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION sct_device_private.retire_membership() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER r35_retire_membership AFTER UPDATE OR DELETE ON public.congregation_members
 FOR EACH ROW EXECUTE FUNCTION sct_device_private.retire_membership();

-- Internal eligibility projection for a future dispatch implementation;
-- inaccessible to clients, no token sent or returned by any public API.
CREATE VIEW sct_device_private.active_bindings WITH (security_invoker=true) AS
 SELECT b.session_id,b.user_id,b.congregation_id,b.device_id,b.platform,b.token,b.expires_at
 FROM sct_device_private.bindings b JOIN auth.sessions s ON s.id=b.session_id AND s.user_id=b.user_id
 JOIN public.congregation_members m ON m.user_id=b.user_id AND m.congregation_id=b.congregation_id
 WHERE NOT b.closed AND b.token IS NOT NULL AND b.expires_at>pg_catalog.clock_timestamp()
   AND (s.not_after IS NULL OR s.not_after>pg_catalog.clock_timestamp()) AND m.status='ACTIVE';
REVOKE ALL ON sct_device_private.active_bindings FROM PUBLIC,anon,authenticated,service_role;
