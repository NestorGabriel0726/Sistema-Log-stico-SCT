-- Dedicated IDs for this suite, on the disposable runner only.
INSERT INTO auth.users (id,email) VALUES
 ('e2010000-0000-4000-8000-000000000001','admin201@example.test'),
 ('e2010000-0000-4000-8000-000000000002','helper201@example.test');
INSERT INTO public.profiles(id,email,full_name)
 SELECT id,email,email FROM auth.users WHERE email IN ('admin201@example.test','helper201@example.test')
 ON CONFLICT (id) DO NOTHING;
INSERT INTO public.congregations(id,name,city,state) VALUES
 ('e2010000-0000-4000-8000-000000000003','E201','Salvador','BA');
INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES
 ('e2010000-0000-4000-8000-000000000003','e2010000-0000-4000-8000-000000000001','ADMIN','ACTIVE'),
 ('e2010000-0000-4000-8000-000000000003','e2010000-0000-4000-8000-000000000002','MEMBER','ACTIVE');
INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,minimum_paying_age,status,created_by)
 VALUES ('e2010000-0000-4000-8000-000000000004','e2010000-0000-4000-8000-000000000003','E201',
 'REGIONAL_CONVENTION','2027-07-10','2027-07-11',10000,6,'OPEN','e2010000-0000-4000-8000-000000000001');
INSERT INTO public.event_days(id,event_id,event_date,label,sequence_order) VALUES
 ('e2010000-0000-4000-8000-000000000005','e2010000-0000-4000-8000-000000000004','2027-07-10','D1',1),
 ('e2010000-0000-4000-8000-000000000006','e2010000-0000-4000-8000-000000000004','2027-07-11','D2',2);
INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
 VALUES ('e2010000-0000-4000-8000-000000000007','e2010000-0000-4000-8000-000000000004','Bus','BUS',40,40,'ACTIVE');
INSERT INTO public.access_assignments(id,congregation_id,user_id,role,scope_kind,created_by)
 VALUES ('e2010000-0000-4000-8000-000000000008','e2010000-0000-4000-8000-000000000003',
 'e2010000-0000-4000-8000-000000000002','COORDINATOR_HELPER','SPECIFIC_EVENT','e2010000-0000-4000-8000-000000000001');
INSERT INTO public.access_assignment_events(assignment_id,event_id) VALUES
 ('e2010000-0000-4000-8000-000000000008','e2010000-0000-4000-8000-000000000004');
INSERT INTO public.access_assignment_permissions(assignment_id,permission,is_granted) VALUES
 ('e2010000-0000-4000-8000-000000000008','register_passages',true);
