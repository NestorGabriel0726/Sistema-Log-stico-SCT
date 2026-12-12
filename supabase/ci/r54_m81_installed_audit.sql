-- Read-only catalog and default-off behavior with a rollback-only denial probe.
BEGIN;
DO $audit$
DECLARE s oid := 'sct_receipt_gc_private'::regnamespace;
BEGIN
 -- PG17 may record an automatic admin-only grant to the creating role and
 -- a separate explicit SET grant. Neither grants inheritance. Require exact
 -- allowed recipient, at least one SET grant, and no other member or parent.
 RAISE NOTICE 'R54_M81_ROLE_MEMBERSHIP_COUNTS total=% admin_only=% set_only_or_admin=% inherit=% other_member=%',
   (SELECT count(*) FROM pg_auth_members WHERE roleid='sct_receipt_gc_executor'::regrole),
   (SELECT count(*) FROM pg_auth_members WHERE roleid='sct_receipt_gc_executor'::regrole AND admin_option AND NOT set_option AND NOT inherit_option),
   (SELECT count(*) FROM pg_auth_members WHERE roleid='sct_receipt_gc_executor'::regrole AND set_option AND NOT inherit_option),
   (SELECT count(*) FROM pg_auth_members WHERE roleid='sct_receipt_gc_executor'::regrole AND inherit_option),
   (SELECT count(*) FROM pg_auth_members WHERE roleid='sct_receipt_gc_executor'::regrole AND member<>'postgres'::regrole);
 IF NOT EXISTS (SELECT 1 FROM sct_receipt_gc_private.worker_identity WHERE singleton AND user_id IS NULL AND NOT enabled AND NOT native_expiry_verified)
 THEN RAISE EXCEPTION 'R54_M81_DEFAULT_ROW'; END IF;
 IF (SELECT count(*) FROM sct_receipt_gc_private.worker_identity)<>1
 THEN RAISE EXCEPTION 'R54_M81_DEFAULT_COUNT'; END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='sct_receipt_gc_executor'
   AND NOT rolcanlogin AND NOT rolinherit AND NOT rolbypassrls AND NOT rolsuper AND NOT rolcreaterole AND NOT rolcreatedb AND NOT rolreplication)
 THEN RAISE EXCEPTION 'R54_M81_ROLE_FLAGS'; END IF;
 IF EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid JOIN pg_roles u ON u.oid=m.member
   WHERE r.rolname='sct_receipt_gc_executor' AND (u.rolname<>'postgres' OR m.inherit_option OR (NOT m.set_option AND NOT m.admin_option)))
 OR NOT EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid JOIN pg_roles u ON u.oid=m.member
   WHERE r.rolname='sct_receipt_gc_executor' AND u.rolname='postgres' AND m.set_option AND NOT m.inherit_option)
 THEN RAISE EXCEPTION 'R54_M81_ROLE_MEMBERSHIP'; END IF;
 IF EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles u ON u.oid=m.member WHERE u.rolname='sct_receipt_gc_executor')
 THEN RAISE EXCEPTION 'R54_M81_ROLE_PARENT'; END IF;
 IF EXISTS (SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) AS r(role_name) WHERE has_schema_privilege(role_name,s,'USAGE'))
 THEN RAISE EXCEPTION 'R54_M81_SCHEMA_ACL'; END IF;
 IF (SELECT count(*) FROM pg_proc WHERE pronamespace=s AND has_function_privilege('sct_receipt_gc_executor',oid,'EXECUTE'))<>3
 THEN RAISE EXCEPTION 'R54_M81_EXECUTE_COUNT'; END IF;
 IF EXISTS (SELECT 1 FROM pg_proc WHERE pronamespace=s AND has_function_privilege('sct_receipt_gc_executor',oid,'EXECUTE') AND proname NOT IN ('executor_claim','executor_dispatch','executor_recover'))
 THEN RAISE EXCEPTION 'R54_M81_EXECUTE_SCOPE'; END IF;
 IF EXISTS (SELECT 1 FROM pg_class c WHERE c.relnamespace=s AND c.relkind='r' AND (NOT relrowsecurity OR has_table_privilege('sct_receipt_gc_executor',c.oid,'SELECT,INSERT,UPDATE,DELETE')))
 THEN RAISE EXCEPTION 'R54_M81_PRIVATE_TABLE_ACL'; END IF;
 IF has_table_privilege('sct_receipt_gc_executor','storage.objects','SELECT,INSERT,UPDATE,DELETE')
 THEN RAISE EXCEPTION 'R54_M81_STORAGE_ACL'; END IF;
 IF has_table_privilege('sct_receipt_gc_executor','public.payment_receipts','SELECT,INSERT,UPDATE,DELETE')
 THEN RAISE EXCEPTION 'R54_M81_RECEIPT_ACL'; END IF;
 IF EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace=s AND p.prosecdef AND p.proconfig IS DISTINCT FROM ARRAY['search_path=""']::text[])
 THEN RAISE EXCEPTION 'R54_M81_DEFINER_PATH'; END IF;
 IF EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace=s AND
   (has_function_privilege('anon',p.oid,'EXECUTE') OR has_function_privilege('service_role',p.oid,'EXECUTE')
   OR (has_function_privilege('authenticated',p.oid,'EXECUTE') AND p.proname NOT IN ('upload_guard','is_worker','worker_can_remove'))))
 THEN RAISE EXCEPTION 'R54_M81_CLIENT_EXECUTE'; END IF;
 IF (SELECT count(*) FROM pg_policy WHERE polrelid='storage.objects'::regclass AND polname LIKE 'r54_%')<>7
 THEN RAISE EXCEPTION 'R54_M81_POLICY_COUNT'; END IF;
 IF (SELECT count(*) FROM pg_trigger WHERE NOT tgisinternal AND tgenabled='O' AND tgname IN ('r54_receipt_reference_guard','r54_receipt_object_write_guard'))<>2
 THEN RAISE EXCEPTION 'R54_M81_TRIGGER_COUNT'; END IF;
 IF EXISTS (SELECT 1 FROM public.payment_receipts r WHERE NOT EXISTS (SELECT 1 FROM sct_receipt_gc_private.paths p WHERE p.path=r.storage_path AND p.ever_referenced))
 THEN RAISE EXCEPTION 'R54_M81_REFERENCE_BACKFILL'; END IF;
 IF EXISTS (SELECT 1 FROM storage.objects o WHERE o.bucket_id='payment-receipts' AND NOT EXISTS (SELECT 1 FROM sct_receipt_gc_private.paths p WHERE p.path=o.name AND p.legacy_protected))
 THEN RAISE EXCEPTION 'R54_M81_LEGACY_BACKFILL'; END IF;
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
