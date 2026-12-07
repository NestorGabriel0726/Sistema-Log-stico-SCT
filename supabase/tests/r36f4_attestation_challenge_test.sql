-- I8 transactional attestation challenge store (pgTAP).
-- Never call set_config('role',…) / SET LOCAL ROLE in the outer test session
-- around pgTAP wrappers: fixture has no pgTAP in search_path → 42883 ok(boolean, text).
-- Assume the restricted role only inside DO blocks so role reverts before ok()/lives_ok finishes.
BEGIN;
SELECT plan(12);

SELECT ok(EXISTS(SELECT 1 FROM pg_roles WHERE rolname='sct_attestation_fixture' AND NOT rolcanlogin AND NOT rolsuper AND NOT rolbypassrls AND NOT rolinherit),'attestation fixture role restricted');
SELECT ok(NOT EXISTS(SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.member WHERE r.rolname='sct_attestation_fixture'),'fixture inherits no role');
SELECT ok(has_function_privilege('sct_attestation_fixture','sct_attestation_private.issue_challenge(text,text,text,uuid,text,text,text,bigint)','EXECUTE'),'fixture may issue');
SELECT ok(has_function_privilege('sct_attestation_fixture','sct_attestation_private.consume_challenge(text,text,timestamptz)','EXECUTE'),'fixture may consume');
SELECT ok(NOT has_table_privilege('sct_attestation_fixture','sct_attestation_private.challenges','SELECT'),'fixture no direct table select');
SELECT ok(NOT has_table_privilege('anon','sct_attestation_private.challenges','SELECT'),'anon no table select');

-- #7: assume fixture inside DO (role reverts at block end; pgTAP stays resolvable).
SELECT lives_ok($q$
DO $body$
BEGIN
  PERFORM set_config('role', 'sct_attestation_fixture', true);
  IF current_user IS DISTINCT FROM 'sct_attestation_fixture' THEN
    RAISE EXCEPTION 'fixture role not assumed';
  END IF;
  IF session_user = current_user THEN
    RAISE EXCEPTION 'session_user must remain elevated';
  END IF;
END
$body$;
$q$, 'assume fixture');

SELECT lives_ok($q$
DO $body$
BEGIN
  PERFORM set_config('role', 'sct_attestation_fixture', true);
  PERFORM sct_attestation_private.issue_challenge(
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    'acct-a','env-a','11111111-1111-4111-8111-111111111111'::uuid,'sess-a',
    '04'||repeat('ab',64),
    '{"accountId":"acct-a","environmentId":"env-a","installationId":"11111111-1111-4111-8111-111111111111","sessionId":"sess-a","publicKeyHex":"04'||repeat('ab',64)||'"}',
    60000);
END
$body$;
$q$, 'issue ok');

SELECT throws_ok($q$
DO $body$
BEGIN
  PERFORM set_config('role', 'sct_attestation_fixture', true);
  PERFORM sct_attestation_private.issue_challenge(
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    'acct-a','env-a','11111111-1111-4111-8111-111111111111'::uuid,'sess-a',
    '04'||repeat('ab',64),
    '{"accountId":"acct-a","environmentId":"env-a","installationId":"11111111-1111-4111-8111-111111111111","sessionId":"sess-a","publicKeyHex":"04'||repeat('ab',64)||'"}',
    60000);
END
$body$;
$q$, '42501', 'ATTESTATION_DENIED', 'collision denied');

SELECT lives_ok($q$
DO $body$
BEGIN
  PERFORM set_config('role', 'sct_attestation_fixture', true);
  PERFORM sct_attestation_private.consume_challenge(
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    '{"accountId":"acct-a","environmentId":"env-a","installationId":"11111111-1111-4111-8111-111111111111","sessionId":"sess-a","publicKeyHex":"04'||repeat('ab',64)||'"}',
    clock_timestamp());
END
$body$;
$q$, 'consume once');

SELECT throws_ok($q$
DO $body$
BEGIN
  PERFORM set_config('role', 'sct_attestation_fixture', true);
  PERFORM sct_attestation_private.consume_challenge(
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    '{"accountId":"acct-a","environmentId":"env-a","installationId":"11111111-1111-4111-8111-111111111111","sessionId":"sess-a","publicKeyHex":"04'||repeat('ab',64)||'"}',
    clock_timestamp());
END
$body$;
$q$, '42501', 'ATTESTATION_DENIED', 'replay denied');

SELECT throws_ok($q$
DO $body$
BEGIN
  PERFORM set_config('role', 'sct_attestation_fixture', true);
  PERFORM sct_attestation_private.consume_challenge(
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    '{"accountId":"acct-a","environmentId":"env-a","installationId":"11111111-1111-4111-8111-111111111111","sessionId":"sess-a","publicKeyHex":"04'||repeat('ab',64)||'"}',
    clock_timestamp());
END
$body$;
$q$, '42501', 'ATTESTATION_DENIED', 'unknown denied');

SELECT * FROM finish();
ROLLBACK;
