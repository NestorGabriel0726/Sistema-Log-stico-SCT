// Minimal DER helpers for Android Key Attestation extension OID
// 1.3.6.1.4.1.11129.2.1.17 (KeyDescription). Fail closed on ambiguity.
const ATTESTATION_OID = '1.3.6.1.4.1.11129.2.1.17';
const SECURITY_LEVEL = Object.freeze({Software: 0, TrustedEnvironment: 1, StrongBox: 2});
const VERIFIED_BOOT_STATE = Object.freeze({
  Verified: 0,
  SelfSigned: 1,
  Unverified: 2,
  Failed: 3,
});

function fail(msg) {
  throw new Error(`ATTESTATION_ASN1_DENIED: ${msg}`);
}

function encLen(n) {
  if (!Number.isInteger(n) || n < 0) fail('length');
  if (n < 0x80) return Buffer.from([n]);
  if (n < 0x100) return Buffer.from([0x81, n]);
  if (n < 0x10000) return Buffer.from([0x82, (n >> 8) & 255, n & 255]);
  fail('length too large');
}

function contextTagBytes(tagNumber, constructed) {
  if (!Number.isInteger(tagNumber) || tagNumber < 0) fail('tag');
  const head = 0x80 | (constructed ? 0x20 : 0);
  if (tagNumber < 31) return Buffer.from([head | tagNumber]);
  const bytes = [];
  let n = tagNumber;
  bytes.unshift(n & 0x7f);
  n >>= 7;
  while (n > 0) {
    bytes.unshift((n & 0x7f) | 0x80);
    n >>= 7;
  }
  return Buffer.from([head | 0x1f, ...bytes]);
}

function tlvTag(tagBytes, body) {
  const b = Buffer.isBuffer(body) ? body : Buffer.from(body);
  return Buffer.concat([tagBytes, encLen(b.length), b]);
}

function tlv(tag, body) {
  return tlvTag(Buffer.from([tag]), body);
}

function integer(n) {
  if (!Number.isInteger(n) || n < 0 || n > 0xffffffff) fail('integer');
  let hex = n.toString(16);
  if (hex.length % 2) hex = `0${hex}`;
  let buf = Buffer.from(hex, 'hex');
  if (buf[0] & 0x80) buf = Buffer.concat([Buffer.from([0]), buf]);
  return tlv(0x02, buf);
}

/** ASN.1 ENUMERATED (universal tag 10). Used for SecurityLevel / VerifiedBootState. */
function enumerated(n) {
  if (!Number.isInteger(n) || n < 0 || n > 0xffffffff) fail('enumerated');
  let hex = n.toString(16);
  if (hex.length % 2) hex = `0${hex}`;
  let buf = Buffer.from(hex, 'hex');
  if (buf[0] & 0x80) buf = Buffer.concat([Buffer.from([0]), buf]);
  return tlv(0x0a, buf);
}

function octetString(bytes) {
  return tlv(0x04, Buffer.from(bytes));
}

function boolean(value) {
  return tlv(0x01, Buffer.from([value ? 0xff : 0x00]));
}

/** Android schema: verifiedBootHash required for attestationVersion >= 3. */
function rootOfTrustRequiresHash(attestationVersion) {
  return Number(attestationVersion) >= 3;
}

function encodeRootOfTrust({
  verifiedBootKey = Buffer.alloc(32, 0x11),
  deviceLocked = true,
  verifiedBootState = VERIFIED_BOOT_STATE.Verified,
  verifiedBootHash,
  attestationVersion = 200,
} = {}) {
  if (!Buffer.isBuffer(verifiedBootKey) && !(verifiedBootKey instanceof Uint8Array)) {
    fail('verifiedBootKey');
  }
  if (![0, 1, 2, 3].includes(verifiedBootState)) fail('verifiedBootState');
  const parts = [
    octetString(verifiedBootKey),
    boolean(Boolean(deviceLocked)),
    // Official schema: VerifiedBootState ::= ENUMERATED
    enumerated(verifiedBootState),
  ];
  const requireHash = rootOfTrustRequiresHash(attestationVersion);
  if (requireHash) {
    if (verifiedBootHash == null) fail('verifiedBootHash required');
    parts.push(octetString(verifiedBootHash));
  } else if (verifiedBootHash != null) {
    fail('verifiedBootHash unexpected');
  }
  return sequence(parts);
}

function parseRootOfTrust(body, {attestationVersion} = {}) {
  const seq = readSequence(body, 0);
  if (seq.next !== body.length) fail('rootOfTrust trailing');
  let i = 0;
  const key = readOctet(seq.body, i); i = key.next;
  const locked = readTlv(seq.body, i);
  if (locked.cls !== 0 || locked.tagNumber !== 1 || locked.value.length !== 1) {
    fail('deviceLocked');
  }
  i = locked.next;
  // ENUMERATED only — INTEGER encoding of VerifiedBootState is rejected (C12).
  const state = readEnumerated(seq.body, i); i = state.next;
  let verifiedBootHash = null;
  if (i < seq.body.length) {
    const hash = readOctet(seq.body, i);
    i = hash.next;
    verifiedBootHash = hash.bytes;
  }
  if (i !== seq.body.length) fail('rootOfTrust extra');
  if (![0, 1, 2, 3].includes(state.n)) fail('verifiedBootState');
  if (attestationVersion != null) {
    const requireHash = rootOfTrustRequiresHash(attestationVersion);
    if (requireHash && !verifiedBootHash) fail('verifiedBootHash required');
    if (!requireHash && verifiedBootHash) fail('verifiedBootHash unexpected');
  }
  return {
    verifiedBootKey: key.bytes,
    deviceLocked: locked.value[0] !== 0x00,
    verifiedBootState: state.n,
    verifiedBootHash,
  };
}

function sequence(parts) {
  return tlv(0x30, Buffer.concat(parts.map((p) => Buffer.from(p))));
}

function setOf(parts) {
  return tlv(0x31, Buffer.concat(parts.map((p) => Buffer.from(p))));
}

function context(tagNumber, constructed, body) {
  return tlvTag(contextTagBytes(tagNumber, constructed), body);
}

function encodeAttestationApplicationId({packageName, version = 1, signatureDigest}) {
  const pkg = sequence([octetString(Buffer.from(packageName, 'utf8')), integer(version)]);
  const dig = octetString(Buffer.from(signatureDigest));
  return sequence([setOf([pkg]), setOf([dig])]);
}

function encodeAuthorizationList(
  {
    purposes,
    algorithm,
    keySize,
    digests,
    ecCurve,
    origin,
    packageName,
    signatureDigest,
    rootOfTrust,
  } = {},
  {attestationVersion = 200} = {},
) {
  // No implicit defaults: callers must pass fields explicitly so tests can
  // encode sparse teeEnforced lists (C7).
  const out = [];
  if (purposes) out.push(context(1, true, setOf(purposes.map(integer))));
  if (algorithm != null) out.push(context(2, true, integer(algorithm)));
  if (keySize != null) out.push(context(3, true, integer(keySize)));
  if (digests) out.push(context(5, true, setOf(digests.map(integer))));
  if (ecCurve != null) out.push(context(10, true, integer(ecCurve)));
  if (origin != null) out.push(context(702, true, integer(origin)));
  if (rootOfTrust) {
    out.push(
      context(
        704,
        true,
        encodeRootOfTrust({...rootOfTrust, attestationVersion}),
      ),
    );
  }
  if (packageName && signatureDigest) {
    out.push(
      context(
        709,
        true,
        octetString(encodeAttestationApplicationId({packageName, signatureDigest})),
      ),
    );
  }
  return sequence(out);
}

function encodeEmptyAuthorizationList() {
  return sequence([]);
}

function encodeKeyDescription({
  attestationVersion = 200,
  attestationSecurityLevel = SECURITY_LEVEL.Software,
  keymasterVersion = 41,
  keymasterSecurityLevel = SECURITY_LEVEL.Software,
  attestationChallenge,
  uniqueId = Buffer.alloc(0),
  softwareEnforced = {},
  teeEnforced = null,
}) {
  if (!Buffer.isBuffer(attestationChallenge) && !(attestationChallenge instanceof Uint8Array)) {
    fail('challenge required');
  }
  const challenge = Buffer.from(attestationChallenge);
  if (challenge.length < 16 || challenge.length > 128) fail('challenge length');
  const authOpts = {attestationVersion};
  return sequence([
    integer(attestationVersion),
    // Official schema: SecurityLevel ::= ENUMERATED
    enumerated(attestationSecurityLevel),
    integer(keymasterVersion),
    enumerated(keymasterSecurityLevel),
    octetString(challenge),
    octetString(uniqueId),
    encodeAuthorizationList(softwareEnforced, authOpts),
    teeEnforced == null
      ? encodeEmptyAuthorizationList()
      : encodeAuthorizationList(teeEnforced, authOpts),
  ]);
}

function readTag(buf, i) {
  if (i >= buf.length) fail('truncated');
  const b0 = buf[i];
  const cls = b0 & 0xc0;
  const constructed = (b0 & 0x20) !== 0;
  let tagNumber = b0 & 0x1f;
  let next = i + 1;
  if (tagNumber === 0x1f) {
    tagNumber = 0;
    let guard = 0;
    for (;;) {
      if (next >= buf.length || guard++ > 4) fail('tag');
      const b = buf[next++];
      tagNumber = (tagNumber << 7) | (b & 0x7f);
      if (!(b & 0x80)) break;
    }
  }
  return {cls, constructed, tagNumber, next, tagStart: i};
}

function readLen(buf, i) {
  if (i >= buf.length) fail('truncated');
  const b = buf[i];
  if (b < 0x80) return {len: b, next: i + 1};
  const n = b & 0x7f;
  if (n < 1 || n > 2) fail('len form');
  let len = 0;
  for (let k = 0; k < n; k++) len = (len << 8) | buf[i + 1 + k];
  if (len < 0x80 && n === 1) fail('non-canonical len');
  return {len, next: i + 1 + n};
}

function readTlv(buf, i) {
  const tag = readTag(buf, i);
  const {len, next} = readLen(buf, tag.next);
  const end = next + len;
  if (end > buf.length) fail('truncated');
  return {
    cls: tag.cls,
    constructed: tag.constructed,
    tagNumber: tag.tagNumber,
    universalTag: tag.cls === 0 ? tag.tagNumber : null,
    value: buf.subarray(next, end),
    next: end,
  };
}

function readInteger(buf, i) {
  const t = readTlv(buf, i);
  // Universal INTEGER tag number is 2.
  if (t.cls !== 0 || t.tagNumber !== 2) fail('expected integer');
  if (t.value.length < 1 || t.value.length > 5) fail('integer size');
  if (t.value[0] & 0x80) fail('negative integer');
  if (t.value.length > 1 && t.value[0] === 0 && !(t.value[1] & 0x80)) fail('redundant integer');
  let n = 0;
  for (const b of t.value) n = (n << 8) | b;
  return {n, next: t.next};
}

function readEnumerated(buf, i) {
  const t = readTlv(buf, i);
  // Universal ENUMERATED tag number is 10 — do not accept INTEGER (tag 2).
  if (t.cls !== 0 || t.tagNumber !== 10) fail('expected enumerated');
  if (t.value.length < 1 || t.value.length > 5) fail('enumerated size');
  if (t.value[0] & 0x80) fail('negative enumerated');
  if (t.value.length > 1 && t.value[0] === 0 && !(t.value[1] & 0x80)) fail('redundant enumerated');
  let n = 0;
  for (const b of t.value) n = (n << 8) | b;
  return {n, next: t.next};
}

function readOctet(buf, i) {
  const t = readTlv(buf, i);
  // Universal OCTET STRING tag number is 4.
  if (t.cls !== 0 || t.tagNumber !== 4) fail('expected octet');
  return {bytes: Buffer.from(t.value), next: t.next};
}

function readSequence(buf, i) {
  const t = readTlv(buf, i);
  // Universal SEQUENCE tag number is 16 (0x10), encoded as 0x30.
  if (t.cls !== 0 || t.tagNumber !== 16) fail('expected sequence');
  return {body: t.value, next: t.next};
}

function readSet(buf, i) {
  const t = readTlv(buf, i);
  // Universal SET tag number is 17 (0x11), encoded as 0x31.
  if (t.cls !== 0 || t.tagNumber !== 17) fail('expected set');
  return {body: t.value, next: t.next};
}

function parseAuthorizationList(body, {attestationVersion} = {}) {
  const out = {
    purposes: [],
    algorithm: null,
    keySize: null,
    digests: [],
    ecCurve: null,
    origin: null,
    rootOfTrust: null,
    attestationApplicationId: null,
  };
  let i = 0;
  const seen = new Set();
  while (i < body.length) {
    const t = readTlv(body, i);
    if (t.cls !== 0x80) fail('auth class');
    const num = t.tagNumber;
    if (seen.has(num)) fail(`duplicate auth tag ${num}`);
    seen.add(num);
    if (num === 1) {
      let p = 0;
      const set = readSet(t.value, 0);
      if (set.next !== t.value.length) fail('purpose set');
      while (p < set.body.length) {
        const v = readInteger(set.body, p);
        out.purposes.push(v.n);
        p = v.next;
      }
    } else if (num === 2) {
      const v = readInteger(t.value, 0);
      if (v.next !== t.value.length) fail('algorithm trailing');
      out.algorithm = v.n;
    } else if (num === 3) {
      const v = readInteger(t.value, 0);
      if (v.next !== t.value.length) fail('keySize trailing');
      out.keySize = v.n;
    } else if (num === 5) {
      let p = 0;
      const set = readSet(t.value, 0);
      if (set.next !== t.value.length) fail('digest set');
      while (p < set.body.length) {
        const v = readInteger(set.body, p);
        out.digests.push(v.n);
        p = v.next;
      }
    } else if (num === 10) {
      const v = readInteger(t.value, 0);
      if (v.next !== t.value.length) fail('ecCurve trailing');
      out.ecCurve = v.n;
    } else if (num === 702) {
      const v = readInteger(t.value, 0);
      if (v.next !== t.value.length) fail('origin trailing');
      out.origin = v.n;
    } else if (num === 704) {
      out.rootOfTrust = parseRootOfTrust(t.value, {attestationVersion});
    } else if (num === 709) {
      const oct = readOctet(t.value, 0);
      if (oct.next !== t.value.length) fail('appId trailing');
      out.attestationApplicationId = parseAttestationApplicationId(oct.bytes);
    } else {
      // Unknown authorization tags fail closed (C12).
      fail(`unsupported auth tag ${num}`);
    }
    i = t.next;
  }
  return out;
}

function parseAttestationApplicationId(bytes) {
  const seq = readSequence(bytes, 0);
  if (seq.next !== bytes.length) fail('appId trailing');
  let i = 0;
  const pkgs = readSet(seq.body, i);
  i = pkgs.next;
  const digs = readSet(seq.body, i);
  if (digs.next !== seq.body.length) fail('digest set');
  const packages = [];
  let p = 0;
  while (p < pkgs.body.length) {
    const one = readSequence(pkgs.body, p);
    const name = readOctet(one.body, 0);
    const ver = readInteger(one.body, name.next);
    if (ver.next !== one.body.length) fail('package trailing');
    packages.push({packageName: name.bytes.toString('utf8'), version: ver.n});
    p = one.next;
  }
  const signatureDigests = [];
  p = 0;
  while (p < digs.body.length) {
    const d = readOctet(digs.body, p);
    signatureDigests.push(Buffer.from(d.bytes));
    p = d.next;
  }
  if (packages.length !== 1 || signatureDigests.length !== 1) fail('appId cardinality');
  return {packages, signatureDigests};
}

function parseKeyDescription(der) {
  const buf = Buffer.from(der);
  const seq = readSequence(buf, 0);
  if (seq.next !== buf.length) fail('keyDescription trailing');
  let i = 0;
  const attestationVersion = readInteger(seq.body, i); i = attestationVersion.next;
  // SecurityLevel must be ENUMERATED (reject INTEGER-encoded levels).
  const attestationSecurityLevel = readEnumerated(seq.body, i); i = attestationSecurityLevel.next;
  const keymasterVersion = readInteger(seq.body, i); i = keymasterVersion.next;
  const keymasterSecurityLevel = readEnumerated(seq.body, i); i = keymasterSecurityLevel.next;
  const attestationChallenge = readOctet(seq.body, i); i = attestationChallenge.next;
  const uniqueId = readOctet(seq.body, i); i = uniqueId.next;
  const software = readSequence(seq.body, i); i = software.next;
  const tee = readSequence(seq.body, i); i = tee.next;
  if (i !== seq.body.length) fail('keyDescription extra fields');
  for (const lvl of [attestationSecurityLevel.n, keymasterSecurityLevel.n]) {
    if (![0, 1, 2].includes(lvl)) fail('security level');
  }
  const authOpts = {attestationVersion: attestationVersion.n};
  return {
    attestationVersion: attestationVersion.n,
    attestationSecurityLevel: attestationSecurityLevel.n,
    keymasterVersion: keymasterVersion.n,
    keymasterSecurityLevel: keymasterSecurityLevel.n,
    attestationChallenge: attestationChallenge.bytes,
    uniqueId: uniqueId.bytes,
    softwareEnforced: parseAuthorizationList(software.body, authOpts),
    teeEnforced: parseAuthorizationList(tee.body, authOpts),
  };
}

function unwrapExtensionOctet(extValue) {
  const buf = Buffer.from(extValue);
  try {
    return parseKeyDescription(buf);
  } catch {
    const oct = readOctet(buf, 0);
    if (oct.next !== buf.length) fail('extension wrapper');
    return parseKeyDescription(oct.bytes);
  }
}

export {
  ATTESTATION_OID,
  SECURITY_LEVEL,
  VERIFIED_BOOT_STATE,
  encodeKeyDescription,
  encodeAuthorizationList,
  encodeAttestationApplicationId,
  encodeRootOfTrust,
  parseRootOfTrust,
  parseKeyDescription,
  unwrapExtensionOctet,
  rootOfTrustRequiresHash,
  enumerated,
  integer,
};
