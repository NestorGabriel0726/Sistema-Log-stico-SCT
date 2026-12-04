-- R2.1-F3 experiment: disposable Actions stack only, NOT a migration.
BEGIN;
DO $$
BEGIN
    IF current_database() <> 'postgres' OR inet_server_port() <> 5432 THEN
        RAISE EXCEPTION 'Unexpected local database context';
    END IF;
    IF to_regclass('_realtime.tenants') IS NULL OR
       to_regclass('realtime.messages') IS NULL THEN
        RAISE EXCEPTION 'Local Realtime catalogs unavailable';
    END IF;
    IF (SELECT count(*) FROM _realtime.tenants) <> 1 THEN
        RAISE EXCEPTION 'Expected exactly one disposable Realtime tenant';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_class c JOIN pg_namespace ns ON ns.oid=c.relnamespace
        WHERE ns.nspname='realtime' AND c.relname='messages' AND c.relrowsecurity
    ) THEN
        RAISE EXCEPTION 'Realtime messages must already have RLS enabled';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_policies
               WHERE schemaname='realtime' AND tablename='messages') THEN
        RAISE EXCEPTION 'Unexpected pre-existing Realtime message policies';
    END IF;
    UPDATE _realtime.tenants SET private_only=true;
END;
$$;
-- No new grants, writes or changes to the original business-table RLS.
-- Private channel admission is not row authorization: CDC still uses RLS.
CREATE POLICY sct_r21_private_channel_read
ON realtime.messages FOR SELECT TO authenticated
USING (
    (SELECT auth.uid()) IS NOT NULL
    AND extension = 'broadcast'
    AND (SELECT realtime.topic()) LIKE 'sct-r21-%'
);
COMMIT;
