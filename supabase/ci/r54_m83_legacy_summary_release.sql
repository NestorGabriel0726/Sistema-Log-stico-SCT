BEGIN;
-- CI-only candidate. Never install into a hosted environment or migration
-- history until the complete equivalence and integration gates pass.
CREATE OR REPLACE VIEW public.passage_financial_summary
WITH (security_invoker = true) AS
SELECT p.id AS passage_id,
       p.event_id,
       p.buyer_person_id,
       p.buyer_name_snapshot,
       p.status AS passage_status,
       p.created_at,
       e.daily_fare_cents,
       f.total_passengers,
       COALESCE(f.expected,0::numeric)::integer AS total_expected_cents,
       COALESCE(pay.paid,0::bigint)::integer AS total_paid_cents,
       (COALESCE(f.expected,0::numeric)-COALESCE(pay.paid,0::bigint)::numeric)::integer AS balance_cents,
       CASE
         WHEN COALESCE(f.expected,0::numeric)=0::numeric THEN 'NOT_APPLICABLE'::text
         WHEN COALESCE(pay.paid,0::bigint)=0 THEN 'UNPAID'::text
         WHEN COALESCE(pay.paid,0::bigint)::numeric<COALESCE(f.expected,0::numeric) THEN 'PARTIALLY_PAID'::text
         WHEN COALESCE(pay.paid,0::bigint)::numeric=COALESCE(f.expected,0::numeric) THEN 'PAID'::text
         ELSE 'OVERPAID'::text
       END AS financial_status
FROM public.passages p
JOIN public.events e ON e.id=p.event_id
LEFT JOIN LATERAL (
  SELECT pg_catalog.count(pp.id) AS total_passengers,
         pg_catalog.sum(CASE
           WHEN ep.id IS NULL THEN 0::bigint
           WHEN NOT public.is_paying_passenger(ep.category,ep.birth_date_snapshot,e.start_date,e.minimum_paying_age)
             THEN 0::bigint
           ELSE (SELECT pg_catalog.count(pd.id)
                 FROM public.passenger_days pd WHERE pd.event_passenger_id=ep.id)*e.daily_fare_cents
         END) AS expected
  FROM public.passage_passengers pp
  LEFT JOIN public.event_passengers ep ON ep.id=pp.event_passenger_id
  WHERE pp.passage_id=p.id
) f ON true
LEFT JOIN LATERAL (
  SELECT pg_catalog.sum(py.amount_cents) AS paid
  FROM public.payments py
  WHERE py.passage_id=p.id AND py.status='ACTIVE'::public.payment_status
) pay ON true;
COMMIT;
