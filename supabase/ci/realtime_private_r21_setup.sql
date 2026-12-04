-- R2.1-F7: verify the deployed migration in the disposable stack.
-- This file no longer creates any policy. The production migration is
-- exercised by both CI workflows; runtime settings remain local-only.
DO $r21$
BEGIN
    IF current_database() <> 'postgres' OR current_setting('port') <> '5432'
       OR inet_server_addr() IS NOT NULL OR current_user <> 'supabase_admin' THEN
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
    IF NOT has_table_privilege(current_user, '_realtime.tenants', 'UPDATE') THEN
        RAISE EXCEPTION 'R21_ADMIN_TENANT_UPDATE_DENIED';
    END IF;
    RAISE NOTICE 'R21_STAGE tenant_preflight';
    IF (SELECT count(*) FROM pg_policies WHERE schemaname='realtime'
         AND tablename='messages') <> 1 OR NOT EXISTS (
        SELECT 1 FROM pg_policies WHERE schemaname='realtime' AND tablename='messages'
          AND policyname='sct_r21_private_channel_read' AND cmd='SELECT'
          AND roles=ARRAY['authenticated']::name[]
          AND with_check IS NULL
    ) THEN
        RAISE EXCEPTION 'R21_PRIVATE_POLICY_NOT_SET';
    END IF;
    RAISE NOTICE 'R21_STAGE migrated_policy_verified';
END;
$r21$;
