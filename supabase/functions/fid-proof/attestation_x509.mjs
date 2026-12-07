// X.509 helpers for I6: extension extraction from signed cert DER and
// OpenSSL-backed chain validation. Fail closed.
import {spawnSync} from 'node:child_process';
import {mkdtempSync, writeFileSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {X509Certificate} from 'node:crypto';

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

function opensslText(pemPath) {
  const r = spawnSync('openssl', ['x509', '-in', pemPath, '-noout', '-text'], {
    encoding: 'utf8',
    maxBuffer: 10 * 1024 * 1024,
  });
  if (r.status !== 0) fail(`openssl text: ${(r.stderr || '').slice(0, 300)}`);
  return r.stdout;
}

/**
 * Full chain validation: parse, temporal validity, issuer/subject linkage,
 * OpenSSL cryptographic verify (-x509_strict), CA basicConstraints / keyUsage
 * on issuers, leaf must not be CA, depth/size/duplicates.
 */
export function validateCertificateChain(chainPem, {now, maxDepth = 8, maxPemBytes = 65536} = {}) {
  if (!Array.isArray(chainPem) || chainPem.length < 2) fail('chain length');
  if (chainPem.length > maxDepth) fail('chain depth');
  for (const p of chainPem) {
    if (typeof p !== 'string' || p.length > maxPemBytes) fail('certificate size');
    if (!p.includes('BEGIN CERTIFICATE')) fail('malformed chain');
  }
  const uniq = new Set(chainPem.map((p) => String(p).replace(/\s+/g, '')));
  if (uniq.size !== chainPem.length) fail('duplicate certificate');

  const certs = chainPem.map((p) => {
    try {
      return new X509Certificate(p);
    } catch {
      fail('certificate parse');
    }
  });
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
    const paths = chainPem.map((pem, idx) => {
      const p = join(dir, `c${idx}.pem`);
      writeFileSync(p, pem);
      return p;
    });
    const leaf = paths[0];
    const ca = paths[paths.length - 1];
    const args = ['verify', '-CAfile', ca, '-x509_strict'];
    for (let i = 1; i < paths.length - 1; i++) {
      args.push('-untrusted', paths[i]);
    }
    args.push(leaf);
    const out = spawnSync('openssl', args, {encoding: 'utf8'});
    if (out.status !== 0 || !String(out.stdout).includes(': OK')) {
      fail(`chain verify:${(out.stderr || out.stdout || '').slice(0, 300)}`);
    }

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
