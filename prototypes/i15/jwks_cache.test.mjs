import test from 'node:test';
import assert from 'node:assert/strict';
import {createFixtureJwksCache,I15_PROTOTYPE as meta} from './jwks_cache.mjs';
const t=1800000000000;
const userId='00000000-0000-4000-8000-000000000001',sessionId='00000000-0000-4000-8000-000000000002';
async function key(kid){const pair=await crypto.subtle.generateKey({name:'ECDSA',namedCurve:'P-256'},true,['sign','verify']);return {pair,jwk:{...await crypto.subtle.exportKey('jwk',pair.publicKey),kid,alg:'ES256',use:'sig'}};}
const a=await key('a'),b=await key('b');
async function token(k,header={},claims={}){const enc=o=>Buffer.from(JSON.stringify(o)).toString('base64url');const h=enc({alg:'ES256',kid:k.jwk.kid,typ:'JWT',...header}),p=enc({iss:meta.issuer,aud:'authenticated',role:'authenticated',sub:userId,session_id:sessionId,iat:t/1000-1,exp:t/1000+3600,...claims});const sig=await crypto.subtle.sign({name:'ECDSA',hash:'SHA-256'},k.pair.privateKey,Buffer.from(h+'.'+p));return 'Bearer '+h+'.'+p+'.'+Buffer.from(sig).toString('base64url');}
const ta=await token(a),tb=await token(b);
const response=(keys=[a.jwk],extra={})=>({status:200,url:meta.url,redirected:false,contentType:'application/json',body:JSON.stringify({keys}),...extra});
function fixture(opts={}){let time=t,r=response(),calls=0;const c=createFixtureJwksCache({simulateResponse:async()=>{calls++;return r;},checkLiveSession:async()=>true,now:()=>time,...opts});return {c,setTime:v=>time=v,setResponse:v=>r=v,calls:()=>calls};}
const denied=p=>assert.rejects(p,{message:'FID_GATEWAY_DENIED'});
test('default closed; no live transport or production',async()=>{const {c}=fixture();assert.equal(meta.liveJwksWired,false);assert.equal(meta.productionAllowed,false);await denied(c.authenticate(ta));});
test('valid ES256 identity via original Session Gate',async()=>{const {c}=fixture();await c.refresh();assert.deepEqual(await c.authenticate(ta),{userId,sessionId});});
test('rotation overlap accepts both keys then retirement denies old key',async()=>{const f=fixture();await f.c.refresh();f.setResponse(response([a.jwk,b.jwk]));await f.c.refresh();await f.c.authenticate(ta);await f.c.authenticate(tb);f.setResponse(response([b.jwk]));await f.c.refresh();await denied(f.c.authenticate(ta));await f.c.authenticate(tb);});
test('unknown kid does not initiate refresh',async()=>{const f=fixture();await f.c.refresh();await denied(f.c.authenticate(tb));assert.equal(f.calls(),1);});
test('cache expires at exact deadline',async()=>{const f=fixture({maxAgeMs:100});await f.c.refresh();f.setTime(t+100);await denied(f.c.authenticate(ta));assert.equal(f.c.status().available,false);});
test('failed refresh discards previous key set',async()=>{const f=fixture();await f.c.refresh();f.setResponse(response([]));await denied(f.c.refresh());await denied(f.c.authenticate(ta));});
test('duplicate JSON names including escaped names fail closed',async()=>{for(const body of ['{"keys":[],"keys":[]}',JSON.stringify({keys:[a.jwk]}).replace('"kid":"a"','"kid":"a","k\\u0069d":"b"')]){const f=fixture();f.setResponse(response([],{body}));await denied(f.c.refresh());}});
test('duplicate kid, private key, wrong algorithm and signing operations denied',async()=>{for(const keys of [[a.jwk,a.jwk],[{...a.jwk,d:'x'}],[{...a.jwk,alg:'HS256'}],[{...a.jwk,key_ops:['sign']}],[{...a.jwk,x:'bad'}]]){const f=fixture();f.setResponse(response(keys));await denied(f.c.refresh());}});
test('untrusted origin, redirect, HTTP error and non-JSON denied',async()=>{for(const extra of [{url:'https://other.invalid'},{redirected:true},{status:503},{contentType:'text/html'}]){const f=fixture();f.setResponse(response([a.jwk],extra));await denied(f.c.refresh());}});
test('bounded document size',async()=>{const f=fixture({maxBytes:20});await denied(f.c.refresh());});
test('timeout aborts adapter and rejects late result',async()=>{let signal;const f=fixture({timeoutMs:15,simulateResponse:async req=>{signal=req.signal;await new Promise(r=>setTimeout(r,40));return response();}});await denied(f.c.refresh());assert.equal(signal.aborted,true);await new Promise(r=>setTimeout(r,50));await denied(f.c.authenticate(ta));});
test('simultaneous refresh shares one retrieval',async()=>{const f=fixture();await Promise.all(Array.from({length:32},()=>f.c.refresh()));assert.equal(f.calls(),1);});
test('session revoked even with valid signature',async()=>{const f=fixture({checkLiveSession:async()=>false});await f.c.refresh();await denied(f.c.authenticate(ta));});
test('in-flight authentication denied after rotation or expiry',async()=>{let release,started;const wait=new Promise(r=>started=r);const f=fixture({checkLiveSession:async()=>{started();return new Promise(r=>release=r);}});await f.c.refresh();const p=f.c.authenticate(ta);await wait;f.setResponse(response([b.jwk]));await f.c.refresh();release(true);await denied(p);});
test('clock rollback invalidates cache',async()=>{const f=fixture();await f.c.refresh();f.setTime(t-1);await denied(f.c.authenticate(ta));assert.equal(f.c.status().available,false);});
test('JWT header cannot choose remote key endpoint',async()=>{const f=fixture();await f.c.refresh();await denied(f.c.authenticate(await token(a,{jku:'https://attacker.invalid'})));assert.equal(f.calls(),1);});
