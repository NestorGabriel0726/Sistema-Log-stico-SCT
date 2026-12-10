-- Disposable CI only. No migration, new grants or production activation.
-- Use existing native local administrator to replace ONLY the body of the
-- existing restricted executor function; fail closed on any catalog drift.
BEGIN;
DO $candidate$
DECLARE
  target oid := 'sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)'::regprocedure;
  before_row jsonb;
  after_row jsonb;
  definition text;
  old_body text;
  new_body text;
  old_payment constant text := $pay$FROM public.payments py JOIN roots r ON r.id=py.passage_id$pay$;
  new_payment constant text := $pay$FROM (
      SELECT p.* FROM roots r CROSS JOIN LATERAL (
        SELECT src.* FROM public.payments src WHERE src.passage_id=r.id OFFSET 0
      ) p WHERE (SELECT pg_catalog.count(*) FROM roots)<=1205
      UNION ALL
      SELECT p.* FROM public.payments p JOIN roots r ON r.id=p.passage_id
      WHERE (SELECT pg_catalog.count(*) FROM roots)>1205
    ) py$pay$;
  old_alloc constant text := $alloc$FROM public.payment_allocations pa JOIN payments py ON py.id=pa.payment_id$alloc$;
  new_alloc constant text := $alloc$FROM (
      SELECT a.* FROM payments py CROSS JOIN LATERAL (
        SELECT src.* FROM public.payment_allocations src WHERE src.payment_id=py.id OFFSET 0
      ) a WHERE (SELECT pg_catalog.count(*) FROM payments)<=1206
      UNION ALL
      SELECT a.* FROM public.payment_allocations a JOIN payments py ON py.id=a.payment_id
      WHERE (SELECT pg_catalog.count(*) FROM payments)>1206
    ) pa$alloc$;
BEGIN
  IF current_user <> 'supabase_admin' OR current_database()<>'postgres'
    OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname=current_user AND rolsuper)
    OR (SELECT count(*) FROM supabase_migrations.schema_migrations)<>72
    OR NOT EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations WHERE version='20261209212729')
  THEN RAISE EXCEPTION 'R44_CAPTURE_CONTEXT'; END IF;
  SELECT pg_catalog.to_jsonb(p),p.prosrc,pg_catalog.pg_get_functiondef(p.oid)
    INTO STRICT before_row,old_body,definition FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_roles r ON r.oid=p.proowner
    WHERE p.oid=target AND r.rolname='sct_financial_snapshot_executor'
      AND NOT r.rolsuper AND NOT r.rolbypassrls AND NOT r.rolcanlogin
      AND p.prosecdef AND p.proconfig=ARRAY['search_path=""']::text[];
  IF old_body IS DISTINCT FROM $original$
DECLARE
  v_id uuid := pg_catalog.gen_random_uuid();
  v_session uuid;
  v_expiry timestamptz := pg_catalog.clock_timestamp() + interval '5 minutes';
  v_count bigint;
  v_bytes bigint;
  v_counts jsonb;
  v_page_hashes jsonb;
  v_generation bigint;
  v_environment_generation bigint;
  v_phase timestamptz;
BEGIN
  IF NOT sct_financial_snapshot_private.session_is_live() OR p_environment_id IS NULL OR p_event_id IS NULL
    OR NOT COALESCE(public.has_event_permission(p_event_id,'view_financial_data'),false)
    OR NOT EXISTS (SELECT 1 FROM public.events e WHERE e.id=p_event_id AND e.congregation_id=p_environment_id)
    OR NULLIF(auth.jwt()->>'session_id','') IS NULL THEN RETURN NULL; END IF;
  v_session := (auth.jwt()->>'session_id')::uuid;
  SELECT g.generation,COALESCE(e.generation,0) INTO STRICT v_generation,v_environment_generation
    FROM sct_financial_snapshot_private.authority_generation g
    LEFT JOIN sct_financial_snapshot_private.environment_generation e ON e.environment_id=p_environment_id
    WHERE g.singleton;
  -- One outstanding snapshot per session. A collision fails, never replaces
  -- someone else's data or silently returns a different snapshot.
  INSERT INTO sct_financial_snapshot_private.snapshots VALUES
    (v_id,auth.uid(),v_session,p_environment_id,p_event_id,p_passage_id,v_expiry,v_generation,v_environment_generation);
  -- All financial source projections (including event metadata) are read
  -- by ONE statement under the caller's RLS and MVCC snapshot.
  v_phase := pg_catalog.clock_timestamp();
  WITH ctx AS MATERIALIZED (
    SELECT e.id, e.congregation_id, e.start_date, e.daily_fare_cents, e.minimum_paying_age
    FROM public.events e WHERE e.id=p_event_id AND e.congregation_id=p_environment_id
      AND public.has_event_permission(p_event_id,'view_financial_data')
  ), roots AS MATERIALIZED (
    -- Explicit projection freezes the versioned transport contract; future
    -- columns cannot accidentally become part of a financial payload.
    SELECT p.id,p.event_id,p.buyer_person_id,p.buyer_name_snapshot,p.status,
      p.created_by,p.created_at,p.updated_at,p.deadline_bypass,p.registration_date
    FROM public.passages p JOIN ctx e ON e.id=p.event_id
    WHERE ((p_passage_id IS NULL AND p.status <> 'CANCELLED') OR p.id=p_passage_id)
  ), links AS MATERIALIZED (
    SELECT pp.id,pp.passage_id,pp.event_passenger_id,pp.created_at
    FROM public.passage_passengers pp JOIN roots r ON r.id=pp.passage_id
  ), payments AS MATERIALIZED (
    SELECT py.id,py.passage_id,py.amount_cents,py.payment_method,py.notes,py.payment_date,
      py.payer_person_id,py.payer_name_snapshot,py.allocations_known,py.status,
      py.voided_at,py.void_reason,py.created_at,py.updated_at
    FROM public.payments py JOIN roots r ON r.id=py.passage_id
  ), allocations AS MATERIALIZED (
    SELECT pa.id,pa.payment_id,pa.amount_cents,pa.passenger_name_snapshot,pa.event_date_snapshot,
      pa.created_at,pa.updated_xid,
      CASE WHEN pd.id IS NULL THEN NULL ELSE pg_catalog.jsonb_build_object(
        'event_passenger_id',pd.event_passenger_id,'event_day_id',pd.event_day_id) END AS passenger_days
    FROM public.payment_allocations pa JOIN payments py ON py.id=pa.payment_id
    LEFT JOIN public.passenger_days pd ON pd.id=pa.passenger_day_id
  ), passengers AS MATERIALIZED (
    SELECT ep.id,ep.event_id,ep.category,ep.birth_date_snapshot,ep.status
    FROM public.event_passengers ep JOIN links l ON l.event_passenger_id=ep.id
    WHERE ep.event_id=p_event_id
  ), days AS MATERIALIZED (
    SELECT pd.id,pd.event_passenger_id,pd.event_day_id FROM public.passenger_days pd
    JOIN passengers ep ON ep.id=pd.event_passenger_id
  ), day_counts AS MATERIALIZED (
    SELECT d.event_passenger_id, pg_catalog.count(d.id) AS n
    FROM days d GROUP BY d.event_passenger_id
  ), expected AS MATERIALIZED (
    -- Same paying-passenger rule and integer cent semantics as the existing
    -- security-invoker summary. Reuse source RLS-filtered materializations
    -- instead of repeating the source joins and correlated day counts.
    SELECT l.passage_id, pg_catalog.sum(
      CASE WHEN ep.id IS NULL THEN 0::bigint
        WHEN NOT public.is_paying_passenger(ep.category,ep.birth_date_snapshot,
          e.start_date,e.minimum_paying_age) THEN 0::bigint
        ELSE COALESCE(dc.n,0::bigint)*e.daily_fare_cents END
    ) AS cents
    FROM links l CROSS JOIN ctx e
    LEFT JOIN passengers ep ON ep.id=l.event_passenger_id
    LEFT JOIN day_counts dc ON dc.event_passenger_id=ep.id
    GROUP BY l.passage_id
  ), paid AS MATERIALIZED (
    SELECT py.passage_id,pg_catalog.sum(py.amount_cents) AS cents
    FROM payments py WHERE py.status='ACTIVE' GROUP BY py.passage_id
  ), totals AS MATERIALIZED (
    SELECT r.id AS passage_id,r.event_id,
      COALESCE(x.cents,0::numeric)::integer AS total_expected_cents,
      COALESCE(p.cents,0::bigint)::integer AS total_paid_cents
    FROM roots r LEFT JOIN expected x ON x.passage_id=r.id
    LEFT JOIN paid p ON p.passage_id=r.id
  ), records AS (
    SELECT 0 AS k,'event'::text AS kind,id,pg_catalog.to_jsonb(e) AS body FROM ctx e
    UNION ALL SELECT 1,'passages',id,pg_catalog.to_jsonb(r) FROM roots r
    UNION ALL SELECT 2,'links',id,pg_catalog.to_jsonb(l) FROM links l
    UNION ALL SELECT 3,'payments',id,pg_catalog.to_jsonb(p) FROM payments p
    UNION ALL SELECT 4,'allocations',id,pg_catalog.to_jsonb(a) FROM allocations a
    UNION ALL SELECT 5,'passengers',id,pg_catalog.to_jsonb(p) FROM passengers p
    UNION ALL SELECT 6,'passenger_days',id,pg_catalog.to_jsonb(d) FROM days d
    UNION ALL SELECT 7,'totals',passage_id,pg_catalog.to_jsonb(t) FROM totals t
  )
  INSERT INTO sct_financial_snapshot_private.rows(snapshot_id,ordinal,kind,row_id,body)
  SELECT v_id,pg_catalog.row_number() OVER (ORDER BY k,id),kind,id,body
  FROM records ORDER BY k,id LIMIT 100001;
  RAISE LOG 'R42C2B_PHASE capture_ms=%',
    pg_catalog.floor(EXTRACT(epoch FROM (pg_catalog.clock_timestamp()-v_phase))*1000)::bigint;
  v_phase := pg_catalog.clock_timestamp();
  -- Operational diagnostic budgets, not a commercial entitlement or a
  -- memory bound on the underlying SQL plan. Overflow rolls back ALL rows.
  SELECT count(*),COALESCE(sum(pg_catalog.octet_length(body::text)),0)
    INTO v_count,v_bytes FROM sct_financial_snapshot_private.rows WHERE snapshot_id=v_id;
  IF v_count>100000 OR v_bytes>33554432 OR EXISTS (
    SELECT 1 FROM sct_financial_snapshot_private.rows WHERE snapshot_id=v_id AND pg_catalog.octet_length(body::text)>65536
  ) THEN RAISE EXCEPTION USING ERRCODE='54000',MESSAGE='R42C2_PAGED_RESOURCE_LIMIT'; END IF;
  SELECT pg_catalog.jsonb_object_agg(k,n) INTO v_counts FROM (
    SELECT k,count(r.ordinal) AS n FROM pg_catalog.unnest(ARRAY[
      'event','passages','links','payments','allocations','passengers','passenger_days','totals']) AS kinds(k)
    LEFT JOIN sct_financial_snapshot_private.rows r ON r.snapshot_id=v_id AND r.kind=k GROUP BY k
  ) q;
  IF (v_counts->>'event')::int<>1 OR v_counts->>'passages'<>v_counts->>'totals'
    OR v_counts->>'links'<>v_counts->>'passengers'
    OR EXISTS (SELECT 1 FROM sct_financial_snapshot_private.rows WHERE snapshot_id=v_id AND kind='allocations'
      AND body->'passenger_days'='null'::jsonb)
    OR (p_passage_id IS NOT NULL AND (v_counts->>'passages')::int<>1)
    OR NOT EXISTS (SELECT 1 FROM sct_financial_snapshot_private.snapshots WHERE id=v_id)
  THEN RAISE EXCEPTION USING ERRCODE='22000',MESSAGE='R42C2_PAGED_INCOMPLETE'; END IF;
  RAISE LOG 'R42C2B_PHASE validate_ms=%',
    pg_catalog.floor(EXTRACT(epoch FROM (pg_catalog.clock_timestamp()-v_phase))*1000)::bigint;
  v_phase := pg_catalog.clock_timestamp();
  -- Commit to the exact UTF-8 page payloads before the first page is read.
  -- Identical projection, ordinal ordering and JSONB serialization as read().
  SELECT COALESCE(pg_catalog.jsonb_agg(page_hash ORDER BY page_no),'[]'::jsonb)
    INTO v_page_hashes FROM (
      SELECT (ordinal-1)/100 AS page_no,
        pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
          pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('ordinal',ordinal,
            'kind',kind,'row_id',row_id,'body',body) ORDER BY ordinal)::text,'UTF8')),'hex') AS page_hash
      FROM sct_financial_snapshot_private.rows WHERE snapshot_id=v_id GROUP BY (ordinal-1)/100
    ) q;
  IF pg_catalog.jsonb_array_length(v_page_hashes)<>(v_count+99)/100
    OR NOT EXISTS (SELECT 1 FROM sct_financial_snapshot_private.snapshots WHERE id=v_id)
  THEN RAISE EXCEPTION USING ERRCODE='22000',MESSAGE='R42C2_PAGED_MANIFEST_INCOMPLETE'; END IF;
  RAISE LOG 'R42C2B_PHASE manifest_ms=%',
    pg_catalog.floor(EXTRACT(epoch FROM (pg_catalog.clock_timestamp()-v_phase))*1000)::bigint;
  RETURN pg_catalog.jsonb_build_object('id',v_id,'environment_id',p_environment_id,
    'event_id',p_event_id,'passage_id',p_passage_id,'expires_at',v_expiry,'count',v_count,
    'counts',v_counts,'page_size',100,'page_hashes',v_page_hashes);
END;
$original$
    OR (pg_catalog.length(old_body)-pg_catalog.length(pg_catalog.replace(old_body,old_payment,'')))<>pg_catalog.length(old_payment)
    OR (pg_catalog.length(old_body)-pg_catalog.length(pg_catalog.replace(old_body,old_alloc,'')))<>pg_catalog.length(old_alloc)
  THEN RAISE EXCEPTION 'R44_CAPTURE_BODY_DRIFT'; END IF;
  new_body:=pg_catalog.replace(pg_catalog.replace(old_body,old_payment,new_payment),old_alloc,new_alloc);
  EXECUTE pg_catalog.replace(definition,old_body,new_body);
  SELECT pg_catalog.to_jsonb(p) INTO STRICT after_row FROM pg_catalog.pg_proc p WHERE p.oid=target;
  IF (before_row-'prosrc') IS DISTINCT FROM (after_row-'prosrc')
    OR after_row->>'prosrc' IS DISTINCT FROM new_body
  THEN RAISE EXCEPTION 'R44_CAPTURE_CATALOG_DRIFT'; END IF;
END;
$candidate$;
COMMIT;
\echo PASS: R4.4B2 disposable capture candidate body only catalog identity preserved
