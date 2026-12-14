-- Disposable SQL proof. Synthetic inconsistency only; no hosted data or HTTP.
\set ON_ERROR_STOP on
\pset tuples_only on
\pset format unaligned
BEGIN;
SET LOCAL statement_timeout='8s';
DO $guard$
BEGIN
 IF current_user <> 'supabase_admin' OR current_database() <> 'postgres'
 OR inet_server_addr() IS NOT NULL
 OR (SELECT count(*) FROM supabase_migrations.schema_migrations) <> 83
 OR (SELECT max(version) FROM supabase_migrations.schema_migrations) <> '20261213005021'
 OR to_regnamespace('sct_session_private') IS NOT NULL
 OR encode(sha256(convert_to(pg_get_functiondef('public.get_my_pending_invitations()'::regprocedure),'UTF8')),'hex')
 <> '7ead6a8d8c47b39e25dd113dc8e4c8b2edc4d38a3487827bddf51f563bde3583'
 THEN RAISE EXCEPTION 'R612_PENDING_INVITE_CONTEXT_DRIFT'; END IF;
END;
$guard$;
SELECT encode(sha256(convert_to(to_jsonb(p)::text,'UTF8')),'hex') AS before_fp
FROM pg_proc p WHERE p.oid='public.get_my_pending_invitations()'::regprocedure \gset
CREATE TEMP TABLE r612_pending_before ON COMMIT DROP AS
SELECT to_jsonb(p)-'prosrc' AS metadata FROM pg_proc p
WHERE p.oid='public.get_my_pending_invitations()'::regprocedure;

INSERT INTO auth.users(id,email,aud,role,encrypted_password,email_confirmed_at,created_at,updated_at)
VALUES ('e612ff00-0000-4000-8000-000000000001','r612.pending.admin@example.test','authenticated','authenticated','',now(),now(),now()),
       ('e612ff00-0000-4000-8000-000000000002','r612.pending.other@example.test','authenticated','authenticated','',now(),now(),now()),
       ('e612ff00-0000-4000-8000-000000000003','r612.pending.guest@example.test','authenticated','authenticated','',now(),now(),now());
INSERT INTO public.profiles(id,email,full_name)
VALUES ('e612ff00-0000-4000-8000-000000000001','r612.pending.admin@example.test','Synthetic admin'),
       ('e612ff00-0000-4000-8000-000000000002','r612.pending.other@example.test','Synthetic other'),
       ('e612ff00-0000-4000-8000-000000000003','r612.pending.guest@example.test','Synthetic guest')
ON CONFLICT(id) DO NOTHING;
INSERT INTO public.congregations(id,name,code,city,state)
VALUES ('e612ff00-0000-4000-8000-000000000004','Synthetic identity proof','R612-PENDING','Salvador','BA');
INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
VALUES ('e612ff00-0000-4000-8000-000000000004','e612ff00-0000-4000-8000-000000000001','ADMIN','ACTIVE');
SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='e612ff00-0000-4000-8000-000000000001';
SET LOCAL request.jwt.claims='{"sub":"e612ff00-0000-4000-8000-000000000001","role":"authenticated"}';
DO $create$
BEGIN
 PERFORM public.create_environment_invitation('r612.pending.guest@example.test','e612ff00-0000-4000-8000-000000000004',7,NULL);
END;
$create$;
RESET ROLE;

-- Model an inconsistent legacy profile, using the established phase2 fixture
-- technique. This is not evidence of a reachable client-side email mutation.
ALTER TABLE public.profiles DISABLE TRIGGER trg_prevent_profile_email_impersonation;
UPDATE public.profiles SET email='r612.pending.guest@example.test'
WHERE id='e612ff00-0000-4000-8000-000000000002';
ALTER TABLE public.profiles ENABLE TRIGGER trg_prevent_profile_email_impersonation;

SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='e612ff00-0000-4000-8000-000000000002';
SET LOCAL request.jwt.claims='{"sub":"e612ff00-0000-4000-8000-000000000002","role":"authenticated"}';
DO $baseline$
DECLARE direct_count integer; rpc_count integer;
BEGIN
 SELECT count(*) INTO direct_count FROM public.invitations
 WHERE congregation_id='e612ff00-0000-4000-8000-000000000004';
 SELECT count(*) INTO rpc_count FROM public.get_my_pending_invitations()
 WHERE congregation_id='e612ff00-0000-4000-8000-000000000004';
 IF direct_count<>0 OR public.current_auth_email() IS DISTINCT FROM 'r612.pending.other@example.test'
 THEN RAISE EXCEPTION 'R612_PENDING_INVITE_BASELINE_IDENTITY_DRIFT'; END IF;
 IF rpc_count<>1 THEN RAISE EXCEPTION 'R612_PENDING_INVITE_HYPOTHESIS_NOT_REPRODUCED'; END IF;
 RAISE NOTICE 'R612_PENDING_INVITE_HISTORICAL synthetic_profile_mismatch=true direct_rls=0 rpc=1';
END;
$baseline$;
RESET ROLE;

-- Patch only the historical identity lookup; preserve result shape and all
-- other predicates. Guard exact installed source and metadata.
DO $candidate$
DECLARE original text; patched text;
 old_block constant text := $old$    SELECT lower(trim(p.email)) INTO v_user_email
    FROM public.profiles p
    WHERE p.id = auth.uid();

    IF v_user_email IS NULL OR v_user_email = '' THEN
        SELECT lower(trim(u.email)) INTO v_user_email
        FROM auth.users u
        WHERE u.id = auth.uid();
    END IF;$old$;
BEGIN
 SELECT pg_get_functiondef('public.get_my_pending_invitations()'::regprocedure) INTO original;
 IF (length(original)-length(replace(original,old_block,'')))<>length(old_block)
 THEN RAISE EXCEPTION 'R612_PENDING_INVITE_SOURCE_DRIFT'; END IF;
 patched:=replace(original,old_block,'    v_user_email := public.current_auth_email();');
 EXECUTE patched;
 IF EXISTS (SELECT 1 FROM pg_proc p CROSS JOIN pg_temp.r612_pending_before b
 WHERE p.oid='public.get_my_pending_invitations()'::regprocedure
 AND (to_jsonb(p)-'prosrc') IS DISTINCT FROM b.metadata)
 THEN RAISE EXCEPTION 'R612_PENDING_INVITE_METADATA_DRIFT'; END IF;
 RAISE NOTICE 'R612_PENDING_INVITE_CANDIDATE source_only=true metadata_unchanged=true';
END;
$candidate$;
SET LOCAL ROLE authenticated;
DO $negative$
BEGIN
 IF EXISTS (SELECT 1 FROM public.get_my_pending_invitations()
 WHERE congregation_id='e612ff00-0000-4000-8000-000000000004')
 THEN RAISE EXCEPTION 'R612_PENDING_INVITE_CANDIDATE_LEAK'; END IF;
 RAISE NOTICE 'R612_PENDING_INVITE_CANDIDATE other_account=denied';
END;
$negative$;
SET LOCAL request.jwt.claim.sub='e612ff00-0000-4000-8000-000000000003';
SET LOCAL request.jwt.claims='{"sub":"e612ff00-0000-4000-8000-000000000003","role":"authenticated"}';
DO $positive$
BEGIN
 IF (SELECT count(*) FROM public.get_my_pending_invitations()
 WHERE congregation_id='e612ff00-0000-4000-8000-000000000004'
 AND email='r612.pending.guest@example.test')<>1
 THEN RAISE EXCEPTION 'R612_PENDING_INVITE_CANDIDATE_OWNER_DENIED'; END IF;
 RAISE NOTICE 'R612_PENDING_INVITE_CANDIDATE intended_account=allowed';
END;
$positive$;
RESET ROLE;
ROLLBACK;
SELECT encode(sha256(convert_to(to_jsonb(p)::text,'UTF8')),'hex')=:'before_fp' AS exact_rollback
FROM pg_proc p WHERE p.oid='public.get_my_pending_invitations()'::regprocedure \gset
\if :exact_rollback
SELECT 'PASS: R612 pending invitation identity candidate exact rollback';
\else
DO $$ BEGIN RAISE EXCEPTION 'R612_PENDING_INVITE_ROLLBACK_DRIFT'; END $$;
\endif
