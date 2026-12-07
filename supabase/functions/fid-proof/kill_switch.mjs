// I11: unified kill switch for pilot/sim push operations.
// Default OFF. Spans claim → begin → dispatch → proof → retry (+ acquire/open/complete/revoke/worker).
// Cannot enable real HTTP egress. Flutter/client flags cannot override server state.

export const I11_KILL_STAGES = Object.freeze([
  'acquire',
  'claim',
  'open',
  'begin',
  'dispatch',
  'proof',
  'complete',
  'retry',
  'revoke',
  'worker',
]);

export const I11_KILL_DEFAULTS = Object.freeze({
  enabled: false,
  mode: 'FIXTURE_ONLY',
  allowRealHttp: false,
});

const deny = () => {
  throw new Error('PUSH_KILL_SWITCH');
};

/**
 * @param {{
 *   enabled?: boolean,
 *   mode?: string,
 *   allowRealHttp?: boolean,
 *   layers?: {
 *     controlEnabled?: boolean,
 *     workerEnabled?: boolean,
 *     httpEntryEnabled?: boolean,
 *     flutterOverride?: boolean,
 *     productionAttestation?: boolean,
 *   },
 * }} [opts]
 */
export function createUnifiedKillSwitch(opts = {}) {
  const enabled = opts.enabled === true;
  const mode = opts.mode ?? I11_KILL_DEFAULTS.mode;
  // Real HTTP can never be armed by this API — even if a caller passes true.
  const allowRealHttp = false;
  const layers = Object.freeze({
    controlEnabled: opts.layers?.controlEnabled === true,
    workerEnabled: opts.layers?.workerEnabled === true,
    httpEntryEnabled: false, // index.ts PUSH_DISABLED is permanent for I11
    flutterOverride: false, // client cannot override
    productionAttestation: false, // I6 remains blocked
  });

  // If caller attempted to enable real HTTP or Flutter override, refuse construction.
  if (opts.allowRealHttp === true) deny();
  if (opts.layers?.httpEntryEnabled === true) deny();
  if (opts.layers?.flutterOverride === true) deny();
  if (opts.layers?.productionAttestation === true) deny();
  if (mode !== 'FIXTURE_ONLY') deny();

  let generation = 0;
  const observers = new Set();

  function snapshot() {
    return Object.freeze({
      enabled,
      mode,
      allowRealHttp,
      generation,
      layers: Object.freeze({ ...layers }),
      stages: I11_KILL_STAGES,
    });
  }

  function isArmed() {
    // Armed only when explicitly enabled AND fixture mode AND no real HTTP path.
    return (
      enabled === true &&
      mode === 'FIXTURE_ONLY' &&
      allowRealHttp === false &&
      layers.httpEntryEnabled === false &&
      layers.flutterOverride === false &&
      layers.productionAttestation === false
    );
  }

  function allow(stage) {
    if (!I11_KILL_STAGES.includes(stage)) return false;
    return isArmed();
  }

  function assert(stage) {
    if (allow(stage) !== true) deny();
    return true;
  }

  /** Fail-closed gate used as gateway preDispatchRevalidate. */
  async function preDispatchRevalidate(ctx) {
    const op = ctx?.op;
    const stage =
      op === 'open'
        ? 'open'
        : op === 'begin'
          ? 'begin'
          : op === 'complete'
            ? 'complete'
            : op === 'revoke'
              ? 'revoke'
              : null;
    if (stage == null) return false;
    return allow(stage) === true;
  }

  function subscribe(fn) {
    if (typeof fn !== 'function') deny();
    observers.add(fn);
    return () => observers.delete(fn);
  }

  // Mutable arming is intentionally absent: recreate the switch to change state.
  // Concurrent readers always see the frozen construction-time policy.
  void generation;

  return Object.freeze({
    kind: 'UNIFIED_KILL_SWITCH',
    persistence: Object.freeze({ class: 'process-local', distributed: false }),
    snapshot,
    isArmed,
    allow,
    assert,
    preDispatchRevalidate,
    subscribe,
  });
}

/**
 * Wrap a simulated worker run with kill-switch checks at acquire/claim/begin/dispatch/retry.
 * When the switch is OFF, returns disabled even if `enabled: true` was requested.
 */
export function withKillSwitchWorker(runWorkerFn, killSwitch) {
  if (typeof runWorkerFn !== 'function' || !killSwitch || typeof killSwitch.allow !== 'function') {
    throw new Error('PUSH_KILL_SWITCH');
  }
  return async function runWorkerGuarded(opts = {}) {
    if (killSwitch.allow('worker') !== true || killSwitch.allow('acquire') !== true) {
      return {
        status: 'disabled',
        metrics: {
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
        },
        killSwitch: 'off',
      };
    }
    const innerRepo = opts.repo;
    if (!innerRepo || typeof innerRepo !== 'object') throw new Error('PUSH_KILL_SWITCH');
    const repo = {
      acquire: async (...a) => {
        killSwitch.assert('acquire');
        return innerRepo.acquire(...a);
      },
      maintain: async (...a) => innerRepo.maintain(...a),
      claim: async (...a) => {
        killSwitch.assert('claim');
        return innerRepo.claim(...a);
      },
      begin: async (...a) => {
        killSwitch.assert('begin');
        return innerRepo.begin(...a);
      },
      finish: async (run, job, outcome) => {
        if (outcome?.kind === 'transient') killSwitch.assert('retry');
        else if (outcome?.kind === 'accepted') killSwitch.assert('dispatch');
        else killSwitch.assert('dispatch');
        return innerRepo.finish(run, job, outcome);
      },
      release: async (...a) => innerRepo.release(...a),
    };
    const adapter = async (signal) => {
      killSwitch.assert('dispatch');
      return opts.adapter(signal);
    };
    return runWorkerFn({ ...opts, repo, adapter });
  };
}
