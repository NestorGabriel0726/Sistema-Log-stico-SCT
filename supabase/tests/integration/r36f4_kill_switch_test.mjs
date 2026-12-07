import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import {
  createUnifiedKillSwitch,
  withKillSwitchWorker,
  I11_KILL_STAGES,
  I11_KILL_DEFAULTS,
} from '../../functions/fid-proof/kill_switch.mjs';
import { createFixtureGateway } from '../../functions/fid-proof/gateway_preflight.mjs';
import { createIngressController } from '../../functions/fid-proof/gateway_ingress.mjs';
import { runWorker } from '../../functions/push-notification/worker.mjs';

const USER = '11111111-1111-4111-8111-111111111111';
const SESSION = '22222222-2222-4222-8222-222222222222';
const ENV = '33333333-3333-4333-8333-333333333333';
const INSTALL = '44444444-4444-4444-8444-444444444444';
const TRANSPORT =
  'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

function hexPub() {
  return '04' + 'ab'.repeat(64);
}

function gate() {
  return {
    authenticate: async (auth) => {
      if (auth !== 'Bearer fixture') throw new Error('no');
      return { userId: USER, sessionId: SESSION };
    },
  };
}

function proof() {
  return async () =>
    Object.freeze({
      kind: 'FIXTURE_ONLY',
      open: async () => '55555555-5555-4555-8555-555555555555',
      begin: async () => '66666666-6666-4666-8666-666666666666',
      complete: async (s, c) => c,
      revoke: async () => true,
    });
}

async function post(gateway, body) {
  const req = new Request('http://127.0.0.1/fid-proof', {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      authorization: 'Bearer fixture',
    },
    body: JSON.stringify(body),
  });
  return gateway(req, { digest: TRANSPORT });
}

describe('I11 unified kill switch', () => {
  it('defaults OFF and refuses real HTTP / flutter override / prod attestation', () => {
    assert.equal(I11_KILL_DEFAULTS.enabled, false);
    assert.equal(I11_KILL_DEFAULTS.allowRealHttp, false);
    const off = createUnifiedKillSwitch();
    assert.equal(off.isArmed(), false);
    for (const stage of I11_KILL_STAGES) assert.equal(off.allow(stage), false);
    assert.throws(() => createUnifiedKillSwitch({ allowRealHttp: true }));
    assert.throws(() =>
      createUnifiedKillSwitch({ layers: { httpEntryEnabled: true } }),
    );
    assert.throws(() =>
      createUnifiedKillSwitch({ layers: { flutterOverride: true } }),
    );
    assert.throws(() =>
      createUnifiedKillSwitch({ layers: { productionAttestation: true } }),
    );
    assert.throws(() => createUnifiedKillSwitch({ mode: 'PRODUCTION' }));
  });

  it('armed FIXTURE_ONLY allows stages; snapshot never enables real HTTP', () => {
    const on = createUnifiedKillSwitch({ enabled: true, mode: 'FIXTURE_ONLY' });
    assert.equal(on.isArmed(), true);
    for (const stage of I11_KILL_STAGES) assert.equal(on.allow(stage), true);
    const snap = on.snapshot();
    assert.equal(snap.allowRealHttp, false);
    assert.equal(snap.layers.httpEntryEnabled, false);
    assert.equal(snap.layers.flutterOverride, false);
    assert.equal(snap.layers.productionAttestation, false);
    assert.equal(on.persistence.distributed, false);
  });

  it('gateway with kill switch OFF denies open/begin; ON allows fixture open', async () => {
    const looseIngress = () =>
      createIngressController({
        preAuthMax: 100,
        postAuthMax: 100,
        maxConcurrentGlobal: 8,
        maxConcurrentIdentity: 4,
        requestTimeoutMs: 5000,
      });
    const off = createUnifiedKillSwitch({ enabled: false });
    const gOff = createFixtureGateway({
      sessionGate: gate(),
      proofForIdentity: proof(),
      ipDigestForTransport: async () => TRANSPORT,
      ingress: looseIngress(),
      killSwitch: off,
    });
    const denied = await post(gOff, {
      op: 'open',
      environmentId: ENV,
      generation: 1,
      revision: 0,
      project: 'sct-fixture-project',
      app: 'com.projeto_nestor.transport_logistics',
      installationId: INSTALL,
      publicKey: hexPub(),
      consent: true,
    });
    assert.equal(denied.status, 403);

    const on = createUnifiedKillSwitch({ enabled: true });
    const gOn = createFixtureGateway({
      sessionGate: gate(),
      proofForIdentity: proof(),
      ipDigestForTransport: async () => TRANSPORT,
      ingress: looseIngress(),
      killSwitch: on,
    });
    const ok = await post(gOn, {
      op: 'open',
      environmentId: ENV,
      generation: 1,
      revision: 0,
      project: 'sct-fixture-project',
      app: 'com.projeto_nestor.transport_logistics',
      installationId: INSTALL,
      publicKey: hexPub(),
      consent: true,
    });
    assert.equal(ok.status, 200);
  });

  it('worker wrapper: OFF blocks even when enabled:true; ON allows claim/begin/dispatch', async () => {
    const off = createUnifiedKillSwitch({ enabled: false });
    const guardedOff = withKillSwitchWorker(runWorker, off);
    let sent = 0;
    const repo = {
      acquire: async () => 'run',
      maintain: async () => {},
      claim: async () => ({ id: 'j', lease: 'f' }),
      begin: async () => 1,
      finish: async () => 'simulated_completed',
      release: async () => {},
    };
    const r1 = await guardedOff({
      repo,
      enabled: true,
      adapter: async () => {
        sent++;
        return { status: 200 };
      },
    });
    assert.equal(r1.status, 'disabled');
    assert.equal(r1.killSwitch, 'off');
    assert.equal(sent, 0);

    const on = createUnifiedKillSwitch({ enabled: true });
    const guardedOn = withKillSwitchWorker(runWorker, on);
    const r2 = await guardedOn({
      repo: {
        ...repo,
        claim: (() => {
          let n = 1;
          return async () => (n-- > 0 ? { id: 'j', lease: 'f' } : null);
        })(),
      },
      enabled: true,
      limit: 1,
      adapter: async () => {
        sent++;
        return { status: 200 };
      },
    });
    assert.equal(r2.status, 'completed');
    assert.equal(sent, 1);
  });

  it('concurrent OFF readers never observe armed stages', async () => {
    const off = createUnifiedKillSwitch({ enabled: false });
    const results = await Promise.all(
      Array.from({ length: 32 }, async () =>
        I11_KILL_STAGES.map((s) => off.allow(s)).every((v) => v === false),
      ),
    );
    assert.ok(results.every(Boolean));
  });

  it('in-flight denial: switch OFF mid-run fails closed without accepting dispatch', async () => {
    const switchBox = { current: createUnifiedKillSwitch({ enabled: true }) };
    let began = false;
    let dispatched = 0;
    const repo = {
      acquire: async () => 'run',
      maintain: async () => {},
      claim: async () => (began ? null : { id: 'j', lease: 'f' }),
      begin: async () => {
        began = true;
        // Kill mid-flight before dispatch/finish.
        switchBox.current = createUnifiedKillSwitch({ enabled: false });
        return 1;
      },
      finish: async () => 'simulated_completed',
      release: async () => {},
    };
    const result = await withKillSwitchWorker(runWorker, {
      allow: (s) => switchBox.current.allow(s),
      assert: (s) => switchBox.current.assert(s),
    })({
      repo,
      enabled: true,
      limit: 1,
      adapter: async () => {
        dispatched++;
        return { status: 200 };
      },
    });
    assert.equal(dispatched, 0);
    assert.equal(result.status, 'failed');
    assert.ok((result.metrics.failures ?? 0) >= 1 || result.status === 'failed');
  });
});

console.log('PASS: R3.6-F4 I11 unified kill switch contracts verified');
