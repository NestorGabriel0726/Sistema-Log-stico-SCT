import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import {
  runRealWorker,
  I12_REAL_WORKER,
  loopbackAdapter,
  fakeControlledAdapter,
  SCT_ADAPTER_KIND,
  isRegisteredControlledAdapter,
  authenticateScheduler,
  fixtureSchedulerProof,
  createSchedulerReplayStore,
  schedulerSecretDigest,
  fixtureSchedulerSecretKey,
  I12_SCHEDULER_AUTH,
} from '../../functions/push-notification/real_worker.mjs';
import { createUnifiedKillSwitch } from '../../functions/fid-proof/kill_switch.mjs';

const secretKeyHex = fixtureSchedulerSecretKey();
const secretDigest = schedulerSecretDigest(secretKeyHex);
const audience = 'sct-push-scheduler@fixture.invalid';
const purpose = 'sct.worker.claim';
const operationId = '66666666-6666-4666-8666-666666666666';
const jti = '77777777-7777-4777-8777-777777777777';
const iat = 1_800_000_000;

function authHeaders(proof) {
  return { authorization: `Scheduler ${proof}` };
}

function validCtx(overrides = {}) {
  return {
    secretKeyHex,
    secretDigest,
    audience,
    purpose,
    operationId,
    iat,
    jti,
    now: () => iat * 1000,
    replayStore: createSchedulerReplayStore({ now: () => iat * 1000 }),
    ...overrides,
  };
}

function repoFixture(jobs = 1) {
  let left = jobs;
  return {
    acquire: async () => 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    maintain: async () => {},
    claim: async () =>
      left-- > 0
        ? {
            id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
            lease: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
          }
        : null,
    begin: async () => 1,
    finish: async () => 'simulated_completed',
    release: async () => {},
  };
}

describe('I12 real worker disabled + scheduler auth', () => {
  it('skeleton permanently disables external dispatch', () => {
    assert.equal(I12_REAL_WORKER.enabled, false);
    assert.equal(I12_REAL_WORKER.externalDispatch, false);
    assert.equal(I12_REAL_WORKER.destinations.real, false);
    assert.equal(I12_REAL_WORKER.kms, 'FAKE_ONLY');
    assert.equal(I12_SCHEDULER_AUTH.deployed, false);
    assert.equal(I12_SCHEDULER_AUTH.algorithm, 'HMAC-SHA256');
  });

  it('default runRealWorker is disabled and never calls adapter', async () => {
    let sent = 0;
    const r = await runRealWorker({
      repo: repoFixture(),
      adapter: fakeControlledAdapter(async () => {
        sent++;
        return { status: 200 };
      }),
    });
    assert.equal(r.status, 'disabled');
    assert.equal(r.reason, 'REAL_WORKER_DISABLED');
    assert.equal(sent, 0);
  });

  it('allowExternal:true is always denied even with enabled:true', async () => {
    let sent = 0;
    const proof = fixtureSchedulerProof({
      secretKeyHex,
      audience,
      purpose,
      operationId,
      iat,
      jti,
    });
    const r = await runRealWorker({
      repo: repoFixture(),
      enabled: true,
      allowExternal: true,
      killSwitch: createUnifiedKillSwitch({ enabled: true }),
      adapter: fakeControlledAdapter(async () => {
        sent++;
        return { status: 200 };
      }),
      schedulerHeaders: authHeaders(proof),
      schedulerContext: validCtx(),
    });
    assert.equal(r.status, 'denied');
    assert.equal(r.reason, 'REAL_WORKER_DISABLED');
    assert.equal(sent, 0);
  });

  it('arbitrary function adapters cannot bypass destination controls', async () => {
    const proof = fixtureSchedulerProof({
      secretKeyHex,
      audience,
      purpose,
      operationId,
      iat,
      jti: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
    });
    let sent = 0;
    const arbitrary = async () => {
      sent++;
      return { status: 200 };
    };
    assert.equal(arbitrary[SCT_ADAPTER_KIND], undefined);
    const r = await runRealWorker({
      repo: repoFixture(),
      enabled: true,
      killSwitch: createUnifiedKillSwitch({ enabled: true }),
      adapter: arbitrary,
      schedulerHeaders: authHeaders(proof),
      schedulerContext: validCtx({
        jti: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
        replayStore: createSchedulerReplayStore({ now: () => iat * 1000 }),
      }),
    });
    assert.equal(r.status, 'denied');
    assert.equal(r.reason, 'ADAPTER_NOT_CONTROLLED');
    assert.equal(sent, 0);
  });

  it('I12: markControlledAdapter is not part of the real_worker public surface', async () => {
    const mod = await import('../../functions/push-notification/real_worker.mjs');
    assert.equal('markControlledAdapter' in mod, false);
    assert.equal(typeof mod.markControlledAdapter, 'undefined');
    assert.equal(typeof mod.fakeControlledAdapter, 'function');
    assert.equal(typeof mod.loopbackAdapter, 'function');
    // Raw handler identity must not enter the WeakSet — only the factory wrapper.
    const raw = async () => ({ status: 200 });
    const wrapped = fakeControlledAdapter(raw);
    assert.equal(isRegisteredControlledAdapter(raw), false);
    assert.equal(isRegisteredControlledAdapter(wrapped), true);
  });

  it('I12: forging Symbol/property adapter tags does not grant egress', async () => {
    const proof = fixtureSchedulerProof({
      secretKeyHex,
      audience,
      purpose,
      operationId,
      iat,
      jti: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2',
    });
    let sent = 0;
    const forged = async () => {
      sent++;
      return { status: 200 };
    };
    // Forge diagnostic Symbol and enumerable kind — WeakSet still excludes it.
    Object.defineProperty(forged, SCT_ADAPTER_KIND, {
      value: 'FAKE_CONTROLLED',
      enumerable: false,
      configurable: false,
    });
    forged.kind = 'LOOPBACK_SIMULATED';
    assert.equal(forged[SCT_ADAPTER_KIND], 'FAKE_CONTROLLED');
    const r = await runRealWorker({
      repo: repoFixture(),
      enabled: true,
      killSwitch: createUnifiedKillSwitch({ enabled: true }),
      adapter: forged,
      schedulerHeaders: authHeaders(proof),
      schedulerContext: validCtx({
        jti: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2',
        replayStore: createSchedulerReplayStore({ now: () => iat * 1000 }),
      }),
    });
    assert.equal(r.status, 'denied');
    assert.equal(r.reason, 'ADAPTER_NOT_CONTROLLED');
    assert.equal(sent, 0);
  });

  it('I11: withKillSwitchWorker mid-stage OFF blocks claim/begin/dispatch after entry', async () => {
    const proof = fixtureSchedulerProof({
      secretKeyHex,
      audience,
      purpose,
      operationId,
      iat,
      jti: 'cccccccc-cccc-4ccc-8ccc-ccccccccccc1',
    });
    const switchBox = { current: createUnifiedKillSwitch({ enabled: true }) };
    let began = false;
    let dispatched = 0;
    const repo = {
      acquire: async () => 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      maintain: async () => {},
      claim: async () => (began ? null : { id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', lease: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc' }),
      begin: async () => {
        began = true;
        // Mid-flight: kill before dispatch — entry allow was already true.
        switchBox.current = createUnifiedKillSwitch({ enabled: false });
        return 1;
      },
      finish: async () => 'simulated_completed',
      release: async () => {},
    };
    const r = await runRealWorker({
      repo,
      enabled: true,
      schedulerHeaders: authHeaders(proof),
      schedulerContext: validCtx({
        jti: 'cccccccc-cccc-4ccc-8ccc-ccccccccccc1',
        replayStore: createSchedulerReplayStore({ now: () => iat * 1000 }),
      }),
      killSwitch: {
        allow: (s) => switchBox.current.allow(s),
        assert: (s) => switchBox.current.assert(s),
      },
      limit: 1,
      adapter: fakeControlledAdapter(async () => {
        dispatched++;
        return { status: 200 };
      }),
    });
    assert.equal(dispatched, 0);
    assert.equal(r.killSwitchStages, 'withKillSwitchWorker');
    assert.ok(r.status === 'failed' || (r.metrics?.failures ?? 0) >= 1);
  });

  it('scheduler HMAC auth: valid proof accepts; spoofed / replay / missing store deny', () => {
    const proof = fixtureSchedulerProof({
      secretKeyHex,
      audience,
      purpose,
      operationId,
      iat,
      jti,
    });
    const store = createSchedulerReplayStore({ now: () => iat * 1000 });
    const ok = authenticateScheduler(authHeaders(proof), validCtx({ replayStore: store }));
    assert.equal(ok.ok, true);
    assert.equal(ok.externalDispatch, false);
    assert.equal(ok.purpose, purpose);
    assert.equal(ok.operationId, operationId);

    assert.throws(() =>
      authenticateScheduler(
        { ...authHeaders(proof), 'x-forwarded-for': '1.2.3.4' },
        validCtx({ replayStore: createSchedulerReplayStore({ now: () => iat * 1000 }) }),
      ),
    );
    assert.throws(() =>
      authenticateScheduler(
        { authorization: 'Bearer ' + proof },
        validCtx({ replayStore: createSchedulerReplayStore({ now: () => iat * 1000 }) }),
      ),
    );
    assert.throws(() =>
      authenticateScheduler(authHeaders(proof), validCtx({ replayStore: null })),
    );
    assert.throws(() =>
      authenticateScheduler(authHeaders(proof), validCtx({ replayStore: store, jti })),
    );
  });

  it('enabled fixture path requires kill switch + HMAC + controlled adapter', async () => {
    const proof = fixtureSchedulerProof({
      secretKeyHex,
      audience,
      purpose,
      operationId,
      iat,
      jti: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',
    });
    let sent = 0;
    const missingKill = await runRealWorker({
      repo: repoFixture(1),
      enabled: true,
      schedulerHeaders: authHeaders(proof),
      schedulerContext: validCtx({
        jti: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',
        replayStore: createSchedulerReplayStore({ now: () => iat * 1000 }),
      }),
      adapter: fakeControlledAdapter(async () => {
        sent++;
        return { status: 200 };
      }),
    });
    assert.equal(missingKill.status, 'disabled');
    assert.equal(missingKill.reason, 'KILL_SWITCH_REQUIRED');

    const r = await runRealWorker({
      repo: repoFixture(1),
      enabled: true,
      allowExternal: false,
      schedulerHeaders: authHeaders(proof),
      schedulerContext: validCtx({
        jti: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',
        replayStore: createSchedulerReplayStore({ now: () => iat * 1000 }),
      }),
      killSwitch: createUnifiedKillSwitch({ enabled: true }),
      limit: 1,
      adapter: fakeControlledAdapter(async () => {
        sent++;
        return { status: 200 };
      }),
    });
    assert.equal(r.status, 'completed');
    assert.equal(sent, 1);
    assert.equal(r.worker.externalDispatch, false);
    assert.equal(r.scheduler.audience, audience);
    assert.equal(r.scheduler.purpose, purpose);
  });

  it('kill switch OFF blocks enabled fixture worker after scheduler auth', async () => {
    const proof = fixtureSchedulerProof({
      secretKeyHex,
      audience,
      purpose,
      operationId,
      iat,
      jti: '99999999-9999-4999-8999-999999999999',
    });
    let sent = 0;
    const r = await runRealWorker({
      repo: repoFixture(1),
      enabled: true,
      schedulerHeaders: authHeaders(proof),
      schedulerContext: validCtx({
        jti: '99999999-9999-4999-8999-999999999999',
        replayStore: createSchedulerReplayStore({ now: () => iat * 1000 }),
      }),
      killSwitch: createUnifiedKillSwitch({ enabled: false }),
      adapter: fakeControlledAdapter(async () => {
        sent++;
        return { status: 200 };
      }),
    });
    assert.equal(r.status, 'disabled');
    assert.equal(r.reason, 'KILL_SWITCH_OFF');
    assert.equal(sent, 0);
  });

  it('loopbackAdapter registers WeakSet trust and rejects non-loopback endpoints', () => {
    assert.throws(() => loopbackAdapter('https://fcm.googleapis.com/v1/send'));
    assert.throws(() => loopbackAdapter('http://example.test:80/simulate'));
    // Construction with a valid loopback URL shape registers trust (no fetch until invoke).
    const tagged = loopbackAdapter('http://127.0.0.1:9/simulate');
    assert.equal(tagged[SCT_ADAPTER_KIND], 'LOOPBACK_SIMULATED');
    assert.equal(isRegisteredControlledAdapter(tagged), true);
    assert.equal(isRegisteredControlledAdapter(async () => ({ status: 200 })), false);
  });

  it('enabled fixture path reports withKillSwitchWorker stage wiring', async () => {
    const proof = fixtureSchedulerProof({
      secretKeyHex,
      audience,
      purpose,
      operationId,
      iat,
      jti: 'dddddddd-dddd-4ddd-8ddd-ddddddddddd1',
    });
    const r = await runRealWorker({
      repo: repoFixture(1),
      enabled: true,
      schedulerHeaders: authHeaders(proof),
      schedulerContext: validCtx({
        jti: 'dddddddd-dddd-4ddd-8ddd-ddddddddddd1',
        replayStore: createSchedulerReplayStore({ now: () => iat * 1000 }),
      }),
      killSwitch: createUnifiedKillSwitch({ enabled: true }),
      limit: 1,
      adapter: fakeControlledAdapter(async () => ({ status: 200 })),
    });
    assert.equal(r.status, 'completed');
    assert.equal(r.killSwitchStages, 'withKillSwitchWorker');
  });
});

console.log('PASS: R3.6-F4 I12 real-worker-disabled and scheduler auth verified');
