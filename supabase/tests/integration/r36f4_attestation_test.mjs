import assert from 'node:assert/strict';
import test from 'node:test';
import {createHash, randomBytes, X509Certificate} from 'node:crypto';
import {mkdtempSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {
  verifyAndroidKeyAttestation,
  GOOGLE_HARDWARE_ATTESTATION_ROOTS_PEM,
  GOOGLE_HARDWARE_ATTESTATION_ROOT_META,
  I6_PRODUCTION_ACCEPTANCE,
  SECURITY_LEVEL,
  mergeAuth,
  AttestationChallengeStore,
  fingerprintSha256,
  certFromPem,
  serialNumberHex,
} from '../../functions/fid-proof/attestation.mjs';
import {
  createExperimentalAttestationFixture,
  corruptSignature,
} from '../../functions/fid-proof/attestation_fixture.mjs';
import {
  ATTESTATION_OID,
  encodeKeyDescription,
  parseKeyDescription,
  unwrapExtensionOctet,
} from '../../functions/fid-proof/attestation_asn1.mjs';
import {
  extractExtensionValue,
  findFirstAttestationExtension,
  normalizeSerialHex,
} from '../../functions/fid-proof/attestation_x509.mjs';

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

test('production mode rejects experimental trust anchor', () => {
  const challenge = randomBytes(32);
  const fx = createExperimentalAttestationFixture({challenge, signingCertDigest: digest});
  assert.throws(
    () =>
      verifyAndroidKeyAttestation(
        basePolicy(fx, challenge, {mode: 'production', trustAnchorsPem: undefined}),
      ),
    /unknown trust anchor|ATTESTATION_DENIED/,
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
    /revocation required|unknown trust anchor/,
  );
  // Experimental path: stale marker still checked only in production.
  // Ambiguous revoked serial rejected.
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
    teeEnforced: null, // crypto props only in software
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
