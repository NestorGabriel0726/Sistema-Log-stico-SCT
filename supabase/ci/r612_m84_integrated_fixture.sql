-- Domain fixture for M84 integrated Storage/Auth proofs (disposable stacks only).
\set ON_ERROR_STOP on
BEGIN;
DO $$
BEGIN
  IF to_regprocedure('public.sct_reject_revoked_session()') IS NULL THEN
    RAISE EXCEPTION 'M84_GATE_NOT_ACTIVE_FOR_FIXTURE';
  END IF;
END;
$$;

-- IDs aligned with tool/ci/r612_m84_auth_seed.py
-- P = e6128400-0000-4000-8000-
INSERT INTO public.profiles (id, email, full_name)
SELECT u.id, u.email, u.email
FROM auth.users u
WHERE u.email LIKE 'm84-%@example.com' OR u.email = 'm84-disposable@example.com'
ON CONFLICT (id) DO UPDATE SET email = EXCLUDED.email, full_name = EXCLUDED.full_name;

INSERT INTO public.congregations (id, name, city, state) VALUES
  ('e6128400-0000-4000-8000-000000000008', 'M84INT', 'Salvador', 'BA'),
  ('e6128400-0000-4000-8000-000000000009', 'M84EXT', 'Salvador', 'BA')
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.congregation_members (congregation_id, user_id, role, status) VALUES
  ('e6128400-0000-4000-8000-000000000008', 'e6128400-0000-4000-8000-000000000001', 'ADMIN', 'ACTIVE'),
  ('e6128400-0000-4000-8000-000000000008', 'e6128400-0000-4000-8000-000000000002', 'MEMBER', 'ACTIVE'),
  ('e6128400-0000-4000-8000-000000000008', 'e6128400-0000-4000-8000-000000000003', 'MEMBER', 'ACTIVE'),
  ('e6128400-0000-4000-8000-000000000008', 'e6128400-0000-4000-8000-000000000004', 'MEMBER', 'ACTIVE'),
  ('e6128400-0000-4000-8000-000000000008', 'e6128400-0000-4000-8000-000000000005', 'MEMBER', 'ACTIVE'),
  ('e6128400-0000-4000-8000-000000000009', 'e6128400-0000-4000-8000-000000000006', 'MEMBER', 'ACTIVE'),
  ('e6128400-0000-4000-8000-000000000008', '11111111-1111-4111-8111-111111111111', 'MEMBER', 'ACTIVE')
ON CONFLICT DO NOTHING;

INSERT INTO public.events (id, congregation_id, theme, type, start_date, end_date, daily_fare_cents, minimum_paying_age, status, created_by)
VALUES (
  'e6128400-0000-4000-8000-000000000010',
  'e6128400-0000-4000-8000-000000000008',
  'M84 integrated', 'REGIONAL_CONVENTION', '2027-08-10', '2027-08-11', 10000, 6, 'OPEN',
  'e6128400-0000-4000-8000-000000000001'
) ON CONFLICT (id) DO NOTHING;

INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order) VALUES
  ('e6128400-0000-4000-8000-000000000011', 'e6128400-0000-4000-8000-000000000010', '2027-08-10', 'D1', 1)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.vehicles (id, event_id, name, type, physical_capacity, local_capacity, status) VALUES
  ('e6128400-0000-4000-8000-000000000012', 'e6128400-0000-4000-8000-000000000010', 'Bus', 'BUS', 40, 40, 'ACTIVE')
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.access_assignments (id, congregation_id, user_id, role, scope_kind, created_by) VALUES
  ('e6128400-0000-4000-8000-000000000030', 'e6128400-0000-4000-8000-000000000008', 'e6128400-0000-4000-8000-000000000002', 'COORDINATOR', 'SPECIFIC_EVENT', 'e6128400-0000-4000-8000-000000000001'),
  ('e6128400-0000-4000-8000-000000000031', 'e6128400-0000-4000-8000-000000000008', 'e6128400-0000-4000-8000-000000000003', 'COORDINATOR_HELPER', 'SPECIFIC_EVENT', 'e6128400-0000-4000-8000-000000000001'),
  ('e6128400-0000-4000-8000-000000000032', 'e6128400-0000-4000-8000-000000000008', 'e6128400-0000-4000-8000-000000000004', 'BUS_CAPTAIN', 'SPECIFIC_EVENT', 'e6128400-0000-4000-8000-000000000001'),
  ('e6128400-0000-4000-8000-000000000033', 'e6128400-0000-4000-8000-000000000008', 'e6128400-0000-4000-8000-000000000005', 'CAPTAIN_HELPER', 'SPECIFIC_EVENT', 'e6128400-0000-4000-8000-000000000001')
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.access_assignment_events (assignment_id, event_id) VALUES
  ('e6128400-0000-4000-8000-000000000030', 'e6128400-0000-4000-8000-000000000010'),
  ('e6128400-0000-4000-8000-000000000031', 'e6128400-0000-4000-8000-000000000010'),
  ('e6128400-0000-4000-8000-000000000032', 'e6128400-0000-4000-8000-000000000010'),
  ('e6128400-0000-4000-8000-000000000033', 'e6128400-0000-4000-8000-000000000010')
ON CONFLICT DO NOTHING;

INSERT INTO public.access_assignment_permissions (assignment_id, permission, is_granted) VALUES
  ('e6128400-0000-4000-8000-000000000031', 'view_receipts', true),
  ('e6128400-0000-4000-8000-000000000031', 'view_financial_data', true)
ON CONFLICT (assignment_id, permission) DO UPDATE SET is_granted = EXCLUDED.is_granted;

INSERT INTO public.access_assignment_vehicles (assignment_id, vehicle_id) VALUES
  ('e6128400-0000-4000-8000-000000000032', 'e6128400-0000-4000-8000-000000000012'),
  ('e6128400-0000-4000-8000-000000000033', 'e6128400-0000-4000-8000-000000000012')
ON CONFLICT DO NOTHING;

-- Use the actual M83 domain graph, including the mandatory person FK.
INSERT INTO public.people (id, congregation_id, full_name, normalized_name, document_type, document_number, birth_date)
VALUES ('e6128400-0000-4000-8000-000000000041', 'e6128400-0000-4000-8000-000000000008',
        'Passenger M84', public.normalize_text('Passenger M84'), 'OTHER', 'M84DOC', '2000-01-01')
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, document_type_snapshot, document_number_snapshot, birth_date_snapshot, category)
VALUES ('e6128400-0000-4000-8000-000000000040', 'e6128400-0000-4000-8000-000000000010',
        'e6128400-0000-4000-8000-000000000041', 'Passenger M84', 'OTHER', 'M84DOC', '2000-01-01', 'ADULT')
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.passenger_days (event_passenger_id, event_day_id)
VALUES ('e6128400-0000-4000-8000-000000000040', 'e6128400-0000-4000-8000-000000000011')
ON CONFLICT DO NOTHING;

INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by) VALUES
  ('e6128400-0000-4000-8000-000000000050', 'e6128400-0000-4000-8000-000000000010',
   'e6128400-0000-4000-8000-000000000041', 'Passenger M84', 'ACTIVE', 'e6128400-0000-4000-8000-000000000002')
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES
  ('e6128400-0000-4000-8000-000000000050', 'e6128400-0000-4000-8000-000000000040')
ON CONFLICT DO NOTHING;

INSERT INTO public.payments (id, passage_id, amount_cents, payment_method, status, payer_name_snapshot, registered_by) VALUES
  ('e6128400-0000-4000-8000-000000000020', 'e6128400-0000-4000-8000-000000000050', 10000, 'PIX', 'ACTIVE', 'Payer A', 'e6128400-0000-4000-8000-000000000002'),
  ('e6128400-0000-4000-8000-000000000021', 'e6128400-0000-4000-8000-000000000050', 10000, 'PIX', 'ACTIVE', 'Payer B', 'e6128400-0000-4000-8000-000000000002')
ON CONFLICT (id) DO NOTHING;

DO $fixture$
BEGIN
  IF (SELECT count(*) FROM public.payments p JOIN public.passages g ON g.id=p.passage_id
      JOIN public.passage_passengers pp ON pp.passage_id=g.id
      JOIN public.event_passengers ep ON ep.id=pp.event_passenger_id
      JOIN public.passenger_days pd ON pd.event_passenger_id=ep.id
      WHERE g.id='e6128400-0000-4000-8000-000000000050' AND p.status='ACTIVE') <> 2 THEN
    RAISE EXCEPTION 'M84_FIXTURE_DOMAIN_GRAPH';
  END IF;
END;
$fixture$;
COMMIT;
