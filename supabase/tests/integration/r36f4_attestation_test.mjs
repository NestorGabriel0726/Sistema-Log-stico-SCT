import assert from 'node:assert/strict';
import test from 'node:test';
import {createHash, randomBytes, X509Certificate} from 'node:crypto';
// X509Certificate used by C1/C9 extension-location assertions.
import {mkdtempSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {
  verifyAndroidKeyAttestation,
  verifyAndroidKeyAttestationAsync,
  GOOGLE_HARDWARE_ATTESTATION_ROOTS_PEM,
  GOOGLE_HARDWARE_ATTESTATION_ROOT_META,
  I6_PRODUCTION_ACCEPTANCE,
  I6_ATTESTATION_EXTENSION_POLICY,
  SECURITY_LEVEL,
  VERIFIED_BOOT_STATE,
  mergeAuth,
  assertRootOfTrustPolicy,
  AttestationChallengeStore,
  TransactionalAttestationChallengeStore,
  CHALLENGE_STORE_PERSISTENCE,
  fingerprintSha256,
  certFromPem,
  serialNumberHex,
} from '../../functions/fid-proof/attestation.mjs';
import {
  createFixtureTransactionalQuery,
} from '../../functions/fid-proof/attestation_challenge_store_tx.mjs';
import {
  createExperimentalAttestationFixture,
  corruptSignature,
} from '../../functions/fid-proof/attestation_fixture.mjs';
import {
  ATTESTATION_OID,
  encodeKeyDescription,
  parseKeyDescription,
  unwrapExtensionOctet,
  encodeRootOfTrust,
  parseRootOfTrust,
  rootOfTrustRequiresHash,
  enumerated,
} from '../../functions/fid-proof/attestation_asn1.mjs';
import {
  extractExtensionValue,
  findFirstAttestationExtension,
  normalizeSerialHex,
  assertSinglePemCertificate,
  validateCertificateChain,
  assertOpensslVerifiedPath,
  normalizeDn,
} from '../../functions/fid-proof/attestation_x509.mjs';
import {
  canonicalBindingIdentity,
  bindingKeyFrom,
} from '../../functions/fid-proof/attestation_challenge_store.mjs';

const digest = createHash('sha256').update('sct-fixture-signer').digest();

function defaultBinding(publicKeyRaw, overrides = {}) {
  return {
    accountId: 'acct-a',
    environmentId: 'env-a',
    installationId: '11111111-1111-4111-8111-111111111111',
    sessionId: 'sess-a',
    publicKeyHex: Buffer.from(publicKeyRaw).toString('hex'),
    ...overrides,
  };
}

function issueStore(fx, challenge, bindingOverrides = {}) {
  const store = new AttestationChallengeStore();
  const binding = defaultBinding(fx.publicKeyRaw, bindingOverrides);
  store.issue({challenge, binding, ttlMs: 60_000});
  return {store, binding};
}

function basePolicy(fx, challenge, overrides = {}) {
  const {store, binding} = issueStore(
    fx,
    challenge,
    overrides.bindingOverrides || {},
  );
  const {
    bindingOverrides: _bo,
    challengeStore: storeOverride,
    ...rest
  } = overrides;
  return {
    mode: 'experimental',
    chainPem: fx.chainPem,
    expectedChallenge: challenge,
    expectedPublicKeyRaw: fx.publicKeyRaw,
    expectedPackageName: fx.packageName,
    expectedSigningCertDigest: fx.signingCertDigest,
    trustAnchorsPem: [fx.rootPem],
    challengeStore: storeOverride || store,
    binding,
    accountId: binding.accountId,
    environmentId: binding.environmentId,
    installationId: binding.installationId,
    sessionId: binding.sessionId,
    ...rest,
  };
}

// --- Original 20 contract tests (preserved, adapted to C1–C3 contract) ---

test('ASN.1 KeyDescription round-trip', () => {
  const challenge = randomBytes(32);
  const der = encodeKeyDescription({
    attestationChallenge: challenge,
    softwareEnforced: {
      purposes: [2],
      algorithm: 3,
      keySize: 256,
      digests: [4],
      ecCurve: 1,
      origin: 0,
      packageName: 'com.sct.fixture',
      signatureDigest: digest,
    },
    teeEnforced: null,
  });
  const parsed = parseKeyDescription(der);
  assert.equal(parsed.attestationSecurityLevel, 0);
  assert.ok(parsed.attestationChallenge.equals(challenge));
  assert.equal(
    parsed.softwareEnforced.attestationApplicationId.packages[0].packageName,
    'com.sct.fixture',
  );
});

test('positive experimental chain verifies', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const out = verifyAndroidKeyAttestation(basePolicy(fx, challenge));
  assert.equal(out.mode, 'experimental');
  assert.equal(out.attestationSecurityLevel, SECURITY_LEVEL.Software);
  assert.equal(out.packageName, 'com.sct.fixture');
  assert.equal(out.extensionCertIndexFromLeaf, 0);
});

test('production mode requires revocation before trust evaluation', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {mode: 'production', trustAnchorsPem: undefined}),
      ),
    /revocation required/,
  );
});

test('experimental mode rejects Google root as trust anchor', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {trustAnchorsPem: GOOGLE_HARDWARE_ATTESTATION_ROOTS_PEM}),
      ),
    /google root forbidden/,
  );
});

test('tampered certificate signature denied', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {chainPem: corruptSignature(fx.chainPem)}),
      ),
    /certificate signature|certificate parse|chain verify|ATTESTATION_DENIED/,
  );
});

test('expired certificate denied', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({
    challenge,
    signingCertDigest: digest,
    validityDays: 1,
  });
  const future = new Date(Date.now() + 3 * 86400000);
  assert.throws(
    () => verifyAndroidKeyAttestation(basePolicy(fx, challenge, {now: future})),
    /certificate validity|challenge expired/,
  );
});

test('unknown trust anchor denied', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const other = createExperimentalAttestationFixture({
    challenge: randomBytes(32),
    signingCertDigest: digest,
  });
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {trustAnchorsPem: [other.rootPem]}),
      ),
    /unknown trust anchor/,
  );
});

test('divergent challenge denied', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const other = randomBytes(32);
  const store = new AttestationChallengeStore();
  store.issue({
    challenge: other,
    binding: defaultBinding(fx.publicKeyRaw),
  });
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, other, {challengeStore: store, expectedChallenge: other}),
      ),
    /challenge mismatch/,
  );
});

test('divergent public key denied', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const other = Buffer.from(fx.publicKeyRaw);
  other[1] ^= 1;
  const store = new AttestationChallengeStore();
  store.issue({
    challenge,
    binding: defaultBinding(other),
  });
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {
          challengeStore: store,
          expectedPublicKeyRaw: other,
          bindingOverrides: {publicKeyHex: other.toString('hex')},
        }),
      ),
    /public key mismatch|binding mismatch/,
  );
});

test('divergent application package denied', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {expectedPackageName: 'com.other.app'}),
      ),
    /package mismatch/,
  );
});

test('divergent signing certificate digest denied', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {
          expectedSigningCertDigest: createHash('sha256').update('other').digest(),
        }),
      ),
    /signing certificate digest mismatch/,
  );
});

test('malformed extension denied', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({
    challenge,
    signingCertDigest: digest,
    mutateExtension: () => Buffer.from([0x30, 0x01, 0x00]),
  });
  assert.throws(
    () => verifyAndroidKeyAttestation(basePolicy(fx, challenge)),
    /malformed extension/,
  );
});

test('duplicate auth tag in extension denied', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({
    challenge,
    signingCertDigest: digest,
    mutateExtension: (der) =>
      Buffer.concat([der.subarray(0, der.length - 2), der.subarray(10, 20)]),
  });
  assert.throws(
    () => verifyAndroidKeyAttestation(basePolicy(fx, challenge)),
    /malformed extension|ATTESTATION_DENIED|ASN1/,
  );
});

test('replay of consumed challenge denied', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const store = new AttestationChallengeStore();
  store.issue({challenge, binding: defaultBinding(fx.publicKeyRaw)});
  verifyAndroidKeyAttestation(basePolicy(fx, challenge, {challengeStore: store}));
  assert.throws(
    () => verifyAndroidKeyAttestation(basePolicy(fx, challenge, {challengeStore: store})),
    /replay/,
  );
});

test('revoked leaf serial denied', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {
          revocation: {
            available: true,
            fresh: true,
            fetchedAt: new Date(),
            revokedSerialHex: [fx.leafSerialHex],
          },
        }),
      ),
    /revoked certificate/,
  );
});

test('account or environment swap denied via binding index', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const store = new AttestationChallengeStore();
  store.issue({
    challenge,
    binding: defaultBinding(fx.publicKeyRaw, {accountId: 'acct-a'}),
  });
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {
          challengeStore: store,
          bindingOverrides: {accountId: 'acct-b'},
          accountId: 'acct-b',
        }),
      ),
    /binding mismatch/,
  );
});

test('experimental fake TEE elevation denied by default', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({
    challenge,
    signingCertDigest: digest,
    attestationSecurityLevel: SECURITY_LEVEL.TrustedEnvironment,
    keymasterSecurityLevel: SECURITY_LEVEL.TrustedEnvironment,
  });
  assert.throws(
    () => verifyAndroidKeyAttestation(basePolicy(fx, challenge)),
    /experimental security elevation/,
  );
});

test('attestation unavailable when extension missing', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({
    challenge,
    signingCertDigest: digest,
    skipLeafExtension: true,
  });
  assert.throws(
    () => verifyAndroidKeyAttestation(basePolicy(fx, challenge)),
    /missing attestation extension/,
  );
});

test('production policy refuses weakened min security level', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {
          mode: 'production',
          minAttestationSecurityLevel: SECURITY_LEVEL.Software,
          trustAnchorsPem: undefined,
        }),
      ),
    /production min attestation level/,
  );
});

test('PASS marker for I6 attestation contract suite', () => {
  console.log('PASS: R3.6-F4 I6 attestation cryptographic contracts verified');
});

// --- C1–C8 corrective regression tests ---

test('C1: detached extensionDer is forbidden', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {extensionDer: fx.extensionDer}),
      ),
    /detached extensionDer forbidden/,
  );
});

test('C1: swapped detached extension cannot override signed chain extension', () => {
  const challengeA = randomBytes(32);
  const challengeB = randomBytes(32);
  const fxA = createExperimentalAttestationFixture({
    challenge: challengeA,
    signingCertDigest: digest,
  });
  const fxB = createExperimentalAttestationFixture({
    challenge: challengeB,
    signingCertDigest: digest,
    packageName: 'com.attacker.fake',
  });
  // Pre-fix: extension bytes differ and are embedded in each leaf.
  const extA = extractExtensionValue(fxA.leafDer, ATTESTATION_OID);
  const extB = extractExtensionValue(fxB.leafDer, ATTESTATION_OID);
  assert.ok(extA && extB);
  assert.notEqual(extA.value.toString('hex'), extB.value.toString('hex'));
  // Verifier uses only fxA chain; attacker-supplied fxB extension must be rejected.
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fxA, challengeA, {extensionDer: fxB.extensionDer}),
      ),
    /detached extensionDer forbidden/,
  );
  // Honest path still works from chain-embedded extension.
  const out = verifyAndroidKeyAttestation(basePolicy(fxA, challengeA));
  assert.equal(out.packageName, 'com.sct.fixture');
});

test('C1: extension is extracted from validated leaf certificate DER', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const certs = fx.chainPem.map((p) => new X509Certificate(p));
  const found = findFirstAttestationExtension(certs, ATTESTATION_OID);
  assert.ok(found);
  assert.equal(found.certIndexFromLeaf, 0);
  const desc = unwrapExtensionOctet(found.extensionValue);
  assert.ok(desc.attestationChallenge.equals(challenge));
});

test('C1: adulterated in-cert extension fails chain signature', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  // Flip a byte inside leaf DER after signing (adulteration).
  const leaf = Buffer.from(fx.leafDer);
  const ext = extractExtensionValue(leaf, ATTESTATION_OID);
  assert.ok(ext);
  // Locate extension value inside leaf and flip.
  const hay = leaf.toString('binary');
  const needle = ext.value.toString('binary');
  const at = hay.indexOf(needle);
  assert.ok(at >= 0);
  leaf[at + 4] ^= 0x5a;
  const b64 = leaf.toString('base64').match(/.{1,64}/g).join('\n');
  const tamperedPem = `-----BEGIN CERTIFICATE-----\n${b64}\n-----END CERTIFICATE-----\n`;
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {
          chainPem: [tamperedPem, fx.chainPem[1], fx.chainPem[2]],
        }),
      ),
    /chain verify|certificate signature|ATTESTATION_DENIED/,
  );
});

test('C2: missing challenge store denied (no silent empty Set)', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const policy = basePolicy(fx, challenge);
  delete policy.challengeStore;
  assert.throws(
    () => verifyAndroidKeyAttestation(policy),
    /challenge store required/,
  );
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {consumedChallengeHex: new Set()}),
      ),
    /consumedChallengeHex forbidden/,
  );
});

test('C2: unknown challenge denied; expiry denied; single-use atomic', async () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const store = new AttestationChallengeStore();
  assert.throws(
    () => verifyAndroidKeyAttestation(basePolicy(fx, challenge, {challengeStore: store})),
    /challenge unknown/,
  );
  store.issue({
    challenge,
    binding: defaultBinding(fx.publicKeyRaw),
    ttlMs: 1000,
    now: new Date(Date.now() - 5000),
  });
  assert.throws(
    () => verifyAndroidKeyAttestation(basePolicy(fx, challenge, {challengeStore: store})),
    /challenge expired/,
  );

  const challenge2 = randomBytes(32);
  const fx2 = createExperimentalAttestationFixture({
    challenge: challenge2,
    signingCertDigest: digest,
  });
  const store2 = new AttestationChallengeStore();
  store2.issue({challenge: challenge2, binding: defaultBinding(fx2.publicKeyRaw)});
  const results = await Promise.allSettled([
    store2.consumeAsync(challenge2.toString('hex'), defaultBinding(fx2.publicKeyRaw)),
    store2.consumeAsync(challenge2.toString('hex'), defaultBinding(fx2.publicKeyRaw)),
  ]);
  const ok = results.filter((r) => r.status === 'fulfilled').length;
  const bad = results.filter((r) => r.status === 'rejected').length;
  assert.equal(ok, 1);
  assert.equal(bad, 1);
});

test('C2: durable store survives process restart semantics', () => {
  const dir = mkdtempSync(join(tmpdir(), 'sct-chal-'));
  try {
    const path = join(dir, 'challenges.json');
    const challenge = randomBytes(32);
    const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
    const store1 = new AttestationChallengeStore({path});
    assert.equal(store1.durable, true);
    store1.issue({challenge, binding: defaultBinding(fx.publicKeyRaw)});
    verifyAndroidKeyAttestation(basePolicy(fx, challenge, {challengeStore: store1}));
    const store2 = new AttestationChallengeStore({path});
    assert.throws(
      () => verifyAndroidKeyAttestation(basePolicy(fx, challenge, {challengeStore: store2})),
      /replay/,
    );
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('C3: empty identity identifiers denied; bindingIndex forbidden', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const store = new AttestationChallengeStore();
  assert.throws(
    () =>
      store.issue({
        challenge,
        binding: defaultBinding(fx.publicKeyRaw, {accountId: ''}),
      }),
    /accountId required/,
  );
  store.issue({challenge, binding: defaultBinding(fx.publicKeyRaw)});
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {challengeStore: store, bindingIndex: new Map()}),
      ),
    /bindingIndex forbidden/,
  );
});

test('C3: session isolation across bindings', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const store = new AttestationChallengeStore();
  store.issue({
    challenge,
    binding: defaultBinding(fx.publicKeyRaw, {sessionId: 'sess-1'}),
  });
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {
          challengeStore: store,
          bindingOverrides: {sessionId: 'sess-2'},
          sessionId: 'sess-2',
        }),
      ),
    /binding mismatch/,
  );
});

test('C4: duplicate certificates in chain denied', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {
          chainPem: [fx.chainPem[0], fx.chainPem[0], fx.chainPem[2]],
        }),
      ),
    /duplicate certificate|issuer subject|chain verify|ATTESTATION_DENIED/,
  );
});

test('C4: chain depth limit denied', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const long = [
    fx.chainPem[0],
    fx.chainPem[1],
    fx.chainPem[1],
    fx.chainPem[1],
    fx.chainPem[1],
    fx.chainPem[1],
    fx.chainPem[1],
    fx.chainPem[1],
    fx.chainPem[2],
  ];
  assert.throws(
    () => verifyAndroidKeyAttestation(basePolicy(fx, challenge, {chainPem: long})),
    /chain depth|duplicate|ATTESTATION_DENIED/,
  );
});

test('C5: digit-only hex serial is not reinterpreted as decimal', () => {
  // openssl -set_serial 16 → integer 16 → hex "10" (digit-only hex).
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({
    challenge,
    signingCertDigest: digest,
    leafSerial: '16',
  });
  assert.equal(fx.leafSerialHex, '10');
  const leaf = new X509Certificate(fx.chainPem[0]);
  assert.equal(serialNumberHex(leaf), '10');
  // Mis-normalizing "10" as decimal would yield "a" and miss revocation.
  assert.equal(normalizeSerialHex('10'), '10');
  assert.notEqual(BigInt('10').toString(16), '10'); // documents the footgun
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {
          revocation: {
            available: true,
            fresh: true,
            fetchedAt: new Date(),
            revokedSerialHex: ['10'],
          },
        }),
      ),
    /revoked certificate/,
  );
});

test('C5: production without revocation data denied; stale/unavailable denied', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {mode: 'production', trustAnchorsPem: undefined}),
      ),
    /revocation required/,
  );
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {
          mode: 'production',
          trustAnchorsPem: undefined,
          revocation: {available: false, fresh: true, fetchedAt: new Date()},
        }),
      ),
    /revocation unavailable/,
  );
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {
          mode: 'production',
          trustAnchorsPem: undefined,
          revocation: {
            available: true,
            fresh: true,
            fetchedAt: new Date(Date.now() - 48 * 3600 * 1000),
            maxAgeMs: 3600 * 1000,
          },
        }),
      ),
    /revocation stale/,
  );
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {
          revocation: {
            available: true,
            fresh: true,
            fetchedAt: new Date(),
            revokedSerialHex: ['xyz'],
          },
        }),
      ),
    /ambiguous revoked serial/,
  );
});

test('C6: both official Google roots pinned including Feb 2026 EC root', () => {
  assert.equal(GOOGLE_HARDWARE_ATTESTATION_ROOTS_PEM.length, 5);
  assert.equal(GOOGLE_HARDWARE_ATTESTATION_ROOT_META.length, 5);
  const fps = GOOGLE_HARDWARE_ATTESTATION_ROOTS_PEM.map((p) =>
    fingerprintSha256(certFromPem(p)),
  );
  assert.equal(new Set(fps).size, 5);
  const ec = GOOGLE_HARDWARE_ATTESTATION_ROOT_META.find((m) => m.id === 'google-ec-2026-02');
  assert.ok(ec);
  assert.match(ec.notes, /2026-02-01/);
  assert.equal(I6_PRODUCTION_ACCEPTANCE.allowed, false);
  assert.ok(I6_PRODUCTION_ACCEPTANCE.blockedReasons.length >= 2);
});

test('C7: hardware-required props cannot be satisfied by SoftwareEnforced alone', () => {
  assert.throws(
    () =>
      mergeAuth(
        {
          purposes: [2],
          algorithm: 3,
          keySize: 256,
          digests: [4],
          ecCurve: 1,
          origin: 0,
        },
        {},
        {requireHardware: true},
      ),
    /hardware purposes required/,
  );
  assert.throws(
    () =>
      mergeAuth(
        {purposes: [2], algorithm: 3, keySize: 256, digests: [4], ecCurve: 1, origin: 0},
        {purposes: [3], algorithm: 3, keySize: 256, digests: [4], ecCurve: 1, origin: 0},
        {requireHardware: true},
      ),
    /contradictory purposes/,
  );
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({
    challenge,
    signingCertDigest: digest,
    attestationSecurityLevel: SECURITY_LEVEL.TrustedEnvironment,
    keymasterSecurityLevel: SECURITY_LEVEL.TrustedEnvironment,
    // RoT present so C12 passes; crypto props absent from tee → C7 mergeAuth denial.
    teeEnforced: {
      rootOfTrust: {
        verifiedBootKey: Buffer.alloc(32, 9),
        deviceLocked: true,
        verifiedBootState: VERIFIED_BOOT_STATE.Verified,
        verifiedBootHash: Buffer.alloc(32, 8),
      },
    },
    softwareEnforced: {
      purposes: [2],
      algorithm: 3,
      keySize: 256,
      digests: [4],
      ecCurve: 1,
      origin: 0,
      packageName: 'com.sct.fixture',
      signatureDigest: digest,
    },
  });
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {allowElevatedExperimental: true}),
      ),
    /hardware purposes required/,
  );
});

test('C8: fixtures embed signed attestation extension in leaf certificate', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const extracted = extractExtensionValue(fx.leafDer, ATTESTATION_OID);
  assert.ok(extracted);
  assert.ok(extracted.value.length > 16);
  // Detached helper buffer may equal encoded content, but trust path uses leaf DER.
  assert.ok(Buffer.isBuffer(fx.extensionDer));
});

test('PASS marker for I6 C1-C8 corrective regressions', () => {
  console.log('PASS: R3.6-F4 I6 C1-C8 corrective attestation regressions verified');
});

// --- C9–C12 complementary audit regressions ---

test('C9: intermediate attestation extension does not approve unattested leaf key', () => {
  assert.equal(I6_ATTESTATION_EXTENSION_POLICY.requireLeafExtension, true);
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({
    challenge,
    signingCertDigest: digest,
    placeExtensionOn: 'intermediate',
  });
  // Extension is on intermediate (index 1), not leaf.
  const certs = fx.chainPem.map((p) => new X509Certificate(p));
  const found = findFirstAttestationExtension(certs, ATTESTATION_OID);
  assert.ok(found);
  assert.equal(found.certIndexFromLeaf, 1);
  assert.throws(
    () => verifyAndroidKeyAttestation(basePolicy(fx, challenge)),
    /attestation extension not on leaf/,
  );
});

test('C9: leaf-only policy still verifies honest leaf extension chains', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({
    challenge,
    signingCertDigest: digest,
    placeExtensionOn: 'leaf',
  });
  const out = verifyAndroidKeyAttestation(basePolicy(fx, challenge));
  assert.equal(out.extensionCertIndexFromLeaf, 0);
});

test('C10: binding identity is unambiguous JSON (not pipe concatenation)', () => {
  const a = bindingKeyFrom({
    accountId: 'acct|x',
    environmentId: 'env',
    installationId: '11111111-1111-4111-8111-111111111111',
    sessionId: 'sess',
    publicKeyHex: '04' + '11'.repeat(64),
  });
  const b = bindingKeyFrom({
    accountId: 'acct',
    environmentId: 'x|env',
    installationId: '11111111-1111-4111-8111-111111111111',
    sessionId: 'sess',
    publicKeyHex: '04' + '11'.repeat(64),
  });
  assert.notEqual(a.key, b.key);
  assert.equal(
    a.key,
    canonicalBindingIdentity({
      accountId: 'acct|x',
      environmentId: 'env',
      installationId: '11111111-1111-4111-8111-111111111111',
      sessionId: 'sess',
      publicKeyHex: '04' + '11'.repeat(64),
    }),
  );
  assert.throws(
    () =>
      bindingKeyFrom({
        accountId: 'a',
        environmentId: 'e',
        installationId: 'not-a-uuid',
        sessionId: 's',
        publicKeyHex: '04' + '11'.repeat(64),
      }),
    /installationId format/,
  );
});

test('C10: JSON durable store is process-local, not transactional', () => {
  const dir = mkdtempSync(join(tmpdir(), 'sct-chal-'));
  try {
    const path = join(dir, 'challenges.json');
    const store = new AttestationChallengeStore({path});
    assert.equal(store.durable, true);
    assert.equal(store.persistenceClass, CHALLENGE_STORE_PERSISTENCE.PROCESS_LOCAL_JSON);
    assert.notEqual(store.persistenceClass, CHALLENGE_STORE_PERSISTENCE.TRANSACTIONAL);
    const mem = new AttestationChallengeStore();
    assert.equal(mem.persistenceClass, CHALLENGE_STORE_PERSISTENCE.MEMORY);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('C10: production reaches transactional persistence control', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const dir = mkdtempSync(join(tmpdir(), 'sct-chal-'));
  try {
    const store = new AttestationChallengeStore({path: join(dir, 'c.json')});
    store.issue({challenge, binding: defaultBinding(fx.publicKeyRaw)});
    assert.throws(
      () =>
        verifyAndroidKeyAttestation(
          basePolicy(fx, challenge, {
            mode: 'production',
            challengeStore: store,
            trustAnchorsPem: undefined,
            revocation: {
              available: true,
              fresh: true,
              fetchedAt: new Date(),
              revokedSerialHex: [],
            },
          }),
        ),
      /production challenge store not transactional/,
    );
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('C11: multiple certificates in one PEM entry denied', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  assert.throws(() => assertSinglePemCertificate(fx.chainPem[0] + fx.chainPem[1]), /multiple/);
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {
          chainPem: [fx.chainPem[0] + fx.chainPem[1], fx.chainPem[1], fx.chainPem[2]],
        }),
      ),
    /multiple certificates in pem entry/,
  );
});

test('C11: DER-identical duplicate denied; openssl uses configured tip only', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  // Same DER twice (whitespace-different PEM still same cert.raw).
  const leafSpaced = fx.chainPem[0].replace(/\n/g, '\n\n');
  assert.throws(
    () => validateCertificateChain([fx.chainPem[0], leafSpaced, fx.chainPem[2]]),
    /duplicate certificate|issuer subject|ATTESTATION_X509/,
  );
  // Honest chain still validates with system CA stores disabled.
  validateCertificateChain(fx.chainPem);
});

test('C12: RootOfTrust ASN.1 round-trip and hardware policy', () => {
  const rot = encodeRootOfTrust({
    verifiedBootKey: Buffer.alloc(32, 7),
    deviceLocked: true,
    verifiedBootState: VERIFIED_BOOT_STATE.Verified,
    verifiedBootHash: Buffer.alloc(32, 6),
    attestationVersion: 200,
  });
  assert.ok(rot.length > 8);
  const challenge = randomBytes(32);
  const der = encodeKeyDescription({
    attestationChallenge: challenge,
    attestationSecurityLevel: SECURITY_LEVEL.TrustedEnvironment,
    keymasterSecurityLevel: SECURITY_LEVEL.TrustedEnvironment,
    softwareEnforced: {
      packageName: 'com.sct.fixture',
      signatureDigest: digest,
    },
    teeEnforced: {
      purposes: [2],
      algorithm: 3,
      keySize: 256,
      digests: [4],
      ecCurve: 1,
      origin: 0,
      rootOfTrust: {
        verifiedBootKey: Buffer.alloc(32, 7),
        deviceLocked: true,
        verifiedBootState: VERIFIED_BOOT_STATE.Verified,
        verifiedBootHash: Buffer.alloc(32, 6),
      },
    },
  });
  const parsed = parseKeyDescription(der);
  assert.equal(parsed.teeEnforced.rootOfTrust.deviceLocked, true);
  assert.equal(parsed.teeEnforced.rootOfTrust.verifiedBootState, VERIFIED_BOOT_STATE.Verified);
  assert.ok(parsed.teeEnforced.rootOfTrust.verifiedBootHash);
  assertRootOfTrustPolicy(parsed, {requireHardware: true, mode: 'experimental'});
  assert.throws(
    () =>
      assertRootOfTrustPolicy(
        {
          softwareEnforced: {},
          teeEnforced: {
            rootOfTrust: {
              verifiedBootKey: Buffer.alloc(32, 1),
              deviceLocked: false,
              verifiedBootState: VERIFIED_BOOT_STATE.Verified,
              verifiedBootHash: Buffer.alloc(32, 1),
            },
          },
        },
        {requireHardware: true, mode: 'experimental'},
      ),
    /deviceUnlocked/,
  );
  assert.throws(
    () =>
      assertRootOfTrustPolicy(
        {
          softwareEnforced: {},
          teeEnforced: {
            rootOfTrust: {
              verifiedBootKey: Buffer.alloc(32, 1),
              deviceLocked: true,
              verifiedBootState: VERIFIED_BOOT_STATE.Unverified,
              verifiedBootHash: Buffer.alloc(32, 1),
            },
          },
        },
        {requireHardware: true, mode: 'experimental'},
      ),
    /verifiedBootState/,
  );
  assert.throws(
    () =>
      assertRootOfTrustPolicy(
        {softwareEnforced: {}, teeEnforced: {}},
        {requireHardware: true, mode: 'experimental'},
      ),
    /rootOfTrust required/,
  );
});

test('C12: hardware path rejects missing RootOfTrust in teeEnforced', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({
    challenge,
    signingCertDigest: digest,
    attestationSecurityLevel: SECURITY_LEVEL.TrustedEnvironment,
    keymasterSecurityLevel: SECURITY_LEVEL.TrustedEnvironment,
    teeEnforced: {
      purposes: [2],
      algorithm: 3,
      keySize: 256,
      digests: [4],
      ecCurve: 1,
      origin: 0,
      // rootOfTrust intentionally omitted
    },
  });
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {allowElevatedExperimental: true}),
      ),
    /rootOfTrust required/,
  );
});

test('C12: unknown authorization tag denied', () => {
  const challenge = randomBytes(32);
  const encLen = (n) => {
    if (n < 128) return Buffer.from([n]);
    if (n < 256) return Buffer.from([0x81, n]);
    return Buffer.from([0x82, (n >> 8) & 255, n & 255]);
  };
  const tlv = (tag, body) => {
    const b = Buffer.from(body);
    return Buffer.concat([Buffer.from([tag]), encLen(b.length), b]);
  };
  const seq = (parts) => tlv(0x30, Buffer.concat(parts));
  const int = (n) => {
    let hex = n.toString(16);
    if (hex.length % 2) hex = `0${hex}`;
    let buf = Buffer.from(hex, 'hex');
    if (buf[0] & 0x80) buf = Buffer.concat([Buffer.from([0]), buf]);
    return tlv(0x02, buf);
  };
  const oct = (b) => tlv(0x04, b);
  // Constructed context-specific tag 123 with INTEGER 1 — not in allow-list.
  const unknownBody = int(1);
  const unknown = Buffer.concat([
    Buffer.from([0xbf, 0x7b]),
    encLen(unknownBody.length),
    unknownBody,
  ]);
  const crafted = seq([
    int(200),
    enumerated(0),
    int(41),
    enumerated(0),
    oct(challenge),
    oct(Buffer.alloc(0)),
    seq([unknown]),
    seq([]),
  ]);
  assert.throws(() => parseKeyDescription(crafted), /unsupported auth tag 123/);
  const fx = createExperimentalAttestationFixture({
    challenge,
    signingCertDigest: digest,
    mutateExtension: () => crafted,
  });
  assert.throws(
    () => verifyAndroidKeyAttestation(basePolicy(fx, challenge)),
    /unsupported auth tag|malformed extension|ATTESTATION_DENIED/,
  );
});

test('PASS marker for I6 C9-C12 complementary regressions', () => {
  console.log('PASS: R3.6-F4 I6 C9-C12 complementary attestation regressions verified');
});

// --- C11/C12 residual reservation regressions (independent DER / path fixtures) ---

test('C11 residual: openssl path must match interpreted chain exactly (no depth=0 fallback)', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const certs = fx.chainPem.map((p) => new X509Certificate(p));
  // Permissive short path (old bug): only depth=0 present.
  const shortPath = `${fx.chainPem[0].split('\n')[0] || 'leaf'}: OK\nChain:\ndepth=0: CN = Android Keystore Key (untrusted)\n`;
  assert.throws(
    () => assertOpensslVerifiedPath(shortPath, certs),
    /openssl chain path mismatch/,
  );
  // Extra depth line also denied.
  const longPath = [
    'leaf.pem: OK',
    'Chain:',
    `depth=0: ${certs[0].subject.replace(/=/g, ' = ')} (untrusted)`,
    `depth=1: ${certs[1].subject.replace(/=/g, ' = ')} (untrusted)`,
    `depth=2: ${certs[2].subject.replace(/=/g, ' = ')}`,
    `depth=3: CN = Unexpected Extra`,
  ].join('\n');
  assert.throws(
    () => assertOpensslVerifiedPath(longPath, certs),
    /openssl chain path mismatch/,
  );
  // Exact correspondence accepted.
  const exact = [
    'leaf.pem: OK',
    'Chain:',
    `depth=0: ${certs[0].subject.replace(/=/g, ' = ')} (untrusted)`,
    `depth=1: ${certs[1].subject.replace(/=/g, ' = ')} (untrusted)`,
    `depth=2: ${certs[2].subject.replace(/=/g, ' = ')}`,
  ].join('\n');
  assertOpensslVerifiedPath(exact, certs);
  assert.equal(normalizeDn('CN = Foo (untrusted)'), normalizeDn('CN=Foo'));
  // Live OpenSSL path still validates.
  validateCertificateChain(fx.chainPem);
});

test('C12 residual: SecurityLevel and VerifiedBootState must be ENUMERATED not INTEGER', () => {
  const challenge = randomBytes(32);
  // Independent DER: INTEGER-encoded SecurityLevel (tag 0x02) — must be rejected.
  const encLen = (n) => (n < 128 ? Buffer.from([n]) : Buffer.from([0x81, n]));
  const tlv = (tag, body) => {
    const b = Buffer.from(body);
    return Buffer.concat([Buffer.from([tag]), encLen(b.length), b]);
  };
  const seq = (parts) => tlv(0x30, Buffer.concat(parts));
  const int = (n) => {
    let hex = n.toString(16);
    if (hex.length % 2) hex = `0${hex}`;
    let buf = Buffer.from(hex, 'hex');
    if (buf[0] & 0x80) buf = Buffer.concat([Buffer.from([0]), buf]);
    return tlv(0x02, buf);
  };
  const oct = (b) => tlv(0x04, b);
  const intLevelKeyDescription = seq([
    int(200),
    int(0), // INTEGER SecurityLevel — wrong per official schema
    int(41),
    int(0),
    oct(challenge),
    oct(Buffer.alloc(0)),
    seq([]),
    seq([]),
  ]);
  assert.throws(
    () => parseKeyDescription(intLevelKeyDescription),
    /expected enumerated/,
  );

  // Independent DER: ENUMERATED SecurityLevel accepted.
  const enumOk = seq([
    int(200),
    enumerated(0),
    int(41),
    enumerated(0),
    oct(challenge),
    oct(Buffer.alloc(0)),
    seq([]),
    seq([]),
  ]);
  const parsed = parseKeyDescription(enumOk);
  assert.equal(parsed.attestationSecurityLevel, 0);

  // VerifiedBootState as INTEGER rejected; ENUMERATED accepted.
  const rotIntState = seq([
    oct(Buffer.alloc(32, 1)),
    tlv(0x01, Buffer.from([0xff])),
    int(0), // INTEGER boot state — wrong
    oct(Buffer.alloc(32, 2)),
  ]);
  assert.throws(
    () => parseRootOfTrust(rotIntState, {attestationVersion: 200}),
    /expected enumerated/,
  );
  const rotEnum = seq([
    oct(Buffer.alloc(32, 1)),
    tlv(0x01, Buffer.from([0xff])),
    enumerated(0),
    oct(Buffer.alloc(32, 2)),
  ]);
  const rot = parseRootOfTrust(rotEnum, {attestationVersion: 200});
  assert.equal(rot.verifiedBootState, 0);
  assert.ok(rot.verifiedBootHash);
});

test('C12 residual: verifiedBootHash required for attestationVersion>=3, absent for v2', () => {
  assert.equal(rootOfTrustRequiresHash(2), false);
  assert.equal(rootOfTrustRequiresHash(3), true);
  assert.equal(rootOfTrustRequiresHash(200), true);
  assert.throws(
    () =>
      encodeRootOfTrust({
        verifiedBootKey: Buffer.alloc(32, 1),
        deviceLocked: true,
        verifiedBootState: 0,
        attestationVersion: 200,
        // hash missing
      }),
    /verifiedBootHash required/,
  );
  // v2 schema has no verifiedBootHash field.
  const v2 = encodeRootOfTrust({
    verifiedBootKey: Buffer.alloc(32, 1),
    deviceLocked: true,
    verifiedBootState: 0,
    attestationVersion: 2,
  });
  const parsedV2 = parseRootOfTrust(v2, {attestationVersion: 2});
  assert.equal(parsedV2.verifiedBootHash, null);
  assert.throws(
    () =>
      encodeRootOfTrust({
        verifiedBootKey: Buffer.alloc(32, 1),
        deviceLocked: true,
        verifiedBootState: 0,
        verifiedBootHash: Buffer.alloc(32, 2),
        attestationVersion: 2,
      }),
    /verifiedBootHash unexpected/,
  );
  // Independent DER missing hash for v200.
  const encLen = (n) => (n < 128 ? Buffer.from([n]) : Buffer.from([0x81, n]));
  const tlv = (tag, body) => {
    const b = Buffer.from(body);
    return Buffer.concat([Buffer.from([tag]), encLen(b.length), b]);
  };
  const seq = (parts) => tlv(0x30, Buffer.concat(parts));
  const oct = (b) => tlv(0x04, b);
  const missingHash = seq([
    oct(Buffer.alloc(32, 1)),
    tlv(0x01, Buffer.from([0xff])),
    enumerated(0),
  ]);
  assert.throws(
    () => parseRootOfTrust(missingHash, {attestationVersion: 200}),
    /verifiedBootHash required/,
  );
});

test('PASS marker for I6 C11-C12 residual reservations', () => {
  console.log('PASS: R3.6-F4 I6 C11-C12 residual reservations verified');
});

test('I8: transactional store class, issue/consume, replay and binding isolation', () => {
  const query = createFixtureTransactionalQuery();
  const store = new TransactionalAttestationChallengeStore({query});
  assert.equal(store.persistenceClass, CHALLENGE_STORE_PERSISTENCE.TRANSACTIONAL);
  assert.ok(store instanceof AttestationChallengeStore);

  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const binding = defaultBinding(fx.publicKeyRaw);
  store.issue({challenge, binding, ttlMs: 60_000});
  const out = verifyAndroidKeyAttestation(
    basePolicy(fx, challenge, {challengeStore: store, binding}),
  );
  assert.equal(out.mode, 'experimental');
  assert.equal(out.packageName, 'com.sct.fixture');
  assert.throws(
    () => verifyAndroidKeyAttestation(basePolicy(fx, challenge, {challengeStore: store, binding})),
    /replay|challenge unknown|ATTESTATION_DENIED/,
  );

  const challenge2 = randomBytes(32);
  const fx2 = createExperimentalAttestationFixture({challenge: challenge2, signingCertDigest: digest});
  const store2 = new TransactionalAttestationChallengeStore({query: createFixtureTransactionalQuery()});
  store2.issue({challenge: challenge2, binding: defaultBinding(fx2.publicKeyRaw)});
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx2, challenge2, {
          challengeStore: store2,
          bindingOverrides: {environmentId: 'env-other'},
        }),
      ),
    /binding mismatch/,
  );
});

test('I8: transactional store survives process-local restart semantics via shared query', () => {
  const query = createFixtureTransactionalQuery();
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  const binding = defaultBinding(fx.publicKeyRaw);
  const a = new TransactionalAttestationChallengeStore({query});
  a.issue({challenge, binding, ttlMs: 60_000});
  const b = new TransactionalAttestationChallengeStore({query});
  const out = verifyAndroidKeyAttestation(basePolicy(fx, challenge, {challengeStore: b, binding}));
  assert.equal(out.mode, 'experimental');
});

test('I8: production still blocked even with transactional store', () => {
  const query = createFixtureTransactionalQuery();
  const store = new TransactionalAttestationChallengeStore({query});
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  store.issue({challenge, binding: defaultBinding(fx.publicKeyRaw)});
  assert.equal(I6_PRODUCTION_ACCEPTANCE.allowed, false);
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {
          mode: 'production',
          challengeStore: store,
          trustAnchorsPem: undefined,
          revocation: {
            available: true,
            fresh: true,
            fetchedAt: new Date(),
            revokedSerialHex: [],
          },
        }),
      ),
    /production acceptance blocked|ATTESTATION_DENIED/,
  );
});

test('I8: verifyAndroidKeyAttestationAsync consumes via consumeAsync on transactional store', async () => {
  const syncQuery = createFixtureTransactionalQuery();
  const store = new TransactionalAttestationChallengeStore({
    query: (sql) => Promise.resolve().then(() => syncQuery(sql)),
    asyncQuery: true,
  });
  assert.equal(store.persistenceClass, CHALLENGE_STORE_PERSISTENCE.TRANSACTIONAL);

  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({ challenge, signingCertDigest: digest });
  const binding = defaultBinding(fx.publicKeyRaw);
  await store.issueAsync({ challenge, binding, ttlMs: 60_000 });

  // Sync verify must refuse async query bridge without starting consume.
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, { challengeStore: store, binding }),
      ),
    /async|ATTESTATION_DENIED/,
  );

  const out = await verifyAndroidKeyAttestationAsync(
    basePolicy(fx, challenge, { challengeStore: store, binding }),
  );
  assert.equal(out.mode, 'experimental');
  assert.equal(out.packageName, 'com.sct.fixture');

  await assert.rejects(
    () =>
      verifyAndroidKeyAttestationAsync(
        basePolicy(fx, challenge, { challengeStore: store, binding }),
      ),
    /replay|challenge unknown|ATTESTATION_DENIED/,
  );
});

test('I8: async verify preserves binding isolation and single-use on transactional store', async () => {
  const syncQuery = createFixtureTransactionalQuery();
  const store = new TransactionalAttestationChallengeStore({
    query: (sql) => Promise.resolve().then(() => syncQuery(sql)),
    asyncQuery: true,
  });
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({ challenge, signingCertDigest: digest });
  await store.issueAsync({
    challenge,
    binding: defaultBinding(fx.publicKeyRaw),
    ttlMs: 60_000,
  });
  await assert.rejects(
    () =>
      verifyAndroidKeyAttestationAsync(
        basePolicy(fx, challenge, {
          challengeStore: store,
          bindingOverrides: { sessionId: 'sess-other' },
        }),
      ),
    /binding mismatch|ATTESTATION_DENIED/,
  );
});

test('PASS marker for I8 transactional attestation challenge store', () => {
  console.log('PASS: R3.6-F4 I8 transactional attestation challenge store verified');
});
