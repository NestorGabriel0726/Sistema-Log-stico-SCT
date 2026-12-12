BEGIN;
DO $candidate$
DECLARE
  item record;
  old_row record;
  reference_row record;
  after_row record;
  target_expression text;
  expected_expression text;
  candidate_expression text;
  mode constant text := 'install';
BEGIN
  IF current_user <> 'postgres' OR session_user <> 'postgres'
    OR current_database() <> 'postgres'
    OR pg_catalog.current_setting('server_version_num')::int / 10000 <> 17
    OR mode NOT IN ('install','restore')
    OR NOT EXISTS (
      SELECT 1 FROM pg_catalog.pg_roles
      WHERE rolname='sct_financial_snapshot_executor'
        AND NOT rolcanlogin AND NOT rolsuper AND NOT rolbypassrls
    )
    OR NOT EXISTS (
      SELECT 1 FROM pg_catalog.pg_policy
      WHERE polrelid='public.events'::regclass
        AND polname='events_select_authenticated'
        AND polcmd='r'
    )
  THEN RAISE EXCEPTION 'R54_IDENTITY_CANDIDATE_CONTEXT'; END IF;

  FOR item IN SELECT * FROM (VALUES
    ('passages','Authorized staff can view passages',
      $old$public.is_event_coordinator(event_id) OR public.has_event_permission(event_id,'view_financial_data')$old$,
      $new$event_id IN (SELECT e.id FROM public.events e
        WHERE public.is_event_coordinator(e.id) OR public.has_event_permission(e.id,'view_financial_data'))$new$),
    ('event_passengers','Event staff can view event passengers',
      $old$public.is_event_member(event_id)$old$,
      $new$event_id IN (SELECT e.id FROM public.events e WHERE public.is_event_member(e.id))$new$),
    ('passage_passengers','Authorized staff can view passage passengers',
      $old$CASE WHEN current_user = 'sct_financial_snapshot_executor' THEN
        (passage_id IN (SELECT p.id FROM public.passages p
          WHERE public.is_event_coordinator(p.event_id) OR public.has_event_permission(p.event_id,'view_financial_data')))
        ELSE (EXISTS (SELECT 1 FROM public.passages p WHERE p.id=passage_passengers.passage_id
          AND (public.is_event_coordinator(p.event_id) OR public.has_event_permission(p.event_id,'view_financial_data')))) END$old$,
      $new$passage_id IN (SELECT p.id FROM public.passages p
        WHERE p.event_id IN (SELECT e.id FROM public.events e
          WHERE public.is_event_coordinator(e.id) OR public.has_event_permission(e.id,'view_financial_data')))$new$),
    ('passenger_days','Event staff can view passenger days',
      $old$CASE WHEN current_user = 'sct_financial_snapshot_executor' THEN
        (event_passenger_id IN (SELECT ep.id FROM public.event_passengers ep WHERE public.is_event_member(ep.event_id)))
        ELSE (EXISTS (SELECT 1 FROM public.event_passengers ep WHERE ep.id=passenger_days.event_passenger_id
          AND public.is_event_member(ep.event_id))) END$old$,
      $new$event_passenger_id IN (SELECT ep.id FROM public.event_passengers ep
        WHERE ep.event_id IN (SELECT e.id FROM public.events e WHERE public.is_event_member(e.id)))$new$)
    ) AS v(rel,policy_name,old_predicate,new_predicate)
  LOOP
    candidate_expression := pg_catalog.format(
      'CASE WHEN current_user = %L THEN (%s) ELSE (%s) END',
      'sct_financial_snapshot_executor',item.new_predicate,item.old_predicate);
    expected_expression := CASE WHEN mode='install' THEN item.old_predicate ELSE candidate_expression END;
    target_expression := CASE WHEN mode='install' THEN candidate_expression ELSE item.old_predicate END;
    SELECT pg_catalog.to_jsonb(p)-'polqual' AS metadata,
      pg_catalog.pg_get_expr(p.polqual,p.polrelid) AS expression,
      p.polcmd,p.polroles,p.polpermissive,p.polwithcheck IS NULL AS no_check
      INTO STRICT old_row
      FROM pg_catalog.pg_policy p JOIN pg_catalog.pg_class c ON c.oid=p.polrelid
      WHERE p.polrelid=pg_catalog.to_regclass('public.'||item.rel)
        AND p.polname=item.policy_name AND c.relrowsecurity;
    EXECUTE pg_catalog.format('CREATE POLICY r54_identity_reference ON public.%I FOR SELECT TO authenticated USING (%s)',
      item.rel,expected_expression);
    SELECT p.polcmd,p.polroles,p.polpermissive,p.polwithcheck IS NULL AS no_check,
      pg_catalog.pg_get_expr(p.polqual,p.polrelid) AS expression
      INTO STRICT reference_row FROM pg_catalog.pg_policy p
      WHERE p.polrelid=pg_catalog.to_regclass('public.'||item.rel)
        AND p.polname='r54_identity_reference';
    IF old_row.polcmd IS DISTINCT FROM reference_row.polcmd
      OR old_row.polroles IS DISTINCT FROM reference_row.polroles
      OR old_row.polpermissive IS DISTINCT FROM reference_row.polpermissive
      OR old_row.no_check IS DISTINCT FROM reference_row.no_check
      OR old_row.expression IS DISTINCT FROM reference_row.expression
    THEN RAISE EXCEPTION 'R54_IDENTITY_POLICY_DRIFT'; END IF;
    EXECUTE pg_catalog.format('DROP POLICY r54_identity_reference ON public.%I',item.rel);
    EXECUTE pg_catalog.format('ALTER POLICY %I ON public.%I USING (%s)',
      item.policy_name,item.rel,target_expression);
    EXECUTE pg_catalog.format('CREATE POLICY r54_identity_reference ON public.%I FOR SELECT TO authenticated USING (%s)',
      item.rel,target_expression);
    SELECT pg_catalog.to_jsonb(p)-'polqual' AS metadata,
      pg_catalog.pg_get_expr(p.polqual,p.polrelid) AS expression
      INTO STRICT after_row FROM pg_catalog.pg_policy p
      WHERE p.polrelid=pg_catalog.to_regclass('public.'||item.rel) AND p.polname=item.policy_name;
    IF old_row.metadata IS DISTINCT FROM after_row.metadata
      OR after_row.expression IS DISTINCT FROM (
        SELECT pg_catalog.pg_get_expr(p.polqual,p.polrelid) FROM pg_catalog.pg_policy p
        WHERE p.polrelid=pg_catalog.to_regclass('public.'||item.rel)
          AND p.polname='r54_identity_reference')
    THEN RAISE EXCEPTION 'R54_IDENTITY_POLICY_METADATA_DRIFT'; END IF;
    EXECUTE pg_catalog.format('DROP POLICY r54_identity_reference ON public.%I',item.rel);
  END LOOP;
END;
$candidate$;
COMMIT;
