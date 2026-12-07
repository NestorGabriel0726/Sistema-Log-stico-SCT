import test from 'node:test';
import assert from 'node:assert/strict';
import {
  createFixtureGateway,
  createIngressController,
  I7_INGRESS_DEFAULTS,
  I7_INGRESS_PERSISTENCE,
} from '../../functions/fid-proof/gateway_preflight.mjs';
import {createSessionGate} from '../../functions/fid-proof/session_gate.mjs';
import {createUnifiedKillSwitch} from '../../functions/fid-proof/kill_switch.mjs';

const armedKill = () => createUnifiedKillSwitch({enabled: true});

const U='00000000-0000-4000-8000-000000000001', S='00000000-0000-4000-8000-000000000002', C='00000000-0000-4000-8000-000000000003';
const issuer='https://fixture.invalid/auth/v1', t=1800000000;
const key=await crypto.subtle.generateKey({name:'ECDSA',namedCurve:'P-256'},true,['sign','verify']);
const jwk={...await crypto.subtle.exportKey('jwk',key.publicKey),kid:'fixture',alg:'ES256'};
const b64=x=>Buffer.from(x).toString('base64url');
const a=b64(JSON.stringify({alg:'ES256',kid:'fixture'}));
const b=b64(JSON.stringify({iss:issuer,aud:'authenticated',role:'authenticated',sub:U,session_id:S,iat:t-1,exp:t+60}));
const sig=await crypto.subtle.sign({name:'ECDSA',hash:'SHA-256'},key.privateKey,new TextEncoder().encode(a+'.'+b));
const auth='Bearer '+a+'.'+b+'.'+b64(sig);
const ip='a'.repeat(64);
const begin={op:'begin',scopeId:S,fid:'c'+'1'.repeat(21)};
const open={op:'open',environmentId:S,generation:1,revision:0,project:'sct-fixture',app:'com.sct.fixture',installationId:C,publicKey:'04'+'a'.repeat(128),consent:true};
const complete={op:'complete',scopeId:S,challengeId:C,nonce:'a'.repeat(64),signature:'b'.repeat(128)};
const revoke={op:'revoke',scopeId:S};
const req=(body,opts={})=>new Request('https://fixture.invalid/fid-proof'+(opts.suffix??''),{method:opts.method??'POST',headers:{authorization:opts.auth??auth,'content-type':'application/json',...opts.headers},body:typeof body==='string'?body:JSON.stringify(body)});

async function setup({
  live=true,
  kind='FIXTURE_ONLY',
  badIp=false,
  fail=false,
  wrongId=false,
  ingress,
  preDispatchRevalidate,
  transportDigest=ip,
  killSwitch=armedKill(),
}={}){
  const calls=[],transport={trusted:true};
  let lookups=0,factories=0,ips=0;
  const sessionGate=await createSessionGate({issuer,jwks:[jwk],now:()=>t*1000,checkLiveSession:async x=>{lookups++;assert.deepEqual(x,{userId:U,sessionId:S});return live;}});
  const gateway=createFixtureGateway({
    sessionGate,
    ingress,
    preDispatchRevalidate,
    killSwitch,
    ipDigestForTransport:async x=>{ips++;assert.equal(x,transport);return badIp?'invalid':transportDigest;},
    proofForIdentity:async x=>{factories++;assert.deepEqual(x,{userId:U,sessionId:S});assert.ok(Object.isFrozen(x));return {kind,
      open:async(...v)=>{calls.push(['open',...v]);return S;},
      begin:async(...v)=>{calls.push(['begin',...v]);if(fail)throw Error('secret FID nonce JWT');return wrongId?{nonce:'secret'}:C;},
      complete:async(...v)=>{calls.push(['complete',...v]);return wrongId?S:C;},
      revoke:async(...v)=>{calls.push(['revoke',...v]);return true;}};}});
  return {call:(r)=>gateway(r,transport),calls,counts:()=>[lookups,factories,ips],transport};
}

async function denied(r){assert.equal(r.status,403);assert.deepEqual(await r.json(),{error:'FID_GATEWAY_DENIED'});assert.equal(r.headers.get('cache-control'),'no-store');}

test('four fixed operations expose only opaque IDs or revoke result',async()=>{
  const x=await setup();
  for(const [body,expect] of [[open,{scopeId:S}],[begin,{challengeId:C}],[complete,{challengeId:C}],[revoke,{revoked:true}]]){
    const r=await x.call(req(body,{headers:{'x-forwarded-for':'attacker'}}));assert.equal(r.status,200);assert.deepEqual(await r.json(),expect);assert.equal(r.headers.get('cache-control'),'no-store');
  }
  assert.deepEqual(x.calls,[['open',S,1,0,'sct-fixture','com.sct.fixture',C,open.publicKey,true],['begin',S,begin.fid,ip],['complete',S,C,complete.nonce,complete.signature],['revoke',S]]);
  // I7: transport digest is required pre-auth on every accepted path, not only begin.
  assert.deepEqual(x.counts(),[4,4,4]);
});

test('forged identity, IP, dispatch, rotate and invalid shapes never reach auth or adapters',async()=>{
  const x=await setup();
  for(const body of [{...begin,userId:U},{...begin,ipHash:ip},{...begin,sessionId:S},{...begin,fid:'legacy-token'}, {...open,consent:false},{...open,generation:0},{...complete,signature:'a'}, {...revoke,op:'deliverFake'},{...revoke,op:'rotate'}, {...begin,op:'__proto__'}, [], null, 'invalid'])await denied(await x.call(req(body)));
  assert.deepEqual(x.counts(),[0,0,13]);assert.deepEqual(x.calls,[]);
});

test('method, path, encoding, type and bounded actual body length fail closed',async()=>{
  const x=await setup();
  for(const r of [req(begin,{method:'PUT'}),req(begin,{suffix:'?scope=other'}),req(begin,{headers:{'content-type':'text/plain'}}),req(begin,{headers:{'content-encoding':'gzip'}})])await denied(await x.call(r));
  assert.deepEqual(x.counts(),[0,0,0]);
  // Body/length abuses still consume pre-auth transport budget (never client headers).
  for(const r of [req(begin,{headers:{'content-length':'5000'}}),req(begin,{headers:{'content-length':'1'}}),req(' '.repeat(2049))])await denied(await x.call(r));
  assert.deepEqual(x.counts(),[0,0,3]);assert.deepEqual(x.calls,[]);
});

test('invalid signature or revoked session cannot instantiate a proof service',async()=>{
  const x=await setup();await denied(await x.call(req(begin,{auth:'Bearer a.b.c'})));assert.deepEqual(x.counts(),[0,0,1]);
  const y=await setup({live:false});await denied(await y.call(req(begin)));assert.deepEqual(y.counts(),[1,0,1]);
});

test('untrusted IP adapter or real service type is rejected before mutation',async()=>{
  const x=await setup({badIp:true});await denied(await x.call(req(begin)));assert.deepEqual(x.counts(),[0,0,1]);assert.deepEqual(x.calls,[]);
  const y=await setup({kind:'REAL'});await denied(await y.call(req(begin)));assert.deepEqual(y.calls,[]);
});

test('unexpected results and exception details never enter responses; no automatic retry',async()=>{
  const x=await setup({fail:true});await denied(await x.call(req(begin)));assert.equal(x.calls.length,1);
  const y=await setup({wrongId:true});await denied(await y.call(req(begin)));await denied(await y.call(req(complete)));assert.equal(y.calls.length,2);
});

test('I7: process-local ingress is not distributed protection',()=>{
  assert.equal(I7_INGRESS_PERSISTENCE.distributed,false);
  assert.equal(I7_INGRESS_PERSISTENCE.class,'process-local-memory');
  const c=createIngressController();
  assert.equal(c.persistence.distributed,false);
  assert.equal(c.limits.preAuthMax,I7_INGRESS_DEFAULTS.preAuthMax);
});

test('I7: pre-auth transport rate limit denies before session lookup',async()=>{
  let now=1_000_000;
  const ingress=createIngressController({now:()=>now,preAuthMax:2,preAuthWindowMs:60_000,postAuthMax:100});
  const x=await setup({ingress});
  assert.equal((await x.call(req(begin))).status,200);
  assert.equal((await x.call(req(open))).status,200);
  await denied(await x.call(req(revoke)));
  assert.deepEqual(x.counts(),[2,2,3]);
  assert.equal(x.calls.length,2);
  now+=60_001;
  assert.equal((await x.call(req(revoke))).status,200);
});

test('I7: post-auth identity rate limit denies after verified session',async()=>{
  let now=2_000_000;
  const ingress=createIngressController({now:()=>now,preAuthMax:100,postAuthMax:2,postAuthWindowMs:60_000});
  const x=await setup({ingress});
  assert.equal((await x.call(req(begin))).status,200);
  assert.equal((await x.call(req(open))).status,200);
  await denied(await x.call(req(complete)));
  assert.deepEqual(x.counts(),[3,2,3]);
  assert.equal(x.calls.length,2);
});

test('I7: client X-Forwarded-For cannot mint a separate pre-auth budget',async()=>{
  let now=3_000_000;
  const ingress=createIngressController({now:()=>now,preAuthMax:1,preAuthWindowMs:60_000,postAuthMax:100});
  const x=await setup({ingress});
  assert.equal((await x.call(req(begin,{headers:{'x-forwarded-for':'1.2.3.4'}}))).status,200);
  await denied(await x.call(req(open,{headers:{'x-forwarded-for':'9.9.9.9'}})));
  assert.deepEqual(x.counts(),[1,1,2]);
});

test('I7: global concurrency isolates overlapping handlers',async()=>{
  const ingress=createIngressController({maxConcurrentGlobal:1,preAuthMax:100,postAuthMax:100,requestTimeoutMs:5_000});
  const calls=[];
  let lookups=0,factories=0,ips=0;
  const transport={trusted:true};
  const sessionGate=await createSessionGate({issuer,jwks:[jwk],now:()=>t*1000,checkLiveSession:async()=>{lookups++;return true;}});
  let holdResolve;
  const hold=new Promise(r=>{holdResolve=r;});
  const gateway=createFixtureGateway({
    sessionGate,
    ingress,
    killSwitch:armedKill(),
    ipDigestForTransport:async()=>{ips++;return ip;},
    proofForIdentity:async()=>{factories++;return {kind:'FIXTURE_ONLY',
      open:async()=>S,
      begin:async(...v)=>{calls.push(['begin',...v]);await hold;return C;},
      complete:async()=>C,
      revoke:async()=>true};},
  });
  const first=gateway(req(begin),transport);
  await new Promise(r=>setTimeout(r,20));
  await denied(await gateway(req(open),transport));
  holdResolve();
  assert.equal((await first).status,200);
  assert.equal(calls.length,1);
  assert.ok(lookups>=1);assert.ok(factories>=1);assert.ok(ips>=2);
});

test('I7: request timeout fails closed and never returns success after abort',async()=>{
  const ingress=createIngressController({requestTimeoutMs:30,preAuthMax:100,postAuthMax:100,maxConcurrentGlobal:4});
  const transport={trusted:true};
  const sessionGate=await createSessionGate({issuer,jwks:[jwk],now:()=>t*1000,checkLiveSession:async()=>true});
  let beginSettled=false;
  const gateway=createFixtureGateway({
    sessionGate,
    ingress,
    killSwitch:armedKill(),
    ipDigestForTransport:async()=>ip,
    proofForIdentity:async()=>({kind:'FIXTURE_ONLY',
      open:async()=>S,
      begin:async()=>{
        await new Promise(r=>setTimeout(r,200));
        beginSettled=true;
        return C;
      },
      complete:async()=>C,
      revoke:async()=>true}),
  });
  const timedOut=await gateway(req(begin),transport);
  await denied(timedOut);
  await new Promise(r=>setTimeout(r,250));
  assert.equal(beginSettled,true);
  // Late settlement cannot upgrade the already-denied client response.
  assert.equal(timedOut.status,403);
  // Regression: omitted kill switch defaults OFF (no implicit allow).
  const blocked=createFixtureGateway({
    sessionGate,
    ingress:createIngressController({preAuthMax:100,postAuthMax:100}),
    ipDigestForTransport:async()=>ip,
    proofForIdentity:async()=>({kind:'FIXTURE_ONLY',open:async()=>S,begin:async()=>C,complete:async()=>C,revoke:async()=>true}),
  });
  await denied(await blocked(req(begin),transport));
});

test('I7: preDispatchRevalidate hook can deny before proof mutation',async()=>{
  let seen=null;
  const x=await setup({
    preDispatchRevalidate:async(ctx)=>{seen=ctx;return false;},
  });
  await denied(await x.call(req(begin)));
  assert.equal(seen.op,'begin');
  assert.equal(seen.userId,U);
  assert.equal(seen.sessionId,S);
  assert.equal(seen.transportDigest,ip);
  assert.deepEqual(x.calls,[]);
  assert.deepEqual(x.counts(),[1,0,1]);
});

test('I7: preDispatchRevalidate must return exactly true',async()=>{
  const x=await setup({preDispatchRevalidate:async()=>'yes'});
  await denied(await x.call(req(begin)));
  assert.deepEqual(x.calls,[]);
});
