-- R4.2 release SQL v1, staged for review and disposable CI validation.
-- Not yet a migration; do not apply to hosted databases. Application routing
-- remains disabled. Based on the homologated C2B/C2C at 65d433d.
-- API schemas remain public/graphql_public. No scheduler or credentials.
BEGIN;
DO $install_guard$
BEGIN
  IF current_user <> 'postgres' OR current_database() <> 'postgres'
    OR pg_catalog.current_setting('server_version_num')::int / 10000 <> 17
  THEN RAISE EXCEPTION 'FINANCIAL_SNAPSHOT_INSTALL_CONTEXT'; END IF;
END;
$install_guard$;
-- SELECT-policy optimization restricted to the isolated release executor. Keep the
-- exact existing role, command, permissive flag and authorization predicates.
-- Ordinary authenticated reads retain the original correlated predicate.
-- Only the isolated snapshot executor selects the set-based branch; CASE
-- avoids evaluating the expensive alternative for ordinary API reads.
-- Verify each original catalog expression by creating a temporary reference
-- policy on the SAME relation, comparing deparsed predicates, then removing
-- it in this transaction before altering the actual policy. Drift aborts.
-- Parent IDs are non-null primary keys. EXISTS(parent.id=child.fk AND P)
-- and child.fk IN (SELECT parent.id WHERE P) admit the same rows;
-- Prefer the subquery form so PostgreSQL can choose a hashed SubPlan rather
-- than linearly probing an array for each candidate child row.
-- NULL is never admitted by USING. No SECURITY DEFINER or owner bypass here.
DO $source_policy$
DECLARE
  item record;
  original record;
  reference record;
BEGIN
  FOR item IN SELECT * FROM (VALUES
    ('passage_passengers','Authorized staff can view passage passengers',
      $old$EXISTS (SELECT 1 FROM public.passages p
        WHERE p.id=passage_passengers.passage_id
          AND (public.is_event_coordinator(p.event_id)
            OR public.has_event_permission(p.event_id,'view_financial_data')))$old$,
      $new$passage_id IN (SELECT p.id FROM public.passages p
        WHERE public.is_event_coordinator(p.event_id)
          OR public.has_event_permission(p.event_id,'view_financial_data'))$new$),
    ('passenger_days','Event staff can view passenger days',
      $old$EXISTS (SELECT 1 FROM public.event_passengers ep
        WHERE ep.id=passenger_days.event_passenger_id
          AND public.is_event_member(ep.event_id))$old$,
      $new$event_passenger_id IN (SELECT ep.id FROM public.event_passengers ep
        WHERE public.is_event_member(ep.event_id))$new$)
  ) AS v(rel,policy_name,old_predicate,new_predicate)
  LOOP
    SELECT p.polcmd,p.polroles,p.polpermissive,p.polwithcheck IS NULL AS no_check,
      pg_catalog.pg_get_expr(p.polqual,p.polrelid) AS expression
      INTO STRICT original FROM pg_catalog.pg_policy p
      WHERE p.polrelid=pg_catalog.to_regclass('public.'||item.rel)
        AND p.polname=item.policy_name;
    EXECUTE pg_catalog.format('CREATE POLICY sct_financial_snapshot_reference ON public.%I FOR SELECT TO authenticated USING (%s)',
      item.rel,item.old_predicate);
    SELECT p.polcmd,p.polroles,p.polpermissive,p.polwithcheck IS NULL AS no_check,
      pg_catalog.pg_get_expr(p.polqual,p.polrelid) AS expression
      INTO STRICT reference FROM pg_catalog.pg_policy p
      WHERE p.polrelid=pg_catalog.to_regclass('public.'||item.rel)
        AND p.polname='sct_financial_snapshot_reference';
    IF original.polcmd IS DISTINCT FROM reference.polcmd
      OR original.polroles IS DISTINCT FROM reference.polroles
      OR original.polpermissive IS DISTINCT FROM reference.polpermissive
      OR original.no_check IS DISTINCT FROM reference.no_check
      OR original.expression IS DISTINCT FROM reference.expression
    THEN RAISE EXCEPTION USING ERRCODE='22000',MESSAGE='R42C2_SOURCE_POLICY_DRIFT'; END IF;
    EXECUTE pg_catalog.format('DROP POLICY sct_financial_snapshot_reference ON public.%I',item.rel);
    EXECUTE pg_catalog.format(
      'ALTER POLICY %I ON public.%I USING (CASE WHEN current_user = %L THEN (%s) ELSE (%s) END)',
      item.policy_name,item.rel,'sct_financial_snapshot_executor',item.new_predicate,item.old_predicate);
  END LOOP;
  RAISE NOTICE 'PASS: R4.2-C2B source policies catalog verified; set optimization restricted to snapshot executor';
END;
$source_policy$;
CREATE SCHEMA sct_financial_snapshot_private;
REVOKE ALL ON SCHEMA sct_financial_snapshot_private FROM PUBLIC, anon, authenticated, service_role;
-- Private executor inherits the existing authenticated source RLS. It is
-- not a member of any privileged role, cannot log in, and cannot be selected
-- by authenticated/authenticator. Only the fixed private RPCs run as it.
CREATE ROLE sct_financial_snapshot_executor NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE
  INHERIT NOBYPASSRLS NOREPLICATION;
GRANT authenticated TO sct_financial_snapshot_executor WITH INHERIT TRUE, SET FALSE;
GRANT sct_financial_snapshot_executor TO postgres WITH INHERIT FALSE, SET TRUE;
GRANT USAGE ON SCHEMA sct_financial_snapshot_private TO authenticated,sct_financial_snapshot_executor;
GRANT CREATE ON SCHEMA sct_financial_snapshot_private TO sct_financial_snapshot_executor;

-- Environment generation: ordinary authority changes invalidate
-- only leases in the affected environment. Retain a global fail-closed
-- generation for TRUNCATE and unresolvable relationships (e.g. cascades).
-- Epoch records are not deleted/reinitialized when membership is removed.
CREATE TABLE sct_financial_snapshot_private.authority_generation (
  singleton boolean PRIMARY KEY CHECK(singleton),
  generation bigint NOT NULL CHECK(generation>0)
);
INSERT INTO sct_financial_snapshot_private.authority_generation VALUES (true,1);
CREATE TABLE sct_financial_snapshot_private.environment_generation (
  environment_id uuid PRIMARY KEY,
  generation bigint NOT NULL CHECK(generation>0)
);
CREATE FUNCTION sct_financial_snapshot_private.authority_environment(p_table text,p_row jsonb)
RETURNS uuid LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path='' AS $resolve$
DECLARE env uuid;
BEGIN
  CASE p_table
    WHEN 'congregation_members','access_assignments','events' THEN
      env := (p_row->>'congregation_id')::uuid;
    WHEN 'access_assignment_events','access_assignment_permissions' THEN
      SELECT a.congregation_id INTO env FROM public.access_assignments a
        WHERE a.id=(p_row->>'assignment_id')::uuid;
    WHEN 'event_staff' THEN
      SELECT e.congregation_id INTO env FROM public.events e
        WHERE e.id=(p_row->>'event_id')::uuid;
    WHEN 'event_staff_permissions' THEN
      SELECT e.congregation_id INTO env FROM public.event_staff s
        JOIN public.events e ON e.id=s.event_id
        WHERE s.id=(p_row->>'event_staff_id')::uuid;
    ELSE RETURN NULL;
  END CASE;
  RETURN env;
END;
$resolve$;
REVOKE ALL ON FUNCTION sct_financial_snapshot_private.authority_environment(text,jsonb)
  FROM PUBLIC,anon,authenticated,authenticator,service_role,sct_financial_snapshot_executor;
CREATE FUNCTION sct_financial_snapshot_private.bump_authority() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $epoch$
DECLARE old_env uuid; new_env uuid; env uuid;
BEGIN
  IF TG_OP='TRUNCATE' THEN
    UPDATE sct_financial_snapshot_private.authority_generation SET generation=generation+1 WHERE singleton;
    RETURN NULL;
  END IF;
  IF TG_OP IN ('DELETE','UPDATE') THEN
    old_env := sct_financial_snapshot_private.authority_environment(TG_TABLE_NAME,pg_catalog.to_jsonb(OLD));
  END IF;
  IF TG_OP IN ('INSERT','UPDATE') THEN
    new_env := sct_financial_snapshot_private.authority_environment(TG_TABLE_NAME,pg_catalog.to_jsonb(NEW));
  END IF;
  IF (TG_OP IN ('DELETE','UPDATE') AND old_env IS NULL)
    OR (TG_OP IN ('INSERT','UPDATE') AND new_env IS NULL) THEN
    UPDATE sct_financial_snapshot_private.authority_generation SET generation=generation+1 WHERE singleton;
    RETURN NULL;
  END IF;
  FOR env IN SELECT DISTINCT e FROM pg_catalog.unnest(ARRAY[old_env,new_env]) AS u(e)
    WHERE e IS NOT NULL ORDER BY e LOOP
    INSERT INTO sct_financial_snapshot_private.environment_generation AS g(environment_id,generation)
      VALUES(env,1) ON CONFLICT(environment_id) DO UPDATE SET generation=g.generation+1;
  END LOOP;
  RETURN NULL;
END;
$epoch$;
REVOKE ALL ON FUNCTION sct_financial_snapshot_private.bump_authority()
  FROM PUBLIC,anon,authenticated,authenticator,service_role,sct_financial_snapshot_executor;
DO $triggers$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['congregation_members','access_assignments',
      'access_assignment_events','access_assignment_permissions',
      'event_staff','event_staff_permissions'] LOOP
    EXECUTE pg_catalog.format(
      'CREATE TRIGGER sct_financial_snapshot_authority_changed AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION sct_financial_snapshot_private.bump_authority()',t);
    EXECUTE pg_catalog.format(
      'CREATE TRIGGER sct_financial_snapshot_authority_truncate AFTER TRUNCATE ON public.%I FOR EACH STATEMENT EXECUTE FUNCTION sct_financial_snapshot_private.bump_authority()',t);
  END LOOP;
END;
$triggers$;
CREATE TRIGGER sct_financial_snapshot_event_authority_changed
  AFTER INSERT OR DELETE ON public.events
  FOR EACH ROW EXECUTE FUNCTION sct_financial_snapshot_private.bump_authority();
CREATE TRIGGER sct_financial_snapshot_event_authority_truncate
  AFTER TRUNCATE ON public.events
  FOR EACH STATEMENT EXECUTE FUNCTION sct_financial_snapshot_private.bump_authority();
CREATE TRIGGER sct_financial_snapshot_event_scope_changed
  AFTER UPDATE OF congregation_id ON public.events
  FOR EACH ROW WHEN (OLD.congregation_id IS DISTINCT FROM NEW.congregation_id)
  EXECUTE FUNCTION sct_financial_snapshot_private.bump_authority();

-- Fixed boolean lookup only; no client/reader grant on auth.sessions.
-- Owner is the installation role, not the staging executor.
CREATE FUNCTION sct_financial_snapshot_private.session_is_live() RETURNS boolean
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $live$
DECLARE sid text := auth.jwt()->>'session_id'; uid uuid := auth.uid();
BEGIN
  -- Fresh statement snapshots are required by the authority rechecks.
  -- A repeatable-read/serializable caller must not keep an old epoch alive.
  IF pg_catalog.current_setting('transaction_isolation') <> 'read committed'
    OR uid IS NULL OR (auth.jwt()->>'sub') IS DISTINCT FROM uid::text
    OR (auth.jwt()->>'role') IS DISTINCT FROM 'authenticated'
    OR (auth.jwt()->>'is_anonymous')='true'
    OR sid IS NULL OR NOT pg_catalog.pg_input_is_valid(sid,'uuid')
  THEN RETURN false; END IF;
  RETURN EXISTS (SELECT 1 FROM auth.sessions a
    WHERE a.id=sid::uuid AND a.user_id=uid
      AND (a.not_after IS NULL OR a.not_after>pg_catalog.clock_timestamp()));
END;
$live$;
REVOKE ALL ON FUNCTION sct_financial_snapshot_private.session_is_live()
  FROM PUBLIC,anon,authenticated,authenticator,service_role,sct_financial_snapshot_executor;
GRANT EXECUTE ON FUNCTION sct_financial_snapshot_private.session_is_live() TO sct_financial_snapshot_executor;

CREATE TABLE sct_financial_snapshot_private.snapshots (
  id uuid PRIMARY KEY,
  owner_id uuid NOT NULL,
  session_id uuid NOT NULL,
  environment_id uuid NOT NULL,
  event_id uuid NOT NULL,
  passage_id uuid,
  expires_at timestamptz NOT NULL,
  authority_generation bigint NOT NULL,
  environment_generation bigint NOT NULL,
  UNIQUE (owner_id, session_id)
);
CREATE TABLE sct_financial_snapshot_private.rows (
  snapshot_id uuid NOT NULL REFERENCES sct_financial_snapshot_private.snapshots(id) ON DELETE CASCADE,
  ordinal bigint NOT NULL CHECK (ordinal > 0),
  kind text NOT NULL CHECK (kind IN ('event','passages','links','payments','allocations','passengers','passenger_days','totals')),
  row_id uuid NOT NULL,
  body jsonb NOT NULL CHECK (pg_catalog.jsonb_typeof(body) = 'object'),
  PRIMARY KEY (snapshot_id, ordinal),
  UNIQUE (snapshot_id, kind, row_id)
);
ALTER TABLE sct_financial_snapshot_private.snapshots ENABLE ROW LEVEL SECURITY;
ALTER TABLE sct_financial_snapshot_private.snapshots FORCE ROW LEVEL SECURITY;
ALTER TABLE sct_financial_snapshot_private.rows ENABLE ROW LEVEL SECURITY;
ALTER TABLE sct_financial_snapshot_private.rows FORCE ROW LEVEL SECURITY;
REVOKE ALL ON ALL TABLES IN SCHEMA sct_financial_snapshot_private FROM
  PUBLIC,anon,authenticated,authenticator,service_role,sct_financial_snapshot_executor;
GRANT SELECT ON sct_financial_snapshot_private.authority_generation,sct_financial_snapshot_private.environment_generation TO sct_financial_snapshot_executor;
GRANT SELECT, INSERT, DELETE ON sct_financial_snapshot_private.snapshots TO sct_financial_snapshot_executor;
GRANT SELECT, INSERT ON sct_financial_snapshot_private.rows TO sct_financial_snapshot_executor;

-- The private staging tables are not directly accessible by API roles.
-- Forced RLS applies to the non-owner, non-bypass executor; the existing
-- financial source RLS continues to apply via inherited authenticated role.
CREATE POLICY snapshot_select ON sct_financial_snapshot_private.snapshots FOR SELECT TO sct_financial_snapshot_executor
USING (owner_id = (SELECT auth.uid())
  AND session_id::text = (SELECT auth.jwt()->>'session_id')
  AND expires_at > pg_catalog.clock_timestamp()
  AND authority_generation = (SELECT g.generation FROM sct_financial_snapshot_private.authority_generation g WHERE g.singleton)
  AND environment_generation = COALESCE((SELECT g.generation FROM sct_financial_snapshot_private.environment_generation g
    WHERE g.environment_id=snapshots.environment_id),0)
  AND (SELECT sct_financial_snapshot_private.session_is_live())
  AND public.has_event_permission(event_id, 'view_financial_data')
  AND EXISTS (SELECT 1 FROM public.events e WHERE e.id = event_id AND e.congregation_id = environment_id));
CREATE POLICY snapshot_insert ON sct_financial_snapshot_private.snapshots FOR INSERT TO sct_financial_snapshot_executor
WITH CHECK (owner_id = (SELECT auth.uid())
  AND session_id::text = (SELECT auth.jwt()->>'session_id')
  AND expires_at > pg_catalog.clock_timestamp()
  AND expires_at <= pg_catalog.clock_timestamp() + interval '5 minutes'
  AND authority_generation = (SELECT g.generation FROM sct_financial_snapshot_private.authority_generation g WHERE g.singleton)
  AND environment_generation = COALESCE((SELECT g.generation FROM sct_financial_snapshot_private.environment_generation g
    WHERE g.environment_id=snapshots.environment_id),0)
  AND (SELECT sct_financial_snapshot_private.session_is_live())
  AND public.has_event_permission(event_id, 'view_financial_data')
  AND EXISTS (SELECT 1 FROM public.events e WHERE e.id = event_id AND e.congregation_id = environment_id));
CREATE POLICY snapshot_delete ON sct_financial_snapshot_private.snapshots FOR DELETE TO sct_financial_snapshot_executor
USING (owner_id = (SELECT auth.uid())
  AND session_id::text = (SELECT auth.jwt()->>'session_id')
  AND (SELECT sct_financial_snapshot_private.session_is_live()));
-- The authorized snapshot set is independent of each candidate row.
-- ARRAY(SELECT ...) permits a statement-local InitPlan rather than repeated
-- correlated authorization checks for thousands of staging rows. The
-- snapshot SELECT policy still checks account/session/live authority,
-- generation, expiry and event/environment. No cached cross-statement
-- authorization, no bypass, and the final RPC checks remain mandatory.
CREATE POLICY row_select ON sct_financial_snapshot_private.rows FOR SELECT TO sct_financial_snapshot_executor
USING (snapshot_id = ANY (ARRAY(SELECT s.id FROM sct_financial_snapshot_private.snapshots s)));
CREATE POLICY row_insert ON sct_financial_snapshot_private.rows FOR INSERT TO sct_financial_snapshot_executor
WITH CHECK (snapshot_id = ANY (ARRAY(SELECT s.id FROM sct_financial_snapshot_private.snapshots s)));

CREATE FUNCTION sct_financial_snapshot_private.open_snapshot(p_environment_id uuid, p_event_id uuid,
  p_passage_id uuid) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = ''
AS $open$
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
$open$;

CREATE FUNCTION sct_financial_snapshot_private.read_snapshot(p_snapshot_id uuid,p_environment_id uuid,
  p_event_id uuid,p_after bigint) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=''
AS $page$
DECLARE v_payload text; v_count bigint; v_last bigint;
BEGIN
  IF p_after IS NULL OR p_after<0 THEN
    RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='R42C2_PAGED_CURSOR'; END IF;
  IF NOT EXISTS (SELECT 1 FROM sct_financial_snapshot_private.snapshots s WHERE s.id=p_snapshot_id
     AND s.environment_id=p_environment_id AND s.event_id=p_event_id) THEN RETURN NULL; END IF;
  SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('ordinal',ordinal,
     'kind',kind,'row_id',row_id,'body',body) ORDER BY ordinal),'[]'::jsonb)::text,
     count(*),COALESCE(max(ordinal),p_after)
  INTO v_payload,v_count,v_last FROM (
    SELECT ordinal,kind,row_id,body FROM sct_financial_snapshot_private.rows
    WHERE snapshot_id=p_snapshot_id AND ordinal>p_after ORDER BY ordinal LIMIT 100
  ) q;
  IF pg_catalog.octet_length(v_payload)>1048576 THEN
    RAISE EXCEPTION USING ERRCODE='54000',MESSAGE='R42C2_PAGED_PAGE_LIMIT'; END IF;
  -- A second authority check is outside the page SELECT statement.
  IF NOT EXISTS (SELECT 1 FROM sct_financial_snapshot_private.snapshots s WHERE s.id=p_snapshot_id
     AND s.environment_id=p_environment_id AND s.event_id=p_event_id) THEN RETURN NULL; END IF;
  RETURN pg_catalog.jsonb_build_object('id',p_snapshot_id,'after',p_after,
    'last',v_last,'count',v_count,'payload',v_payload,
    'sha256',pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(v_payload,'UTF8')),'hex'));
END;
$page$;

CREATE FUNCTION sct_financial_snapshot_private.close_snapshot(p_snapshot_id uuid,p_environment_id uuid,p_event_id uuid)
RETURNS boolean LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=''
AS $close$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM sct_financial_snapshot_private.snapshots s WHERE s.id=p_snapshot_id
     AND s.environment_id=p_environment_id AND s.event_id=p_event_id) THEN RETURN false; END IF;
  DELETE FROM sct_financial_snapshot_private.snapshots WHERE id=p_snapshot_id
    AND environment_id=p_environment_id AND event_id=p_event_id;
  RETURN FOUND;
END;
$close$;
REVOKE ALL ON FUNCTION sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid),
  sct_financial_snapshot_private.read_snapshot(uuid,uuid,uuid,bigint),
  sct_financial_snapshot_private.close_snapshot(uuid,uuid,uuid)
  FROM PUBLIC,anon,authenticated,authenticator,service_role;
GRANT EXECUTE ON FUNCTION sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid),
  sct_financial_snapshot_private.read_snapshot(uuid,uuid,uuid,bigint),
  sct_financial_snapshot_private.close_snapshot(uuid,uuid,uuid) TO authenticated;
-- Configure ACL while the installer owns the functions, then transfer.
ALTER FUNCTION sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid) OWNER TO sct_financial_snapshot_executor;
ALTER FUNCTION sct_financial_snapshot_private.read_snapshot(uuid,uuid,uuid,bigint) OWNER TO sct_financial_snapshot_executor;
ALTER FUNCTION sct_financial_snapshot_private.close_snapshot(uuid,uuid,uuid) OWNER TO sct_financial_snapshot_executor;
REVOKE CREATE ON SCHEMA sct_financial_snapshot_private FROM sct_financial_snapshot_executor;

-- Only these fixed invoker RPCs are exposed. No client-supplied staging rows,
-- generation values or session IDs; private implementations enforce RLS.
CREATE FUNCTION public.sct_financial_snapshot_open(p_environment_id uuid,p_event_id uuid,
  p_passage_id uuid DEFAULT NULL) RETURNS jsonb
LANGUAGE sql VOLATILE SECURITY INVOKER SET search_path=''
AS $wrapper$ SELECT sct_financial_snapshot_private.open_snapshot(p_environment_id,p_event_id,p_passage_id) $wrapper$;
CREATE FUNCTION public.sct_financial_snapshot_read(p_snapshot_id uuid,p_environment_id uuid,
  p_event_id uuid,p_after bigint) RETURNS jsonb
LANGUAGE sql VOLATILE SECURITY INVOKER SET search_path=''
AS $wrapper$ SELECT sct_financial_snapshot_private.read_snapshot(p_snapshot_id,p_environment_id,p_event_id,p_after) $wrapper$;
CREATE FUNCTION public.sct_financial_snapshot_close(p_snapshot_id uuid,p_environment_id uuid,p_event_id uuid)
RETURNS boolean LANGUAGE sql VOLATILE SECURITY INVOKER SET search_path=''
AS $wrapper$ SELECT sct_financial_snapshot_private.close_snapshot(p_snapshot_id,p_environment_id,p_event_id) $wrapper$;

-- Maintenance is an owner-only invoker, exercised by the disposable CI loop.
-- Production activation requires a separately validated maintenance runner.
-- No user-callable purge, no hosted scheduler, bounded batch and no waiting
-- on a row currently in use by another transaction.
CREATE FUNCTION sct_financial_snapshot_private.purge_stale() RETURNS bigint
LANGUAGE plpgsql VOLATILE SECURITY INVOKER SET search_path='' AS $purge$
DECLARE removed bigint;
BEGIN
  IF current_user <> 'postgres' THEN RAISE EXCEPTION USING ERRCODE='42501'; END IF;
  WITH stale AS MATERIALIZED (
    SELECT s.id FROM sct_financial_snapshot_private.snapshots s
    WHERE s.expires_at<=pg_catalog.clock_timestamp()
      OR s.authority_generation<>(SELECT g.generation FROM sct_financial_snapshot_private.authority_generation g WHERE g.singleton)
      OR s.environment_generation<>COALESCE((SELECT g.generation FROM sct_financial_snapshot_private.environment_generation g
        WHERE g.environment_id=s.environment_id),0)
      OR NOT EXISTS (SELECT 1 FROM auth.sessions a WHERE a.id=s.session_id AND a.user_id=s.owner_id
        AND (a.not_after IS NULL OR a.not_after>pg_catalog.clock_timestamp()))
    ORDER BY s.id LIMIT 100 FOR UPDATE OF s SKIP LOCKED
  )
  DELETE FROM sct_financial_snapshot_private.snapshots s USING stale WHERE s.id=stale.id;
  GET DIAGNOSTICS removed=ROW_COUNT;
  RETURN removed;
END;
$purge$;
REVOKE ALL ON FUNCTION sct_financial_snapshot_private.purge_stale()
  FROM PUBLIC,anon,authenticated,authenticator,service_role,sct_financial_snapshot_executor;
REVOKE ALL ON FUNCTION public.sct_financial_snapshot_open(uuid,uuid,uuid),
  public.sct_financial_snapshot_read(uuid,uuid,uuid,bigint),
  public.sct_financial_snapshot_close(uuid,uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.sct_financial_snapshot_open(uuid,uuid,uuid),
  public.sct_financial_snapshot_read(uuid,uuid,uuid,bigint),
  public.sct_financial_snapshot_close(uuid,uuid,uuid) TO authenticated;
DO $acl$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_catalog.pg_proc p WHERE p.oid IN (
    'public.sct_financial_snapshot_open(uuid,uuid,uuid)'::regprocedure,
    'public.sct_financial_snapshot_read(uuid,uuid,uuid,bigint)'::regprocedure,
    'public.sct_financial_snapshot_close(uuid,uuid,uuid)'::regprocedure)
    AND (p.prosecdef OR pg_catalog.has_function_privilege('anon',p.oid,'EXECUTE')
      OR pg_catalog.has_function_privilege('service_role',p.oid,'EXECUTE')
      OR NOT pg_catalog.has_function_privilege('authenticated',p.oid,'EXECUTE')))
    OR EXISTS (SELECT 1 FROM pg_catalog.pg_roles r WHERE r.rolname='sct_financial_snapshot_executor'
      AND (r.rolcanlogin OR r.rolsuper OR r.rolbypassrls OR r.rolcreaterole OR r.rolcreatedb OR r.rolreplication))
    OR NOT pg_catalog.pg_has_role('sct_financial_snapshot_executor','authenticated','USAGE')
    OR EXISTS (SELECT 1 FROM pg_catalog.unnest(ARRAY['anon','authenticated','authenticator','service_role']) AS u(role_name)
      WHERE pg_catalog.pg_has_role(u.role_name,'sct_financial_snapshot_executor','MEMBER')
        OR pg_catalog.has_table_privilege(u.role_name,'sct_financial_snapshot_private.rows','SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
        OR pg_catalog.has_table_privilege(u.role_name,'sct_financial_snapshot_private.snapshots','SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
        OR pg_catalog.has_table_privilege(u.role_name,'sct_financial_snapshot_private.authority_generation','SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
        OR pg_catalog.has_table_privilege(u.role_name,'sct_financial_snapshot_private.environment_generation','SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
        OR pg_catalog.has_function_privilege(u.role_name,'sct_financial_snapshot_private.authority_environment(text,jsonb)','EXECUTE')
        OR pg_catalog.has_function_privilege(u.role_name,'sct_financial_snapshot_private.purge_stale()','EXECUTE')
        OR pg_catalog.has_function_privilege(u.role_name,'sct_financial_snapshot_private.session_is_live()','EXECUTE')
        OR pg_catalog.has_function_privilege(u.role_name,'sct_financial_snapshot_private.bump_authority()','EXECUTE'))
    OR EXISTS (SELECT 1 FROM pg_catalog.pg_proc p WHERE p.oid IN (
      'sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)'::regprocedure,
      'sct_financial_snapshot_private.read_snapshot(uuid,uuid,uuid,bigint)'::regprocedure,
      'sct_financial_snapshot_private.close_snapshot(uuid,uuid,uuid)'::regprocedure)
      AND (NOT p.prosecdef OR p.proowner<>'sct_financial_snapshot_executor'::regrole
        OR pg_catalog.has_function_privilege('anon',p.oid,'EXECUTE')
        OR pg_catalog.has_function_privilege('service_role',p.oid,'EXECUTE')
        OR pg_catalog.has_function_privilege('authenticator',p.oid,'EXECUTE')
        OR NOT pg_catalog.has_function_privilege('authenticated',p.oid,'EXECUTE')))
    OR pg_catalog.has_schema_privilege('sct_financial_snapshot_executor','sct_financial_snapshot_private','CREATE')
    OR pg_catalog.has_table_privilege('sct_financial_snapshot_executor','sct_financial_snapshot_private.rows','UPDATE,DELETE,TRUNCATE')
    OR pg_catalog.has_table_privilege('sct_financial_snapshot_executor','sct_financial_snapshot_private.snapshots','UPDATE,TRUNCATE')
    OR pg_catalog.has_table_privilege('sct_financial_snapshot_executor','sct_financial_snapshot_private.authority_generation','INSERT,UPDATE,DELETE,TRUNCATE')
    OR pg_catalog.has_table_privilege('sct_financial_snapshot_executor','sct_financial_snapshot_private.environment_generation','INSERT,UPDATE,DELETE,TRUNCATE')
    OR pg_catalog.has_function_privilege('sct_financial_snapshot_executor','sct_financial_snapshot_private.authority_environment(text,jsonb)','EXECUTE')
    OR pg_catalog.has_table_privilege('sct_financial_snapshot_executor','auth.sessions','SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    OR EXISTS (SELECT 1 FROM pg_catalog.pg_class c WHERE c.oid IN (
      'sct_financial_snapshot_private.rows'::regclass,'sct_financial_snapshot_private.snapshots'::regclass)
      AND (NOT c.relrowsecurity OR NOT c.relforcerowsecurity OR c.relowner='sct_financial_snapshot_executor'::regrole))
    OR EXISTS (SELECT 1 FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='sct_financial_snapshot_private'
        AND NOT COALESCE(p.proconfig @> ARRAY['search_path=""'],false))
    OR EXISTS (SELECT 1 FROM pg_catalog.pg_proc p WHERE p.oid IN (
      'public.sct_financial_snapshot_open(uuid,uuid,uuid)'::regprocedure,
      'public.sct_financial_snapshot_read(uuid,uuid,uuid,bigint)'::regprocedure,
      'public.sct_financial_snapshot_close(uuid,uuid,uuid)'::regprocedure)
      AND NOT COALESCE(p.proconfig @> ARRAY['search_path=""'],false))
    OR pg_catalog.has_schema_privilege('authenticated','sct_financial_snapshot_private','CREATE')
    OR pg_catalog.has_schema_privilege('authenticator','sct_financial_snapshot_private','CREATE')
    OR pg_catalog.has_schema_privilege('anon','sct_financial_snapshot_private','USAGE')
    OR pg_catalog.has_schema_privilege('service_role','sct_financial_snapshot_private','USAGE')
  THEN RAISE EXCEPTION 'R42C2_PAGED_UNSAFE_ACL'; END IF;
END;
$acl$;
NOTIFY pgrst,'reload schema';
COMMIT;
