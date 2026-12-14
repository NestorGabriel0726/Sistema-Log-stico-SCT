-- Local disposable CI only. No business rows or secrets are read or emitted.
-- The trigger attachment test creates metadata only; no INSERT/UPDATE/DELETE
-- is issued against its temp table. No URL or HTTP method is supplied.
\set ON_ERROR_STOP on
\pset format unaligned
\pset tuples_only on

BEGIN READ ONLY;
SET LOCAL statement_timeout='8s';
DO $guard$
DECLARE expected constant text[] := ARRAY[
  'accept_environment_invitation',
  'add_colo_passenger',
  'allocate_passenger_for_day',
  'archive_transport_event',
  'assign_event_access',
  'assign_vehicle_staff',
  'begin_notification_device_proof',
  'can_access_receipt_storage_path',
  'can_manage_congregation_people',
  'can_operate_vehicle_check',
  'can_view_person',
  'clear_notification_device_context',
  'clear_secure_notification_device_context',
  'close_notification_device_session',
  'complete_notification_device_proof',
  'create_environment_invitation',
  'create_passage_group',
  'create_passage_group_detailed',
  'create_sct_environment',
  'create_transport_event',
  'current_auth_email',
  'delete_passage',
  'ensure_profile_exists',
  'get_event_deletion_impact',
  'get_event_team_details',
  'get_my_congregations',
  'get_my_pending_invitations',
  'has_active_access_assignments',
  'has_entered_access_assignment_model',
  'has_event_permission',
  'is_assigned_captain',
  'is_congregation_member',
  'is_environment_admin',
  'is_event_coordinator',
  'is_event_member',
  'list_environment_access_assignments',
  'list_environment_event_summaries',
  'list_environment_invitations',
  'list_environment_members',
  'list_environment_vehicle_summaries',
  'mark_all_notifications_read',
  'mark_notification_read',
  'mark_passenger_desisted',
  'mark_travel_group_desisted',
  'notification_device_context_status',
  'open_notification_device_context',
  'patch_event_checkin_settings',
  'peek_environment_invitation',
  'perform_checkin',
  'reconcile_payment_allocations',
  'record_payment',
  'register_notification_device',
  'relocate_travel_group',
  'remove_event_staff',
  'remove_passenger_from_passage',
  'replace_passenger_days',
  'revert_checkin',
  'revoke_environment_invitation',
  'revoke_event_access',
  'rotate_environment_invitation_token',
  'select_secure_notification_device_context',
  'set_access_assignment_permission',
  'set_access_assignment_vehicles',
  'set_captain_helper_check_flags',
  'set_checkin_outcome',
  'set_notification_device_consent',
  'set_vehicle_day_departure',
  'substitute_allocated_passenger',
  'substitute_new_passenger',
  'substitute_with_relocation',
  'unregister_notification_device',
  'update_allocation_stop',
  'update_passage_group',
  'update_staff_permissions',
  'update_transport_event',
  'upsert_vehicle_with_stops',
  'void_payment'
];
DECLARE actual text[];
BEGIN
  IF current_database()<>'postgres' OR current_user<>'supabase_admin'
     OR inet_server_addr() IS NOT NULL
     OR (SELECT count(*) FROM supabase_migrations.schema_migrations)<>83
     OR (SELECT max(version) FROM supabase_migrations.schema_migrations)<>'20261213005021'
     OR to_regnamespace('sct_session_private') IS NOT NULL
  THEN RAISE EXCEPTION 'R612_INDIVIDUAL_AUDIT_CONTEXT'; END IF;
  SELECT array_agg(p.proname::text ORDER BY p.proname::text) INTO actual
  FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public' AND p.prosecdef
    AND pg_catalog.has_function_privilege('authenticated',p.oid,'EXECUTE');
  IF actual IS DISTINCT FROM expected THEN RAISE EXCEPTION 'R612_INDIVIDUAL_INVENTORY_DRIFT'; END IF;
  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
    JOIN pg_catalog.pg_roles r ON r.oid=p.proowner
    WHERE n.nspname='public' AND p.prosecdef
      AND pg_catalog.has_function_privilege('authenticated',p.oid,'EXECUTE')
      AND (r.rolname<>'postgres'
        OR NOT EXISTS (SELECT 1 FROM unnest(p.proconfig) AS cfg
          WHERE cfg IN ('search_path=""','search_path='))
        OR EXISTS (SELECT 1 FROM pg_catalog.aclexplode(coalesce(p.proacl,pg_catalog.acldefault('f',p.proowner))) a
          WHERE a.grantee=0 AND a.privilege_type='EXECUTE')
        OR pg_catalog.has_function_privilege('anon',p.oid,'EXECUTE') IS DISTINCT FROM (p.proname='peek_environment_invitation'))
  ) THEN RAISE EXCEPTION 'R612_INDIVIDUAL_PUBLIC_ACL_OR_OWNER_DRIFT'; END IF;
  IF pg_catalog.has_schema_privilege('anon','public','CREATE')
     OR pg_catalog.has_schema_privilege('authenticated','public','CREATE')
  THEN RAISE EXCEPTION 'R612_INDIVIDUAL_PUBLIC_SCHEMA_CREATE'; END IF;
  IF to_regprocedure('supabase_functions.http_request()') IS NULL
  THEN RAISE EXCEPTION 'R612_HTTP_MANAGED_ROUTINE_MISSING'; END IF;
END;
$guard$;

-- Exact installed identity and definition fingerprint for each public routine.
SELECT 'R612_INDIVIDUAL_ROUTINE ' || jsonb_build_object(
  'identity',format('%I.%I(%s)',n.nspname,p.proname,pg_get_function_identity_arguments(p.oid)),
  'definition_sha256',encode(sha256(convert_to(pg_get_functiondef(p.oid),'UTF8')),'hex'),
  'owner',r.rolname,'owner_superuser',r.rolsuper,'owner_bypassrls',r.rolbypassrls,
  'authenticated_execute',has_function_privilege('authenticated',p.oid,'EXECUTE'),
  'anon_execute',has_function_privilege('anon',p.oid,'EXECUTE'),
  'service_role_execute',has_function_privilege('service_role',p.oid,'EXECUTE'),
  'authenticated_schema_usage',has_schema_privilege('authenticated',n.oid,'USAGE'),
  'volatility',p.provolatile,'language',l.lanname,
  'catalog_function_dependencies',coalesce((SELECT jsonb_agg(
    format('%I.%I(%s)',dn.nspname,dp.proname,pg_get_function_identity_arguments(dp.oid))
    ORDER BY dn.nspname,dp.proname,dp.oid)
    FROM pg_depend dep JOIN pg_proc dp ON dp.oid=dep.refobjid JOIN pg_namespace dn ON dn.oid=dp.pronamespace
    WHERE dep.classid='pg_proc'::regclass AND dep.refclassid='pg_proc'::regclass
      AND dep.objid=p.oid AND dep.deptype='n'),'[]'::jsonb)
)::text
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
JOIN pg_roles r ON r.oid=p.proowner JOIN pg_language l ON l.oid=p.prolang
WHERE n.nspname='public' AND p.prosecdef
  AND has_function_privilege('authenticated',p.oid,'EXECUTE')
ORDER BY p.proname,p.oid;

-- The managed trigger function is audited separately; EXECUTE alone does
-- not establish direct RPC exposure or the ability to create a trigger.
SELECT 'R612_HTTP_MANAGED ' || jsonb_build_object(
  'identity',p.oid::regprocedure::text,'owner',r.rolname,'security_definer',p.prosecdef,
  'return_type',p.prorettype::regtype::text,
  'definition_sha256',encode(sha256(convert_to(pg_get_functiondef(p.oid),'UTF8')),'hex'),
  'owner_superuser',r.rolsuper,'owner_bypassrls',r.rolbypassrls,
  'anon_execute',has_function_privilege('anon',p.oid,'EXECUTE'),
  'authenticated_execute',has_function_privilege('authenticated',p.oid,'EXECUTE'),
  'anon_schema_usage',has_schema_privilege('anon',n.oid,'USAGE'),
  'authenticated_schema_usage',has_schema_privilege('authenticated',n.oid,'USAGE'),
  'anon_schema_create',has_schema_privilege('anon',n.oid,'CREATE'),
  'authenticated_schema_create',has_schema_privilege('authenticated',n.oid,'CREATE'),
  'anon_temp',has_database_privilege('anon',current_database(),'TEMP'),
  'authenticated_temp',has_database_privilege('authenticated',current_database(),'TEMP'),
  'explicit_search_path',EXISTS(SELECT 1 FROM unnest(p.proconfig) cfg WHERE cfg LIKE 'search_path=%'),
  'references_http_get',position('http_get' in lower(p.prosrc))>0,
  'references_http_post',position('http_post' in lower(p.prosrc))>0,
  'references_trigger_arguments',position('tg_argv' in lower(p.prosrc))>0,
  'existing_trigger_bindings',coalesce((SELECT jsonb_agg(jsonb_build_object(
     'schema',tn.nspname,'table',c.relname,'trigger',t.tgname,'enabled',t.tgenabled))
     FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace tn ON tn.oid=c.relnamespace
     WHERE t.tgfoid=p.oid AND NOT t.tgisinternal),'[]'::jsonb),
  'authenticated_public_table_trigger_grants',(SELECT count(*) FROM pg_class c JOIN pg_namespace tn ON tn.oid=c.relnamespace
      WHERE tn.nspname='public' AND c.relkind IN ('r','p') AND has_table_privilege('authenticated',c.oid,'TRIGGER'))
)::text FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
JOIN pg_roles r ON r.oid=p.proowner
WHERE p.oid='supabase_functions.http_request()'::regprocedure;
ROLLBACK;

BEGIN;
SET LOCAL statement_timeout='8s';
SET LOCAL ROLE anon;
DO $attach$
DECLARE stage text := 'temp_table';
BEGIN
  BEGIN
    CREATE TEMP TABLE r612_http_attach_probe(id integer) ON COMMIT DROP;
    stage := 'create_trigger';
    CREATE TRIGGER r612_http_attach_probe AFTER INSERT ON pg_temp.r612_http_attach_probe
      FOR EACH ROW EXECUTE FUNCTION supabase_functions.http_request();
    RAISE NOTICE 'R612_HTTP_ATTACH role=% stage=% outcome=allowed_no_fire',current_user,stage;
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'R612_HTTP_ATTACH role=% stage=% outcome=denied sqlstate=42501',current_user,stage;
  END;
END;
$attach$;
ROLLBACK;

BEGIN;
SET LOCAL statement_timeout='8s';
SET LOCAL ROLE authenticated;
DO $attach$
DECLARE stage text := 'temp_table';
BEGIN
  BEGIN
    CREATE TEMP TABLE r612_http_attach_probe(id integer) ON COMMIT DROP;
    stage := 'create_trigger';
    CREATE TRIGGER r612_http_attach_probe AFTER INSERT ON pg_temp.r612_http_attach_probe
      FOR EACH ROW EXECUTE FUNCTION supabase_functions.http_request();
    RAISE NOTICE 'R612_HTTP_ATTACH role=% stage=% outcome=allowed_no_fire',current_user,stage;
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'R612_HTTP_ATTACH role=% stage=% outcome=denied sqlstate=42501',current_user,stage;
  END;
END;
$attach$;
ROLLBACK;
SELECT 'PASS: R612 individual catalog evidence and HTTP attachment-only probes completed (not individual homologation)';
