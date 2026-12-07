import test,{after} from 'node:test';
import assert from 'node:assert/strict';
import {generateKeyPairSync,sign,X509Certificate} from 'node:crypto';
import {mkdtempSync,writeFileSync,readFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {execFileSync} from 'node:child_process';
import {createDiagnosticFixture,FIXTURE_OID} from './diagnostic.mjs';
import {transcript} from '../i14/enrollment.mjs';
import {I15_PROTOTYPE} from '../i15/jwks_cache.mjs';
import {I13_PROTOTYPE} from '../i13/revocation_cache.mjs';
const d=mkdtempSync(join(tmpdir(),'sct-combined-'));after(()=>rmSync(d,{recursive:true,force:true}));
const openssl=(...args)=>execFileSync('openssl',args,{cwd:d,stdio:['ignore','pipe','pipe'],timeout:10000});
const read=n=>readFileSync(join(d,n),'utf8');
openssl('req','-x509','-newkey','ec','-pkeyopt','ec_paramgen_curve:P-256','-nodes','-keyout','ca.key','-out','ca.pem','-days','1','-subj','/CN=SCT Synthetic Diagnostic CA','-addext','basicConstraints=critical,CA:TRUE','-addext','keyUsage=critical,keyCertSign,cRLSign','-addext','subjectKeyIdentifier=hash');
const root=read('ca.pem');let serial=100;
const uid=n=>`00000000-0000-4000-8000-${String(n).padStart(12,'0')}`;
const scope=Object.freeze({accountId:uid(1),sessionId:uid(2),environmentId:uid(3),installationId:uid(4)});
const makeKey=kid=>{const pair=generateKeyPairSync('ec',{namedCurve:'prime256v1'});return {...pair,jwk:{...pair.publicKey.export({format:'jwk'}),kid,alg:'ES256',use:'sig'}};};
const a=makeKey('a'),b=makeKey('b');const start=1800000000000;
function token(k,claims={}){const enc=o=>Buffer.from(JSON.stringify(o)).toString('base64url');const h=enc({alg:'ES256',kid:k.jwk.kid,typ:'JWT'}),p=enc({iss:I15_PROTOTYPE.issuer,aud:'authenticated',role:'authenticated',sub:scope.accountId,session_id:scope.sessionId,iat:start/1000-1,exp:start/1000+3600,...claims});return 'Bearer '+h+'.'+p+'.'+sign('sha256',Buffer.from(h+'.'+p),{key:k.privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url');}
const ta=token(a),tb=token(b);
function response(url,doc){return {status:200,url,redirected:false,contentType:'application/json',body:JSON.stringify(doc)};}
function setup(opts={}){let t=start,keys=[a.jwk],entries={},live=true,permit=true;const f=createDiagnosticFixture({fixtureRootPem:root,simulateJwks:async()=>response(I15_PROTOTYPE.url,{keys}),simulateRevocation:async()=>response(I13_PROTOTYPE.officialUrl,{entries}),checkLiveSession:async()=>live,checkLiveScope:async s=>permit&&s.environmentId===scope.environmentId,now:()=>t,...opts});return {f,keys:v=>keys=v,entries:v=>entries=v,time:v=>t=v,live:v=>live=v,permit:v=>permit=v,async refresh(){await f.refreshJwks();await f.refreshRevocation();}};}
function proof(nonce,{certNonce=nonce,signScope=scope}={}){const id=++serial;const key=`leaf${id}.key`,csr=`leaf${id}.csr`,pem=`leaf${id}.pem`,ext=`leaf${id}.ext`;openssl('req','-new','-newkey','ec','-pkeyopt','ec_paramgen_curve:P-256','-nodes','-keyout',key,'-out',csr,'-subj',`/CN=SCT Synthetic Leaf ${id}`);writeFileSync(join(d,ext),`basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n${FIXTURE_OID}=DER:${certNonce.match(/../g).join(':')}\n`);openssl('x509','-req','-in',csr,'-CA','ca.pem','-CAkey','ca.key','-set_serial',String(id),'-days','1','-extfile',ext,'-out',pem);const cert=new X509Certificate(read(pem)),j=cert.publicKey.export({format:'jwk'}),keyHex='04'+Buffer.from(j.x,'base64url').toString('hex')+Buffer.from(j.y,'base64url').toString('hex');return {nonce,keyHex,signatureHex:sign('sha256',transcript(signScope,nonce,keyHex),{key:read(key),dsaEncoding:'ieee-p1363'}).toString('hex'),fixtureEvidence:[read(pem),root]};}
const denied=p=>assert.rejects(p,{message:'SCT_DIAGNOSTIC_DENIED'});
test('closed by default; both fixture caches required',async()=>{const s=setup();await denied(s.f.reserve(ta,scope));await s.f.refreshJwks();await denied(s.f.reserve(ta,scope));});
test('full diagnostic: ES256 session + signed synthetic nonce + same key + revocation',async()=>{const s=setup();await s.refresh();const r=await s.f.reserve(ta,scope);const out=await s.f.complete(ta,scope,proof(r.nonce));assert.equal(out.status,'DIAGNOSTIC_VERIFIED');assert.equal(out.operationalAuthorization,false);assert.equal(out.productionAcceptance,false);});
test('different user/session or unauthorized environment denied',async()=>{const s=setup();await s.refresh();for(const v of [{...scope,accountId:uid(9)},{...scope,sessionId:uid(9)},{...scope,environmentId:uid(9)}])await denied(s.f.reserve(ta,v));});
test('synthetic certificate with wrong signed nonce rejected',async()=>{const s=setup();await s.refresh();const r=await s.f.reserve(ta,scope);await denied(s.f.complete(ta,scope,proof(r.nonce,{certNonce:'00'.repeat(32)})));});
test('substituted certificate key rejected despite valid proof signature',async()=>{const s=setup();await s.refresh();const r=await s.f.reserve(ta,scope),p=proof(r.nonce);p.fixtureEvidence=proof(r.nonce).fixtureEvidence;await denied(s.f.complete(ta,scope,p));});
test('revoked leaf and suspended root denied',async()=>{for(const index of [0,1]){const s=setup();await s.refresh();const r=await s.f.reserve(ta,scope),p=proof(r.nonce);s.entries({[new X509Certificate(p.fixtureEvidence[index]).serialNumber]:{status:index?'SUSPENDED':'REVOKED'}});await s.f.refreshRevocation();await denied(s.f.complete(ta,scope,p));}});
test('old JWT rejected after JWKS rotation; new key succeeds',async()=>{const s=setup();await s.refresh();const r=await s.f.reserve(ta,scope);s.keys([b.jwk]);await s.f.refreshJwks();const p=proof(r.nonce);await denied(s.f.complete(ta,scope,p));assert.equal((await s.f.complete(tb,scope,p)).status,'DIAGNOSTIC_VERIFIED');});
test('expired revocation cache rejects completion',async()=>{const s=setup({revocationMaxAgeMs:100});await s.refresh();const r=await s.f.reserve(ta,scope);s.time(start+100);await denied(s.f.complete(ta,scope,proof(r.nonce)));});
test('session logout and scope revocation block completion',async()=>{for(const which of ['live','permit']){const s=setup();await s.refresh();const r=await s.f.reserve(ta,scope);s[which](false);await denied(s.f.complete(ta,scope,proof(r.nonce)));}});
test('only one diagnostic completion under 16 parallel requests',async()=>{const s=setup();await s.refresh();const r=await s.f.reserve(ta,scope),p=proof(r.nonce);const out=await Promise.allSettled(Array.from({length:16},()=>s.f.complete(ta,scope,p)));assert.equal(out.filter(x=>x.status==='fulfilled').length,1);});
test('revocation refreshed during final session check prevents success',async()=>{let calls=0,trigger;const s=setup({checkLiveSession:async()=>{if(++calls===3)await trigger();return true;}});await s.refresh();const r=await s.f.reserve(ta,scope),p=proof(r.nonce);trigger=async()=>{s.entries({[new X509Certificate(p.fixtureEvidence[0]).serialNumber]:{status:'REVOKED'}});await s.f.refreshRevocation();};await denied(s.f.complete(ta,scope,p));await denied(s.f.complete(ta,scope,p));});
test('installation revocation during final session check prevents success',async()=>{let calls=0,trigger;const s=setup({checkLiveSession:async()=>{if(++calls===3)trigger();return true;}});await s.refresh();const r=await s.f.reserve(ta,scope),p=proof(r.nonce);trigger=()=>s.f.revoke(scope);await denied(s.f.complete(ta,scope,p));await denied(s.f.reserve(ta,scope));});
