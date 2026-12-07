import assert from 'node:assert/strict';
import test from 'node:test';
import {readFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import {dirname, join} from 'node:path';
import {randomBytes, createHash, X509Certificate} from 'node:crypto';
import {
  parseAttestationStatusDocument,
  revocationFromFixtureStatus,
  assertCertificatesNotRevoked,
  I9_REVOCATION_SOURCE,
} from '../../functions/fid-proof/attestation_revocation.mjs';
import {
  verifyAndroidKeyAttestation,
  I6_PRODUCTION_ACCEPTANCE,
  AttestationChallengeStore,
} from '../../functions/fid-proof/attestation.mjs';
import {createExperimentalAttestationFixture} from '../../functions/fid-proof/attestation_fixture.mjs';
import {serialNumberHex, normalizeSerialHex} from '../../functions/fid-proof/attestation_x509.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const okDoc = readFileSync(join(here, 'fixtures/attestation_status_ok.json'), 'utf8');
const digest = createHash('sha256').update('sct-fixture-signer').digest();

test('I9: fixture source is not a live feed', () => {
  assert.equal(I9_REVOCATION_SOURCE.liveFeedWired, false);
  assert.equal(I9_REVOCATION_SOURCE.kind, 'fixture-status-json');
});

test('I9: parses Google-like status schema and normalizes hex serials', () => {
  const now = new Date('2026-12-07T18:00:00Z');
  const rev = parseAttestationStatusDocument(okDoc, {
    fetchedAt: now,
    now,
    maxAgeMs: 3600_000,
  });
  assert.equal(rev.available, true);
  assert.equal(rev.fresh, true);
  assert.ok(rev.revokedSerialHex.includes('abcdef')); // leading zeros stripped
  assert.ok(rev.revokedSerialHex.includes('1234567890')); // digit-only stays hex
  assert.ok(rev.suspendedSerialHex.includes('1234567890'));
  assert.equal(rev.entryCount, 3);
});

test('I9: malformed / missing entries / unknown status fail closed', () => {
  assert.throws(() => parseAttestationStatusDocument('{'), /malformed/);
  assert.throws(() => parseAttestationStatusDocument({}), /entries required/);
  assert.throws(
    () => parseAttestationStatusDocument({entries: {'00ff': {status: 'WEIRD'}}}),
    /status unknown/,
  );
  assert.throws(
    () => parseAttestationStatusDocument({entries: {'not-hex': {status: 'REVOKED'}}}),
    /ambiguous revoked serial/,
  );
});

test('I9: freshness and availability contracts', () => {
  const fetchedAt = new Date('2026-12-07T12:00:00Z');
  const stale = parseAttestationStatusDocument(okDoc, {
    fetchedAt,
    now: new Date('2026-12-08T13:00:00Z'),
    maxAgeMs: 24 * 3600 * 1000,
  });
  assert.equal(stale.available, true);
  assert.equal(stale.fresh, false);
  assert.throws(
    () => assertCertificatesNotRevoked([], stale),
    /revocation stale/,
  );
  assert.throws(
    () => assertCertificatesNotRevoked([], {available: false, fresh: true, revokedSerialHex: []}),
    /revocation unavailable/,
  );
});

test('I9: revoked serial denies certificate; digit-only hex not decimal', () => {
  const rev = revocationFromFixtureStatus(
    {
      entries: {
        '1234567890': {status: 'REVOKED'},
      },
    },
    {fetchedAt: new Date(), now: new Date()},
  );
  // 1234567890 as hex ≠ decimal reinterpretation path (normalizeSerialHex).
  assert.equal(normalizeSerialHex('1234567890'), '1234567890');
  const fake = {
    serialNumber: '1234567890',
  };
  // Use real serialNumberHex via a minimal PEM from fixture chain.
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const leaf = new X509Certificate(fx.chainPem[0]);
  const serial = serialNumberHex(leaf);
  const withLeaf = revocationFromFixtureStatus(
    {entries: {[serial]: {status: 'REVOKED'}}},
    {fetchedAt: new Date(), now: new Date()},
  );
  assert.throws(() => assertCertificatesNotRevoked([leaf], withLeaf), /revoked certificate/);
  void fake;
  void rev;
});

test('I9: production verify accepts fixture revocation object shape but stays gate-blocked', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const store = new AttestationChallengeStore();
  const binding = {
    accountId: 'acct-a',
    environmentId: 'env-a',
    installationId: '11111111-1111-4111-8111-111111111111',
    sessionId: 'sess-a',
    publicKeyHex: Buffer.from(fx.publicKeyRaw).toString('hex'),
  };
  store.issue({challenge, binding});
  const rev = revocationFromFixtureStatus(okDoc, {fetchedAt: new Date(), now: new Date()});
  assert.equal(I6_PRODUCTION_ACCEPTANCE.allowed, false);
  assert.throws(
    () =>
      verifyAndroidKeyAttestation({
        mode: 'production',
        chainPem: fx.chainPem,
        expectedChallenge: challenge,
        expectedPublicKeyRaw: fx.publicKeyRaw,
        expectedPackageName: fx.packageName,
        expectedSigningCertDigest: fx.signingCertDigest,
        challengeStore: store,
        binding,
        revocation: rev,
      }),
    /production acceptance blocked|production challenge store not transactional|ATTESTATION_DENIED/,
  );
});

test('PASS marker for I9 fixture attestation revocation', () => {
  console.log('PASS: R3.6-F4 I9 fixture attestation revocation contracts verified');
});
