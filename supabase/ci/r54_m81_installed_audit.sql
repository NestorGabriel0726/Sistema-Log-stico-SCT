-- Read-only catalog and default-off behavior with a rollback-only denial probe.
BEGIN;
DO $audit$
DECLARE s oid := 'sct_receipt_gc_private'::regnamespace;
BEGIN
 IF NOT EXISTS (SELECT 1 FROM sct_receipt_gc_private.worker_identity WHERE singleton AND user_id IS NULL AND NOT enabled AND NOT native_expiry_verified)
 OR (SELECT count(*) FROM sct_receipt_gc_private.worker_identity)<>1
 OR NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='sct_receipt_gc_executor'
   AND NOT rolcanlogin AND NOT rolinherit AND NOT rolbypassrls AND NOT rolsuper AND NOT rolcreaterole AND NOT rolcreatedb AND NOT rolreplication)
 OR EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid JOIN pg_roles u ON u.oid=m.member
   WHERE r.rolname='sct_receipt_gc_executor' AND (u.rolname<>'postgres' OR m.inherit_option OR NOT m.set_option))
 OR EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles u ON u.oid=m.member WHERE u.rolname='sct_receipt_gc_executor')
 OR EXISTS (SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) AS r(role_name) WHERE has_schema_privilege(role_name,s,'USAGE'))
 OR (SELECT count(*) FROM pg_proc WHERE pronamespace=s AND has_function_privilege('sct_receipt_gc_executor',oid,'EXECUTE'))<>3
 OR EXISTS (SELECT 1 FROM pg_proc WHERE pronamespace=s AND has_function_privilege('sct_receipt_gc_executor',oid,'EXECUTE') AND proname NOT IN ('executor_claim','executor_dispatch','executor_recover'))
 OR EXISTS (SELECT 1 FROM pg_class c WHERE c.relnamespace=s AND c.relkind='r' AND (NOT relrowsecurity OR has_table_privilege('sct_receipt_gc_executor',c.oid,'SELECT,INSERT,UPDATE,DELETE')))
 OR has_table_privilege('sct_receipt_gc_executor','storage.objects','SELECT,INSERT,UPDATE,DELETE')
 OR has_table_privilege('sct_receipt_gc_executor','public.payment_receipts','SELECT,INSERT,UPDATE,DELETE')
 OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace=s AND p.prosecdef AND p.proconfig IS DISTINCT FROM ARRAY['search_path=""']::text[])
 OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace=s AND
   (has_function_privilege('anon',p.oid,'EXECUTE') OR has_function_privilege('service_role',p.oid,'EXECUTE')
   OR (has_function_privilege('authenticated',p.oid,'EXECUTE') AND p.proname NOT IN ('upload_guard','is_worker','worker_can_remove'))))
 OR (SELECT count(*) FROM pg_policy WHERE polrelid='storage.objects'::regclass AND polname LIKE 'r54_%')<>7
 OR (SELECT count(*) FROM pg_trigger WHERE NOT tgisinternal AND tgenabled='O' AND tgname IN ('r54_receipt_reference_guard','r54_receipt_object_write_guard'))<>2
 OR EXISTS (SELECT 1 FROM public.payment_receipts r WHERE NOT EXISTS (SELECT 1 FROM sct_receipt_gc_private.paths p WHERE p.path=r.storage_path AND p.ever_referenced))
 OR EXISTS (SELECT 1 FROM storage.objects o WHERE o.bucket_id='payment-receipts' AND NOT EXISTS (SELECT 1 FROM sct_receipt_gc_private.paths p WHERE p.path=o.name AND p.legacy_protected))
 THEN RAISE EXCEPTION 'R54_M81_CATALOG_OR_BACKFILL'; END IF;
 IF sct_receipt_gc_private.executor_claim('invalid')<>'disabled'
 OR sct_receipt_gc_private.executor_dispatch('invalid')
 OR sct_receipt_gc_private.executor_recover('invalid')<>'not_claimed'
 THEN RAISE EXCEPTION 'R54_M81_DEFAULT_OFF'; END IF;
 BEGIN
   UPDATE sct_receipt_gc_private.worker_identity SET enabled=true WHERE singleton;
   RAISE EXCEPTION 'R54_M81_UNSAFE_ENABLE';
 EXCEPTION WHEN check_violation THEN NULL;
 END;
END;
$audit$;
ROLLBACK;
\echo PASS: R54 M81 installed default off exact worker ACL reference and legacy protection
