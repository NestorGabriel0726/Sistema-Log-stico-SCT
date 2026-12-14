-- Single-line catalog fingerprint for M84 atomic proof (disposable only).
\set ON_ERROR_STOP on
SELECT md5(
  concat_ws(
    '|',
    coalesce((
      SELECT p.oid::text
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'can_access_receipt_storage_path'
    ), 'missing'),
    coalesce((
      SELECT count(*)::text
      FROM pg_policy pol
      JOIN pg_depend d ON d.classid = 'pg_policy'::regclass
        AND d.objid = pol.oid
        AND d.refobjid = 'public.can_access_receipt_storage_path(text,text)'::regprocedure
      WHERE pol.polname IN (
        'Only financial staff can select payment receipts in storage',
        'Financial staff can upload payment receipts to storage',
        'Financial staff can insert receipt metadata'
      )
    ), '0'),
    coalesce((
      SELECT cfg
      FROM pg_roles r
      CROSS JOIN LATERAL unnest(coalesce(r.rolconfig, ARRAY[]::text[])) cfg
      WHERE r.rolname = 'authenticator' AND cfg LIKE 'pgrst.db_pre_request=%'
      LIMIT 1
    ), 'none'),
    coalesce((
      SELECT count(*)::text
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'sct_reject_revoked_session'
    ), '0'),
    (SELECT count(*)::text FROM supabase_migrations.schema_migrations)
  )
);