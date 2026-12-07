// R3.6-F4 I6 — server-side Android Key Attestation verifier (fail closed).
// Validation must never run on the attested device. Client claims are ignored.
import {X509Certificate, createHash, createPublicKey} from 'node:crypto';
import {
  ATTESTATION_OID,
  SECURITY_LEVEL,
  unwrapExtensionOctet,
} from './attestation_asn1.mjs';

// Current + previously issued Google Hardware Attestation roots (developer.android.com).
// Production mode accepts ONLY these anchors. Experimental fixtures must NEVER use them.
export const GOOGLE_HARDWARE_ATTESTATION_ROOTS_PEM = Object.freeze([
  `-----BEGIN CERTIFICATE-----
MIIFHDCCAwSgAwIBAgIJAPHBcqaZ6vUdMA0GCSqGSIb3DQEBCwUAMBsxGTAXBgNV
BAUTEGY5MjAwOWU4NTNiNmIwNDUwHhcNMjIwMzIwMTgwNzQ4WhcNNDIwMzE1MTgw
NzQ4WjAbMRkwFwYDVQQFExBmOTIwMDllODUzYjZiMDQ1MIICIjANBgkqhkiG9w0B
AQEFAAOCAg8AMIICCgKCAgEAr7bHgiuxpwHsK7Qui8xUFmOr75gvMsd/dTEDDJdS
Sxtf6An7xyqpRR90PL2abxM1dEqlXnf2tqw1Ne4Xwl5jlRfdnJLmN0pTy/4lj4/7
tv0Sk3iiKkypnEUtR6WfMgH0QZfKHM1+di+y9TFRtv6y//0rb+T+W8a9nsNL/ggj
nar86461qO0rOs2cXjp3kOG1FEJ5MVmFmBGtnrKpa73XpXyTqRxB/M0n1n/W9nGq
C4FSYa04T6N5RIZGBN2z2MT5IKGbFlbC8UrW0DxW7AYImQQcHtGl/m00QLVWutHQ
oVJYnFPlXTcHYvASLu+RhhsbDmxMgJJ0mcDpvsC4PjvB+TxywElgS70vE0XmLD+O
JtvsBslHZvPBKCOdT0MS+tgSOIfga+z1Z1g7+DVagf7quvmag8jfPioyKvxnK/Eg
sTUVi2ghzq8wm27ud/mIM7AY2qEORR8Go3TVB4HzWQgpZrt3i5MIlCaY504LzSRi
igHCzAPlHws+W0rB5N+er5/2pJKnfBSDiCiFAVtCLOZ7gLiMm0jhO2B6tUXHI/+M
RPjy02i59lINMRRev56GKtcd9qO/0kUJWdZTdA2XoS82ixPvZtXQpUpuL12ab+9E
aDK8Z4RHJYYfCT3Q5vNAXaiWQ+8PTWm2QgBR/bkwSWc+NpUFgNPN9PvQi8WEg5Um
AGMCAwEAAaNjMGEwHQYDVR0OBBYEFDZh4QB8iAUJUYtEbEf/GkzJ6k8SMB8GA1Ud
IwQYMBaAFDZh4QB8iAUJUYtEbEf/GkzJ6k8SMA8GA1UdEwEB/wQFMAMBAf8wDgYD
VR0PAQH/BAQDAgIEMA0GCSqGSIb3DQEBCwUAA4ICAQB8cMqTllHc8U+qCrOlg3H7
174lmaCsbo/bJ0C17JEgMLb4kvrqsXZs01U3mB/qABg/1t5Pd5AORHARs1hhqGIC
W/nKMav574f9rZN4PC2ZlufGXb7sIdJpGiO9ctRhiLuYuly10JccUZGEHpHSYM2G
tkgYbZba6lsCPYAAP83cyDV+1aOkTf1RCp/lM0PKvmxYN10RYsK631jrleGdcdkx
oSK//mSQbgcWnmAEZrzHoF1/0gso1HZgIn0YLzVhLSA/iXCX4QT2h3J5z3znluKG
1nv8NQdxei2DIIhASWfu804CA96cQKTTlaae2fweqXjdN1/v2nqOhngNyz1361mF
mr4XmaKH/ItTwOe72NI9ZcwS1lVaCvsIkTDCEXdm9rCNPAY10iTunIHFXRh+7KPz
lHGewCq/8TOohBRn0/NNfh7uRslOSZ/xKbN9tMBtw37Z8d2vvnXq/YWdsm1+JLVw
n6yYD/yacNJBlwpddla8eaVMjsF6nBnIgQOf9zKSe06nSTqvgwUHosgOECZJZ1Eu
zbH4yswbt02tKtKEFhx+v+OTge/06V+jGsqTWLsfrOCNLuA8H++z+pUENmpqnnHo
vaI47gC+TNpkgYGkkBT6B/m/U01BuOBBTzhIlMEZq9qkDWuM2cA5kW5V3FJUcfHn
w1IdYIg2Wxg7yHcQZemFQg==
-----END CERTIFICATE-----`,
]);

function denied(reason) {
  const err = new Error(`ATTESTATION_DENIED: ${reason}`);
  err.code = 'ATTESTATION_DENIED';
  err.reason = reason;
  throw err;
}

function sha256(buf) {
  return createHash('sha256').update(buf).digest();
}

function normalizePem(pem) {
  const text = String(pem).replace(/\r\n/g, '\n').trim();
  if (!text.includes('BEGIN CERTIFICATE')) denied('pem');
  return `${text}\n`;
}

function certFromPem(pem) {
  try {
    return new X509Certificate(normalizePem(pem));
  } catch {
    denied('certificate parse');
  }
}

function spkiRawUncompressedP256(cert) {
  // cert.publicKey is already a public KeyObject; do not wrap with createPublicKey().
  const key = cert.publicKey;
  let jwk;
  try {
    jwk = key.export({format: 'jwk'});
  } catch {
    const der = key.export({type: 'spki', format: 'der'});
    jwk = createPublicKey({key: der, format: 'der', type: 'spki'}).export({format: 'jwk'});
  }
  if (jwk.kty !== 'EC' || jwk.crv !== 'P-256' || !jwk.x || !jwk.y) denied('leaf key type');
  const x = Buffer.from(jwk.x, 'base64url');
  const y = Buffer.from(jwk.y, 'base64url');
  if (x.length !== 32 || y.length !== 32) denied('leaf key size');
  return Buffer.concat([Buffer.from([0x04]), x, y]);
}

function verifyChainSignatures(certsLeafToRoot, now) {
  if (!Array.isArray(certsLeafToRoot) || certsLeafToRoot.length < 2) denied('chain length');
  for (const c of certsLeafToRoot) {
    if (!(c instanceof X509Certificate)) denied('cert type');
    const n = now ?? new Date();
    if (new Date(c.validFrom) > n || new Date(c.validTo) < n) denied('certificate validity');
  }
  const verifyWithIssuer = (child, issuer) => {
    // Node may reject cert.publicKey KeyObjects; re-wrap via SPKI DER.
    const der = issuer.publicKey.export({type: 'spki', format: 'der'});
    const key = createPublicKey({key: der, format: 'der', type: 'spki'});
    return child.verify(key);
  };
  for (let i = 0; i < certsLeafToRoot.length - 1; i++) {
    if (!verifyWithIssuer(certsLeafToRoot[i], certsLeafToRoot[i + 1])) {
      denied('certificate signature');
    }
  }
  const root = certsLeafToRoot[certsLeafToRoot.length - 1];
  if (!verifyWithIssuer(root, root)) denied('root self-signature');
}

function fingerprintSha256(cert) {
  return createHash('sha256').update(cert.raw).digest('hex');
}

function assertTrustAnchor(root, trustAnchorsPem) {
  if (!Array.isArray(trustAnchorsPem) || trustAnchorsPem.length < 1) denied('trust anchors');
  const rootFp = fingerprintSha256(root);
  const anchors = trustAnchorsPem.map((p) => fingerprintSha256(certFromPem(p)));
  if (!anchors.includes(rootFp)) denied('unknown trust anchor');
}

function mergeAuth(software, tee) {
  // Prefer TEE-enforced crypto properties when present; app id may be software.
  return {
    purposes: tee.purposes?.length ? tee.purposes : software.purposes,
    algorithm: tee.algorithm ?? software.algorithm,
    keySize: tee.keySize ?? software.keySize,
    digests: tee.digests?.length ? tee.digests : software.digests,
    ecCurve: tee.ecCurve ?? software.ecCurve,
    origin: tee.origin ?? software.origin,
    attestationApplicationId:
      tee.attestationApplicationId ?? software.attestationApplicationId,
  };
}

/**
 * @param {object} input
 * @param {'production'|'experimental'} input.mode
 * @param {string[]} input.chainPem leaf-first PEMs
 * @param {Buffer} input.extensionDer KeyDescription DER (first trusted occurrence)
 * @param {Buffer|Uint8Array} input.expectedChallenge
 * @param {Buffer|Uint8Array} input.expectedPublicKeyRaw 65-byte SEC1
 * @param {string} input.expectedPackageName
 * @param {Buffer|Uint8Array} input.expectedSigningCertDigest sha256 of app signing cert
 * @param {string[]} [input.trustAnchorsPem] required for experimental; production uses Google roots
 * @param {number} [input.minAttestationSecurityLevel]
 * @param {number} [input.minKeymasterSecurityLevel]
 * @param {Set<string>|string[]} [input.revokedSerialHex]
 * @param {Set<string>} [input.consumedChallengeHex] mutable replay set
 * @param {Date} [input.now]
 * @param {string} [input.accountId]
 * @param {string} [input.environmentId]
 * @param {string} [input.installationId]
 * @param {Map<string,string>} [input.bindingIndex] maps challengeHex -> binding key
 */
export function verifyAndroidKeyAttestation(input) {
  const mode = input.mode;
  if (mode !== 'production' && mode !== 'experimental') denied('mode');

  const trustAnchors =
    mode === 'production'
      ? GOOGLE_HARDWARE_ATTESTATION_ROOTS_PEM
      : input.trustAnchorsPem;
  if (mode === 'experimental') {
    if (!trustAnchors?.length) denied('experimental trust anchors required');
    // Refuse to treat Google hardware roots as experimental anchors.
    const googleFps = new Set(
      GOOGLE_HARDWARE_ATTESTATION_ROOTS_PEM.map((p) => fingerprintSha256(certFromPem(p))),
    );
    for (const p of trustAnchors) {
      if (googleFps.has(fingerprintSha256(certFromPem(p)))) {
        denied('google root forbidden in experimental mode');
      }
    }
  }

  const minAtt =
    input.minAttestationSecurityLevel ??
    (mode === 'production' ? SECURITY_LEVEL.TrustedEnvironment : SECURITY_LEVEL.Software);
  const minKm =
    input.minKeymasterSecurityLevel ??
    (mode === 'production' ? SECURITY_LEVEL.TrustedEnvironment : SECURITY_LEVEL.Software);
  if (mode === 'production' && minAtt < SECURITY_LEVEL.TrustedEnvironment) {
    denied('production min attestation level');
  }
  if (mode === 'production' && minKm < SECURITY_LEVEL.TrustedEnvironment) {
    denied('production min keymaster level');
  }

  const challenge = Buffer.from(input.expectedChallenge ?? []);
  if (challenge.length < 16 || challenge.length > 128) denied('challenge length');
  const challengeHex = challenge.toString('hex');
  const consumed = input.consumedChallengeHex ?? new Set();
  if (consumed.has(challengeHex)) denied('replay');

  const expectedPub = Buffer.from(input.expectedPublicKeyRaw ?? []);
  if (expectedPub.length !== 65 || expectedPub[0] !== 0x04) denied('expected public key');

  const expectedPkg = input.expectedPackageName;
  if (!expectedPkg || typeof expectedPkg !== 'string') denied('package');
  const expectedSigDig = Buffer.from(input.expectedSigningCertDigest ?? []);
  if (expectedSigDig.length !== 32) denied('signing digest');

  const chainPem = input.chainPem;
  if (!Array.isArray(chainPem) || chainPem.length < 2) denied('chain');
  const certs = chainPem.map(certFromPem);
  const now = input.now ?? new Date();
  verifyChainSignatures(certs, now);
  assertTrustAnchor(certs[certs.length - 1], trustAnchors);

  const revoked = new Set(
    [...(input.revokedSerialHex ?? [])].map((s) =>
      String(s).toLowerCase().replace(/^0x/, '').replace(/^0+/, '') || '0',
    ),
  );
  for (const c of certs) {
    // Node may expose serialNumber as decimal or hex depending on version/value.
    const raw = String(c.serialNumber);
    const serial = (/^[0-9]+$/.test(raw) ? BigInt(raw).toString(16) : raw.toLowerCase())
      .replace(/^0+/, '') || '0';
    if (revoked.has(serial)) denied('revoked certificate');
  }

  if (!input.extensionDer) denied('missing attestation extension');
  let description;
  try {
    description = unwrapExtensionOctet(input.extensionDer);
  } catch (e) {
    denied(`malformed extension:${e.message}`);
  }

  if (!challenge.equals(description.attestationChallenge)) denied('challenge mismatch');
  if (description.attestationSecurityLevel < minAtt) denied('attestation security level');
  if (description.keymasterSecurityLevel < minKm) denied('keymaster security level');
  // Elevation attempt: experimental Software chain presented under production policy is already denied by anchor.
  if (
    mode === 'experimental' &&
    description.attestationSecurityLevel >= SECURITY_LEVEL.TrustedEnvironment &&
    !input.allowElevatedExperimental
  ) {
    // Fixtures may encode TEE levels only when explicitly allowed; default deny fake elevation.
    denied('experimental security elevation');
  }

  const auth = mergeAuth(description.softwareEnforced, description.teeEnforced);
  if (!auth.purposes.includes(2)) denied('purpose');
  if (auth.algorithm !== 3) denied('algorithm');
  if (auth.keySize !== 256) denied('key size');
  if (!auth.digests.includes(4)) denied('digest');
  if (auth.ecCurve !== 1) denied('curve');
  if (auth.origin !== 0) denied('origin');
  if (!auth.attestationApplicationId) denied('application id');
  const pkg = auth.attestationApplicationId.packages[0].packageName;
  const dig = auth.attestationApplicationId.signatureDigests[0];
  if (pkg !== expectedPkg) denied('package mismatch');
  if (!dig.equals(expectedSigDig)) denied('signing certificate digest mismatch');

  const leafPub = spkiRawUncompressedP256(certs[0]);
  if (!leafPub.equals(expectedPub)) denied('public key mismatch');

  // Binding isolation: optional durable index ties challenge to account/env/install.
  const bindingKey = [
    input.accountId ?? '',
    input.environmentId ?? '',
    input.installationId ?? '',
    expectedPub.toString('hex'),
  ].join('|');
  if (input.bindingIndex) {
    const prior = input.bindingIndex.get(challengeHex);
    if (prior && prior !== bindingKey) denied('binding isolation');
    input.bindingIndex.set(challengeHex, bindingKey);
  }

  // Consume challenge after all checks (replay protection).
  consumed.add(challengeHex);

  return Object.freeze({
    mode,
    attestationSecurityLevel: description.attestationSecurityLevel,
    keymasterSecurityLevel: description.keymasterSecurityLevel,
    packageName: pkg,
    publicKeyHash: sha256(leafPub).toString('hex'),
    challengeHash: sha256(challenge).toString('hex'),
    rootFingerprint: fingerprintSha256(certs[certs.length - 1]),
  });
}

export {SECURITY_LEVEL, ATTESTATION_OID, denied, certFromPem, fingerprintSha256, sha256};
