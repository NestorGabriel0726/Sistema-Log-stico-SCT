import test from 'node:test';
import assert from 'node:assert/strict';
import {createFixtureGateway} from '../../functions/fid-proof/gateway_preflight.mjs';
import {createSessionGate} from '../../functions/fid-proof/session_gate.mjs';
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
async function setup({live=true,kind='FIXTURE_ONLY',badIp=false,fail=false,wrongId=false}={}){
  const calls=[],transport={trusted:true};
  let lookups=0,factories=0,ips=0;
  const sessionGate=await createSessionGate({issuer,jwks:[jwk],now:()=>t*1000,checkLiveSession:async x=>{lookups++;assert.deepEqual(x,{userId:U,sessionId:S});return live;}});
  const gateway=createFixtureGateway({sessionGate,ipDigestForTransport:async x=>{ips++;assert.equal(x,transport);return badIp?'invalid':ip;},
    proofForIdentity:async x=>{factories++;assert.deepEqual(x,{userId:U,sessionId:S});assert.ok(Object.isFrozen(x));return {kind,
      open:async(...v)=>{calls.push(['open',...v]);return S;},
      begin:async(...v)=>{calls.push(['begin',...v]);if(fail)throw Error('secret FID nonce JWT');return wrongId?{nonce:'secret'}:C;},
      complete:async(...v)=>{calls.push(['complete',...v]);return wrongId?S:C;},
      revoke:async(...v)=>{calls.push(['revoke',...v]);return true;}};}});
  return {call:(r)=>gateway(r,transport),calls,counts:()=>[lookups,factories,ips]};
}
async function denied(r){assert.equal(r.status,403);assert.deepEqual(await r.json(),{error:'FID_GATEWAY_DENIED'});assert.equal(r.headers.get('cache-control'),'no-store');}
test('four fixed operations expose only opaque IDs or revoke result',async()=>{
  const x=await setup();
  for(const [body,expect] of [[open,{scopeId:S}],[begin,{challengeId:C}],[complete,{challengeId:C}],[revoke,{revoked:true}]]){
    const r=await x.call(req(body,{headers:{'x-forwarded-for':'attacker'}}));assert.equal(r.status,200);assert.deepEqual(await r.json(),expect);assert.equal(r.headers.get('cache-control'),'no-store');
  }
  assert.deepEqual(x.calls,[['open',S,1,0,'sct-fixture','com.sct.fixture',C,open.publicKey,true],['begin',S,begin.fid,ip],['complete',S,C,complete.nonce,complete.signature],['revoke',S]]);
  assert.deepEqual(x.counts(),[4,4,1]);
});
test('forged identity, IP, dispatch, rotate and invalid shapes never reach auth or adapters',async()=>{
  const x=await setup();
  for(const body of [{...begin,userId:U},{...begin,ipHash:ip},{...begin,sessionId:S},{...begin,fid:'legacy-token'}, {...open,consent:false},{...open,generation:0},{...complete,signature:'a'}, {...revoke,op:'deliverFake'},{...revoke,op:'rotate'}, {...begin,op:'__proto__'}, [], null, 'invalid'])await denied(await x.call(req(body)));
  assert.deepEqual(x.counts(),[0,0,0]);assert.deepEqual(x.calls,[]);
});
test('method, path, encoding, type and bounded actual body length fail closed',async()=>{
  const x=await setup();
  for(const r of [req(begin,{method:'PUT'}),req(begin,{suffix:'?scope=other'}),req(begin,{headers:{'content-type':'text/plain'}}),req(begin,{headers:{'content-encoding':'gzip'}}),req(begin,{headers:{'content-length':'5000'}}),req(begin,{headers:{'content-length':'1'}}),req(' '.repeat(2049))])await denied(await x.call(r));
  assert.deepEqual(x.counts(),[0,0,0]);
});
test('invalid signature or revoked session cannot instantiate a proof service',async()=>{
  const x=await setup();await denied(await x.call(req(begin,{auth:'Bearer a.b.c'})));assert.deepEqual(x.counts(),[0,0,0]);
  const y=await setup({live:false});await denied(await y.call(req(begin)));assert.deepEqual(y.counts(),[1,0,0]);
});
test('untrusted IP adapter or real service type is rejected before mutation',async()=>{
  const x=await setup({badIp:true});await denied(await x.call(req(begin)));assert.deepEqual(x.counts(),[1,0,1]);assert.deepEqual(x.calls,[]);
  const y=await setup({kind:'REAL'});await denied(await y.call(req(begin)));assert.deepEqual(y.calls,[]);
});
test('unexpected results and exception details never enter responses; no automatic retry',async()=>{
  const x=await setup({fail:true});await denied(await x.call(req(begin)));assert.equal(x.calls.length,1);
  const y=await setup({wrongId:true});await denied(await y.call(req(begin)));await denied(await y.call(req(complete)));assert.equal(y.calls.length,2);
});
