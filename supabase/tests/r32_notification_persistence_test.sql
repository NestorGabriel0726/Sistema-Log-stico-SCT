-- Real fixtures and production predicates; transaction rolls back.
BEGIN;
SELECT plan(24);
-- Dedicated IDs for this suite, on the disposable runner only.
INSERT INTO auth.users (id,email) VALUES
 ('e3200000-0000-4000-8000-000000000001','admin320@example.test'),
 ('e3200000-0000-4000-8000-000000000002','helper320@example.test');
INSERT INTO public.profiles(id,email,full_name)
 SELECT id,email,email FROM auth.users WHERE email IN ('admin320@example.test','helper320@example.test')
 ON CONFLICT (id) DO NOTHING;
INSERT INTO public.congregations(id,name,city,state) VALUES
 ('e3200000-0000-4000-8000-000000000003','E203','Salvador','BA');
INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES
 ('e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000001','ADMIN','ACTIVE'),
 ('e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000002','MEMBER','ACTIVE');
INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,minimum_paying_age,status,created_by)
 VALUES ('e3200000-0000-4000-8000-000000000004','e3200000-0000-4000-8000-000000000003','E203',
 'REGIONAL_CONVENTION','2027-07-10','2027-07-11',10000,6,'OPEN','e3200000-0000-4000-8000-000000000001');
INSERT INTO public.event_days(id,event_id,event_date,label,sequence_order) VALUES
 ('e3200000-0000-4000-8000-000000000005','e3200000-0000-4000-8000-000000000004','2027-07-10','D1',1),
 ('e3200000-0000-4000-8000-000000000006','e3200000-0000-4000-8000-000000000004','2027-07-11','D2',2);
INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
 VALUES ('e3200000-0000-4000-8000-000000000007','e3200000-0000-4000-8000-000000000004','Bus','BUS',40,40,'ACTIVE');
INSERT INTO public.access_assignments(id,congregation_id,user_id,role,scope_kind,created_by)
 VALUES ('e3200000-0000-4000-8000-000000000008','e3200000-0000-4000-8000-000000000003',
 'e3200000-0000-4000-8000-000000000002','COORDINATOR_HELPER','SPECIFIC_EVENT','e3200000-0000-4000-8000-000000000001');
INSERT INTO public.access_assignment_events(assignment_id,event_id) VALUES
 ('e3200000-0000-4000-8000-000000000008','e3200000-0000-4000-8000-000000000004');
INSERT INTO public.access_assignment_permissions(assignment_id,permission,is_granted) VALUES
 ('e3200000-0000-4000-8000-000000000008','register_passages',true);


INSERT INTO auth.users(id,email) VALUES ('e3200000-0000-4000-8000-000000000009','r32-0@example.test'),('e3200000-0000-4000-8000-000000000010','r32-1@example.test'),('e3200000-0000-4000-8000-000000000011','r32-2@example.test'),('e3200000-0000-4000-8000-000000000012','r32-3@example.test');
INSERT INTO public.profiles(id,email,full_name)
 SELECT id,email,email FROM auth.users WHERE id IN ('e3200000-0000-4000-8000-000000000009','e3200000-0000-4000-8000-000000000010','e3200000-0000-4000-8000-000000000011','e3200000-0000-4000-8000-000000000012') ON CONFLICT(id) DO NOTHING;
INSERT INTO public.congregations(id,name,city,state) VALUES ('e3200000-0000-4000-8000-000000000013','R32 other','Salvador','BA');
INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES
 ('e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000009','MEMBER','ACTIVE'),('e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000010','MEMBER','ACTIVE'),('e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000011','MEMBER','ACTIVE'),('e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000012','MEMBER','ACTIVE'),
 ('e3200000-0000-4000-8000-000000000013','e3200000-0000-4000-8000-000000000009','MEMBER','ACTIVE');
INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,minimum_paying_age,status,created_by)
 VALUES ('e3200000-0000-4000-8000-000000000014','e3200000-0000-4000-8000-000000000013','R32 other','REGIONAL_CONVENTION','2027-07-10','2027-07-11',10000,6,'OPEN','e3200000-0000-4000-8000-000000000001');
INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
 VALUES ('e3200000-0000-4000-8000-000000000015','e3200000-0000-4000-8000-000000000004','R32 other bus','BUS',40,40,'ACTIVE');
INSERT INTO public.event_staff(event_id,user_id,role) VALUES
 ('e3200000-0000-4000-8000-000000000004','e3200000-0000-4000-8000-000000000009','COORDINATOR_HELPER'),('e3200000-0000-4000-8000-000000000004','e3200000-0000-4000-8000-000000000010','COORDINATOR');
INSERT INTO public.access_assignments(id,congregation_id,user_id,role,scope_kind,created_by,revoked_at) VALUES
 ('e3200000-0000-4000-8000-000000000016','e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000011','BUS_CAPTAIN','SPECIFIC_EVENT','e3200000-0000-4000-8000-000000000001',NULL),
 ('e3200000-0000-4000-8000-000000000017','e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000010','COORDINATOR','ALL_EVENTS','e3200000-0000-4000-8000-000000000001',now()),
 ('e3200000-0000-4000-8000-000000000018','e3200000-0000-4000-8000-000000000013','e3200000-0000-4000-8000-000000000009','COORDINATOR_HELPER','ALL_EVENTS','e3200000-0000-4000-8000-000000000001',NULL);
INSERT INTO public.access_assignment_events(assignment_id,event_id) VALUES ('e3200000-0000-4000-8000-000000000016','e3200000-0000-4000-8000-000000000004');
INSERT INTO public.access_assignment_vehicles(assignment_id,vehicle_id) VALUES ('e3200000-0000-4000-8000-000000000016','e3200000-0000-4000-8000-000000000007');

SET LOCAL request.jwt.claim.sub='e3200000-0000-4000-8000-000000000002';
SET LOCAL request.jwt.claims='{"sub":"e3200000-0000-4000-8000-000000000002","role":"authenticated"}';

SELECT ok(sct_notification_private.eligible('e3200000-0000-4000-8000-000000000009','e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000004','FINANCE','{}'), 'legacy helper eligible even when actor has canonical assignment');
SELECT ok(NOT sct_notification_private.eligible('e3200000-0000-4000-8000-000000000010','e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000004','EVENT','{}'), 'revoked recipient cannot recover legacy');
SET LOCAL request.jwt.claim.sub='e3200000-0000-4000-8000-000000000001';
SET LOCAL request.jwt.claims='{"sub":"e3200000-0000-4000-8000-000000000001","role":"authenticated"}';

SELECT ok(NOT sct_notification_private.eligible('e3200000-0000-4000-8000-000000000010','e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000004','EVENT','{}'), 'actor with no assignment cannot reactivate revoked legacy');
SELECT ok(sct_notification_private.eligible('e3200000-0000-4000-8000-000000000009','e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000004','EVENT','{}'), 'assignment in another environment does not block local legacy');
SELECT ok(sct_notification_private.eligible('e3200000-0000-4000-8000-000000000011','e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000004','VEHICLE',ARRAY['e3200000-0000-4000-8000-000000000007'::uuid]), 'captain explicit vehicle');
SELECT ok(NOT sct_notification_private.eligible('e3200000-0000-4000-8000-000000000011','e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000004','VEHICLE',ARRAY['e3200000-0000-4000-8000-000000000015'::uuid]), 'captain not assigned other vehicle');
SELECT ok(NOT sct_notification_private.eligible('e3200000-0000-4000-8000-000000000011','e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000004','FINANCE','{}'), 'captain cannot receive finance');
SELECT ok(NOT sct_notification_private.eligible('e3200000-0000-4000-8000-000000000012','e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000004','EVENT','{}'), 'read only member excluded');
SELECT ok(NOT sct_notification_private.eligible('e3200000-0000-4000-8000-000000000002','e3200000-0000-4000-8000-000000000013','e3200000-0000-4000-8000-000000000004','EVENT','{}'), 'mismatched congregation excluded');
UPDATE public.events SET theme='R32 committed candidate' WHERE id='e3200000-0000-4000-8000-000000000004';
SELECT is((SELECT count(*) FROM public.notifications WHERE event_id='e3200000-0000-4000-8000-000000000004' AND type='EVENT_UPDATED'), 4::bigint, 'server trigger generates four eligible recipients');
SELECT is((SELECT array_agg(recipient_user_id ORDER BY recipient_user_id) FROM public.notifications WHERE event_id='e3200000-0000-4000-8000-000000000004' AND type='EVENT_UPDATED'), ARRAY['e3200000-0000-4000-8000-000000000001'::uuid,'e3200000-0000-4000-8000-000000000002'::uuid,'e3200000-0000-4000-8000-000000000009'::uuid,'e3200000-0000-4000-8000-000000000011'::uuid], 'exact recipient set');
UPDATE public.events SET theme='R32 same transaction' WHERE id='e3200000-0000-4000-8000-000000000004';
SELECT is((SELECT count(*) FROM public.notifications WHERE event_id='e3200000-0000-4000-8000-000000000004' AND type='EVENT_UPDATED'), 4::bigint, 'coalesces event edits in same transaction');
DO $$ BEGIN PERFORM sct_notification_private.emit('e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000004','FINANCIAL_STATUS_CHANGED','FINANCE','{}','r32:finance'); END $$;
DO $$ BEGIN PERFORM sct_notification_private.emit('e3200000-0000-4000-8000-000000000003','e3200000-0000-4000-8000-000000000004','FINANCIAL_STATUS_CHANGED','FINANCE','{}','r32:finance'); END $$;
SELECT is((SELECT count(*) FROM public.notifications WHERE occurrence_key='r32:finance'), 3::bigint, 'idempotent finance recipient set');
SELECT ok(NOT EXISTS(SELECT 1 FROM public.notifications WHERE occurrence_key='r32:finance' AND recipient_user_id NOT IN ('e3200000-0000-4000-8000-000000000001','e3200000-0000-4000-8000-000000000002','e3200000-0000-4000-8000-000000000009')), 'finance private');
SELECT ok(NOT has_table_privilege('authenticated','public.notifications','INSERT') AND NOT has_table_privilege('authenticated','public.notifications','UPDATE') AND NOT has_table_privilege('authenticated','public.notifications','DELETE'), 'client cannot mutate notification table');
SELECT ok(NOT has_function_privilege('authenticated','sct_notification_private.eligible(uuid,uuid,uuid,text,uuid[])','EXECUTE') AND NOT has_function_privilege('authenticated','sct_notification_private.emit(uuid,uuid,text,text,uuid[],text,uuid)','EXECUTE'), 'client cannot call internal functions');
SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='e3200000-0000-4000-8000-000000000002';
SET LOCAL request.jwt.claims='{"sub":"e3200000-0000-4000-8000-000000000002","role":"authenticated"}';

SELECT is((SELECT count(*) FROM public.notifications WHERE congregation_id='e3200000-0000-4000-8000-000000000003'), 2::bigint, 'recipient RLS only own notices');
SELECT is(public.mark_notification_read('e3200000-0000-4000-8000-000000000013',(SELECT id FROM public.notifications WHERE occurrence_key='r32:finance')), false, 'wrong environment cannot mark');
SELECT is(public.mark_notification_read('e3200000-0000-4000-8000-000000000003',(SELECT id FROM public.notifications WHERE occurrence_key='r32:finance')), true, 'own mark read succeeds');
SELECT is(public.mark_all_notifications_read('e3200000-0000-4000-8000-000000000003',statement_timestamp()), 1, 'bulk mark only unread current environment');
SELECT is(public.mark_all_notifications_read('e3200000-0000-4000-8000-000000000003',statement_timestamp()), 0, 'bulk repeat idempotent');
RESET ROLE;
SET LOCAL request.jwt.claim.sub='e3200000-0000-4000-8000-000000000001';
SET LOCAL request.jwt.claims='{"sub":"e3200000-0000-4000-8000-000000000001","role":"authenticated"}';

UPDATE public.access_assignments SET revoked_at=now() WHERE id='e3200000-0000-4000-8000-000000000008';
SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='e3200000-0000-4000-8000-000000000002';
SET LOCAL request.jwt.claims='{"sub":"e3200000-0000-4000-8000-000000000002","role":"authenticated"}';

SELECT is((SELECT count(*) FROM public.notifications WHERE event_id='e3200000-0000-4000-8000-000000000004'), 0::bigint, 'revocation hides historical event notices');
SELECT is((SELECT count(*) FROM public.notifications WHERE audience='ACCESS' AND type='ACCESS_REVOKED'), 1::bigint, 'affected active user gets generic revocation notice');
RESET ROLE;
SET LOCAL request.jwt.claim.sub='e3200000-0000-4000-8000-000000000001';
SET LOCAL request.jwt.claims='{"sub":"e3200000-0000-4000-8000-000000000001","role":"authenticated"}';
UPDATE public.congregation_members SET status='INACTIVE' WHERE congregation_id='e3200000-0000-4000-8000-000000000003' AND user_id='e3200000-0000-4000-8000-000000000002';
SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='e3200000-0000-4000-8000-000000000002';
SET LOCAL request.jwt.claims='{"sub":"e3200000-0000-4000-8000-000000000002","role":"authenticated"}';
SELECT is((SELECT count(*) FROM public.notifications WHERE congregation_id='e3200000-0000-4000-8000-000000000003'), 0::bigint, 'inactive member cannot read access notices');
RESET ROLE;
SELECT * FROM finish();
ROLLBACK;
