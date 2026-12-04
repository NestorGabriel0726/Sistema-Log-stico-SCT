-- R3.2: recipient-specific historical marker. Never resolve another user's
-- legacy fallback through auth.uid() (the actor during generation).
-- Preserve the R1 marker semantics: any assignment, including revoked,
-- disables fallback only for that user in that congregation.
CREATE OR REPLACE FUNCTION sct_notification_private.eligible(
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
         OR (NOT EXISTS (
           SELECT 1 FROM public.access_assignments history
           WHERE history.congregation_id=p_cong AND history.user_id=p_user
         ) AND EXISTS(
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
