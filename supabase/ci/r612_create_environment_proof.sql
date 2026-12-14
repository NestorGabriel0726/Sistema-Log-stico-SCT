-- R6.12 real create_sct_environment SQL proof, guarded disposable CI.
-- No fixture, migration or ACL may persist. No synthetic pass() assertions.
BEGIN;
SET LOCAL statement_timeout='8s';
INSERT INTO auth.users(id,email) VALUES
 ('e6121000-0000-4000-8000-000000000001','r612-create-env-a@example.test'),
 ('e6121000-0000-4000-8000-000000000002','r612-create-env-b@example.test');
SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='';
SET LOCAL request.jwt.claims='{}';
DO $proof$
BEGIN
 BEGIN
  PERFORM public.create_sct_environment('R612 unauthorized','Salvador','BA',NULL,'BR');
  RAISE EXCEPTION 'R612_MISSING_AUTH_ACCEPTED';
 EXCEPTION WHEN SQLSTATE 'P0001' THEN
  IF SQLERRM <> 'PERMISSION_DENIED' THEN RAISE; END IF;
 END;
END;
$proof$;
SET LOCAL request.jwt.claim.sub='e6121000-0000-4000-8000-000000000001';
SET LOCAL request.jwt.claims='{"sub":"e6121000-0000-4000-8000-000000000001","role":"authenticated"}';
DO $proof$
DECLARE result jsonb;
BEGIN
 BEGIN
  PERFORM public.create_sct_environment(' ','Salvador','BA',NULL,'BR');
  RAISE EXCEPTION 'R612_INVALID_NAME_ACCEPTED';
 EXCEPTION WHEN SQLSTATE 'P0001' THEN
  IF SQLERRM <> 'INVALID_ENVIRONMENT_NAME' THEN RAISE; END IF;
 END;
 result:=public.create_sct_environment(' R612 Real Environment ',' Salvador ','ba',NULL,'br');
 IF result->>'success' IS DISTINCT FROM 'true' OR result->>'member_role' IS DISTINCT FROM 'ADMIN'
 OR result->>'status' IS DISTINCT FROM 'ACTIVE' OR result->>'name' IS DISTINCT FROM 'R612 Real Environment'
 THEN RAISE EXCEPTION 'R612_CREATE_RETURN_INVALID'; END IF;
 BEGIN
  PERFORM public.create_sct_environment('R612 forbidden second','Salvador','BA',NULL,'BR');
  RAISE EXCEPTION 'R612_SECOND_ENV_ACCEPTED';
 EXCEPTION WHEN SQLSTATE 'P0001' THEN
  IF SQLERRM <> 'ENVIRONMENT_ALREADY_ASSOCIATED' THEN RAISE; END IF;
 END;
END;
$proof$;
RESET ROLE;
DO $proof$
BEGIN
 IF (SELECT count(*) FROM public.congregation_members m JOIN public.congregations c ON c.id=m.congregation_id
 WHERE m.user_id='e6121000-0000-4000-8000-000000000001' AND m.role='ADMIN' AND m.status='ACTIVE'
 AND c.name='R612 Real Environment' AND c.city='Salvador' AND c.state='BA' AND c.country_code='BR')<>1
 OR (SELECT count(*) FROM public.congregation_members WHERE user_id='e6121000-0000-4000-8000-000000000001')<>1
 OR (SELECT count(*) FROM public.audit_logs WHERE actor_user_id='e6121000-0000-4000-8000-000000000001' AND action='CREATE_SCT_ENVIRONMENT')<>1
 OR EXISTS(SELECT 1 FROM public.congregations WHERE name IN ('R612 unauthorized','R612 forbidden second'))
 THEN RAISE EXCEPTION 'R612_CREATE_GRAPH_INVALID'; END IF;
END;
$proof$;
SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='e6121000-0000-4000-8000-000000000002';
SET LOCAL request.jwt.claims='{"sub":"e6121000-0000-4000-8000-000000000002","role":"authenticated"}';
DO $proof$
BEGIN
 IF EXISTS(SELECT 1 FROM public.congregations WHERE name='R612 Real Environment')
 THEN RAISE EXCEPTION 'R612_CREATE_FOREIGN_VISIBLE'; END IF;
 BEGIN
  PERFORM public.create_sct_environment('R612 rollback environment','Salvador','BA',NULL,'BR');
  RAISE EXCEPTION 'R612_FORCE_ROLLBACK';
 EXCEPTION WHEN SQLSTATE 'P0001' THEN
  IF SQLERRM <> 'R612_FORCE_ROLLBACK' THEN RAISE; END IF;
 END;
END;
$proof$;
RESET ROLE;
DO $proof$
BEGIN
 IF EXISTS(SELECT 1 FROM public.congregations WHERE name='R612 rollback environment')
 OR EXISTS(SELECT 1 FROM public.congregation_members WHERE user_id='e6121000-0000-4000-8000-000000000002')
 OR EXISTS(SELECT 1 FROM public.audit_logs WHERE actor_user_id='e6121000-0000-4000-8000-000000000002' AND action='CREATE_SCT_ENVIRONMENT')
 THEN RAISE EXCEPTION 'R612_CREATE_PARTIAL_ROLLBACK'; END IF;
 RAISE NOTICE 'PASS: R612_CREATE_ENV auth validation normalized owner duplicate denial foreign isolation atomic rollback';
END;
$proof$;
ROLLBACK;
DO $proof$
BEGIN
 IF EXISTS(SELECT 1 FROM auth.users WHERE id IN ('e6121000-0000-4000-8000-000000000001','e6121000-0000-4000-8000-000000000002'))
 OR EXISTS(SELECT 1 FROM public.congregations WHERE name IN ('R612 Real Environment','R612 rollback environment'))
 THEN RAISE EXCEPTION 'R612_CREATE_FIXTURE_LEAK'; END IF;
 RAISE NOTICE 'PASS: R612_CREATE_ENV fixture rollback';
END;
$proof$;
