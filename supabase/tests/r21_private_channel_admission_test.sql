BEGIN;
SELECT plan(6);
SELECT ok(EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='realtime' AND c.relname='messages' AND c.relrowsecurity
), 'Realtime messages RLS remains enabled');
SELECT is((SELECT count(*) FROM pg_policies
    WHERE schemaname='realtime' AND tablename='messages'), 1::bigint,
    'Only the scoped private admission policy exists');
SELECT ok(EXISTS (
    SELECT 1 FROM pg_policies WHERE schemaname='realtime' AND tablename='messages'
    AND policyname='sct_r21_private_channel_read' AND cmd='SELECT'
    AND roles=ARRAY['authenticated']::name[] AND with_check IS NULL
    AND position('auth.uid()' in qual)>0 AND position('IS NOT NULL' in qual)>0
    AND position('broadcast' in qual)>0 AND position('sct-r21-%' in qual)>0
    AND position('realtime.topic()' in qual)>0
), 'Policy requires authenticated identity, broadcast extension and reserved topic');
SELECT is((SELECT count(*) FROM pg_policies
    WHERE schemaname='realtime' AND tablename='messages' AND cmd<>'SELECT'),
    0::bigint, 'No channel write or ALL policy');
SELECT is((SELECT count(*) FROM pg_publication_tables
    WHERE pubname='supabase_realtime'), 10::bigint,
    'Published table count remains ten');
SELECT ok(EXISTS (
    SELECT 1 FROM pg_publication WHERE pubname='supabase_realtime'
    AND NOT puballtables AND pubinsert AND pubupdate AND NOT pubdelete AND NOT pubtruncate
), 'Publication still allows INSERT/UPDATE only');
SELECT * FROM finish();
ROLLBACK;
