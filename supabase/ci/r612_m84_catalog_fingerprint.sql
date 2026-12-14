\set ON_ERROR_STOP on
\pset tuples_only on
\pset format unaligned
SELECT encode(
  digest(
    concat_ws(
      '|',
      (SELECT string_agg(version, ',' ORDER BY version) FROM supabase_migrations.schema_migrations),
      coalesce((SELECT pg_get_functiondef(p.oid) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public' AND p.proname = 'can_access_receipt_storage_path'), ''),
      coalesce((SELECT pg_get_functiondef(p.oid) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public' AND p.proname = 'sct_reject_revoked_session'), ''),
      coalesce((SELECT p.oid::text || ':' || r.rolname || ':' || coalesce(p.proacl::text, '')
        FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace JOIN pg_roles r ON r.oid = p.proowner
        WHERE n.nspname = 'public' AND p.proname = 'can_access_receipt_storage_path'), ''),
      coalesce((SELECT string_agg(pol.polname || '::' || pg_get_expr(pol.polqual, pol.polrelid), ';' ORDER BY pol.polname)
        FROM pg_policy pol
        JOIN pg_depend d ON d.classid = 'pg_policy'::regclass AND d.objid = pol.oid
          AND d.refobjid = 'public.can_access_receipt_storage_path(text,text)'::regprocedure), ''),
      coalesce((SELECT string_agg(cfg, ',' ORDER BY cfg) FROM pg_roles r
        CROSS JOIN LATERAL unnest(coalesce(r.rolconfig, ARRAY[]::text[])) cfg
        WHERE r.rolname = 'authenticator'), ''),
      coalesce((SELECT count(*)::text FROM pg_namespace WHERE nspname = 'sct_session_private'), '0'),
      coalesce((SELECT count(*)::text FROM pg_proc WHERE proname = 'sct_reject_revoked_session'), '0'),
      coalesce((SELECT pg_get_functiondef(p.oid) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'sct_session_private' AND p.proname = 'session_is_live'), '')
    ),
    'sha256'
  ),
  'hex'
);