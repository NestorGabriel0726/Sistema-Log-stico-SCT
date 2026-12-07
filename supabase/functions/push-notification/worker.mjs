// No credentials, destination, notification content or external network access.
export function classify(reply, attempt, now = Date.now(), random = Math.random) {
  const status = reply?.status;
  const code = reply?.code;
  if ([200, 202, 204].includes(status)) return { kind: 'accepted', delay: null };
  if (status === 401 || status === 403) return { kind: 'configuration', delay: null };
  if ((status === 404 || status === 410) && code === 'UNREGISTERED') return { kind: 'unregistered', delay: null };
  if (status === 400 && code === 'INVALID_ARGUMENT') return { kind: 'invalid_argument', delay: null };
  if (status === 429 || status === 503) {
    const base = Math.min(480, 60 * 2 ** (attempt - 1));
    const jitter = Math.floor(Math.max(0, Math.min(0.999999, random())) * 30);
    const header = typeof reply.retryAfter === 'string' ? reply.retryAfter.trim() : '';
    let retry = 0;
    if (/^\d+$/.test(header)) retry = Number(header);
    else if (/^[A-Za-z]{3}, \d{2} [A-Za-z]{3} \d{4} \d{2}:\d{2}:\d{2} GMT$/.test(header)) {
      const time = Date.parse(header);
      if (Number.isFinite(time)) retry = Math.max(0, Math.ceil((time - now) / 1000));
    }
    // >=900 seconds cannot fit within a 15-minute job TTL. DB expires it.
    return { kind: 'transient', delay: Math.min(900, Math.max(retry, Math.min(480, base + jitter))) };
  }
  return { kind: 'ambiguous', delay: null };
}

/** Diagnostic tag only — NOT a trust boundary. Trust is WeakSet registration. */
export const SCT_ADAPTER_KIND = Symbol.for('sct.push.adapter.kind');

/** Opaque registry: only factory-minted adapters are trusted for egress. */
const CONTROLLED_ADAPTERS = new WeakSet();
const ADAPTER_KINDS = new WeakMap();

/**
 * Internal registration only — NOT exported.
 * Exporting this would let callers mint WeakSet trust for arbitrary functions
 * (including real-network handlers). Public factories: loopbackAdapter /
 * fakeControlledAdapter.
 */
function markControlledAdapter(fn, kind) {
  if (typeof fn !== 'function') throw new Error('INVALID_ADAPTER');
  if (kind !== 'LOOPBACK_SIMULATED' && kind !== 'FAKE_CONTROLLED') throw new Error('INVALID_ADAPTER_KIND');
  CONTROLLED_ADAPTERS.add(fn);
  ADAPTER_KINDS.set(fn, kind);
  Object.defineProperty(fn, SCT_ADAPTER_KIND, { value: kind, enumerable: false, configurable: false });
  return fn;
}

/** True only for adapters registered via markControlledAdapter (WeakSet). */
export function isRegisteredControlledAdapter(adapter) {
  return typeof adapter === 'function' && CONTROLLED_ADAPTERS.has(adapter);
}

export function controlledAdapterKind(adapter) {
  if (!isRegisteredControlledAdapter(adapter)) return null;
  return ADAPTER_KINDS.get(adapter) ?? null;
}

export function loopbackAdapter(endpoint) {
  const url = new URL(endpoint);
  if (url.protocol !== 'http:' || url.hostname !== '127.0.0.1' || !url.port || url.username || url.password || url.pathname !== '/simulate' || url.search || url.hash) {
    throw new Error('SIMULATION_ENDPOINT_DENIED');
  }
  return markControlledAdapter(async (signal) => {
    const response = await fetch(url, { method: 'POST', redirect: 'error', signal,
      headers: { 'content-type': 'application/json' }, body: '{"kind":"SCT_WAKEUP_SIMULATED"}' });
    // Only fixed synthetic headers are consulted. Never parse/log the body.
    const result = { status: response.status, code: response.headers.get('x-simulated-code'), retryAfter: response.headers.get('retry-after') };
    await response.body?.cancel();
    return result;
  }, 'LOOPBACK_SIMULATED');
}

/**
 * Test-only synthetic adapter factory. Registers a wrapper — never the caller's
 * raw function — so arbitrary handlers cannot self-enter the WeakSet by identity.
 * Destinations remain synthetic: the wrapper only forwards to `handler` and does
 * not perform network I/O itself. Real egress stays denied by runRealWorker.
 */
export function fakeControlledAdapter(handler) {
  if (typeof handler !== 'function') throw new Error('INVALID_ADAPTER');
  const wrapper = async (signal) => {
    const reply = await handler(signal);
    if (reply == null || typeof reply !== 'object') throw new Error('INVALID_ADAPTER_REPLY');
    const status = reply.status;
    if (![200, 202, 204, 400, 401, 403, 404, 410, 429, 503].includes(status)) {
      throw new Error('INVALID_ADAPTER_REPLY');
    }
    return {
      status,
      code: typeof reply.code === 'string' ? reply.code : undefined,
      retryAfter: typeof reply.retryAfter === 'string' ? reply.retryAfter : undefined,
    };
  };
  return markControlledAdapter(wrapper, 'FAKE_CONTROLLED');
}

async function withTimeout(adapter, timeoutMs) {
  const controller = new AbortController();
  let timer;
  try {
    return await Promise.race([Promise.resolve().then(() => adapter(controller.signal)), new Promise((_, reject) => {
      timer = setTimeout(() => { controller.abort(); reject(new Error('SIMULATION_TIMEOUT')); }, timeoutMs);
    })]);
  } finally { clearTimeout(timer); controller.abort(); }
}

// Repository must be a restricted server-side identity, not user JWT/service_role.
// No endpoint is supplied by a request. A run is explicit and disabled by default.
export async function runWorker({ repo, adapter, enabled = false, limit = 50, timeoutMs = 10000, budgetMs = 45000, clock = () => performance.now(), now = Date.now, random = Math.random }) {
  const metrics = { started: 0, accepted: 0, transient: 0, configuration: 0, unregistered: 0, invalid_argument: 0, ambiguous: 0, suppressed: 0, stale: 0, failures: 0, expired: 0, permanent_failure: 0 };
  if (enabled !== true || typeof adapter !== 'function') return { status: 'disabled', metrics };
  if (!Number.isInteger(limit) || limit < 1 || limit > 50 || !Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 10000 || !Number.isInteger(budgetMs) || budgetMs <= timeoutMs || budgetMs > 45000) throw new Error('INVALID_WORKER_LIMIT');
  const start = clock();
  let run = null;
  let status = 'completed';
  try {
    run = await repo.acquire();
    if (!run) return { status: 'unavailable', metrics };
    await repo.maintain(run);
    for (let i = 0; i < limit && clock() - start + timeoutMs + 1000 < budgetMs; i++) {
      const job = await repo.claim(run);
      if (!job) break;
      if (clock() - start + timeoutMs + 1000 >= budgetMs) break; // unstarted lease recoverable
      const attempt = await repo.begin(run, job);
      if (!Number.isInteger(attempt) || attempt < 1 || attempt > 5) { metrics.suppressed++; continue; }
      metrics.started++;
      let outcome;
      try {
        const remaining = Math.max(1, Math.floor(budgetMs - (clock() - start) - 1000));
        outcome = clock() - start + 1000 >= budgetMs ? { kind: 'ambiguous', delay: null } : classify(await withTimeout(adapter, Math.min(timeoutMs, remaining)), attempt, now(), random);
      } catch (_) { outcome = { kind: 'ambiguous', delay: null }; }
      const finished = await repo.finish(run, job, outcome);
      if (finished === 'simulated_completed') metrics.accepted++;
      else if (finished === 'retry_wait') metrics.transient++;
      else if (finished === 'ambiguous' || finished === 'expired' || finished === 'suppressed') metrics[finished]++;
      else if (finished === 'permanent_failure') { metrics.permanent_failure++; if (['configuration','unregistered','invalid_argument'].includes(outcome.kind)) metrics[outcome.kind]++; }
      else metrics.stale++;
      if (outcome.kind === 'configuration') { status = 'circuit_open'; break; }
    }
  } catch (_) { metrics.failures++; status = 'failed'; } // never print raw DB/provider errors
  finally {
    if (run) { try { await repo.release(run); } catch (_) { metrics.failures++; status = 'failed'; } }
  }
  return { status, metrics };
}
