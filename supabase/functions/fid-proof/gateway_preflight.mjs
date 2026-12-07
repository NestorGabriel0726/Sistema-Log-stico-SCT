// F4 preflight only: a request boundary, not a deployed listener.
// No network, provider dispatch, DB credentials or public route registration.
// I7 adds process-local ingress rate/concurrency/timeout. Not distributed.
// I11: kill switch defaults OFF when omitted — absence never implies allow.
import {
  createIngressController,
  I7_INGRESS_DEFAULTS,
  I7_INGRESS_PERSISTENCE,
} from './gateway_ingress.mjs';
import { createUnifiedKillSwitch } from './kill_switch.mjs';

const MAX = 2048;
const deny = () => new Error('FID_GATEWAY_DENIED');
const uuid = (x) =>
  typeof x === 'string' &&
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(x);
const hex = (x, n) => typeof x === 'string' && x.length === n && /^[0-9a-f]+$/.test(x);
const int = (x, min) => Number.isSafeInteger(x) && x >= min;
const shape = (x, keys) =>
  x !== null &&
  typeof x === 'object' &&
  !Array.isArray(x) &&
  Object.keys(x).sort().join(',') === keys.split(',').sort().join(',');
const response = (status, body) =>
  new Response(JSON.stringify(body), {
    status,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      'cache-control': 'no-store',
      'x-content-type-options': 'nosniff',
    },
  });

async function read(req) {
  const len = req.headers.get('content-length');
  if (len !== null && (!/^\d{1,4}$/.test(len) || Number(len) > MAX)) throw deny();
  if (!req.body) throw deny();
  const reader = req.body.getReader(),
    chunks = [];
  let size = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > MAX) {
        void reader.cancel().catch(() => {});
        throw deny();
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  if (len !== null && Number(len) !== size) throw deny();
  const data = new Uint8Array(size);
  let offset = 0;
  for (const c of chunks) {
    data.set(c, offset);
    offset += c.length;
  }
  try {
    return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(data));
  } finally {
    data.fill(0);
  }
}

function validate(x) {
  if (
    shape(x, 'op,environmentId,generation,revision,project,app,installationId,publicKey,consent') &&
    x.op === 'open' &&
    uuid(x.environmentId) &&
    int(x.generation, 1) &&
    int(x.revision, 0) &&
    typeof x.project === 'string' &&
    /^[a-z][a-z0-9-]{5,62}$/.test(x.project) &&
    typeof x.app === 'string' &&
    x.app.length <= 200 &&
    /^[a-zA-Z][a-zA-Z0-9_]+(?:\.[a-zA-Z][a-zA-Z0-9_]+)+$/.test(x.app) &&
    uuid(x.installationId) &&
    hex(x.publicKey, 130) &&
    x.publicKey.startsWith('04') &&
    x.consent === true
  )
    return;
  if (
    shape(x, 'op,scopeId,fid') &&
    x.op === 'begin' &&
    uuid(x.scopeId) &&
    typeof x.fid === 'string' &&
    /^[c-f][A-Za-z0-9_-]{21}$/.test(x.fid)
  )
    return;
  if (
    shape(x, 'op,scopeId,challengeId,nonce,signature') &&
    x.op === 'complete' &&
    uuid(x.scopeId) &&
    uuid(x.challengeId) &&
    hex(x.nonce, 64) &&
    hex(x.signature, 128)
  )
    return;
  if (shape(x, 'op,scopeId') && x.op === 'revoke' && uuid(x.scopeId)) return;
  throw deny();
}

/**
 * @param {{
 *   sessionGate: { authenticate: Function },
 *   proofForIdentity: Function,
 *   ipDigestForTransport: Function,
 *   ingress?: ReturnType<typeof createIngressController>,
 *   preDispatchRevalidate?: (ctx: object) => Promise<boolean>|boolean,
 *   killSwitch?: { allow: (stage: string) => boolean, preDispatchRevalidate?: Function },
 * }} deps
 */
export function createFixtureGateway({
  sessionGate,
  proofForIdentity,
  ipDigestForTransport,
  ingress,
  preDispatchRevalidate,
  killSwitch,
}) {
  if (
    typeof sessionGate?.authenticate !== 'function' ||
    typeof proofForIdentity !== 'function' ||
    typeof ipDigestForTransport !== 'function'
  )
    throw deny();
  if (preDispatchRevalidate != null && typeof preDispatchRevalidate !== 'function') throw deny();
  // I11: omitting killSwitch no longer implies allow — default OFF blocks all stages.
  const gate =
    killSwitch == null
      ? createUnifiedKillSwitch({ enabled: false })
      : killSwitch;
  if (typeof gate.allow !== 'function') throw deny();
  const limiter = ingress ?? createIngressController();
  if (
    limiter.persistence?.distributed === true ||
    limiter.persistence?.class !== I7_INGRESS_PERSISTENCE.class
  ) {
    // Only the documented process-local controller is accepted in I7.
    throw deny();
  }

  const assertAlive = (signal) => {
    if (signal?.aborted) throw deny();
  };

  /** Reject when aborted so a late proof result cannot become an HTTP 200. */
  const abortRace = (signal, promise) => {
    if (signal?.aborted) return Promise.reject(deny());
    return new Promise((resolve, reject) => {
      const onAbort = () => reject(deny());
      signal.addEventListener('abort', onAbort, { once: true });
      Promise.resolve(promise).then(
        (v) => {
          signal.removeEventListener('abort', onAbort);
          if (signal.aborted) reject(deny());
          else resolve(v);
        },
        (e) => {
          signal.removeEventListener('abort', onAbort);
          reject(e);
        },
      );
    });
  };

  return async (req, transport) => {
    let release = null;
    try {
      return await limiter.withTimeout(async (signal) => {
        const url = new URL(req.url);
        if (
          req.method !== 'POST' ||
          url.pathname !== '/fid-proof' ||
          url.search ||
          url.hash ||
          req.headers.get('content-type') !== 'application/json' ||
          req.headers.has('content-encoding')
        )
          throw deny();

        // Pre-auth: transport digest from trusted server injection only.
        // Never read X-Forwarded-For, X-Real-IP, JSON ip fields, or client identity.
        const transportDigest = await ipDigestForTransport(transport);
        assertAlive(signal);
        if (!hex(transportDigest, 64)) throw deny();
        limiter.assertPreAuth(transportDigest);

        // Global concurrency before expensive auth / body work completion path.
        release = limiter.acquire(null);

        const body = await read(req);
        assertAlive(signal);
        validate(body);

        const identity = await sessionGate.authenticate(req.headers.get('authorization'));
        assertAlive(signal);
        if (!shape(identity, 'userId,sessionId') || !uuid(identity.userId) || !uuid(identity.sessionId))
          throw deny();

        const identityKey = limiter.assertPostAuth(identity);
        // Upgrade concurrency accounting to verified identity (release global-only slot first).
        release();
        release = limiter.acquire(identityKey);

        let beginIp;
        if (body.op === 'begin') {
          // Same trusted transport digest as pre-auth; never client headers.
          beginIp = transportDigest;
        }

        // I11 unified kill switch — required (default OFF). Precedence over proof work.
        const stage =
          body.op === 'open'
            ? 'open'
            : body.op === 'begin'
              ? 'begin'
              : body.op === 'complete'
                ? 'complete'
                : body.op === 'revoke'
                  ? 'revoke'
                  : null;
        if (stage == null || gate.allow(stage) !== true) throw deny();

        // Post-custody / pre-dispatch revalidation hook (still no real provider).
        if (typeof preDispatchRevalidate === 'function') {
          const ok = await preDispatchRevalidate(
            Object.freeze({
              op: body.op,
              userId: identity.userId,
              sessionId: identity.sessionId,
              transportDigest,
            }),
          );
          assertAlive(signal);
          if (ok !== true) throw deny();
        }

        const proof = await proofForIdentity(
          Object.freeze({ userId: identity.userId, sessionId: identity.sessionId }),
        );
        assertAlive(signal);
        if (proof?.kind !== 'FIXTURE_ONLY') throw deny();

        switch (body.op) {
          case 'open': {
            assertAlive(signal);
            const id = await abortRace(
              signal,
              proof.open(
                body.environmentId,
                body.generation,
                body.revision,
                body.project,
                body.app,
                body.installationId,
                body.publicKey,
                true,
              ),
            );
            assertAlive(signal);
            if (!uuid(id)) throw deny();
            return response(200, { scopeId: id });
          }
          case 'begin': {
            assertAlive(signal);
            const id = await abortRace(signal, proof.begin(body.scopeId, body.fid, beginIp));
            assertAlive(signal);
            if (!uuid(id)) throw deny();
            return response(200, { challengeId: id });
          }
          case 'complete': {
            assertAlive(signal);
            const id = await abortRace(
              signal,
              proof.complete(body.scopeId, body.challengeId, body.nonce, body.signature),
            );
            assertAlive(signal);
            if (id !== body.challengeId) throw deny();
            return response(200, { challengeId: id });
          }
          case 'revoke': {
            assertAlive(signal);
            if ((await abortRace(signal, proof.revoke(body.scopeId))) !== true) throw deny();
            assertAlive(signal);
            return response(200, { revoked: true });
          }
        }
        throw deny();
      });
    } catch {
      return response(403, { error: 'FID_GATEWAY_DENIED' });
    } finally {
      if (typeof release === 'function') release();
    }
  };
}

export { createIngressController, I7_INGRESS_DEFAULTS, I7_INGRESS_PERSISTENCE };
