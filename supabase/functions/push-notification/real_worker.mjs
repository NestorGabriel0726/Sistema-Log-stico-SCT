// I12: "real" worker path skeleton — permanently disabled for external ops.
// Preserves D contracts via the simulated worker, but never arms real egress.
// Only LOOPBACK_SIMULATED / FAKE_CONTROLLED adapters; kill switch required; HMAC scheduler.

import {
  classify,
  loopbackAdapter,
  fakeControlledAdapter,
  runWorker,
  SCT_ADAPTER_KIND,
} from './worker.mjs';
import {
  authenticateScheduler,
  fixtureSchedulerProof,
  createSchedulerReplayStore,
  schedulerSecretDigest,
  fixtureSchedulerSecretKey,
  I12_SCHEDULER_AUTH,
} from './scheduler_auth.mjs';

export const I12_REAL_WORKER = Object.freeze({
  kind: 'REAL_WORKER_SKELETON',
  enabled: false,
  externalDispatch: false,
  destinations: Object.freeze({ real: false, loopbackOnly: true }),
  kms: 'FAKE_ONLY',
  scheduler: I12_SCHEDULER_AUTH,
  requireKillSwitch: true,
  requireControlledAdapter: true,
});

const emptyMetrics = () => ({
  started: 0,
  accepted: 0,
  transient: 0,
  configuration: 0,
  unregistered: 0,
  invalid_argument: 0,
  ambiguous: 0,
  suppressed: 0,
  stale: 0,
  failures: 0,
  expired: 0,
  permanent_failure: 0,
});

function isControlledAdapter(adapter) {
  if (typeof adapter !== 'function') return false;
  const kind = adapter[SCT_ADAPTER_KIND];
  return kind === 'LOOPBACK_SIMULATED' || kind === 'FAKE_CONTROLLED';
}

/**
 * Real-path entry. Always refuses external dispatch.
 * Fixture simulation requires: armed kill switch, HMAC scheduler auth,
 * mandatory replay store, and a tagged controlled adapter (not arbitrary fetch).
 */
export async function runRealWorker(opts = {}) {
  const {
    repo,
    adapter,
    enabled = false,
    allowExternal = false,
    schedulerHeaders,
    schedulerContext,
    killSwitch,
    limit = 50,
    timeoutMs = 10000,
    budgetMs = 45000,
    clock,
    now,
    random,
  } = opts;

  if (allowExternal === true || I12_REAL_WORKER.externalDispatch === true) {
    return {
      status: 'denied',
      reason: 'REAL_WORKER_DISABLED',
      metrics: emptyMetrics(),
      worker: I12_REAL_WORKER,
    };
  }

  if (enabled !== true) {
    return {
      status: 'disabled',
      reason: 'REAL_WORKER_DISABLED',
      metrics: emptyMetrics(),
      worker: I12_REAL_WORKER,
    };
  }

  // Kill switch is mandatory — absence is OFF, never implicit allow.
  if (!killSwitch || typeof killSwitch.allow !== 'function') {
    return {
      status: 'disabled',
      reason: 'KILL_SWITCH_REQUIRED',
      metrics: emptyMetrics(),
      worker: I12_REAL_WORKER,
    };
  }
  if (killSwitch.allow('worker') !== true || killSwitch.allow('acquire') !== true) {
    return {
      status: 'disabled',
      reason: 'KILL_SWITCH_OFF',
      metrics: emptyMetrics(),
      worker: I12_REAL_WORKER,
    };
  }

  if (!schedulerHeaders || !schedulerContext) {
    return {
      status: 'denied',
      reason: 'SCHEDULER_AUTH_REQUIRED',
      metrics: emptyMetrics(),
      worker: I12_REAL_WORKER,
    };
  }

  let auth;
  try {
    auth = authenticateScheduler(schedulerHeaders, schedulerContext);
  } catch {
    return {
      status: 'denied',
      reason: 'SCHEDULER_AUTH_DENIED',
      metrics: emptyMetrics(),
      worker: I12_REAL_WORKER,
    };
  }
  if (auth?.ok !== true || auth.externalDispatch !== false) {
    return {
      status: 'denied',
      reason: 'SCHEDULER_AUTH_DENIED',
      metrics: emptyMetrics(),
      worker: I12_REAL_WORKER,
    };
  }

  // Arbitrary functions cannot bypass destination controls.
  if (!isControlledAdapter(adapter)) {
    return {
      status: 'denied',
      reason: 'ADAPTER_NOT_CONTROLLED',
      metrics: emptyMetrics(),
      worker: I12_REAL_WORKER,
    };
  }

  const result = await runWorker({
    repo,
    adapter,
    enabled: true,
    limit,
    timeoutMs,
    budgetMs,
    clock,
    now,
    random,
  });
  return Object.freeze({
    ...result,
    worker: I12_REAL_WORKER,
    scheduler: Object.freeze({
      audience: auth.audience,
      purpose: auth.purpose,
      operationId: auth.operationId,
      jti: auth.jti,
    }),
  });
}

export {
  classify,
  loopbackAdapter,
  fakeControlledAdapter,
  SCT_ADAPTER_KIND,
  authenticateScheduler,
  fixtureSchedulerProof,
  createSchedulerReplayStore,
  schedulerSecretDigest,
  fixtureSchedulerSecretKey,
  I12_SCHEDULER_AUTH,
};
