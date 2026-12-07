// I7 — fixture gateway ingress controls (preflight only).
// Persistence class is process-local memory. This is NOT a distributed rate
// limiter: multiple Edge isolates / processes do not share counters, slots or
// clocks. Production multi-node protection requires an authorized shared store
// (not implemented here). Never key limits on client-supplied headers or JSON.

export const I7_INGRESS_PERSISTENCE = Object.freeze({
  class: 'process-local-memory',
  distributed: false,
  reason:
    'Counters and concurrency slots live in the current process only; do not claim cluster-wide protection',
});

export const I7_INGRESS_DEFAULTS = Object.freeze({
  // Pre-auth: trusted transport digest only (server-injected), before JWT work.
  preAuthWindowMs: 60_000,
  preAuthMax: 30,
  // Post-auth: verified userId+sessionId only (never client identity fields).
  postAuthWindowMs: 60_000,
  postAuthMax: 20,
  // Concurrent in-flight handlers (resource isolation).
  maxConcurrentGlobal: 4,
  maxConcurrentIdentity: 2,
  // Hard wall-clock budget for a single gateway invocation.
  requestTimeoutMs: 5_000,
});

function deny(code = 'ingress') {
  const err = new Error('FID_GATEWAY_DENIED');
  err.code = 'FID_GATEWAY_DENIED';
  err.reason = code;
  throw err;
}

function hex64(x) {
  return typeof x === 'string' && x.length === 64 && /^[0-9a-f]+$/.test(x);
}

function uuid(x) {
  return (
    typeof x === 'string' &&
    /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(x)
  );
}

function prune(bucket, now, windowMs) {
  while (bucket.length && bucket[0] <= now - windowMs) bucket.shift();
}

/**
 * Process-local sliding-window + concurrency limiter for the fixture gateway.
 * @param {{ now?: () => number } & Partial<typeof I7_INGRESS_DEFAULTS>} [opts]
 */
export function createIngressController(opts = {}) {
  const cfg = {
    ...I7_INGRESS_DEFAULTS,
    ...opts,
    now: typeof opts.now === 'function' ? opts.now : () => Date.now(),
  };
  for (const k of [
    'preAuthWindowMs',
    'preAuthMax',
    'postAuthWindowMs',
    'postAuthMax',
    'maxConcurrentGlobal',
    'maxConcurrentIdentity',
    'requestTimeoutMs',
  ]) {
    if (!Number.isSafeInteger(cfg[k]) || cfg[k] < 1) deny('ingress-config');
  }

  const preAuth = new Map(); // transportDigest -> number[]
  const postAuth = new Map(); // `${userId}|${sessionId}` -> number[]
  let globalInFlight = 0;
  const identityInFlight = new Map(); // identityKey -> count

  function takeWindow(map, key, windowMs, max, now) {
    let bucket = map.get(key);
    if (!bucket) {
      bucket = [];
      map.set(key, bucket);
    }
    prune(bucket, now, windowMs);
    if (bucket.length >= max) deny('rate');
    bucket.push(now);
  }

  return Object.freeze({
    persistence: I7_INGRESS_PERSISTENCE,
    limits: Object.freeze({
      preAuthWindowMs: cfg.preAuthWindowMs,
      preAuthMax: cfg.preAuthMax,
      postAuthWindowMs: cfg.postAuthWindowMs,
      postAuthMax: cfg.postAuthMax,
      maxConcurrentGlobal: cfg.maxConcurrentGlobal,
      maxConcurrentIdentity: cfg.maxConcurrentIdentity,
      requestTimeoutMs: cfg.requestTimeoutMs,
    }),

    /** Pre-authentication budget keyed only by trusted transport digest. */
    assertPreAuth(transportDigest) {
      if (!hex64(transportDigest)) deny('transport');
      takeWindow(preAuth, transportDigest, cfg.preAuthWindowMs, cfg.preAuthMax, cfg.now());
    },

    /** Post-authentication budget keyed by verified session identity. */
    assertPostAuth(identity) {
      if (!uuid(identity?.userId) || !uuid(identity?.sessionId)) deny('identity');
      const key = `${identity.userId}|${identity.sessionId}`;
      takeWindow(postAuth, key, cfg.postAuthWindowMs, cfg.postAuthMax, cfg.now());
      return key;
    },

    /**
     * Acquire concurrency slots. Returns a release function that must run once.
     * Identity key is optional (pre-auth phase has no verified identity yet).
     */
    acquire(identityKey = null) {
      if (globalInFlight >= cfg.maxConcurrentGlobal) deny('concurrency');
      if (identityKey != null) {
        const n = identityInFlight.get(identityKey) ?? 0;
        if (n >= cfg.maxConcurrentIdentity) deny('concurrency');
        identityInFlight.set(identityKey, n + 1);
      }
      globalInFlight += 1;
      let released = false;
      return () => {
        if (released) return;
        released = true;
        globalInFlight = Math.max(0, globalInFlight - 1);
        if (identityKey != null) {
          const n = identityInFlight.get(identityKey) ?? 0;
          if (n <= 1) identityInFlight.delete(identityKey);
          else identityInFlight.set(identityKey, n - 1);
        }
      };
    },

    /**
     * Fail-closed wall-clock timeout around an async handler.
     * On timeout the AbortSignal is aborted so callers must stop mutating
     * (issue/consume/dispatch). Racing alone is insufficient — work must honor `signal`.
     * @param {(signal: AbortSignal) => Promise<any>|any} work
     */
    async withTimeout(work) {
      if (typeof work !== 'function') deny('ingress-config');
      const ac = new AbortController();
      let timer;
      try {
        return await Promise.race([
          Promise.resolve().then(() => work(ac.signal)),
          new Promise((_, reject) => {
            timer = setTimeout(() => {
              ac.abort();
              const err = new Error('FID_GATEWAY_DENIED');
              err.code = 'FID_GATEWAY_DENIED';
              err.reason = 'timeout';
              reject(err);
            }, cfg.requestTimeoutMs);
            if (typeof timer.unref === 'function') timer.unref();
          }),
        ]);
      } finally {
        if (timer) clearTimeout(timer);
        // Ensure late work sees aborted even if race resolved via work first.
        if (!ac.signal.aborted) {
          /* leave open only when work won the race; gateway completed */
        }
      }
    },

    /** Test/observability only — never expose to clients. */
    snapshot() {
      return Object.freeze({
        persistence: I7_INGRESS_PERSISTENCE,
        globalInFlight,
        preAuthKeys: preAuth.size,
        postAuthKeys: postAuth.size,
        identityInFlight: identityInFlight.size,
      });
    },
  });
}
