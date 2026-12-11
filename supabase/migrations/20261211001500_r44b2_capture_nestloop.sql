-- R4.4B2c: nest-loop LATERAL for passages/links/passengers/days under the
-- already-released payment/allocation candidate. Same payload contract;
-- no RLS/auth/timeout/volume change. Versioned successor after revert of the
-- unparked 20261210234500 attempt; must stay parked until migrations 70-73 apply.
-- LATERAL only for small authorized root sets (<=500); large/margin keeps the
-- hash-friendly joins — always-LATERAL regressed margin capture vs baseline.
BEGIN;
DO $nestloop$
DECLARE
  target oid;
  before_row jsonb;
  after_row jsonb;
  before_schema jsonb;
  before_role jsonb;
  definition text;
  old_body text;
  new_body text;
  old_roots constant text := $old_roots$FROM public.passages p JOIN ctx e ON e.id=p.event_id
    WHERE ((p_passage_id IS NULL AND p.status <> 'CANCELLED') OR p.id=p_passage_id)$old_roots$;
  new_roots constant text := $new_roots$FROM (
      SELECT p.* FROM ctx e CROSS JOIN LATERAL (
      SELECT src.* FROM public.passages src
      WHERE src.event_id=e.id
        AND ((p_passage_id IS NULL AND src.status <> 'CANCELLED') OR src.id=p_passage_id)
      OFFSET 0
    ) p WHERE (SELECT pg_catalog.count(*) FROM public.passages src
         WHERE src.event_id=p_event_id
           AND ((p_passage_id IS NULL AND src.status <> 'CANCELLED') OR src.id=p_passage_id))<=500
      UNION ALL
      SELECT p.* FROM public.passages p JOIN ctx e ON e.id=p.event_id
      WHERE ((p_passage_id IS NULL AND p.status <> 'CANCELLED') OR p.id=p_passage_id)
        AND (SELECT pg_catalog.count(*) FROM public.passages src
         WHERE src.event_id=p_event_id
           AND ((p_passage_id IS NULL AND src.status <> 'CANCELLED') OR src.id=p_passage_id))>500
    ) p$new_roots$;
  old_links constant text := $old_links$FROM public.passage_passengers pp JOIN roots r ON r.id=pp.passage_id$old_links$;
  new_links constant text := $new_links$FROM (
      SELECT pp.* FROM roots r CROSS JOIN LATERAL (
      SELECT src.* FROM public.passage_passengers src WHERE src.passage_id=r.id OFFSET 0
    ) pp WHERE (SELECT pg_catalog.count(*) FROM roots)<=500
      UNION ALL
      SELECT pp.* FROM public.passage_passengers pp JOIN roots r ON r.id=pp.passage_id
      WHERE (SELECT pg_catalog.count(*) FROM roots)>500
    ) pp$new_links$;
  old_passengers constant text := $old_passengers$FROM public.event_passengers ep JOIN links l ON l.event_passenger_id=ep.id
    WHERE ep.event_id=p_event_id$old_passengers$;
  new_passengers constant text := $new_passengers$FROM (
      SELECT ep.* FROM links l CROSS JOIN LATERAL (
      SELECT src.* FROM public.event_passengers src
      WHERE src.id=l.event_passenger_id AND src.event_id=p_event_id OFFSET 0
    ) ep WHERE (SELECT pg_catalog.count(*) FROM links)<=500
      UNION ALL
      SELECT ep.* FROM public.event_passengers ep JOIN links l ON l.event_passenger_id=ep.id
      WHERE ep.event_id=p_event_id AND (SELECT pg_catalog.count(*) FROM links)>500
    ) ep$new_passengers$;
  old_days constant text := $old_days$FROM public.passenger_days pd
    JOIN passengers ep ON ep.id=pd.event_passenger_id$old_days$;
  new_days constant text := $new_days$FROM (
      SELECT pd.* FROM passengers ep CROSS JOIN LATERAL (
      SELECT src.* FROM public.passenger_days src WHERE src.event_passenger_id=ep.id OFFSET 0
    ) pd WHERE (SELECT pg_catalog.count(*) FROM passengers)<=500
      UNION ALL
      SELECT pd.* FROM public.passenger_days pd
      JOIN passengers ep ON ep.id=pd.event_passenger_id
      WHERE (SELECT pg_catalog.count(*) FROM passengers)>500
    ) pd$new_days$;
BEGIN
  target := pg_catalog.to_regprocedure('sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)');
  IF target IS NULL
    OR current_user <> 'postgres' OR session_user <> 'postgres' OR current_database()<>'postgres'
    OR NOT pg_catalog.pg_has_role(current_user,'sct_financial_snapshot_executor','SET')
    OR pg_catalog.has_schema_privilege('sct_financial_snapshot_executor',
         'sct_financial_snapshot_private','CREATE')
    OR (SELECT count(*) FROM supabase_migrations.schema_migrations)<>73
    OR NOT EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations WHERE version='20261210161937')
  THEN RAISE EXCEPTION 'R44_NESTLOOP_CONTEXT'; END IF;
  SELECT pg_catalog.to_jsonb(p),p.prosrc,pg_catalog.pg_get_functiondef(p.oid)
    INTO STRICT before_row,old_body,definition FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_roles r ON r.oid=p.proowner
    WHERE p.oid=target AND r.rolname='sct_financial_snapshot_executor'
      AND NOT r.rolsuper AND NOT r.rolbypassrls AND NOT r.rolcanlogin
      AND p.prosecdef AND p.proconfig=ARRAY['search_path=""']::text[];
  -- Require the R4.4B2b payment/allocation candidate already present exactly twice.
  IF (pg_catalog.length(old_body)-pg_catalog.length(pg_catalog.replace(old_body,
        'CROSS JOIN LATERAL','')))/pg_catalog.length('CROSS JOIN LATERAL')<>2
    OR (pg_catalog.length(old_body)-pg_catalog.length(pg_catalog.replace(old_body,old_roots,'')))
         <>pg_catalog.length(old_roots)
    OR (pg_catalog.length(old_body)-pg_catalog.length(pg_catalog.replace(old_body,old_links,'')))
         <>pg_catalog.length(old_links)
    OR (pg_catalog.length(old_body)-pg_catalog.length(pg_catalog.replace(old_body,old_passengers,'')))
         <>pg_catalog.length(old_passengers)
    OR (pg_catalog.length(old_body)-pg_catalog.length(pg_catalog.replace(old_body,old_days,'')))
         <>pg_catalog.length(old_days)
  THEN RAISE EXCEPTION 'R44_NESTLOOP_BODY_DRIFT'; END IF;
  SELECT pg_catalog.to_jsonb(n) INTO STRICT before_schema FROM pg_catalog.pg_namespace n
    WHERE n.nspname='sct_financial_snapshot_private';
  SELECT pg_catalog.to_jsonb(r) INTO STRICT before_role FROM pg_catalog.pg_roles r
    WHERE r.rolname='sct_financial_snapshot_executor';
  new_body:=pg_catalog.replace(pg_catalog.replace(pg_catalog.replace(pg_catalog.replace(
    old_body,old_roots,new_roots),old_links,new_links),old_passengers,new_passengers),old_days,new_days);
  EXECUTE 'GRANT CREATE ON SCHEMA sct_financial_snapshot_private TO sct_financial_snapshot_executor';
  EXECUTE 'SET LOCAL ROLE sct_financial_snapshot_executor';
  IF current_user<>'sct_financial_snapshot_executor' THEN
    RAISE EXCEPTION 'R44_NESTLOOP_ROLE_DRIFT';
  END IF;
  EXECUTE pg_catalog.replace(definition,old_body,new_body);
  EXECUTE 'RESET ROLE';
  IF current_user<>'postgres' THEN RAISE EXCEPTION 'R44_NESTLOOP_ROLE_DRIFT'; END IF;
  EXECUTE 'REVOKE CREATE ON SCHEMA sct_financial_snapshot_private FROM sct_financial_snapshot_executor';
  SELECT pg_catalog.to_jsonb(p) INTO STRICT after_row FROM pg_catalog.pg_proc p WHERE p.oid=target;
  IF (before_row-'prosrc') IS DISTINCT FROM (after_row-'prosrc')
    OR after_row->>'prosrc' IS DISTINCT FROM new_body
    OR before_schema IS DISTINCT FROM (SELECT pg_catalog.to_jsonb(n) FROM pg_catalog.pg_namespace n
      WHERE n.nspname='sct_financial_snapshot_private')
    OR before_role IS DISTINCT FROM (SELECT pg_catalog.to_jsonb(r) FROM pg_catalog.pg_roles r
      WHERE r.rolname='sct_financial_snapshot_executor')
    OR pg_catalog.has_schema_privilege('sct_financial_snapshot_executor',
         'sct_financial_snapshot_private','CREATE')
    OR (pg_catalog.length(new_body)-pg_catalog.length(pg_catalog.replace(new_body,
         'CROSS JOIN LATERAL','')))/pg_catalog.length('CROSS JOIN LATERAL')<>6
  THEN RAISE EXCEPTION 'R44_NESTLOOP_CATALOG_DRIFT'; END IF;
  RAISE NOTICE 'R44_NESTLOOP_RELEASE_CATALOG_OK';
END;
$nestloop$;
COMMIT;
