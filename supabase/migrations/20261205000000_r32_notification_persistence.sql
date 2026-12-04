-- R3.2: private, transaction-bound notification persistence.
-- Existing untrusted legacy rows are retained but quarantined (no occurrence).
-- No change to publication, business RPC bodies, roles or device registration.
ALTER TABLE public.notifications
  ADD COLUMN congregation_id uuid REFERENCES public.congregations(id) ON DELETE CASCADE,
  ADD COLUMN occurrence_key text,
  ADD COLUMN audience text,
  ADD COLUMN scope_vehicle_ids uuid[] NOT NULL DEFAULT '{}'::uuid[],
  ADD COLUMN priority text NOT NULL DEFAULT 'NORMAL';
ALTER TABLE public.notifications ADD CONSTRAINT notification_server_contract
 CHECK (occurrence_key IS NOT NULL AND congregation_id IS NOT NULL
   AND audience IS NOT NULL AND audience IN ('EVENT','VEHICLE','FINANCE','ACCESS')
   AND priority IN ('NORMAL','HIGH')
   AND ((audience='ACCESS' AND event_id IS NULL AND cardinality(scope_vehicle_ids)=0)
        OR (audience<>'ACCESS' AND event_id IS NOT NULL
            AND ((audience='VEHICLE' AND cardinality(scope_vehicle_ids)>0)
                 OR (audience<>'VEHICLE' AND cardinality(scope_vehicle_ids)=0))))) NOT VALID;
-- NOT VALID does not permit new invalid rows. Existing legacy rows remain hidden.
CREATE UNIQUE INDEX notification_recipient_occurrence
 ON public.notifications(recipient_user_id,occurrence_key);
CREATE INDEX notification_environment_history
 ON public.notifications(recipient_user_id,congregation_id,created_at DESC,id DESC)
 WHERE occurrence_key IS NOT NULL;

CREATE SCHEMA sct_notification_private;
REVOKE ALL ON SCHEMA sct_notification_private FROM PUBLIC,anon,authenticated,service_role;
GRANT USAGE ON SCHEMA sct_notification_private TO authenticated;

-- Internal eligibility is intentionally NOT a callable API. Match the R1
-- active membership, canonical assignment coverage and legacy fallback.
-- Vehicle alerts require explicit authorized vehicle scope for captain roles;
-- the visual staff names/person IDs are never used to grant access.
CREATE FUNCTION sct_notification_private.eligible(
 p_user uuid,p_cong uuid,p_event uuid,p_audience text,p_vehicles uuid[]
) RETURNS boolean LANGUAGE sql STABLE SET search_path='' AS $$
 SELECT EXISTS (
   SELECT 1 FROM public.congregation_members m
   WHERE m.user_id=p_user AND m.congregation_id=p_cong AND m.status='ACTIVE'
   AND (
     (p_audience='ACCESS' AND p_event IS NULL)
     OR (p_audience IN ('EVENT','VEHICLE','FINANCE')
       AND EXISTS(SELECT 1 FROM public.events e WHERE e.id=p_event AND e.congregation_id=p_cong)
       AND (
         m.role='ADMIN'
         OR EXISTS (
           SELECT 1 FROM public.access_assignments a
           WHERE a.user_id=p_user AND a.congregation_id=p_cong AND a.revoked_at IS NULL
             AND public.assignment_covers_event(a.id,p_event)
             AND (a.role IN ('COORDINATOR','COORDINATOR_HELPER')
               OR (a.role IN ('BUS_CAPTAIN','CAPTAIN_HELPER')
                   AND (p_audience='EVENT' OR (p_audience='VEHICLE' AND EXISTS (
                     SELECT 1 FROM public.access_assignment_vehicles av
                     JOIN public.vehicles v ON v.id=av.vehicle_id
                     WHERE av.assignment_id=a.id AND v.event_id=p_event
                       AND av.vehicle_id=ANY(p_vehicles)
                   )))))
         )
         OR (NOT public.has_entered_access_assignment_model(p_cong) AND EXISTS(
           SELECT 1 FROM public.event_staff es WHERE es.user_id=p_user AND es.event_id=p_event
             AND (es.role IN ('COORDINATOR','COORDINATOR_HELPER')
               OR (p_audience='EVENT' AND es.role IN ('BUS_CAPTAIN','CAPTAIN_HELPER')))
         ))
       )
     )
   )
 );
$$;
REVOKE ALL ON FUNCTION sct_notification_private.eligible(uuid,uuid,uuid,text,uuid[]) FROM PUBLIC,anon,authenticated,service_role;

-- A policy helper is only callable for the authenticated caller's own
-- authority; never accepts another user's identity.
CREATE FUNCTION sct_notification_private.can_read(
 p_cong uuid,p_event uuid,p_audience text,p_vehicles uuid[]
) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT auth.uid() IS NOT NULL AND
 sct_notification_private.eligible(auth.uid(),p_cong,p_event,p_audience,p_vehicles);
$$;
REVOKE ALL ON FUNCTION sct_notification_private.can_read(uuid,uuid,text,uuid[]) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION sct_notification_private.can_read(uuid,uuid,text,uuid[]) TO authenticated;
DROP POLICY "Users can view and manage their own notifications" ON public.notifications;
REVOKE ALL ON public.notifications FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.notifications TO authenticated;
CREATE POLICY sct_notification_read ON public.notifications FOR SELECT TO authenticated
 USING (recipient_user_id=auth.uid() AND occurrence_key IS NOT NULL
   AND sct_notification_private.can_read(congregation_id,event_id,audience,scope_vehicle_ids));

CREATE FUNCTION public.mark_notification_read(p_congregation_id uuid,p_notification_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v_count integer;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION 'PERMISSION_DENIED'; END IF;
 UPDATE public.notifications n SET read_at=coalesce(n.read_at,pg_catalog.statement_timestamp())
 WHERE n.id=p_notification_id AND n.recipient_user_id=auth.uid()
   AND n.congregation_id=p_congregation_id AND n.occurrence_key IS NOT NULL
   AND sct_notification_private.can_read(n.congregation_id,n.event_id,n.audience,n.scope_vehicle_ids);
 GET DIAGNOSTICS v_count=ROW_COUNT;
 RETURN v_count=1;
END;
$$;
CREATE FUNCTION public.mark_all_notifications_read(p_congregation_id uuid,p_through timestamptz)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v_count integer;
BEGIN
 IF auth.uid() IS NULL OR p_through IS NULL OR p_through>pg_catalog.statement_timestamp()
 THEN RAISE EXCEPTION 'INVALID_NOTIFICATION_READ_CUTOFF'; END IF;
 UPDATE public.notifications n SET read_at=pg_catalog.statement_timestamp()
 WHERE n.recipient_user_id=auth.uid() AND n.congregation_id=p_congregation_id
   AND n.occurrence_key IS NOT NULL AND n.read_at IS NULL AND n.created_at<=p_through
   AND sct_notification_private.can_read(n.congregation_id,n.event_id,n.audience,n.scope_vehicle_ids);
 GET DIAGNOSTICS v_count=ROW_COUNT;
 RETURN v_count;
END;
$$;
REVOKE ALL ON FUNCTION public.mark_notification_read(uuid,uuid),public.mark_all_notifications_read(uuid,timestamptz)
 FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.mark_notification_read(uuid,uuid),public.mark_all_notifications_read(uuid,timestamptz) TO authenticated;

-- Server only: a closed type vocabulary with fixed, privacy-minimal text.
-- One row per recipient + source occurrence. The source key never includes
-- the actor, amount, name, document, audit payload or device token.
CREATE FUNCTION sct_notification_private.emit(
 p_cong uuid,p_event uuid,p_type text,p_audience text,p_vehicles uuid[],
 p_key text,p_target uuid DEFAULT NULL
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v_title text; v_priority text:='NORMAL';
BEGIN
 v_title:=CASE p_type
  WHEN 'EVENT_UPDATED' THEN 'Evento atualizado'
  WHEN 'VEHICLE_UPDATED' THEN 'Veículo atualizado'
  WHEN 'DEPARTURE_CHANGED' THEN 'Horário de saída atualizado'
  WHEN 'VEHICLE_STAFF_CHANGED' THEN 'Equipe do veículo atualizada'
  WHEN 'PASSENGER_ALLOCATED' THEN 'Lista de embarque atualizada'
  WHEN 'PASSENGER_RELOCATED' THEN 'Realocação registrada'
  WHEN 'PASSENGER_SUBSTITUTED' THEN 'Substituição registrada'
  WHEN 'PASSENGER_WITHDRAWN' THEN 'Desistência registrada'
  WHEN 'FINANCIAL_STATUS_CHANGED' THEN 'Registro financeiro atualizado'
  WHEN 'PAYMENT_VOIDED' THEN 'Estorno registrado'
  WHEN 'ACCESS_GRANTED' THEN 'Acesso atualizado'
  WHEN 'ACCESS_CHANGED' THEN 'Acesso atualizado'
  WHEN 'ACCESS_REVOKED' THEN 'Acesso atualizado'
 END;
 IF v_title IS NULL OR p_key IS NULL THEN RAISE EXCEPTION 'INVALID_NOTIFICATION_SOURCE'; END IF;
 IF p_type IN ('DEPARTURE_CHANGED','PASSENGER_RELOCATED','PASSENGER_SUBSTITUTED',
   'PASSENGER_WITHDRAWN','PAYMENT_VOIDED','ACCESS_CHANGED','ACCESS_REVOKED') THEN v_priority:='HIGH'; END IF;
 INSERT INTO public.notifications(recipient_user_id,congregation_id,event_id,type,title,body,
   occurrence_key,audience,scope_vehicle_ids,priority,created_at)
 SELECT m.user_id,p_cong,p_event,p_type,v_title,
   CASE WHEN p_audience='ACCESS' THEN 'Consulte suas permissões atuais no SCT.'
        ELSE 'Consulte as informações atualizadas no SCT.' END,
   p_key,p_audience,p_vehicles,v_priority,pg_catalog.clock_timestamp()
 FROM public.congregation_members m
 WHERE m.congregation_id=p_cong AND m.status='ACTIVE'
   AND (p_target IS NULL OR m.user_id=p_target)
   AND sct_notification_private.eligible(m.user_id,p_cong,p_event,p_audience,p_vehicles)
 ORDER BY m.user_id
 ON CONFLICT (recipient_user_id,occurrence_key) DO NOTHING;
END;
$$;
REVOKE ALL ON FUNCTION sct_notification_private.emit(uuid,uuid,text,text,uuid[],text,uuid)
 FROM PUBLIC,anon,authenticated,service_role;

-- A trusted audit insert is part of the business transaction. No new
-- business RPC privileges. The audit id is the occurrence identifier.
CREATE FUNCTION sct_notification_private.from_audit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v_cong uuid; v_type text; v_audience text; v_vehicles uuid[]:='{}';
BEGIN
 IF auth.uid() IS NULL OR NEW.actor_user_id IS DISTINCT FROM auth.uid() OR NEW.event_id IS NULL THEN RETURN NEW; END IF;
 SELECT e.congregation_id INTO v_cong FROM public.events e WHERE e.id=NEW.event_id;
 IF v_cong IS NULL OR (NEW.congregation_id IS NOT NULL AND NEW.congregation_id<>v_cong) THEN RETURN NEW; END IF;
 v_type:=CASE NEW.action
   WHEN 'CREATE_VEHICLE' THEN 'VEHICLE_UPDATED'
   WHEN 'UPDATE_VEHICLE' THEN 'VEHICLE_UPDATED'
   WHEN 'SET_VEHICLE_DAY_DEPARTURE' THEN 'DEPARTURE_CHANGED'
   WHEN 'ASSIGN_VEHICLE_OPERATIONAL_STAFF' THEN 'VEHICLE_STAFF_CHANGED'
   WHEN 'ALLOCATE_PASSENGER' THEN 'PASSENGER_ALLOCATED'
   WHEN 'RELOCATE_PASSENGER' THEN 'PASSENGER_RELOCATED'
   WHEN 'SUBSTITUTE_PASSENGER' THEN 'PASSENGER_SUBSTITUTED'
   WHEN 'MARK_DESISTED' THEN 'PASSENGER_WITHDRAWN'
   WHEN 'RECORD_PAYMENT' THEN 'FINANCIAL_STATUS_CHANGED'
   WHEN 'RECONCILE_PAYMENT_ALLOCATIONS' THEN 'FINANCIAL_STATUS_CHANGED'
   WHEN 'VOID_PAYMENT' THEN 'PAYMENT_VOIDED'
 END;
 IF v_type IS NULL THEN RETURN NEW; END IF;
 IF NEW.before_data IS NOT NULL AND NEW.before_data=NEW.after_data THEN RETURN NEW; END IF;
 IF v_type IN ('FINANCIAL_STATUS_CHANGED','PAYMENT_VOIDED') THEN
   IF NEW.entity_type<>'payments' OR NOT EXISTS (
     SELECT 1 FROM public.payments py JOIN public.passages p ON p.id=py.passage_id
     WHERE py.id=NEW.entity_id AND p.event_id=NEW.event_id) THEN RETURN NEW; END IF;
   v_audience:='FINANCE';
 ELSE
   v_audience:='VEHICLE';
   -- Resolve authoritative vehicle/event relationships. Audit JSON only
   -- contributes candidate UUIDs; never copied to the notification.
   SELECT coalesce(array_agg(DISTINCT v.id ORDER BY v.id),'{}'::uuid[]) INTO v_vehicles
   FROM public.vehicles v WHERE v.event_id=NEW.event_id AND (
     (NEW.entity_type='vehicles' AND v.id=NEW.entity_id)
     OR (NEW.entity_type='passenger_allocations' AND (
       EXISTS(SELECT 1 FROM public.passenger_allocations a WHERE a.id=NEW.entity_id AND a.vehicle_id=v.id)
       OR v.id=public.try_parse_uuid(NEW.before_data->>'vehicle_id')
       OR v.id=public.try_parse_uuid(NEW.after_data->>'vehicle_id')
       OR EXISTS(SELECT 1 FROM public.passenger_allocations a
         WHERE a.id=public.try_parse_uuid(NEW.after_data->>'new_allocation_id') AND a.vehicle_id=v.id)
     )));
   IF cardinality(v_vehicles)=0 THEN RETURN NEW; END IF;
 END IF;
 PERFORM sct_notification_private.emit(v_cong,NEW.event_id,v_type,v_audience,v_vehicles,'audit:'||NEW.id::text);
 RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION sct_notification_private.from_audit() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER sct_notification_from_audit AFTER INSERT ON public.audit_logs
 FOR EACH ROW EXECUTE FUNCTION sct_notification_private.from_audit();

-- Events can also be edited by the existing authorized direct table path.
-- Exclude timestamp-only changes and financial-only fields from general alerts.
CREATE FUNCTION sct_notification_private.from_event()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF auth.uid() IS NULL OR NOT public.is_event_coordinator(NEW.id) THEN RETURN NEW; END IF;
 IF (NEW.theme,NEW.type,NEW.start_date,NEW.end_date,NEW.status,NEW.timezone,
      NEW.passage_deadline,NEW.preliminary_list_deadline,NEW.final_list_deadline,
      NEW.captain_checkin_enabled,NEW.helper_checkin_enabled)
 IS DISTINCT FROM
    (OLD.theme,OLD.type,OLD.start_date,OLD.end_date,OLD.status,OLD.timezone,
      OLD.passage_deadline,OLD.preliminary_list_deadline,OLD.final_list_deadline,
      OLD.captain_checkin_enabled,OLD.helper_checkin_enabled) THEN
   PERFORM sct_notification_private.emit(NEW.congregation_id,NEW.id,'EVENT_UPDATED','EVENT','{}',
     'event:'||NEW.id::text||':'||pg_catalog.pg_current_xact_id()::text);
 END IF;
 RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION sct_notification_private.from_event() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER sct_notification_from_event AFTER UPDATE ON public.events
 FOR EACH ROW EXECUTE FUNCTION sct_notification_private.from_event();

-- Generic access notice to the affected account only; no event IDs or
-- assignment details. Coalesce child changes in the same transaction.
CREATE FUNCTION sct_notification_private.from_access()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v_assignment public.access_assignments%ROWTYPE; v_type text; v_key text;
BEGIN
 IF auth.uid() IS NULL THEN RETURN NULL; END IF;
 IF TG_TABLE_NAME='access_assignments' THEN
   v_assignment:=NEW;
   IF TG_OP='INSERT' THEN v_type:='ACCESS_GRANTED';
   ELSIF OLD.revoked_at IS NULL AND NEW.revoked_at IS NOT NULL THEN v_type:='ACCESS_REVOKED';
   ELSIF (OLD.role,OLD.scope_kind,OLD.check_in_authorized,OLD.check_out_authorized,OLD.revoked_at)
      IS DISTINCT FROM (NEW.role,NEW.scope_kind,NEW.check_in_authorized,NEW.check_out_authorized,NEW.revoked_at)
      THEN v_type:='ACCESS_CHANGED';
   ELSE RETURN NULL; END IF;
 ELSE
   IF TG_OP='UPDATE' AND to_jsonb(NEW)=to_jsonb(OLD) THEN RETURN NULL; END IF;
   IF TG_OP='DELETE' THEN SELECT * INTO v_assignment FROM public.access_assignments WHERE id=OLD.assignment_id;
   ELSE SELECT * INTO v_assignment FROM public.access_assignments WHERE id=NEW.assignment_id; END IF;
   IF v_assignment.id IS NULL OR v_assignment.revoked_at IS NOT NULL THEN RETURN NULL; END IF;
   v_type:='ACCESS_CHANGED';
 END IF;
 v_key:='access:'||v_assignment.id::text||':'||pg_catalog.pg_current_xact_id()::text;
 -- Child inserts during initial grant are part of that same occurrence.
 IF v_type='ACCESS_CHANGED' AND EXISTS (SELECT 1 FROM public.notifications n
   WHERE n.recipient_user_id=v_assignment.user_id AND n.occurrence_key=v_key||':ACCESS_GRANTED') THEN RETURN NULL; END IF;
 PERFORM sct_notification_private.emit(v_assignment.congregation_id,NULL,v_type,'ACCESS','{}',
   v_key||':'||v_type,v_assignment.user_id);
 RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION sct_notification_private.from_access() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER sct_notification_access_parent AFTER INSERT OR UPDATE ON public.access_assignments
 FOR EACH ROW EXECUTE FUNCTION sct_notification_private.from_access();
CREATE TRIGGER sct_notification_access_event AFTER INSERT OR UPDATE OR DELETE ON public.access_assignment_events
 FOR EACH ROW EXECUTE FUNCTION sct_notification_private.from_access();
CREATE TRIGGER sct_notification_access_permission AFTER INSERT OR UPDATE OR DELETE ON public.access_assignment_permissions
 FOR EACH ROW EXECUTE FUNCTION sct_notification_private.from_access();
CREATE TRIGGER sct_notification_access_vehicle AFTER INSERT OR UPDATE OR DELETE ON public.access_assignment_vehicles
 FOR EACH ROW EXECUTE FUNCTION sct_notification_private.from_access();
