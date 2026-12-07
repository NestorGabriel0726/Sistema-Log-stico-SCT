// I8 live integration: TransactionalAttestationChallengeStore ↔ disposable Postgres.
// Requires local supabase DB on 127.0.0.1:54322 (CI Database Validation).
// Exercises the Node X.509 verifier against real local psql. Deno's X509Certificate.raw is not implemented in the tested runtime.

import { Buffer } from 'node:buffer';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { createHash } from 'node:crypto';
import { TransactionalAttestationChallengeStore } from '../../functions/fid-proof/attestation_challenge_store_tx.mjs';
import {
  bindingKeyFrom,
  CHALLENGE_STORE_PERSISTENCE,
} from '../../functions/fid-proof/attestation_challenge_store.mjs';
import { verifyAndroidKeyAttestationAsync } from '../../functions/fid-proof/attestation.mjs';
import { createExperimentalAttestationFixture } from '../../functions/fid-proof/attestation_fixture.mjs';

const execFileAsync = promisify(execFile);
const fixtureRole = 'sct_attestation_fixture';

async function psql(sql, { role = null, rollback = false } = {}) {
  if (role !== null && role !== fixtureRole) throw new Error('unexpected fixture role');
  const wrapped = "BEGIN; SET LOCAL statement_timeout='8s'; " +
    (role ? 'SET LOCAL ROLE ' + fixtureRole + '; ' : '') +
    sql + (rollback ? '; ROLLBACK;' : '; COMMIT;');
  try {
    const result = await execFileAsync('psql', [
      '-X','-w','-q','-t','-A','-v','ON_ERROR_STOP=1','-v','VERBOSITY=verbose',
      '-h','127.0.0.1','-p','54322','-U','postgres','-d','postgres','-c',wrapped,
    ], {
      env: {PATH: process.env.PATH, LC_ALL: 'C', PGPASSWORD: 'postgres', PGCONNECT_TIMEOUT: '3'},
      encoding: 'utf8', timeout: 15000, maxBuffer: 1024*1024,
    });
    return result.stdout.trim();
  } catch (e) {
    // Only the explicit generic denial from our SQL contract counts. Connection,
    // timeout, syntax, missing-function and arbitrary ACL failures are NOT proof.
    if ([1, 3].includes(e.code) && !e.killed && !e.signal &&
        /^ERROR:\s+42501:\s+ATTESTATION_DENIED\s*$/m.test(String(e.stderr))) {
      const denial = new Error('ATTESTATION_DENIED');
      denial.sqlstate = '42501';
      throw denial;
    }
    throw new Error('unexpected psql fixture failure', {cause: e});
  }
}

function pgQuery() {
  const query = async sql => {
    query.calls++;
    try { return await psql(sql, {role: fixtureRole}); }
    catch (e) { if (e.sqlstate === '42501') query.denials++; throw e; }
  };
  query.calls = 0;
  query.denials = 0;
  return query;
}

async function assertSqlDenial(query, action) {
  const previous = query.denials;
  await assert.rejects(action, e => e.code === 'ATTESTATION_DENIED');
  assert.equal(query.denials, previous + 1, 'must observe actual SQLSTATE 42501 / ATTESTATION_DENIED');
}

// Privileged read-only verification is restricted to the disposable test harness.
// The adapter itself always uses the restricted role.
async function challengeState(hex) {
  assert.match(hex, /^[0-9a-f]{64}$/);
  return await psql("SELECT CASE WHEN consumed_at IS NOT NULL THEN 'consumed' WHEN expires_at <= clock_timestamp() THEN 'expired' ELSE 'available' END FROM sct_attestation_private.challenges WHERE challenge_hex = '" + hex + "'");
}

function binding(overrides = {}) {
  return {
    accountId: 'acct-live-a',
    environmentId: 'env-live-a',
    installationId: '11111111-1111-4111-8111-111111111111',
    sessionId: 'sess-live-a',
    publicKeyHex: '04' + 'ab'.repeat(64),
    ...overrides,
  };
}

test('I8 live: issue/consume via TransactionalAttestationChallengeStore on Postgres', async () => {
  const query = pgQuery();
  const store = new TransactionalAttestationChallengeStore({query, asyncQuery: true});
  if (store.persistenceClass !== CHALLENGE_STORE_PERSISTENCE.TRANSACTIONAL) {
    throw new Error('persistenceClass');
  }
  const b = binding();
  const challenge = crypto.getRandomValues(new Uint8Array(32));
  const issued = await store.issueAsync({ challenge, binding: b, ttlMs: 60_000 });
  if (!issued.expiresAt || !(issued.expiresAt instanceof Date)) throw new Error('expiresAt');
  // Server clock: expires_at must be in the future relative to wall clock.
  if (issued.expiresAt.getTime() <= Date.now() - 5_000) throw new Error('server clock skew');

  const consumed = await store.consumeAsync(issued.challengeHex, b);
  if (Buffer.from(consumed.challenge).toString('hex') !== issued.challengeHex) {
    throw new Error('consume mismatch');
  }

  assert.equal(await challengeState(issued.challengeHex), 'consumed');
  await assertSqlDenial(query, () => store.consumeAsync(issued.challengeHex, b));
  assert.equal(await challengeState(issued.challengeHex), 'consumed');

  // A mismatched binding must not burn the rightful holder's challenge.
  const rightful = binding({ environmentId: 'env-live-b', sessionId: 'sess-live-b' });
  const other = await store.issueAsync({
    challenge: crypto.getRandomValues(new Uint8Array(32)),
    binding: rightful,
    ttlMs: 60_000,
  });
  await assertSqlDenial(query, () => store.consumeAsync(other.challengeHex, b));
  assert.equal(await challengeState(other.challengeHex), 'available');
  await store.consumeAsync(other.challengeHex, rightful);
  assert.equal(await challengeState(other.challengeHex), 'consumed');

  console.log('PASS: R3.6-F4 I8 live transactional store issue/consume/replay/isolation');
});

test('I8 live: concurrent consume across independent psql connections', async () => {
  const hex = Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('hex');
  const b = binding({ sessionId: 'sess-conc', accountId: 'acct-conc' });
  const bound = bindingKeyFrom(b);
  // Issue once via SQL under fixture role.
  await psql(
    `SELECT sct_attestation_private.issue_challenge(` +
      `'${hex}',` +
      `'${b.accountId}',` +
      `'${b.environmentId}',` +
      `'${b.installationId}'::uuid,` +
      `'${b.sessionId}',` +
      `'${b.publicKeyHex}',` +
      `'${bound.key.replace(/'/g, "''")}',` +
      `60000)::text`,
    { role: 'sct_attestation_fixture' },
  );

  const queryA = pgQuery(), queryB = pgQuery();
  const storeA = new TransactionalAttestationChallengeStore({query: queryA, asyncQuery: true});
  const storeB = new TransactionalAttestationChallengeStore({query: queryB, asyncQuery: true});
  const results = await Promise.allSettled([
    storeA.consumeAsync(hex, b),
    storeB.consumeAsync(hex, b),
  ]);
  const wins = results.filter((r) => r.status === 'fulfilled').length;
  const losses = results.filter((r) => r.status === 'rejected').length;
  if (wins !== 1 || losses !== 1) {
    throw new Error(`expected exactly one concurrent consume win, got wins=${wins} losses=${losses}`);
  }
  assert.equal(queryA.denials + queryB.denials, 1);
  assert.equal(await challengeState(hex), 'consumed');
  console.log('PASS: R3.6-F4 I8 live concurrent multi-connection consume');
});

test('I8 live: expiry uses server clock; sync interface rejects async query', async () => {
  const query = pgQuery();
  const store = new TransactionalAttestationChallengeStore({query, asyncQuery: true});
  const b = binding({sessionId: 'sess-exp'});
  const issued = await store.issueAsync({
    challenge: crypto.getRandomValues(new Uint8Array(32)), binding: b, ttlMs: 1,
  });
  await new Promise(r => setTimeout(r, 50));
  assert.equal(await challengeState(issued.challengeHex), 'expired');
  // Use the actual DB clock, not a fabricated future time. SQL's optional
  // caller-provided timestamp remains a fixture API, not a production contract.
  const dbNow = new Date(await psql('SELECT clock_timestamp()'));
  assert.ok(Number.isFinite(dbNow.getTime()));
  await assertSqlDenial(query, () => store.consumeAsync(issued.challengeHex, b, dbNow));
  assert.equal(await challengeState(issued.challengeHex), 'expired');
  const calls = query.calls;
  assert.throws(() => store.issue({binding:b,ttlMs:1000}), /async/i);
  assert.throws(() => store.consumeSync(issued.challengeHex,b), /async/i);
  assert.equal(query.calls,calls,'sync APIs must not start SQL');
  console.log('PASS: R3.6-F4 I8 live expiry and sync/async compatibility');
});

test('I8 live: rollback leaves no durable challenge', async () => {
  const hex = Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('hex');
  const b = binding({ sessionId: 'sess-rb' });
  const bound = bindingKeyFrom(b);
  // Rollback the real restricted-role transaction, then verify absence.
  await psql("SELECT sct_attestation_private.issue_challenge('" + hex + "','" +
    b.accountId + "','" + b.environmentId + "','" + b.installationId +
    "'::uuid,'" + b.sessionId + "','" + b.publicKeyHex + "','" +
    bound.key.replace(/'/g, "''") + "',60000)", {role:fixtureRole,rollback:true});
  assert.equal(await challengeState(hex), '');
  const query = pgQuery();
  const store = new TransactionalAttestationChallengeStore({query,asyncQuery:true});
  await assertSqlDenial(query, () => store.consumeAsync(hex,b));
  assert.equal(await challengeState(hex), '');
  console.log('PASS: R3.6-F4 I8 live rollback isolation');
});

test('I8 live: verifyAndroidKeyAttestationAsync ↔ Postgres transactional consume', async () => {
  const digest = createHash('sha256').update('sct-fixture-signer').digest();
  const challenge = crypto.getRandomValues(new Uint8Array(32));
  const fx = createExperimentalAttestationFixture({
    challenge: Buffer.from(challenge),
    signingCertDigest: digest,
  });
  const b = {
    accountId: 'acct-verify-live',
    environmentId: 'env-verify-live',
    installationId: '11111111-1111-4111-8111-111111111111',
    sessionId: 'sess-verify-live',
    publicKeyHex: Buffer.from(fx.publicKeyRaw).toString('hex'),
  };
  const query = pgQuery();
  const store = new TransactionalAttestationChallengeStore({query,asyncQuery:true});
  await store.issueAsync({ challenge: Buffer.from(challenge), binding: b, ttlMs: 60_000 });

  const out = await verifyAndroidKeyAttestationAsync({
    mode: 'experimental',
    chainPem: fx.chainPem,
    expectedChallenge: Buffer.from(challenge),
    expectedPublicKeyRaw: fx.publicKeyRaw,
    expectedPackageName: fx.packageName,
    expectedSigningCertDigest: fx.signingCertDigest,
    trustAnchorsPem: [fx.rootPem],
    challengeStore: store,
    binding: b,
  });
  if (out.mode !== 'experimental' || out.packageName !== 'com.sct.fixture') {
    throw new Error('async verify output mismatch');
  }

  const hex = Buffer.from(challenge).toString('hex');
  assert.equal(await challengeState(hex), 'consumed');
  await assertSqlDenial(query, () => verifyAndroidKeyAttestationAsync({
    mode:'experimental', chainPem:fx.chainPem, expectedChallenge:Buffer.from(challenge),
    expectedPublicKeyRaw:fx.publicKeyRaw, expectedPackageName:fx.packageName,
    expectedSigningCertDigest:fx.signingCertDigest, trustAnchorsPem:[fx.rootPem],
    challengeStore:store, binding:b,
  }));
  assert.equal(await challengeState(hex), 'consumed');
  console.log('PASS: R3.6-F4 I8 live async cryptographic verify ↔ Postgres');
});
