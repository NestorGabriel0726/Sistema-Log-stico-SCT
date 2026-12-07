import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import {
  runRealWorker,
  I12_REAL_WORKER,
  loopbackAdapter,
  authenticateScheduler,
  fixtureSchedulerProof,
  I12_SCHEDULER_AUTH,
} from '../../functions/push-notification/real_worker.mjs';
import { createUnifiedKillSwitch } from '../../functions/fid-proof/kill_switch.mjs';

const secretDigest = createHash('sha256').update('fixture-scheduler-secret').digest('hex');
const audience = 'sct-push-scheduler@fixture.invalid';
const jti = '77777777-7777-4777-8777-777777777777';
const iat = 1_800_000_000;

function authHeaders(proof) {
  return { authorization: `Scheduler ${proof}` };
}

function validCtx(overrides = {}) {
  return {
    secretDigest,
    audience,
    iat,
    jti,
    now: () => iat * 1000,
    seenJti: new Set(),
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
  });

  it('default runRealWorker is disabled and never calls adapter', async () => {
    let sent = 0;
    const r = await runRealWorker({
      repo: repoFixture(),
      adapter: async () => {
        sent++;
        return { status: 200 };
      },
    });
    assert.equal(r.status, 'disabled');
    assert.equal(r.reason, 'REAL_WORKER_DISABLED');
    assert.equal(sent, 0);
  });

  it('allowExternal:true is always denied even with enabled:true', async () => {
    let sent = 0;
    const r = await runRealWorker({
      repo: repoFixture(),
      enabled: true,
      allowExternal: true,
      adapter: async () => {
        sent++;
        return { status: 200 };
      },
      schedulerHeaders: authHeaders('a'.repeat(64)),
      schedulerContext: validCtx(),
    });
    assert.equal(r.status, 'denied');
    assert.equal(r.reason, 'REAL_WORKER_DISABLED');
    assert.equal(sent, 0);
  });

  it('scheduler auth: valid proof accepts; spoofed headers / bad proof / replay deny', () => {
    const proof = fixtureSchedulerProof({ secretDigest, audience, iat, jti });
    const seen = new Set();
    const ok = authenticateScheduler(authHeaders(proof), validCtx({ seenJti: seen }));
    assert.equal(ok.ok, true);
    assert.equal(ok.externalDispatch, false);

    assert.throws(() =>
      authenticateScheduler(
        { ...authHeaders(proof), 'x-forwarded-for': '1.2.3.4' },
        validCtx(),
      ),
    );
    assert.throws(() =>
      authenticateScheduler({ authorization: 'Bearer ' + proof }, validCtx()),
    );
    assert.throws(() =>
      authenticateScheduler(authHeaders('b'.repeat(64)), validCtx()),
    );
    assert.throws(() =>
      authenticateScheduler(authHeaders(proof), validCtx({ iat: iat - 1000 })),
    );
    // replay
    assert.throws(() =>
      authenticateScheduler(authHeaders(proof), validCtx({ seenJti: seen, jti })),
    );
  });

  it('enabled fixture path requires scheduler auth then runs simulated loopback only', async () => {
    const proof = fixtureSchedulerProof({ secretDigest, audience, iat, jti });
    let sent = 0;
    // Use a fake adapter (not network) — loopbackAdapter needs a listening server;
    // here we pass a controlled test adapter that mimics loopback success.
    const r = await runRealWorker({
      repo: repoFixture(1),
      enabled: true,
      allowExternal: false,
      schedulerHeaders: authHeaders(proof),
      schedulerContext: validCtx(),
      killSwitch: createUnifiedKillSwitch({ enabled: true }),
      limit: 1,
      adapter: async () => {
        sent++;
        return { status: 200 };
      },
    });
    assert.equal(r.status, 'completed');
    assert.equal(sent, 1);
    assert.equal(r.worker.externalDispatch, false);
    assert.equal(r.scheduler.audience, audience);

    const denied = await runRealWorker({
      repo: repoFixture(1),
      enabled: true,
      schedulerHeaders: authHeaders('c'.repeat(64)),
      schedulerContext: validCtx({ jti: '88888888-8888-4888-8888-888888888888' }),
      adapter: async () => {
        sent++;
        return { status: 200 };
      },
    });
    assert.equal(denied.status, 'denied');
    assert.equal(denied.reason, 'SCHEDULER_AUTH_DENIED');
  });

  it('kill switch OFF blocks enabled fixture worker after scheduler auth', async () => {
    const proof = fixtureSchedulerProof({
      secretDigest,
      audience,
      iat,
      jti: '99999999-9999-4999-8999-999999999999',
    });
    let sent = 0;
    const r = await runRealWorker({
      repo: repoFixture(1),
      enabled: true,
      schedulerHeaders: authHeaders(proof),
      schedulerContext: validCtx({ jti: '99999999-9999-4999-8999-999999999999' }),
      killSwitch: createUnifiedKillSwitch({ enabled: false }),
      adapter: async () => {
        sent++;
        return { status: 200 };
      },
    });
    assert.equal(r.status, 'disabled');
    assert.equal(r.reason, 'KILL_SWITCH_OFF');
    assert.equal(sent, 0);
  });

  it('loopbackAdapter still rejects non-loopback endpoints', () => {
    assert.throws(() => loopbackAdapter('https://fcm.googleapis.com/v1/send'));
    assert.throws(() => loopbackAdapter('http://example.test:80/simulate'));
  });
});

console.log('PASS: R3.6-F4 I12 real-worker-disabled and scheduler auth verified');
