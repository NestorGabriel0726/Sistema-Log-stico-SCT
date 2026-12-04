-- H: one settings mutation changes only the supplied flags.
-- A null means unchanged, not false. The event lock serializes coordinators.
CREATE FUNCTION public.patch_event_checkin_settings(
  p_event_id uuid, p_captain_checkin_enabled boolean DEFAULT NULL,
  p_helper_checkin_enabled boolean DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v_event public.events%ROWTYPE; v_after public.events%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'PERMISSION_DENIED'; END IF;
  SELECT * INTO v_event FROM public.events WHERE id=p_event_id FOR UPDATE;
  IF NOT FOUND OR NOT public.is_event_coordinator(p_event_id)
    THEN RAISE EXCEPTION 'PERMISSION_DENIED'; END IF;
  IF v_event.status IN ('ARCHIVED','COMPLETED') THEN
    RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
  END IF;
  IF p_captain_checkin_enabled IS NULL AND p_helper_checkin_enabled IS NULL THEN
    RAISE EXCEPTION 'INVALID_CHECKIN_SETTINGS';
  END IF;
  UPDATE public.events SET
    captain_checkin_enabled=coalesce(p_captain_checkin_enabled,v_event.captain_checkin_enabled),
    helper_checkin_enabled=coalesce(p_helper_checkin_enabled,v_event.helper_checkin_enabled),
    updated_at=now()
    WHERE id=p_event_id RETURNING * INTO v_after;
  IF (v_after.captain_checkin_enabled,v_after.helper_checkin_enabled)
     IS DISTINCT FROM (v_event.captain_checkin_enabled,v_event.helper_checkin_enabled) THEN
    INSERT INTO public.audit_logs(congregation_id,event_id,actor_user_id,action,entity_type,entity_id,before_data,after_data)
    VALUES(v_event.congregation_id,p_event_id,auth.uid(),'UPDATE_CHECKIN_SETTINGS','events',p_event_id,
      jsonb_build_object('captain_checkin_enabled',v_event.captain_checkin_enabled,'helper_checkin_enabled',v_event.helper_checkin_enabled),
      jsonb_build_object('captain_checkin_enabled',v_after.captain_checkin_enabled,'helper_checkin_enabled',v_after.helper_checkin_enabled));
  END IF;
  RETURN jsonb_build_object('success',true,'event_id',p_event_id,
    'captain_checkin_enabled',v_after.captain_checkin_enabled,'helper_checkin_enabled',v_after.helper_checkin_enabled);
END;
$$;
REVOKE ALL ON FUNCTION public.patch_event_checkin_settings(uuid,boolean,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.patch_event_checkin_settings(uuid,boolean,boolean) TO authenticated,service_role;
