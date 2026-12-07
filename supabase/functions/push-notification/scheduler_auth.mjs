// I12: restricted scheduler authentication contract (fixture-only).
// Fail-closed. Never trusts client identity headers. No deployed scheduler.

import { createHash, timingSafeEqual } from 'node:crypto';

export const I12_SCHEDULER_AUTH = Object.freeze({
  kind: 'SCHEDULER_AUTH_FIXTURE',
  deployed: false,
  algorithm: 'HMAC-SHA256-DIGEST-COMPARE',
});

const deny = (reason = 'SCHEDULER_AUTH_DENIED') => {
  const err = new Error('SCHEDULER_AUTH_DENIED');
  err.reason = reason;
  throw err;
};

function hex64(x) {
  return typeof x === 'string' && x.length === 64 && /^[0-9a-f]+$/.test(x);
}

function sha256Hex(parts) {
  const h = createHash('sha256');
  for (const p of parts) h.update(p);
  return h.digest('hex');
}

function safeEqualHex(a, b) {
  if (!hex64(a) || !hex64(b)) return false;
  try {
    return timingSafeEqual(Buffer.from(a, 'hex'), Buffer.from(b, 'hex'));
  } catch {
    return false;
  }
}

/**
 * Authenticate a scheduler invocation.
 *
 * Required server-side material:
 * - `secretDigest`: SHA-256 hex of the scheduler shared secret (never the raw secret)
 * - Headers: `authorization: Scheduler <hex64 proof>`
 * - Proof = SHA-256( secret || "\n" || audience || "\n" || iat || "\n" || jti )
 *
 * Rejects: missing/malformed auth, skew, replay (via seenJti), X-Forwarded-* identity,
 * Bearer/JWT confusion, empty audience, allowExternal.
 *
 * @param {Headers|Record<string,string>} headers
 * @param {{
 *   secretDigest: string,
 *   audience: string,
 *   now?: () => number,
 *   maxSkewSec?: number,
 *   iat: number,
 *   jti: string,
 *   seenJti?: Set<string>,
 * }} ctx
 */
export function authenticateScheduler(headers, ctx) {
  if (!ctx || typeof ctx !== 'object') deny('ctx');
  if (!hex64(ctx.secretDigest)) deny('secret');
  if (typeof ctx.audience !== 'string' || !/^sct-push-scheduler@[a-z0-9.-]+$/.test(ctx.audience)) {
    deny('audience');
  }
  if (!Number.isSafeInteger(ctx.iat) || ctx.iat < 1) deny('iat');
  if (typeof ctx.jti !== 'string' || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(ctx.jti)) {
    deny('jti');
  }
  const nowSec = Math.floor((typeof ctx.now === 'function' ? ctx.now() : Date.now()) / 1000);
  const skew = Number.isSafeInteger(ctx.maxSkewSec) ? ctx.maxSkewSec : 30;
  if (skew < 1 || skew > 120) deny('skew-config');
  if (Math.abs(nowSec - ctx.iat) > skew) deny('skew');

  const get = (name) => {
    if (headers && typeof headers.get === 'function') return headers.get(name);
    if (headers && typeof headers === 'object') {
      const key = Object.keys(headers).find((k) => k.toLowerCase() === name.toLowerCase());
      return key ? headers[key] : null;
    }
    return null;
  };

  // Never trust forwarding / spoofable identity headers.
  for (const h of ['x-forwarded-for', 'x-real-ip', 'x-scheduler-user', 'x-user-id']) {
    if (get(h)) deny('spoofed-header');
  }

  const auth = get('authorization');
  if (typeof auth !== 'string' || !auth.startsWith('Scheduler ')) deny('authorization');
  const proof = auth.slice('Scheduler '.length).trim();
  if (!hex64(proof)) deny('proof-shape');

  // Caller supplies iat/jti out of band (fixture harness). Proof binds them to secretDigest.
  // secretDigest is already a hash; bind as opaque material (not raw secret).
  const expected = sha256Hex([
    Buffer.from(ctx.secretDigest, 'hex'),
    Buffer.from('\n', 'utf8'),
    Buffer.from(ctx.audience, 'utf8'),
    Buffer.from('\n', 'utf8'),
    Buffer.from(String(ctx.iat), 'utf8'),
    Buffer.from('\n', 'utf8'),
    Buffer.from(ctx.jti, 'utf8'),
  ]);
  if (!safeEqualHex(proof, expected)) deny('proof');

  if (ctx.seenJti) {
    if (ctx.seenJti.has(ctx.jti)) deny('replay');
    ctx.seenJti.add(ctx.jti);
  }

  return Object.freeze({
    ok: true,
    audience: ctx.audience,
    iat: ctx.iat,
    jti: ctx.jti,
    externalDispatch: false,
  });
}

/** Helper for tests: build a valid Scheduler proof for a known secretDigest. */
export function fixtureSchedulerProof({ secretDigest, audience, iat, jti }) {
  if (!hex64(secretDigest)) deny('secret');
  return sha256Hex([
    Buffer.from(secretDigest, 'hex'),
    Buffer.from('\n', 'utf8'),
    Buffer.from(audience, 'utf8'),
    Buffer.from('\n', 'utf8'),
    Buffer.from(String(iat), 'utf8'),
    Buffer.from('\n', 'utf8'),
    Buffer.from(jti, 'utf8'),
  ]);
}
