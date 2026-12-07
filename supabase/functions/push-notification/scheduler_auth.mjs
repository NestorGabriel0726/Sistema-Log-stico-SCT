// I12: restricted scheduler authentication (fixture-only, not deployed).
// Uses HMAC-SHA256 over operation-bound fields. Fail-closed.
// Never trusts client identity headers. Replay store is mandatory.

import { createHash, createHmac, timingSafeEqual, randomBytes } from 'node:crypto';

export const I12_SCHEDULER_AUTH = Object.freeze({
  kind: 'SCHEDULER_AUTH_FIXTURE',
  deployed: false,
  algorithm: 'HMAC-SHA256',
  rationale:
    'HMAC-SHA256 binds audience+purpose+operationId+iat+jti under a server-held key; ' +
    'secretDigest is a public identifier (SHA-256 of key) and is never used as the HMAC key',
});

const deny = (reason = 'SCHEDULER_AUTH_DENIED') => {
  const err = new Error('SCHEDULER_AUTH_DENIED');
  err.reason = reason;
  throw err;
};

function hex64(x) {
  return typeof x === 'string' && x.length === 64 && /^[0-9a-f]+$/.test(x);
}

function hexKey(x) {
  return typeof x === 'string' && x.length >= 64 && x.length <= 128 && /^[0-9a-f]+$/.test(x) && x.length % 2 === 0;
}

function safeEqualHex(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string' || a.length !== b.length || !/^[0-9a-f]+$/.test(a) || !/^[0-9a-f]+$/.test(b)) {
    return false;
  }
  try {
    return timingSafeEqual(Buffer.from(a, 'hex'), Buffer.from(b, 'hex'));
  } catch {
    return false;
  }
}

function hmacHex(secretKeyHex, parts) {
  const h = createHmac('sha256', Buffer.from(secretKeyHex, 'hex'));
  for (let i = 0; i < parts.length; i++) {
    if (i) h.update('\n');
    h.update(parts[i]);
  }
  return h.digest('hex');
}

/** SHA-256 hex of key material — safe to log as an identifier, not a secret. */
export function schedulerSecretDigest(secretKeyHex) {
  if (!hexKey(secretKeyHex)) deny('secret-key');
  return createHash('sha256').update(Buffer.from(secretKeyHex, 'hex')).digest('hex');
}

/** Fixture helper: generate 32-byte key material (never log). */
export function fixtureSchedulerSecretKey() {
  return randomBytes(32).toString('hex');
}

/**
 * In-memory replay store for disposable CI. Production would use durable shared storage.
 * Entries expire after maxAgeSec.
 */
export function createSchedulerReplayStore({ maxAgeSec = 120, now = () => Date.now() } = {}) {
  /** @type {Map<string, number>} */
  const seen = new Map();
  const prune = (t) => {
    for (const [k, exp] of seen) if (exp <= t) seen.delete(k);
  };
  return Object.freeze({
    kind: 'PROCESS_LOCAL_REPLAY_STORE',
    distributed: false,
    has(jti) {
      const t = now();
      prune(t);
      return seen.has(jti);
    },
    add(jti) {
      const t = now();
      prune(t);
      if (seen.has(jti)) deny('replay');
      seen.set(jti, t + maxAgeSec * 1000);
    },
    size() {
      prune(now());
      return seen.size;
    },
  });
}

/**
 * Authenticate a scheduler invocation.
 *
 * Required:
 * - `secretKeyHex`: HMAC key material (fixture/KMS only — never client-supplied as header)
 * - `secretDigest`: must equal SHA-256(secretKey)
 * - `audience`, `purpose`, `operationId`, `iat`, `jti`
 * - `replayStore`: mandatory `{ has, add }`
 * - Header `authorization: Scheduler <hmac-hex64>`
 *
 * Message: audience \\n purpose \\n operationId \\n iat \\n jti
 */
export function authenticateScheduler(headers, ctx) {
  if (!ctx || typeof ctx !== 'object') deny('ctx');
  if (!hexKey(ctx.secretKeyHex)) deny('secret-key');
  if (!hex64(ctx.secretDigest)) deny('secret-digest');
  if (!safeEqualHex(ctx.secretDigest, schedulerSecretDigest(ctx.secretKeyHex))) deny('secret-digest-mismatch');
  if (typeof ctx.audience !== 'string' || !/^sct-push-scheduler@[a-z0-9.-]+$/.test(ctx.audience)) {
    deny('audience');
  }
  if (typeof ctx.purpose !== 'string' || !/^sct\.[a-z0-9._-]{1,64}$/.test(ctx.purpose)) deny('purpose');
  if (typeof ctx.operationId !== 'string' || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(ctx.operationId)) {
    deny('operation');
  }
  if (!Number.isSafeInteger(ctx.iat) || ctx.iat < 1) deny('iat');
  if (typeof ctx.jti !== 'string' || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(ctx.jti)) {
    deny('jti');
  }
  if (!ctx.replayStore || typeof ctx.replayStore.has !== 'function' || typeof ctx.replayStore.add !== 'function') {
    deny('replay-store');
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

  for (const h of ['x-forwarded-for', 'x-real-ip', 'x-scheduler-user', 'x-user-id']) {
    if (get(h)) deny('spoofed-header');
  }

  const auth = get('authorization');
  if (typeof auth !== 'string' || !auth.startsWith('Scheduler ')) deny('authorization');
  const proof = auth.slice('Scheduler '.length).trim();
  if (!hex64(proof)) deny('proof-shape');

  const expected = hmacHex(ctx.secretKeyHex, [
    ctx.audience,
    ctx.purpose,
    ctx.operationId,
    String(ctx.iat),
    ctx.jti,
  ]);
  if (!safeEqualHex(proof, expected)) deny('proof');

  if (ctx.replayStore.has(ctx.jti)) deny('replay');
  ctx.replayStore.add(ctx.jti);

  return Object.freeze({
    ok: true,
    audience: ctx.audience,
    purpose: ctx.purpose,
    operationId: ctx.operationId,
    iat: ctx.iat,
    jti: ctx.jti,
    externalDispatch: false,
  });
}

/** Build a valid Scheduler HMAC proof for tests (never log key). */
export function fixtureSchedulerProof({
  secretKeyHex,
  audience,
  purpose,
  operationId,
  iat,
  jti,
}) {
  if (!hexKey(secretKeyHex)) deny('secret-key');
  return hmacHex(secretKeyHex, [audience, purpose, operationId, String(iat), jti]);
}
