-- E.3: departure schedules are civil times (minutes since midnight).
-- One row per vehicle/day; no row means "Não informado".
CREATE TABLE public.vehicle_day_schedules (
    vehicle_id uuid NOT NULL REFERENCES public.vehicles(id) ON DELETE CASCADE,
    event_day_id uuid NOT NULL REFERENCES public.event_days(id) ON DELETE CASCADE,
    departure_minutes integer NOT NULL CHECK (departure_minutes BETWEEN 0 AND 1439),
    PRIMARY KEY(vehicle_id,event_day_id)
);
ALTER TABLE public.vehicle_day_schedules ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.vehicle_day_schedules FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.vehicle_day_schedules TO authenticated,service_role;
CREATE POLICY vehicle_day_schedules_read ON public.vehicle_day_schedules FOR SELECT TO authenticated
USING (EXISTS (SELECT 1 FROM public.vehicles v JOIN public.event_days d ON d.event_id=v.event_id
               WHERE v.id=vehicle_id AND d.id=event_day_id));
CREATE FUNCTION public.set_vehicle_day_departure(
    p_vehicle_id uuid,p_event_day_id uuid,p_departure_minutes integer
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v_event public.events%ROWTYPE; v_vehicle public.vehicles%ROWTYPE; v_before integer;
BEGIN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'PERMISSION_DENIED'; END IF;
    SELECT e.* INTO v_event FROM public.events e JOIN public.vehicles v ON v.event_id=e.id
       WHERE v.id=p_vehicle_id FOR SHARE OF e;
    IF NOT FOUND THEN RAISE EXCEPTION 'VEHICLE_NOT_FOUND'; END IF;
    IF NOT public.is_environment_admin(v_event.congregation_id) AND NOT public.is_event_coordinator(v_event.id)
      THEN RAISE EXCEPTION 'PERMISSION_DENIED'; END IF;
    IF v_event.status IN ('ARCHIVED','COMPLETED') THEN RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS'; END IF;
    SELECT * INTO v_vehicle FROM public.vehicles WHERE id=p_vehicle_id AND event_id=v_event.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'VEHICLE_NOT_FOUND'; END IF;
    IF v_vehicle.status<>'ACTIVE' THEN RAISE EXCEPTION 'VEHICLE_INACTIVE'; END IF;
    IF NOT EXISTS(SELECT 1 FROM public.event_days WHERE id=p_event_day_id AND event_id=v_event.id)
      THEN RAISE EXCEPTION 'DAY_DOES_NOT_BELONG_TO_EVENT'; END IF;
    IF p_departure_minutes IS NOT NULL AND p_departure_minutes NOT BETWEEN 0 AND 1439
      THEN RAISE EXCEPTION 'INVALID_DEPARTURE_MINUTES'; END IF;
    SELECT departure_minutes INTO v_before FROM public.vehicle_day_schedules
      WHERE vehicle_id=p_vehicle_id AND event_day_id=p_event_day_id;
    IF p_departure_minutes IS NULL THEN
      DELETE FROM public.vehicle_day_schedules WHERE vehicle_id=p_vehicle_id AND event_day_id=p_event_day_id;
    ELSE
      INSERT INTO public.vehicle_day_schedules(vehicle_id,event_day_id,departure_minutes)
      VALUES(p_vehicle_id,p_event_day_id,p_departure_minutes)
      ON CONFLICT(vehicle_id,event_day_id) DO UPDATE SET departure_minutes=excluded.departure_minutes;
    END IF;
    IF v_before IS DISTINCT FROM p_departure_minutes THEN
      INSERT INTO public.audit_logs(congregation_id,event_id,actor_user_id,action,entity_type,entity_id,before_data,after_data)
      VALUES(v_event.congregation_id,v_event.id,auth.uid(),'SET_VEHICLE_DAY_DEPARTURE','vehicles',p_vehicle_id,
        jsonb_build_object('event_day_id',p_event_day_id,'departure_minutes',v_before),
        jsonb_build_object('event_day_id',p_event_day_id,'departure_minutes',p_departure_minutes));
    END IF;
    RETURN jsonb_build_object('success',true,'vehicle_id',p_vehicle_id,'event_day_id',p_event_day_id,
        'departure_minutes',p_departure_minutes);
END;
$$;
REVOKE ALL ON FUNCTION public.set_vehicle_day_departure(uuid,uuid,integer) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.set_vehicle_day_departure(uuid,uuid,integer) TO authenticated,service_role;
-- Touch the visible parent after changes, so existing vehicle subscriptions
-- also refresh when a schedule is cleared (DELETE RLS limitations).
CREATE FUNCTION public.trg_notify_vehicle_schedule_change()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
    IF TG_OP='DELETE' THEN
      UPDATE public.vehicles SET updated_at=clock_timestamp() WHERE id=OLD.vehicle_id;
    ELSE
      UPDATE public.vehicles SET updated_at=clock_timestamp() WHERE id=NEW.vehicle_id;
    END IF;
    RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.trg_notify_vehicle_schedule_change() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER trg_notify_vehicle_schedule_change AFTER INSERT OR UPDATE OR DELETE ON public.vehicle_day_schedules
FOR EACH ROW EXECUTE FUNCTION public.trg_notify_vehicle_schedule_change();
