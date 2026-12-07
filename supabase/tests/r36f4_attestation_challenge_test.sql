-- I8 transactional attestation challenge store (pgTAP).
BEGIN;
SELECT plan(12);

SELECT ok(EXISTS(SELECT 1 FROM pg_roles WHERE rolname='sct_attestation_fixture' AND NOT rolcanlogin AND NOT rolsuper AND NOT rolbypassrls AND NOT rolinherit),'attestation fixture role restricted');
SELECT ok(NOT EXISTS(SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.member WHERE r.rolname='sct_attestation_fixture'),'fixture inherits no role');
SELECT ok(has_function_privilege('sct_attestation_fixture','sct_attestation_private.issue_challenge(text,text,text,uuid,text,text,text,bigint)','EXECUTE'),'fixture may issue');
SELECT ok(has_function_privilege('sct_attestation_fixture','sct_attestation_private.consume_challenge(text,text,timestamptz)','EXECUTE'),'fixture may consume');
SELECT ok(NOT has_table_privilege('sct_attestation_fixture','sct_attestation_private.challenges','SELECT'),'fixture no direct table select');
SELECT ok(NOT has_table_privilege('anon','sct_attestation_private.challenges','SELECT'),'anon no table select');

SELECT lives_ok($$SELECT set_config('role','sct_attestation_fixture',true)$$,'assume fixture');

SELECT lives_ok($$SELECT sct_attestation_private.issue_challenge(
  'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  'acct-a','env-a','11111111-1111-4111-8111-111111111111'::uuid,'sess-a',
  '04'||repeat('ab',64),
  '{"accountId":"acct-a","environmentId":"env-a","installationId":"11111111-1111-4111-8111-111111111111","sessionId":"sess-a","publicKeyHex":"04'||repeat('ab',64)||'"}',
  60000)$$,'issue ok');

SELECT throws_ok($$SELECT sct_attestation_private.issue_challenge(
  'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  'acct-a','env-a','11111111-1111-4111-8111-111111111111'::uuid,'sess-a',
  '04'||repeat('ab',64),
  '{"accountId":"acct-a","environmentId":"env-a","installationId":"11111111-1111-4111-8111-111111111111","sessionId":"sess-a","publicKeyHex":"04'||repeat('ab',64)||'"}',
  60000)$$,'42501','ATTESTATION_DENIED','collision denied');

SELECT lives_ok($$SELECT sct_attestation_private.consume_challenge(
  'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  '{"accountId":"acct-a","environmentId":"env-a","installationId":"11111111-1111-4111-8111-111111111111","sessionId":"sess-a","publicKeyHex":"04'||repeat('ab',64)||'"}',
  clock_timestamp())$$,'consume once');

SELECT throws_ok($$SELECT sct_attestation_private.consume_challenge(
  'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  '{"accountId":"acct-a","environmentId":"env-a","installationId":"11111111-1111-4111-8111-111111111111","sessionId":"sess-a","publicKeyHex":"04'||repeat('ab',64)||'"}',
  clock_timestamp())$$,'42501','ATTESTATION_DENIED','replay denied');

SELECT throws_ok($$SELECT sct_attestation_private.consume_challenge(
  'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
  '{"accountId":"acct-a","environmentId":"env-a","installationId":"11111111-1111-4111-8111-111111111111","sessionId":"sess-a","publicKeyHex":"04'||repeat('ab',64)||'"}',
  clock_timestamp())$$,'42501','ATTESTATION_DENIED','unknown denied');

SELECT * FROM finish();
ROLLBACK;
