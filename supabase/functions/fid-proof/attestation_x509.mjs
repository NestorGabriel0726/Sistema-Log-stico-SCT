// X.509 helpers for I6: extension extraction from signed cert DER and
// OpenSSL-backed chain validation. Fail closed.
import {spawnSync} from 'node:child_process';
import {mkdtempSync, writeFileSync, rmSync, mkdirSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {X509Certificate, createHash} from 'node:crypto';

function fail(msg) {
  const err = new Error(`ATTESTATION_X509_DENIED: ${msg}`);
  err.code = 'ATTESTATION_X509_DENIED';
  throw err;
}

function encLen(n) {
  if (n < 0x80) return Buffer.from([n]);
  if (n < 0x100) return Buffer.from([0x81, n]);
  if (n < 0x10000) return Buffer.from([0x82, (n >> 8) & 255, n & 255]);
  fail('length');
}

export function encodeOid(oid) {
  const parts = String(oid).split('.').map((x) => Number(x));
  if (parts.length < 2 || parts.some((n) => !Number.isInteger(n) || n < 0)) fail('oid');
  const body = [];
  body.push(40 * parts[0] + parts[1]);
  for (const n of parts.slice(2)) {
    const stack = [];
    let v = n;
    stack.unshift(v & 0x7f);
    v >>= 7;
    while (v > 0) {
      stack.unshift((v & 0x7f) | 0x80);
      v >>= 7;
    }
    body.push(...stack);
  }
  return Buffer.concat([Buffer.from([0x06]), encLen(body.length), Buffer.from(body)]);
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
    for (;;) {
      if (next >= buf.length) fail('tag');
      const b = buf[next++];
      tagNumber = (tagNumber << 7) | (b & 0x7f);
      if (!(b & 0x80)) break;
    }
  }
  return {cls, constructed, tagNumber, next};
}

function readLen(buf, i) {
  if (i >= buf.length) fail('truncated');
  const b = buf[i];
  if (b < 0x80) return {len: b, next: i + 1};
  const n = b & 0x7f;
  if (n < 1 || n > 3) fail('len');
  let len = 0;
  for (let k = 0; k < n; k++) len = (len << 8) | buf[i + 1 + k];
  return {len, next: i + 1 + n};
}

function readTlv(buf, i) {
  const tag = readTag(buf, i);
  const {len, next} = readLen(buf, tag.next);
  const end = next + len;
  if (end > buf.length) fail('truncated');
  return {...tag, value: buf.subarray(next, end), next: end};
}

/**
 * Normalize certificate serial as lowercase hex with leading zeros stripped.
 * Node's X509Certificate.serialNumber is hex; never reinterpret digit-only
 * strings as decimal (Android CRL matching rule).
 */
export function serialNumberHex(cert) {
  const raw = String(cert.serialNumber || '').trim().toLowerCase().replace(/^0x/, '');
  if (!raw) fail('empty serial');
  if (!/^[0-9a-f]+$/.test(raw)) fail('ambiguous serial');
  return raw.replace(/^0+/, '') || '0';
}

/** Normalize an openssl -serial value (already hex) the same way. */
export function normalizeSerialHex(value) {
  const raw = String(value || '').trim().toLowerCase().replace(/^0x/, '').replace(/^serial=/i, '');
  if (!raw) fail('empty serial');
  if (!/^[0-9a-f]+$/.test(raw)) fail('ambiguous serial');
  return raw.replace(/^0+/, '') || '0';
}

/** Exactly one CERTIFICATE PEM block per entry. */
export function assertSinglePemCertificate(pem) {
  const text = String(pem);
  const begins = text.match(/-----BEGIN CERTIFICATE-----/g) || [];
  const ends = text.match(/-----END CERTIFICATE-----/g) || [];
  if (begins.length !== 1 || ends.length !== 1) fail('multiple certificates in pem entry');
  if (!text.includes('BEGIN CERTIFICATE')) fail('malformed chain');
  return text;
}

/**
 * Extract extnValue octets for OID from a certificate's signed TBS.
 * Returns null if absent.
 */
export function extractExtensionValue(certDer, oid) {
  const der = Buffer.from(certDer);
  const cert = readTlv(der, 0);
  if (cert.cls !== 0 || cert.tagNumber !== 16 || cert.next !== der.length) fail('cert sequence');
  const tbs = readTlv(cert.value, 0);
  if (tbs.cls !== 0 || tbs.tagNumber !== 16) fail('tbs');
  let i = 0;
  let t = readTlv(tbs.value, i);
  if (t.cls === 0x80 && t.tagNumber === 0) i = t.next;
  for (let step = 0; step < 6; step++) {
    t = readTlv(tbs.value, i);
    i = t.next;
  }
  if (i >= tbs.value.length) return null;
  t = readTlv(tbs.value, i);
  if (t.cls === 0x80 && t.tagNumber === 1) {
    i = t.next;
    if (i >= tbs.value.length) return null;
    t = readTlv(tbs.value, i);
  }
  if (t.cls === 0x80 && t.tagNumber === 2) {
    i = t.next;
    if (i >= tbs.value.length) return null;
    t = readTlv(tbs.value, i);
  }
  if (!(t.cls === 0x80 && t.tagNumber === 3)) return null;
  const extsSeq = readTlv(t.value, 0);
  if (extsSeq.cls !== 0 || extsSeq.tagNumber !== 16 || extsSeq.next !== t.value.length) {
    fail('extensions');
  }
  const want = encodeOid(oid);
  let p = 0;
  while (p < extsSeq.value.length) {
    const ext = readTlv(extsSeq.value, p);
    if (ext.cls !== 0 || ext.tagNumber !== 16) fail('extension');
    const oidTlv = readTlv(ext.value, 0);
    if (oidTlv.cls !== 0 || oidTlv.tagNumber !== 6) fail('ext oid');
    const encodedOidInExt = ext.value.subarray(0, oidTlv.next);
    let next = oidTlv.next;
    let critical = false;
    const maybe = readTlv(ext.value, next);
    if (maybe.cls === 0 && maybe.tagNumber === 1) {
      critical = maybe.value[0] === 0xff;
      next = maybe.next;
    }
    const val = readTlv(ext.value, next);
    if (val.cls !== 0 || val.tagNumber !== 4 || val.next !== ext.value.length) fail('extnValue');
    if (encodedOidInExt.equals(want)) {
      return {value: Buffer.from(val.value), critical};
    }
    p = ext.next;
  }
  return null;
}

/**
 * Walk root→leaf; return first attestation extension and the cert that carries it.
 * certsLeafToRoot: [leaf, ..., root]
 */
export function findFirstAttestationExtension(certsLeafToRoot, oid) {
  if (!Array.isArray(certsLeafToRoot) || certsLeafToRoot.length < 2) fail('chain');
  for (let i = certsLeafToRoot.length - 1; i >= 0; i--) {
    const cert = certsLeafToRoot[i];
    if (!(cert instanceof X509Certificate)) fail('cert type');
    const found = extractExtensionValue(cert.raw, oid);
    if (found) {
      return {
        cert,
        certIndexFromLeaf: i,
        extensionValue: found.value,
        critical: found.critical,
      };
    }
  }
  return null;
}

function openssl(args, {timeoutMs = 10_000, maxBuffer = 2 * 1024 * 1024} = {}) {
  const r = spawnSync('openssl', args, {
    encoding: 'utf8',
    maxBuffer,
    timeout: timeoutMs,
  });
  if (r.error) fail(`openssl spawn:${r.error.message}`);
  if (r.signal) fail(`openssl signal:${r.signal}`);
  if (r.status !== 0) {
    fail(`openssl ${args[0]}: ${(r.stderr || r.stdout || '').slice(0, 400)}`);
  }
  return r.stdout;
}

function opensslText(pemPath) {
  return openssl(['x509', '-in', pemPath, '-noout', '-text']);
}

function derFingerprint(cert) {
  return createHash('sha256').update(cert.raw).digest('hex');
}

/** Normalize DNs for OpenSSL vs Node subject comparison. */
export function normalizeDn(value) {
  return String(value || '')
    .replace(/\(untrusted\)/gi, '')
    .replace(/\s+/g, '')
    .toLowerCase();
}

/**
 * Require exact correspondence between OpenSSL -show_chain depths and the
 * interpreted leaf→root certificate array. No permissive short-path fallback.
 */
export function assertOpensslVerifiedPath(combinedOutput, certsLeafToRoot) {
  if (!Array.isArray(certsLeafToRoot) || certsLeafToRoot.length < 2) fail('chain');
  const depthLines = [...String(combinedOutput).matchAll(/^depth=(\d+)\s*:\s*(.+)$/gim)];
  if (depthLines.length !== certsLeafToRoot.length) {
    fail(
      `openssl chain path mismatch: got ${depthLines.length} depth lines, expected ${certsLeafToRoot.length}`,
    );
  }
  for (let i = 0; i < depthLines.length; i++) {
    const depth = Number(depthLines[i][1]);
    if (depth !== i) fail(`openssl chain depth order:${depth}!=${i}`);
    const opensslDn = normalizeDn(depthLines[i][2]);
    const expectedDn = normalizeDn(certsLeafToRoot[i].subject);
    if (!opensslDn || !expectedDn || opensslDn !== expectedDn) {
      fail(`openssl chain subject mismatch at depth ${i}`);
    }
  }
}

/**
 * Full chain validation against ONLY the provided trust tip (no system roots).
 * Interpreted certs must match the OpenSSL-verified path (-show_chain).
 */
export function validateCertificateChain(
  chainPem,
  {now, maxDepth = 8, maxPemBytes = 65536, opensslTimeoutMs = 10_000} = {},
) {
  if (!Array.isArray(chainPem) || chainPem.length < 2) fail('chain length');
  if (chainPem.length > maxDepth) fail('chain depth');

  const normalized = chainPem.map((p) => {
    if (typeof p !== 'string' || p.length > maxPemBytes) fail('certificate size');
    return assertSinglePemCertificate(p);
  });

  const certs = normalized.map((p) => {
    try {
      return new X509Certificate(p);
    } catch {
      fail('certificate parse');
    }
  });

  // DER identity duplicates (not whitespace-normalized PEM text).
  const derIds = new Set(certs.map(derFingerprint));
  if (derIds.size !== certs.length) fail('duplicate certificate');

  const n = now ?? new Date();
  for (const c of certs) {
    if (new Date(c.validFrom) > n || new Date(c.validTo) < n) fail('certificate validity');
  }
  for (let i = 0; i < certs.length - 1; i++) {
    if (certs[i].issuer !== certs[i + 1].subject) fail('issuer subject mismatch');
  }
  const root = certs[certs.length - 1];
  if (root.issuer !== root.subject) fail('root not self-issued');

  const dir = mkdtempSync(join(tmpdir(), 'sct-x509-'));
  try {
    // Restrictive temp dir permissions.
    mkdirSync(dir, {recursive: true, mode: 0o700});
    const paths = normalized.map((pem, idx) => {
      const p = join(dir, `c${idx}.pem`);
      writeFileSync(p, pem, {mode: 0o600});
      return p;
    });
    const leaf = paths[0];
    const ca = paths[paths.length - 1];
    // Trust ONLY the configured tip: disable default system CA stores.
    const args = [
      'verify',
      '-CAfile',
      ca,
      '-no-CAfile',
      '-no-CApath',
      '-no-CAstore',
      '-x509_strict',
      '-show_chain',
    ];
    for (let i = 1; i < paths.length - 1; i++) {
      args.push('-untrusted', paths[i]);
    }
    args.push(leaf);
    const out = spawnSync('openssl', args, {
      encoding: 'utf8',
      maxBuffer: 2 * 1024 * 1024,
      timeout: opensslTimeoutMs,
    });
    if (out.error) fail(`openssl spawn:${out.error.message}`);
    if (out.signal) fail(`openssl signal:${out.signal}`);
    const combined = `${out.stdout || ''}\n${out.stderr || ''}`;
    if (out.status !== 0 || !combined.includes(': OK')) {
      fail(`chain verify:${combined.slice(0, 300)}`);
    }

    assertOpensslVerifiedPath(combined, certs);

    for (let i = 1; i < paths.length; i++) {
      const text = opensslText(paths[i]);
      if (!/CA:\s*TRUE/i.test(text)) fail('issuer basicConstraints CA');
      if (/X509v3 Key Usage/i.test(text) && !/Certificate Sign/i.test(text)) {
        fail('issuer keyUsage');
      }
    }
    const leafText = opensslText(leaf);
    if (/Basic Constraints:[\s\S]*?\bCA:\s*TRUE/i.test(leafText)) fail('leaf is CA');
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
  return certs;
}
