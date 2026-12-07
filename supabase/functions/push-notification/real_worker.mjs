// I12: "real" worker path skeleton — permanently disabled for external ops.
// Preserves D contracts (queue/leases/fencing/retries/backoff/circuit/timeout/
// budgets/isolation/dedup) via the simulated worker, but never arms real egress.
// Fake KMS / loopback adapters only. No Firebase credentials.

import { classify, loopbackAdapter, runWorker } from './worker.mjs';
import {
  authenticateScheduler,
  fixtureSchedulerProof,
  I12_SCHEDULER_AUTH,
} from './scheduler_auth.mjs';

export const I12_REAL_WORKER = Object.freeze({
  kind: 'REAL_WORKER_SKELETON',
  enabled: false,
  externalDispatch: false,
  destinations: Object.freeze({ real: false, loopbackOnly: true }),
  kms: 'FAKE_ONLY',
  scheduler: I12_SCHEDULER_AUTH,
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

/**
 * Real-path entry. Always refuses external dispatch.
 * Even if a caller passes `enabled: true` + `allowExternal: true`, returns denied.
 *
 * Simulated/fixture runs may proceed only when:
 * - killSwitch (if provided) is armed
 * - scheduler auth succeeds (required)
 * - adapter is the loopback/fake adapter (not arbitrary fetch)
 * - `allowExternal` is not true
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

  // Hard bans — cannot be overridden by flags.
  if (allowExternal === true || I12_REAL_WORKER.externalDispatch === true) {
    return {
      status: 'denied',
      reason: 'REAL_WORKER_DISABLED',
      metrics: emptyMetrics(),
      worker: I12_REAL_WORKER,
    };
  }
  if (enabled === true && allowExternal === true) {
    return {
      status: 'denied',
      reason: 'REAL_WORKER_DISABLED',
      metrics: emptyMetrics(),
      worker: I12_REAL_WORKER,
    };
  }

  // Default path: disabled skeleton (matches F1 "Worker real DESABILITADO").
  if (enabled !== true) {
    return {
      status: 'disabled',
      reason: 'REAL_WORKER_DISABLED',
      metrics: emptyMetrics(),
      worker: I12_REAL_WORKER,
    };
  }

  // Fixture simulation arming still requires scheduler auth + non-external adapter.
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

  if (killSwitch && killSwitch.allow('worker') !== true) {
    return {
      status: 'disabled',
      reason: 'KILL_SWITCH_OFF',
      metrics: emptyMetrics(),
      worker: I12_REAL_WORKER,
    };
  }

  if (typeof adapter !== 'function') {
    return {
      status: 'disabled',
      reason: 'ADAPTER_REQUIRED',
      metrics: emptyMetrics(),
      worker: I12_REAL_WORKER,
    };
  }

  // Delegate to simulated worker contracts — still loopback/fake only.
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
    scheduler: Object.freeze({ audience: auth.audience, jti: auth.jti }),
  });
}

export {
  classify,
  loopbackAdapter,
  authenticateScheduler,
  fixtureSchedulerProof,
  I12_SCHEDULER_AUTH,
};
