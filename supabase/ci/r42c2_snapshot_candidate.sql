-- CI-ONLY prototype. Never apply to a hosted database or as a migration.
-- Installed only by the loopback disposable Realtime workflow.
BEGIN;
CREATE FUNCTION public.r42c2_ci_financial_snapshot(
    p_environment_id uuid, p_event_id uuid, p_passage_id uuid DEFAULT NULL,
    p_row_limit integer DEFAULT 5000
) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER
SET search_path = ''
AS $snapshot$
DECLARE
    v_event jsonb;
    v_result jsonb;
    v_key text;
BEGIN
    IF p_row_limit IS NULL OR p_row_limit < 1 OR p_row_limit > 5000 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'R42C2_INVALID_LIMIT';
    END IF;
    IF auth.uid() IS NULL OR p_environment_id IS NULL OR p_event_id IS NULL
       OR NOT public.has_event_permission(p_event_id, 'view_financial_data') THEN
        RETURN NULL;
    END IF;
    SELECT pg_catalog.jsonb_build_object(
        'id', e.id, 'congregation_id', e.congregation_id,
        'start_date', e.start_date, 'daily_fare_cents', e.daily_fare_cents,
        'minimum_paying_age', e.minimum_paying_age)
    INTO v_event FROM public.events e
    WHERE e.id = p_event_id AND e.congregation_id = p_environment_id;
    IF v_event IS NULL THEN RETURN NULL; END IF;

    -- A root overflow already makes the complete result invalid. Reject it
    -- before computing links, destinations or the expensive financial view.
    -- STABLE shares the caller's MVCC snapshot across this precheck and the
    -- projection below. Same invoker RLS, root predicates, limit and error;
    -- no privileged count, truncation or disclosure to unauthorized callers.
    IF EXISTS (
        SELECT 1 FROM public.passages p
        WHERE p.event_id = p_event_id
          AND ((p_passage_id IS NULL AND p.status <> 'CANCELLED')
            OR p.id = p_passage_id)
        LIMIT 1 OFFSET p_row_limit
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '54000',
            MESSAGE = 'R42C2_SNAPSHOT_ROW_LIMIT', DETAIL = 'R42C2_ROOT_LIMIT';
    END IF;

    -- Every relation is bounded independently; one extra row detects
    -- overflow. The function shares the calling statement's MVCC snapshot.
    WITH roots AS MATERIALIZED (
        SELECT p.* FROM public.passages p
        WHERE p.event_id = p_event_id
          AND ((p_passage_id IS NULL AND p.status <> 'CANCELLED')
            OR p.id = p_passage_id)
        ORDER BY p.id LIMIT (p_row_limit + 1)
    ), links AS MATERIALIZED (
        SELECT pp.id, pp.passage_id, pp.event_passenger_id, pp.created_at
        FROM public.passage_passengers pp JOIN roots r ON r.id = pp.passage_id
        ORDER BY pp.id LIMIT (p_row_limit + 1)
    ), payments AS MATERIALIZED (
        SELECT py.id, py.passage_id, py.amount_cents, py.payment_method,
            py.notes, py.payment_date, py.payer_person_id, py.payer_name_snapshot,
            py.allocations_known, py.status, py.voided_at, py.void_reason,
            py.created_at, py.updated_at
        FROM public.payments py JOIN roots r ON r.id = py.passage_id
        ORDER BY py.id LIMIT (p_row_limit + 1)
    ), destinations AS MATERIALIZED (
        SELECT pa.id, pa.payment_id, pa.amount_cents, pa.passenger_name_snapshot,
            pa.event_date_snapshot, pa.created_at, pa.updated_xid,
            CASE WHEN pd.id IS NULL THEN NULL ELSE pg_catalog.jsonb_build_object(
                'event_passenger_id', pd.event_passenger_id,
                'event_day_id', pd.event_day_id) END AS passenger_days
        FROM public.payment_allocations pa JOIN payments py ON py.id = pa.payment_id
        LEFT JOIN public.passenger_days pd ON pd.id = pa.passenger_day_id
        ORDER BY pa.id LIMIT (p_row_limit + 1)
    ), linked_passengers AS MATERIALIZED (
        SELECT ep.id, ep.event_id, ep.category, ep.birth_date_snapshot, ep.status
        FROM public.event_passengers ep JOIN links pp ON pp.event_passenger_id = ep.id
        WHERE ep.event_id = p_event_id
        ORDER BY ep.id LIMIT (p_row_limit + 1)
    ), linked_days AS MATERIALIZED (
        SELECT pd.id, pd.event_passenger_id, pd.event_day_id
        FROM public.passenger_days pd JOIN linked_passengers ep ON ep.id = pd.event_passenger_id
        ORDER BY pd.id LIMIT (p_row_limit + 1)
    ), totals AS MATERIALIZED (
        SELECT s.passage_id, s.event_id, s.total_expected_cents, s.total_paid_cents
        FROM public.passage_financial_summary s JOIN roots r ON r.id = s.passage_id
        WHERE s.event_id = p_event_id
        ORDER BY s.passage_id LIMIT (p_row_limit + 1)
    )
    SELECT pg_catalog.jsonb_build_object(
        'event', v_event,
        'passages', COALESCE((SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(r) ORDER BY r.id) FROM roots r), '[]'::jsonb),
        'links', COALESCE((SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(l) ORDER BY l.id) FROM links l), '[]'::jsonb),
        'payments', COALESCE((SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(p) ORDER BY p.id) FROM payments p), '[]'::jsonb),
        'allocations', COALESCE((SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(a) ORDER BY a.id) FROM destinations a), '[]'::jsonb),
        'passengers', COALESCE((SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(p) ORDER BY p.id) FROM linked_passengers p), '[]'::jsonb),
        'passenger_days', COALESCE((SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(d) ORDER BY d.id) FROM linked_days d), '[]'::jsonb),
        'totals', COALESCE((SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(t) ORDER BY t.passage_id) FROM totals t), '[]'::jsonb)
    ) INTO v_result;
    FOREACH v_key IN ARRAY ARRAY['passages','links','payments','allocations','passengers','passenger_days','totals']
    LOOP
        IF pg_catalog.jsonb_array_length(v_result -> v_key) > p_row_limit THEN
            RAISE EXCEPTION USING ERRCODE = '54000', MESSAGE = 'R42C2_SNAPSHOT_ROW_LIMIT';
        END IF;
    END LOOP;
    IF pg_catalog.octet_length(v_result::text) > 8388608 THEN
        RAISE EXCEPTION USING ERRCODE = '54000', MESSAGE = 'R42C2_SNAPSHOT_PAYLOAD_LIMIT';
    END IF;
    IF pg_catalog.jsonb_array_length(v_result->'passages') <>
       pg_catalog.jsonb_array_length(v_result->'totals')
       OR pg_catalog.jsonb_array_length(v_result->'links') <>
          pg_catalog.jsonb_array_length(v_result->'passengers')
       OR EXISTS (SELECT 1 FROM pg_catalog.jsonb_array_elements(v_result->'allocations') AS a(value)
                  WHERE a.value->'passenger_days' = 'null'::jsonb) THEN
        RAISE EXCEPTION USING ERRCODE = '22000', MESSAGE = 'R42C2_INCOMPLETE_SNAPSHOT';
    END IF;
    IF p_passage_id IS NOT NULL AND pg_catalog.jsonb_array_length(v_result->'passages') = 0 THEN
        RETURN NULL;
    END IF;
    RETURN v_result;
END;
$snapshot$;

-- Diagnostic barrier ONLY. Two calls inside one STABLE statement are
-- compared across committed writes in another connection. No production RPC.
CREATE FUNCTION public.r42c2_ci_snapshot_barrier(
    p_environment_id uuid, p_event_id uuid, p_passage_id uuid
) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER
SET search_path = ''
AS $barrier$
DECLARE v_before jsonb;
BEGIN
    v_before := public.r42c2_ci_financial_snapshot(p_environment_id,p_event_id,p_passage_id);
    IF v_before IS NULL THEN RETURN NULL; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(4242, 20261209);
    RETURN pg_catalog.jsonb_build_object('before', v_before, 'after',
        public.r42c2_ci_financial_snapshot(p_environment_id,p_event_id,p_passage_id));
END;
$barrier$;

REVOKE ALL ON FUNCTION public.r42c2_ci_financial_snapshot(uuid,uuid,uuid,integer),
    public.r42c2_ci_snapshot_barrier(uuid,uuid,uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.r42c2_ci_financial_snapshot(uuid,uuid,uuid,integer),
    public.r42c2_ci_snapshot_barrier(uuid,uuid,uuid) TO authenticated;
DO $acl$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
        WHERE p.oid IN ('public.r42c2_ci_financial_snapshot(uuid,uuid,uuid,integer)'::regprocedure,
                        'public.r42c2_ci_snapshot_barrier(uuid,uuid,uuid)'::regprocedure)
          AND (p.prosecdef OR p.provolatile <> 's'
             OR pg_catalog.has_function_privilege('anon',p.oid,'EXECUTE')
             OR pg_catalog.has_function_privilege('service_role',p.oid,'EXECUTE')
             OR NOT pg_catalog.has_function_privilege('authenticated',p.oid,'EXECUTE'))
    ) THEN RAISE EXCEPTION 'R42C2_UNSAFE_FUNCTION_CONTRACT'; END IF;
END;
$acl$;
NOTIFY pgrst, 'reload schema';
COMMIT;
