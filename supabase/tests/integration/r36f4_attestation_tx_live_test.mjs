// I8 live integration: TransactionalAttestationChallengeStore ↔ disposable Postgres.
// Requires local supabase DB on 127.0.0.1:54322 (CI Database Validation).
// Not a SQL-only fixture — exercises the Node/Deno adapter against real psql.

import { Buffer } from 'node:buffer';
import { createHash } from 'node:crypto';
import { TransactionalAttestationChallengeStore } from '../../functions/fid-proof/attestation_challenge_store_tx.mjs';
import {
  bindingKeyFrom,
  CHALLENGE_STORE_PERSISTENCE,
} from '../../functions/fid-proof/attestation_challenge_store.mjs';
import { verifyAndroidKeyAttestationAsync } from '../../functions/fid-proof/attestation.mjs';
import { createExperimentalAttestationFixture } from '../../functions/fid-proof/attestation_fixture.mjs';

const decoder = new TextDecoder();

async function psql(sql, { role = null, expectFail = false } = {}) {
  const wrapped =
    'BEGIN; SET LOCAL statement_timeout=\'8s\'; ' +
    (role ? `SET LOCAL ROLE ${role}; ` : '') +
    sql +
    '; COMMIT;';
  const result = await new Deno.Command('psql', {
    args: [
      '-X',
      '-q',
      '-t',
      '-A',
      '-v',
      'ON_ERROR_STOP=1',
      '-v',
      'VERBOSITY=verbose',
      '-h',
      '127.0.0.1',
      '-p',
      '54322',
      '-U',
      'postgres',
      '-d',
      'postgres',
      '-c',
      wrapped,
    ],
    env: { PGPASSWORD: 'postgres', PGCONNECT_TIMEOUT: '3' },
    stdout: 'piped',
    stderr: 'piped',
    signal: AbortSignal.timeout(15000),
  }).output();
  const out = decoder.decode(result.stdout).trim();
  const err = decoder.decode(result.stderr);
  if (expectFail) {
    if (result.success) throw new Error('expected failure');
    return err;
  }
  if (!result.success) throw new Error('psql failed: ' + err.slice(0, 400));
  return out;
}

function pgQuery(role = 'sct_attestation_fixture') {
  return async (sql) => {
    // Adapter issues SELECT fn(...)::text — execute under fixture role.
    return await psql(sql, { role });
  };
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

Deno.test('I8 live: issue/consume via TransactionalAttestationChallengeStore on Postgres', async () => {
  const store = new TransactionalAttestationChallengeStore({
    query: pgQuery(),
    asyncQuery: true,
  });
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

  let replay = false;
  try {
    await store.consumeAsync(issued.challengeHex, b);
  } catch (e) {
    replay = /replay/i.test(String(e?.reason || e?.message || ''));
  }
  if (!replay) throw new Error('expected replay denial');

  // Binding mismatch isolation
  const other = await store.issueAsync({
    challenge: crypto.getRandomValues(new Uint8Array(32)),
    binding: binding({ environmentId: 'env-live-b', sessionId: 'sess-live-b' }),
    ttlMs: 60_000,
  });
  let isolated = false;
  try {
    await store.consumeAsync(other.challengeHex, b);
  } catch (e) {
    isolated = /binding/i.test(String(e?.reason || e?.message || ''));
  }
  if (!isolated) throw new Error('expected binding isolation');

  console.log('PASS: R3.6-F4 I8 live transactional store issue/consume/replay/isolation');
});

Deno.test('I8 live: concurrent consume across independent psql connections', async () => {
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

  const storeA = new TransactionalAttestationChallengeStore({
    query: pgQuery(),
    asyncQuery: true,
  });
  const storeB = new TransactionalAttestationChallengeStore({
    query: pgQuery(),
    asyncQuery: true,
  });
  const results = await Promise.allSettled([
    storeA.consumeAsync(hex, b),
    storeB.consumeAsync(hex, b),
  ]);
  const wins = results.filter((r) => r.status === 'fulfilled').length;
  const losses = results.filter((r) => r.status === 'rejected').length;
  if (wins !== 1 || losses !== 1) {
    throw new Error(`expected exactly one concurrent consume win, got wins=${wins} losses=${losses}`);
  }
  console.log('PASS: R3.6-F4 I8 live concurrent multi-connection consume');
});

Deno.test('I8 live: expiry uses server clock; sync interface rejects async query', async () => {
  const store = new TransactionalAttestationChallengeStore({
    query: pgQuery(),
    asyncQuery: true,
  });
  const b = binding({ sessionId: 'sess-exp' });
  const issued = await store.issueAsync({
    challenge: crypto.getRandomValues(new Uint8Array(32)),
    binding: b,
    ttlMs: 1,
  });
  await new Promise((r) => setTimeout(r, 50));
  let expired = false;
  try {
    // Force client "now" after expiry; SQL also checks expires_at <= clock.
    await store.consumeAsync(issued.challengeHex, b, new Date(Date.now() + 60_000));
  } catch (e) {
    expired = /expired/i.test(String(e?.reason || e?.message || ''));
  }
  if (!expired) throw new Error('expected expiry denial');

  // Sync methods must refuse async query bridge without starting SQL.
  let syncDenied = false;
  try {
    store.issue({ challenge: crypto.getRandomValues(new Uint8Array(32)), binding: b, ttlMs: 1000 });
  } catch (e) {
    syncDenied = /issueAsync|async/i.test(String(e?.reason || e?.message || ''));
  }
  if (!syncDenied) throw new Error('expected sync/async interface guard');
  console.log('PASS: R3.6-F4 I8 live expiry and sync/async compatibility');
});

Deno.test('I8 live: rollback leaves no durable challenge', async () => {
  const hex = Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('hex');
  const b = binding({ sessionId: 'sess-rb' });
  const bound = bindingKeyFrom(b);
  // Explicit transaction that rolls back after issue.
  const result = await new Deno.Command('psql', {
    args: [
      '-X',
      '-q',
      '-v',
      'ON_ERROR_STOP=1',
      '-h',
      '127.0.0.1',
      '-p',
      '54322',
      '-U',
      'postgres',
      '-d',
      'postgres',
      '-c',
      `BEGIN; SET LOCAL ROLE sct_attestation_fixture; SELECT sct_attestation_private.issue_challenge('${hex}','${b.accountId}','${b.environmentId}','${b.installationId}'::uuid,'${b.sessionId}','${b.publicKeyHex}','${bound.key.replace(/'/g, "''")}',60000); ROLLBACK;`,
    ],
    env: { PGPASSWORD: 'postgres', PGCONNECT_TIMEOUT: '3' },
    stdout: 'piped',
    stderr: 'piped',
    signal: AbortSignal.timeout(10000),
  }).output();
  if (!result.success) throw new Error('rollback fixture failed');

  const store = new TransactionalAttestationChallengeStore({
    query: pgQuery(),
    asyncQuery: true,
  });
  let unknown = false;
  try {
    await store.consumeAsync(hex, b);
  } catch (e) {
    unknown = /unknown|consume/i.test(String(e?.reason || e?.message || ''));
  }
  if (!unknown) throw new Error('rolled-back challenge must be unknown');
  console.log('PASS: R3.6-F4 I8 live rollback isolation');
});

Deno.test('I8 live: verifyAndroidKeyAttestationAsync ↔ Postgres transactional consume', async () => {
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
  const store = new TransactionalAttestationChallengeStore({
    query: pgQuery(),
    asyncQuery: true,
  });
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

  let replay = false;
  try {
    await verifyAndroidKeyAttestationAsync({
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
  } catch (e) {
    replay = /replay|unknown|ATTESTATION_DENIED/i.test(String(e?.reason || e?.message || ''));
  }
  if (!replay) throw new Error('expected single-use denial after async verify');
  console.log('PASS: R3.6-F4 I8 live async cryptographic verify ↔ Postgres');
});
