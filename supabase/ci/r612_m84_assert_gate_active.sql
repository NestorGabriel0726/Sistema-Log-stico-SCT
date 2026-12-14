\set ON_ERROR_STOP on
DO $$
BEGIN
  IF to_regprocedure('public.sct_reject_revoked_session()') IS NULL THEN
    RAISE EXCEPTION 'M84_GATE_NOT_ACTIVE';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_roles r
    CROSS JOIN LATERAL unnest(coalesce(r.rolconfig, ARRAY[]::text[])) cfg
    WHERE r.rolname = 'authenticator'
      AND cfg = 'pgrst.db_pre_request=public.sct_reject_revoked_session'
  ) THEN
    RAISE EXCEPTION 'M84_PRE_REQUEST_NOT_ARMED';
  END IF;
  IF (SELECT count(*) FROM pg_catalog.pg_policy p
      JOIN pg_catalog.pg_class c ON c.oid=p.polrelid
      JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
      WHERE n.nspname='public' AND c.relname::text IN ('check_ins','event_days','event_passengers','events','notifications',
    'passages','passenger_allocations','payments','vehicle_stops','vehicles')
        AND c.relrowsecurity AND p.polname='r612_cdc_live_session'
        AND NOT p.polpermissive AND p.polcmd='r' AND p.polwithcheck IS NULL
        AND p.polroles=ARRAY[(SELECT oid FROM pg_catalog.pg_roles WHERE rolname='authenticated')]
        AND EXISTS (SELECT 1 FROM pg_catalog.pg_depend d
          WHERE d.classid='pg_policy'::regclass AND d.objid=p.oid
            AND d.refclassid='pg_proc'::regclass
            AND d.refobjid='public.sct_session_is_live()'::regprocedure)) <> 10
    OR (SELECT count(*) FROM pg_catalog.pg_policy WHERE polname='r612_cdc_live_session') <> 10
  THEN RAISE EXCEPTION 'M84_CDC_SOURCE_GATE_COVERAGE'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_publication
    WHERE pubname='supabase_realtime' AND pubinsert AND pubupdate AND NOT pubdelete AND NOT pubtruncate AND NOT puballtables)
    OR (SELECT array_agg(tablename::text ORDER BY tablename::text) FROM pg_catalog.pg_publication_tables
        WHERE pubname='supabase_realtime' AND schemaname='public')
      IS DISTINCT FROM ARRAY['check_ins','event_days','event_passengers','events','notifications',
    'passages','passenger_allocations','payments','vehicle_stops','vehicles']
    OR (SELECT count(*) FROM pg_catalog.pg_publication_tables WHERE pubname='supabase_realtime') <> 10
  THEN RAISE EXCEPTION 'M84_CDC_PUBLICATION_DRIFT'; END IF;
  RAISE NOTICE 'PASS: M84 CDC source gate exact ten-table restrictive SELECT coverage';
END;
$$;