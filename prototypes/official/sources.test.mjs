import test from 'node:test';
import assert from 'node:assert/strict';
import {generateKeyPairSync,createSign} from 'node:crypto';
import {Buffer} from 'node:buffer';
import {createOfficialPreflightSources,createOfficialSourcesFixture} from './sources.mjs';
const projectRef='abcdefghijklmnopqrst',issuer='https://'+projectRef+'.supabase.co/auth/v1',jwksUrl=issuer+'/.well-known/jwks.json',crlUrl='https://android.googleapis.com/attestation/status';
const t=1800000000000,userId='00000000-0000-4000-8000-000000000001',sessionId='00000000-0000-4000-8000-000000000002';
function key(kid){const p=generateKeyPairSync('ec',{namedCurve:'prime256v1'});return {...p,jwk:{...p.publicKey.export({format:'jwk'}),kid,alg:'ES256',use:'sig'}};}
const a=key('a'),b=key('b');
function token(k,claims={},raw){const h=Buffer.from(JSON.stringify({alg:'ES256',kid:k.jwk.kid,typ:'JWT'})).toString('base64url');const p=Buffer.from(raw??JSON.stringify({iss:issuer,aud:'authenticated',role:'authenticated',sub:userId,session_id:sessionId,iat:t/1000-1,exp:t/1000+3600,...claims})).toString('base64url');// Deno 2.5.6 signOneShot drops signing options; streaming Sign preserves dsaEncoding.
const signature=createSign('sha256').update(Buffer.from(h+'.'+p)).sign({key:k.privateKey,dsaEncoding:'ieee-p1363'});assert.equal(signature.length,64,'fixture must emit raw ES256 r||s');return 'Bearer '+h+'.'+p+'.'+signature.toString('base64url');}
const ta=token(a),tb=token(b);
function response(url,body,extra={}){const r=new Response(typeof body==='string'?body:JSON.stringify(body),{status:200,headers:{'content-type':'application/json','cache-control':'public, max-age=60',date:new Date(t).toUTCString(),...extra.headers}});Object.defineProperties(r,{url:{value:extra.url??url},redirected:{value:extra.redirected??false}});return r;}
function setup(over={}){let time=t,keys=[a.jwk],entries={},live=true,override;const calls=[];const f=createOfficialSourcesFixture({projectRef,checkLiveSession:async()=>live,now:()=>time,...over},async(url,opts)=>{calls.push({url,opts});return override?override(url,opts):response(url,url===crlUrl?{entries}:{keys});});return {f,calls,time:n=>time=n,keys:k=>keys=k,entries:e=>entries=e,live:v=>live=v,set:g=>override=g};}
test('official path explicitly disabled by default, rejects untrusted project strings',()=>{assert.throws(()=>createOfficialPreflightSources({projectRef,checkLiveSession:async()=>true}));for(const ref of ['evil.com','http://localhost','a/b',projectRef+'?x'])assert.throws(()=>createOfficialPreflightSources({enabled:true,projectRef:ref,checkLiveSession:async()=>true}));});
test('fixed official origins, no credentials and no operational authorization',async()=>{const s=setup();await s.f.refreshRevocation();await s.f.refreshJwks();assert.deepEqual(s.calls.map(x=>x.url),[crlUrl,jwksUrl]);for(const {opts} of s.calls){assert.equal(opts.redirect,'error');assert.equal(opts.credentials,'omit');assert.deepEqual(opts.headers,{accept:'application/json'});}assert.equal(s.f.productionAcceptance,false);assert.equal(s.f.operationalAuthorization,false);});
test('fail closed before refresh; accepts real ES256 signature only with live session',async()=>{const s=setup();await assert.rejects(s.f.authenticate(ta));assert.throws(()=>s.f.assertNotRevoked([{serialNumber:'ab'}]));await s.f.refreshJwks();assert.deepEqual(await s.f.authenticate(ta),{userId,sessionId});const [h,p,sig]=ta.slice(7).split('.');const tampered=Buffer.from(sig,'base64url');tampered[0]^=1;await assert.rejects(s.f.authenticate('Bearer '+h+'.'+p+'.'+tampered.toString('base64url')));s.live(false);await assert.rejects(s.f.authenticate(ta));});
test('certificate revocation and suspension enforced with canonical serials',async()=>{const s=setup();s.entries({ab:{status:'REVOKED'},cd:{status:'SUSPENDED'}});await s.f.refreshRevocation();for(const serialNumber of ['00AB','cd'])assert.throws(()=>s.f.assertNotRevoked([{serialNumber}]));assert.equal(s.f.assertNotRevoked([{serialNumber:'ee'}]),true);});
test('CRL duplicate names and noncanonical aliases invalidate existing cache',async()=>{const s=setup();await s.f.refreshRevocation();for(const raw of ['{"entries":{},"entries":{}}','{"entries":{"00ab":{"status":"REVOKED"}}}']){s.set(url=>response(url,raw));await assert.rejects(s.f.refreshRevocation());assert.throws(()=>s.f.assertNotRevoked([{serialNumber:'ab'}]));}});
test('strict TTL includes Age and exact expiry',async()=>{const s=setup();s.set(url=>response(url,{entries:{}},{headers:{age:'59'}}));await s.f.refreshRevocation();s.time(t+999);assert.equal(s.f.assertNotRevoked([{serialNumber:'ab'}]),true);s.time(t+1000);assert.throws(()=>s.f.assertNotRevoked([{serialNumber:'ab'}]));});
test('rejects stale, missing freshness, no-store and future date',async()=>{for(const headers of [{age:'60'},{'cache-control':'public'},{'cache-control':'no-store, max-age=60'},{date:new Date(t+6000).toUTCString()}]){const s=setup();s.set(url=>response(url,{entries:{}},{headers}));await assert.rejects(s.f.refreshRevocation());}});
test('rejects redirected, mismatched URL, non-JSON, HTTP error and oversized header',async()=>{for(const factory of [url=>response(url,{entries:{}},{redirected:true}),url=>response(url,{entries:{}},{url:'https://evil.invalid'}),url=>response(url,{entries:{}},{headers:{'content-type':'text/html'}}),()=>new Response('',{status:503}),url=>response(url,{entries:{}},{headers:{'content-length':'4194305'}})]){const s=setup();s.set(factory);await assert.rejects(s.f.refreshRevocation());}});
test('stream size and invalid UTF8 rejected',async()=>{for(const body of [new Uint8Array(32769),new Uint8Array([0xff])]){const s=setup();s.set(url=>{const r=response(url,'');const out=new Response(body,{headers:r.headers});Object.defineProperties(out,{url:{value:url},redirected:{value:false}});return out;});await assert.rejects(s.f.refreshJwks());}});
test('timeout is bounded even with ignored signal; late response does not publish',async()=>{let release,signal;const s=setup({timeoutMs:15});s.set((url,opts)=>{signal=opts.signal;return new Promise(r=>release=()=>r(response(url,{keys:[a.jwk]})));});await assert.rejects(s.f.refreshJwks());assert.equal(signal.aborted,true);release();await new Promise(r=>setTimeout(r,5));await assert.rejects(s.f.authenticate(ta));});
test('singleflight and rotation reject retired key without implicit network',async()=>{const s=setup();await Promise.all(Array.from({length:16},()=>s.f.refreshJwks()));assert.equal(s.calls.length,1);s.keys([b.jwk]);await s.f.refreshJwks();await assert.rejects(s.f.authenticate(ta));assert.deepEqual(await s.f.authenticate(tb),{userId,sessionId});assert.equal(s.calls.length,2);});
test('duplicate JWT claims rejected even when correctly signed',async()=>{const s=setup();await s.f.refreshJwks();const raw=JSON.stringify({iss:issuer,aud:'authenticated',role:'authenticated',sub:userId,session_id:sessionId,iat:t/1000-1,exp:t/1000+3600}).replace('"sub":','"sub":"00000000-0000-4000-8000-000000000009","sub":');await assert.rejects(s.f.authenticate(token(a,{},raw)));});
test('clock rollback or failed refresh invalidates data',async()=>{const s=setup();await s.f.refreshRevocation();s.time(t-1);assert.throws(()=>s.f.assertNotRevoked([{serialNumber:'ab'}]));s.time(t);s.set(()=>new Response('',{status:503}));await assert.rejects(s.f.refreshJwks());await assert.rejects(s.f.authenticate(ta));});

test('rejected response headers cancel the body without consuming bytes',async()=>{
 const s=setup();let cancelled=0,reads=0;
 s.set(url=>({url,redirected:false,status:503,headers:new Headers(),body:{getReader:()=>({read:async()=>{reads++;throw Error('unexpected');},cancel:async()=>{cancelled++;}})}}));
 await assert.rejects(s.f.refreshRevocation(),{message:'OFFICIAL_PREFLIGHT_DENIED'});
 assert.equal(cancelled,1);assert.equal(reads,0);assert.throws(()=>s.f.assertNotRevoked([{serialNumber:'ab'}]));
});
test('late response body is canceled even if fetch ignored timeout',async()=>{
 const s=setup({timeoutMs:20});let release,cancelled=0;
 s.set(url=>new Promise(resolve=>{release=()=>resolve({url,redirected:false,status:200,body:{cancel:async()=>{cancelled++;}}});}));
 await assert.rejects(s.f.refreshJwks(),{message:'OFFICIAL_PREFLIGHT_DENIED'});
 release();await new Promise(resolve=>setImmediate(resolve));assert.equal(cancelled,1);
 await assert.rejects(s.f.authenticate(ta));
});
test('small and empty chunks cannot exhaust the preflight beyond the chunk ceiling',async()=>{
 for(const value of [new Uint8Array(),new Uint8Array([32])]){
  const s=setup({timeoutMs:10000});let reads=0,cancelled=0;
  s.set(url=>({url,redirected:false,status:200,headers:response(url,{entries:{}}).headers,body:{getReader:()=>({read:async()=>{reads++;return {done:false,value};},cancel:async()=>{cancelled++;}})}}));
  await assert.rejects(s.f.refreshRevocation(),{message:'OFFICIAL_PREFLIGHT_DENIED'});
  assert.equal(reads,8193);assert.equal(cancelled,1);assert.throws(()=>s.f.assertNotRevoked([{serialNumber:'ab'}]));
 }
});
test('monotonic stream deadline denies synchronous microtask pressure and leaves no cached data',async()=>{
 const s=setup({timeoutMs:20});let cancelled=0;
 s.set(url=>({url,redirected:false,status:200,headers:response(url,{entries:{}}).headers,body:{getReader:()=>({read:async()=>{const until=performance.now()+40;while(performance.now()<until){}return {done:false,value:new Uint8Array([32])};},cancel:async()=>{cancelled++;}})}}));
 await assert.rejects(s.f.refreshRevocation(),{message:'OFFICIAL_PREFLIGHT_DENIED'});
 assert.equal(cancelled,1);assert.throws(()=>s.f.assertNotRevoked([{serialNumber:'ab'}]));
});
test('bounded multi-chunk valid body still verifies after empty chunks',async()=>{
 const s=setup(),data=Buffer.from(JSON.stringify({keys:[a.jwk]}));let i=0,cancelled=0;
 s.set(url=>({url,redirected:false,status:200,headers:response(url,{keys:[a.jwk]}).headers,body:{getReader:()=>({read:async()=>i===0?(i++,{done:false,value:new Uint8Array()}):i<=data.length?{done:false,value:data.subarray(i-1,i++)}:{done:true},cancel:async()=>{cancelled++;}})}}));
 await s.f.refreshJwks();assert.deepEqual(await s.f.authenticate(ta),{userId,sessionId});assert.equal(cancelled,1);
});
