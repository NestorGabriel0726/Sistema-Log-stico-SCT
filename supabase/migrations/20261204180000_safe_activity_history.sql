-- H.2: expose only the safe display projection of the existing audit log.
-- Existing RLS applies on both audit_logs and profiles; no new role gains access.
CREATE VIEW public.event_activity_history WITH (security_invoker=true) AS
SELECT a.id,a.event_id,a.action,a.created_at,
       CASE WHEN a.actor_user_id IS NULL THEN 'Sistema'
            ELSE coalesce(nullif(btrim(p.full_name),''),'Usuário (nome indisponível)') END AS actor_name
FROM public.audit_logs a
LEFT JOIN public.profiles p ON p.id=a.actor_user_id
WHERE a.event_id IS NOT NULL;
REVOKE ALL ON public.event_activity_history FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.event_activity_history TO authenticated,service_role;
