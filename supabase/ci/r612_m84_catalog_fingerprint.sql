\set ON_ERROR_STOP on
SELECT encode(sha256(convert_to(jsonb_build_object(
  'history',(SELECT jsonb_agg(to_jsonb(m) ORDER BY version) FROM supabase_migrations.schema_migrations m),
  'functions',(SELECT jsonb_agg(jsonb_build_object('definition',pg_get_functiondef(p.oid),'catalog',to_jsonb(p),'schema',n.nspname) ORDER BY n.nspname,p.oid)
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='sct_session_private' OR (n.nspname='public' AND p.proname IN ('can_access_receipt_storage_path','sct_session_is_live','sct_reject_revoked_session'))),
  'policies',(SELECT jsonb_agg(to_jsonb(pol) ORDER BY pol.oid) FROM pg_policy pol
    WHERE pol.polrelid IN (to_regclass('storage.objects'),to_regclass('public.payment_receipts'),to_regclass('realtime.messages'))),
  'dependencies',(SELECT jsonb_agg(to_jsonb(d) ORDER BY d.classid,d.objid,d.objsubid,d.refclassid,d.refobjid,d.refobjsubid,d.deptype)
    FROM pg_depend d WHERE d.refclassid='pg_proc'::regclass AND d.refobjid='public.can_access_receipt_storage_path(text,text)'::regprocedure),
  'authenticator',(SELECT jsonb_agg(to_jsonb(s) ORDER BY s.setdatabase,s.setrole) FROM pg_db_role_setting s
    WHERE s.setrole IN (0,(SELECT oid FROM pg_roles WHERE rolname='authenticator'))),
  'schema',(SELECT to_jsonb(n) FROM pg_namespace n WHERE n.nspname='sct_session_private')
)::text,'UTF8')),'hex');
