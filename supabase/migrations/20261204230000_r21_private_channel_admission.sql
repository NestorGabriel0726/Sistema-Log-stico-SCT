-- R2.1-F7: channel admission only. Preserve all existing business-table RLS
-- and ACLs. Hosted Realtime must separately have public access disabled.
-- Apply only after inspecting existing realtime.messages policies.
DO $r21$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
        WHERE n.nspname='realtime' AND c.relname='messages' AND c.relrowsecurity
    ) THEN
        RAISE EXCEPTION 'R21_REALTIME_MESSAGES_RLS_REQUIRED';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_policies
        WHERE schemaname='realtime' AND tablename='messages') THEN
        RAISE EXCEPTION 'R21_REVIEW_EXISTING_REALTIME_POLICIES';
    END IF;
END;
$r21$;

CREATE POLICY sct_r21_private_channel_read
ON realtime.messages FOR SELECT TO authenticated
USING (
    (SELECT auth.uid()) IS NOT NULL
    AND extension = 'broadcast'
    AND (SELECT realtime.topic()) LIKE 'sct-r21-%'
);
-- No INSERT policy, new grants, Presence policy, or managed tenant update.
-- Postgres Changes authorization is still checked against source-table RLS.
