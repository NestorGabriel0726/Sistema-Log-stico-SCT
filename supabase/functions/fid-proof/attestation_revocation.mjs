// I9 — experimental attestation revocation contracts (fixture-only).
// Parses the Google Key Attestation status JSON *schema* from isolated fixtures.
// Does NOT fetch https://android.googleapis.com/attestation/status (I13).
import {serialNumberHex} from './attestation_x509.mjs';

export const I9_REVOCATION_SOURCE = Object.freeze({
  kind: 'fixture-status-json',
  liveFeedWired: false,
  officialUrl: 'https://android.googleapis.com/attestation/status',
  reason: 'I9 validates schema/availability/freshness/serials with fixtures only; live CRL is I13',
});

function denied(reason) {
  const err = new Error(`ATTESTATION_DENIED: ${reason}`);
  err.code = 'ATTESTATION_DENIED';
  err.reason = reason;
  throw err;
}

function normalizeSerial(raw) {
  const s = String(raw).toLowerCase().replace(/^0x/, '');
  if (!/^[0-9a-f]+$/.test(s)) denied('ambiguous revoked serial');
  return s.replace(/^0+/, '') || '0';
}

const STATUS_REVOKED = new Set(['REVOKED', 'SUSPENDED']);

/**
 * Parse Google attestation status document (entries map).
 * Fail-closed on malformed documents. Digits-only hex serials stay hex.
 *
 * @param {string|object} doc
 * @param {{ fetchedAt?: Date|string|number, now?: Date|string|number, maxAgeMs?: number }} [opts]
 */
export function parseAttestationStatusDocument(doc, opts = {}) {
  let parsed = doc;
  if (typeof doc === 'string') {
    try {
      parsed = JSON.parse(doc);
    } catch {
      denied('revocation document malformed');
    }
  }
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
    denied('revocation document malformed');
  }
  const entries = parsed.entries;
  if (!entries || typeof entries !== 'object' || Array.isArray(entries)) {
    denied('revocation entries required');
  }

  const revokedSerialHex = [];
  const suspendedSerialHex = [];
  for (const [serial, meta] of Object.entries(entries)) {
    const norm = normalizeSerial(serial);
    if (!meta || typeof meta !== 'object' || Array.isArray(meta)) {
      denied('revocation entry malformed');
    }
    const status = String(meta.status || '');
    if (!STATUS_REVOKED.has(status) && status !== 'UNREVOKED') {
      // Unknown statuses fail closed rather than silently allowing.
      denied('revocation status unknown');
    }
    if (status === 'REVOKED') revokedSerialHex.push(norm);
    if (status === 'SUSPENDED') {
      suspendedSerialHex.push(norm);
      revokedSerialHex.push(norm); // treat suspended as deny for SCT
    }
    if (meta.expires != null) {
      const exp = Date.parse(String(meta.expires));
      if (!Number.isFinite(exp)) denied('revocation entry expires');
    }
  }

  const fetchedAt = opts.fetchedAt != null ? new Date(opts.fetchedAt) : new Date();
  if (!Number.isFinite(fetchedAt.getTime())) denied('revocation fetchedAt');
  const now = opts.now != null ? new Date(opts.now) : new Date();
  if (!Number.isFinite(now.getTime())) denied('server clock');
  const maxAgeMs = Number(opts.maxAgeMs ?? 24 * 3600 * 1000);
  if (!Number.isFinite(maxAgeMs) || maxAgeMs < 1) denied('revocation maxAge');

  const age = now.getTime() - fetchedAt.getTime();
  const fresh = age >= 0 && age <= maxAgeMs;

  return Object.freeze({
    source: I9_REVOCATION_SOURCE,
    available: true,
    fresh,
    fetchedAt,
    maxAgeMs,
    revokedSerialHex: Object.freeze([...new Set(revokedSerialHex)]),
    suspendedSerialHex: Object.freeze([...new Set(suspendedSerialHex)]),
    entryCount: Object.keys(entries).length,
  });
}

/**
 * Build a production-shaped revocation object from a fixture document.
 * If the document is stale, `fresh` is false (caller/policy fails closed).
 */
export function revocationFromFixtureStatus(doc, opts = {}) {
  return parseAttestationStatusDocument(doc, opts);
}

/**
 * Assert certificate chain serials are not present in a parsed revocation set.
 * Digit-only hex normalization matches attestation_x509.serialNumberHex.
 */
export function assertCertificatesNotRevoked(certs, revocation) {
  if (!revocation || revocation.available !== true) denied('revocation unavailable');
  if (revocation.fresh !== true) denied('revocation stale');
  const set = new Set(
    [...(revocation.revokedSerialHex ?? [])].map((s) => normalizeSerial(s)),
  );
  for (const c of certs) {
    const serial = serialNumberHex(c);
    if (set.has(serial)) denied('revoked certificate');
  }
}
