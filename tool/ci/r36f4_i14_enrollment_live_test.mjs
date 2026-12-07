// I14 local PostgreSQL fixture: separate psql sessions, no hosted project or migration.
// Requires the disposable database already started by Database Validation.
import test,{before,after} from 'node:test';
import assert from 'node:assert/strict';
import {execFile} from 'node:child_process';
import {promisify} from 'node:util';
import {randomUUID,randomBytes,createHash,generateKeyPairSync,sign,verify} from 'node:crypto';
import {fileURLToPath} from 'node:url';
import {transcript} from '../../prototypes/i14/enrollment.mjs';
const run=promisify(execFile);
const role='sct_attestation_fixture';
const file=fileURLToPath(new URL('./r36f4_i14_enrollment_fixture.sql',import.meta.url));
async function psql(sql,{as=role,rollback=false,setup=false}={}){
  assert.equal(process.env.SCT_I14_DISPOSABLE_CI,'1','only disposable CI database');
  assert.ok([role,null,'anon','authenticated','service_role','authenticator'].includes(as));
  const env={PATH:process.env.PATH,LC_ALL:'C',PGPASSWORD:'postgres',PGCONNECT_TIMEOUT:'3'};
  const args=['-X','-w','-q','-t','-A','-v','ON_ERROR_STOP=1','-v','VERBOSITY=verbose','-h','127.0.0.1','-p','54322','-U','postgres','-d','postgres'];
  if(setup){assert.equal(as,null);args.push('-f',file);}
  else args.push('-c',"BEGIN; SET LOCAL statement_timeout='8s'; "+(as?'SET LOCAL ROLE '+as+'; ':'')+sql+(rollback?'; ROLLBACK;':'; COMMIT;'));
  const r=await run('psql',args,{env,encoding:'utf8',timeout:15000,maxBuffer:1024*1024});
  return r.stdout.trim();
}
let created=false;
before(async()=>{await psql('',{as:null,setup:true});created=true;});
after(async()=>{if(created)await psql('DROP SCHEMA sct_i14_ci CASCADE',{as:null});});
function q(s){assert.equal(typeof s,'string');assert.match(s,/^[a-f0-9-]+$/);return "'"+s+"'";}
const fn=(name,args,opts)=>psql('SELECT sct_i14_ci.'+name+'('+args.join(',')+')',opts);
const digest=n=>createHash('sha256').update(Buffer.from(n,'hex')).digest('hex');
async function scope(){
  const s={accountId:randomUUID(),environmentId:randomUUID(),sessionId:randomUUID(),installationId:randomUUID()};
  await psql('INSERT INTO sct_i14_ci.scopes(account_id,environment_id,session_id) VALUES('+ids(s).slice(0,3).join(',')+')',{as:null});return s;
}
const ids=s=>[s.accountId,s.environmentId,s.sessionId,s.installationId].map(q);
function key(){
  const pair=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),j=pair.publicKey.export({format:'jwk'});
  return {...pair,hex:'04'+Buffer.from(j.x,'base64url').toString('hex')+Buffer.from(j.y,'base64url').toString('hex')};
}
const reserve=(s,n,ttl=60000,opts)=>fn('reserve',[...ids(s),q(digest(n)),String(ttl)],opts);
const reserveFenced=(s,n,ttl=60000)=>fn('reserve_fenced',[...ids(s),q(digest(n)),String(ttl)]);
const numberSql=n=>{if(n==null)return 'NULL';const v=String(n);assert.match(v,/^[1-9][0-9]{0,18}$/);return v;};
const finishFenced=(s,k,a,valid,stamp,exp)=>fn('finish_fenced',[...ids(s),q(a),q(k.hex),valid?'true':'false',numberSql(stamp?.crl),numberSql(stamp?.jwks),numberSql(exp)]);
function sourceKind(k){assert.ok(['crl','jwks'].includes(k));return "'"+k+"'";}
const fenceFor=s=>({
  environmentId:s.environmentId,
  begin:k=>fn('begin_trust_refresh',[q(s.environmentId),sourceKind(k)]),
  publish:async(k,r,deadline)=>await fn('publish_trust_refresh',[q(s.environmentId),sourceKind(k),numberSql(r),numberSql(deadline)])==='t',
});
const claim=(s,n,k,a)=>fn('claim',[...ids(s),q(digest(n)),q(k.hex),q(a)]);
const finish=(s,k,a,valid)=>fn('finish',[...ids(s),q(a),q(k.hex),valid?'true':'false']);
const revoke=s=>fn('revoke',ids(s));
const row=async s=>JSON.parse(await psql("SELECT coalesce((SELECT row_to_json(r)::text FROM sct_i14_ci.reservations r WHERE installation_id="+q(s.installationId)+"),'null')",{as:null}));
const nonce=()=>randomBytes(32).toString('hex');
const logout=s=>psql('UPDATE sct_i14_ci.scopes SET active=false WHERE account_id='+q(s.accountId)+' AND environment_id='+q(s.environmentId)+' AND session_id='+q(s.sessionId),{as:null});
test('restricted ACL: no direct table or public/anon/authenticated/service role access',async()=>{
  for(const r of ['anon','authenticated','service_role','authenticator']){
    assert.equal(await psql("SELECT has_schema_privilege('"+r+"','sct_i14_ci','USAGE')",{as:null}),'f');
    assert.equal(await psql("SELECT has_function_privilege('"+r+"','sct_i14_ci.reserve(uuid,uuid,uuid,uuid,text,integer)','EXECUTE')",{as:null}),'f');
  }
  assert.equal(await psql("SELECT has_table_privilege('sct_attestation_fixture','sct_i14_ci.reservations','SELECT')",{as:null}),'f');
  await assert.rejects(psql('SELECT * FROM sct_i14_ci.reservations'),e=>/42501/.test(e.stderr));
});
test('reserve before generating key; hash only; actual signed proof; one final diagnostic',async()=>{
  const s=await scope(),n=nonce();assert.equal(await reserve(s,n),'t');
  const r=await row(s);assert.equal(r.state,'RESERVED');assert.equal(r.public_key_hex,null);assert.equal(r.nonce_hash,digest(n));assert.ok(!JSON.stringify(r).includes(n));
  const k=key(),a=randomUUID();assert.equal(await claim(s,n,k,a),'t');
  const sig=sign('sha256',transcript(s,n,k.hex),{key:k.privateKey,dsaEncoding:'ieee-p1363'});
  assert.ok(verify('sha256',transcript(s,n,k.hex),{key:k.publicKey,dsaEncoding:'ieee-p1363'},sig));
  assert.equal(await finish(s,k,a,true),'DIAGNOSTIC_VERIFIED');assert.equal(await finish(s,k,a,true),'DENIED');
  assert.equal((await row(s)).state,'DIAGNOSTIC_VERIFIED');
});
test('same installation concurrently reserved exactly once across connections',async()=>{
  const s=await scope(),ns=Array.from({length:8},nonce);
  const out=await Promise.all(ns.map(n=>reserve(s,n)));assert.equal(out.filter(x=>x==='t').length,1);
  assert.equal((await row(s)).nonce_hash,digest(ns[out.indexOf('t')]));
  const other=await scope();assert.equal(await reserve({...other,installationId:s.installationId},nonce()),'f');
});
test('scope and nonce substitutions denied without burning original reservation',async()=>{
  const s=await scope(),n=nonce(),k=key(),a=randomUUID();assert.equal(await reserve(s,n),'t');
  for(const f of ['accountId','environmentId','sessionId','installationId'])assert.equal(await claim({...s,[f]:randomUUID()},n,k,a),'f');
  assert.equal(await claim(s,nonce(),k,a),'f');assert.equal((await row(s)).state,'RESERVED');
  assert.equal(await claim(s,n,k,a),'t');
});
test('one claim across independent connections; fencing rejects wrong attempt or key',async()=>{
  const s=await scope(),n=nonce();assert.equal(await reserve(s,n),'t');
  const ks=Array.from({length:8},key),attempts=ks.map(()=>randomUUID());
  const results=await Promise.all(ks.map((k,i)=>claim(s,n,k,attempts[i])));
  assert.equal(results.filter(x=>x==='t').length,1);const i=results.indexOf('t'),r=await row(s);
  assert.equal(r.public_key_hex,ks[i].hex);assert.equal(r.attempt_id,attempts[i]);
  assert.equal(await finish(s,key(),attempts[i],true),'DENIED');assert.equal(await finish(s,ks[i],randomUUID(),true),'DENIED');
  const final=await Promise.all(Array.from({length:8},()=>finish(s,ks[i],attempts[i],true)));
  assert.equal(final.filter(x=>x==='DIAGNOSTIC_VERIFIED').length,1);assert.equal(final.filter(x=>x==='DENIED').length,7);
});
test('expiry sampled after locks, denies claim and rejects late finalization',async()=>{
  const s=await scope(),n=nonce(),k=key(),a=randomUUID();assert.equal(await reserve(s,n,1),'t');
  await new Promise(r=>setTimeout(r,30));assert.equal(await claim(s,n,k,a),'f');
  const s2=await scope(),n2=nonce();assert.equal(await reserve(s2,n2),'t');assert.equal(await claim(s2,n2,k,a),'t');
  // Force expiry only in privileged diagnostic harness, preserving real DB clock checks.
  await psql("UPDATE sct_i14_ci.reservations SET created_at=clock_timestamp()-interval '2 seconds',expires_at=clock_timestamp()-interval '1 second' WHERE installation_id="+q(s2.installationId),{as:null});
  assert.equal(await finish(s2,k,a,true),'REJECTED');assert.equal((await row(s2)).state,'REJECTED');
});
test('revocation during verification retires installation and blocks finish/recreation',async()=>{
  const s=await scope(),n=nonce(),k=key(),a=randomUUID();assert.equal(await reserve(s,n),'t');assert.equal(await claim(s,n,k,a),'t');
  assert.equal(await revoke(s),'t');assert.equal(await finish(s,k,a,true),'DENIED');assert.equal(await reserve(s,nonce()),'f');
  assert.equal((await row(s)).state,'REVOKED');
});
test('logout during verification is checked again at finalization',async()=>{
  const s=await scope(),n=nonce(),k=key(),a=randomUUID();assert.equal(await reserve(s,n),'t');assert.equal(await claim(s,n,k,a),'t');
  await logout(s);assert.equal(await finish(s,k,a,true),'REJECTED');assert.equal(await reserve({...s,installationId:randomUUID()},nonce()),'f');
});
test('invalid proof rejects durably; no retry or key swap',async()=>{
  const s=await scope(),n=nonce(),k=key(),a=randomUUID();assert.equal(await reserve(s,n),'t');assert.equal(await claim(s,n,k,a),'t');
  const sig=sign('sha256',transcript(s,n,k.hex),{key:key().privateKey,dsaEncoding:'ieee-p1363'});
  const valid=verify('sha256',transcript(s,n,k.hex),{key:k.publicKey,dsaEncoding:'ieee-p1363'},sig);
  assert.equal(valid,false);assert.equal(await finish(s,k,a,valid),'REJECTED');assert.equal(await claim(s,n,key(),randomUUID()),'f');
  assert.equal(await finish(s,k,a,true),'DENIED');assert.equal((await row(s)).state,'REJECTED');
});
test('rolled back reservation absent; abandoned verifying attempt cannot be taken over',async()=>{
  const s=await scope(),n=nonce(),k=key(),a=randomUUID();assert.equal(await reserve(s,n,60000,{rollback:true}),'t');assert.equal(await row(s),null);
  assert.equal(await reserve(s,n),'t');assert.equal(await claim(s,n,k,a),'t');
  assert.equal(await claim(s,n,key(),randomUUID()),'f');assert.equal((await row(s)).state,'VERIFYING');
  assert.equal(await revoke(s),'t');assert.equal(await finish(s,k,a,true),'DENIED');
});


import {createTransactionalDiagnostic} from './r36f4_i14_transactional_diagnostic.mjs';
import {createOfficialSourcesFixture} from '../../prototypes/official/sources.mjs';
import {encodeKeyDescription} from '../../supabase/functions/fid-proof/attestation_asn1.mjs';
import {mkdtempSync,readFileSync,writeFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {execFileSync} from 'node:child_process';
import {X509Certificate} from 'node:crypto';

const projectRef='abcdefghijklmnopqrst',issuer='https://'+projectRef+'.supabase.co/auth/v1';
const jwksUrl=issuer+'/.well-known/jwks.json',crlUrl='https://android.googleapis.com/attestation/status';
const signerDigest=createHash('sha256').update('sct-fixture-signer').digest(),packageName='com.sct.fixture';
let certDir,rootPem,leafCounter=0;
const openssl=(...args)=>execFileSync('openssl',args,{cwd:certDir,stdio:['ignore','pipe','pipe'],timeout:10000});
before(()=>{
  certDir=mkdtempSync(join(tmpdir(),'sct-i14-tx-'));
  openssl('req','-x509','-newkey','ec','-pkeyopt','ec_paramgen_curve:P-256','-nodes','-keyout','root.key','-out','root.pem','-days','1','-subj','/CN=SCT I14 Transaction Fixture CA','-addext','basicConstraints=critical,CA:TRUE','-addext','keyUsage=critical,keyCertSign,cRLSign','-addext','subjectKeyIdentifier=hash');
  rootPem=readFileSync(join(certDir,'root.pem'),'utf8');
});
after(()=>{if(certDir)rmSync(certDir,{recursive:true,force:true});});
function certProof(s,n,{signedNonce=n,signScope=s}={}){
  // Leaf generated only after the caller has persisted a pre-key reservation.
  const k=key(),i=String(++leafCounter),p='leaf'+i;
  writeFileSync(join(certDir,p+'.key'),k.privateKey.export({type:'pkcs8',format:'pem'}),{mode:0o600});
  openssl('req','-new','-key',p+'.key','-out',p+'.csr','-subj','/CN=SCT I14 Transaction Leaf '+i);
  const ext=encodeKeyDescription({attestationChallenge:Buffer.from(signedNonce,'hex'),
    softwareEnforced:{purposes:[2],algorithm:3,keySize:256,digests:[4],ecCurve:1,origin:0,packageName,signatureDigest:signerDigest}});
  writeFileSync(join(certDir,p+'.ext'),'basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=clientAuth\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n1.3.6.1.4.1.11129.2.1.17=DER:'+ext.toString('hex').match(/../g).join(':')+'\n');
  openssl('x509','-req','-in',p+'.csr','-CA','root.pem','-CAkey','root.key','-set_serial',i,'-days','1','-extfile',p+'.ext','-out',p+'.pem');
  const leaf=readFileSync(join(certDir,p+'.pem'),'utf8');
  return {nonce:n,keyHex:k.hex,signatureHex:sign('sha256',transcript(signScope,n,k.hex),{key:k.privateKey,dsaEncoding:'ieee-p1363'}).toString('hex'),chainPem:[leaf,rootPem]};
}
function jwtKey(kid){const k=key();return {...k,jwk:{...k.publicKey.export({format:'jwk'}),kid,alg:'ES256',use:'sig'}};}
const jwtA=jwtKey('a'),jwtB=jwtKey('b');
function jwt(s,k=jwtA){
  const t=Math.floor(Date.now()/1000),enc=x=>Buffer.from(JSON.stringify(x)).toString('base64url');
  const h=enc({alg:'ES256',kid:k.jwk.kid,typ:'JWT'}),p=enc({iss:issuer,aud:'authenticated',role:'authenticated',sub:s.accountId,session_id:s.sessionId,iat:t-1,exp:t+3600});
  return 'Bearer '+h+'.'+p+'.'+sign('sha256',Buffer.from(h+'.'+p),{key:k.privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url');
}
async function integrated(){
  const s=await scope();let keys=[jwtA.jwk],entries={},calls=0,hook=null,beforeFinish=null;
  const fence=fenceFor(s);
  const sources=createOfficialSourcesFixture({projectRef,fence,checkLiveSession:async id=>{
    calls++;if(hook)await hook(calls);
    return await psql('SELECT EXISTS(SELECT 1 FROM sct_i14_ci.scopes WHERE active AND account_id='+q(id.userId)+' AND session_id='+q(id.sessionId)+')',{as:null})==='t';
  }},async(url,opts)=>{
    assert.ok([crlUrl,jwksUrl].includes(url));assert.equal(opts.credentials,'omit');assert.equal(opts.redirect,'error');
    const r=new Response(JSON.stringify(url===crlUrl?{entries}:{keys}),{headers:{'content-type':'application/json','cache-control':'max-age=60',date:new Date().toUTCString()}});
    Object.defineProperties(r,{url:{value:url},redirected:{value:false}});return r;
  });
  await sources.refreshJwks();await sources.refreshRevocation();
  const flow=createTransactionalDiagnostic({store:{reserveFenced,claim,finishFenced:async(...args)=>{if(beforeFinish)await beforeFinish(...args);return finishFenced(...args);}},sources,trustAnchorPem:rootPem,expectedPackageName:packageName,expectedSigningCertDigest:signerDigest});
  const token=jwt(s);
  return {s,token,flow,sources,setEntries:v=>entries=v,setKeys:v=>keys=v,setHook:v=>hook=v,setBeforeFinish:v=>beforeFinish=v,fence,
    async reserve(){return flow.reserve(token,s.environmentId,s.installationId);},
    async complete(p,t=token){return flow.complete(t,s.environmentId,s.installationId,p);}};
}
const denyIntegrated=p=>assert.rejects(p,{message:'I14_DIAGNOSTIC_DENIED'});
test('integrated JWT, pre-key transaction, full I6 certificate and proof of possession yield diagnostic only',async()=>{
  const x=await integrated(),r=await x.reserve();assert.equal((await row(x.s)).public_key_hex,null);
  const p=certProof(x.s,r.nonce),out=await x.complete(p);
  assert.deepEqual(out,{status:'DIAGNOSTIC_VERIFIED',productionAcceptance:false,operationalAuthorization:false});
  assert.equal((await row(x.s)).public_key_hex,p.keyHex);await denyIntegrated(x.complete(p));
});
test('integrated foreign session and environment do not consume the rightful reservation',async()=>{
  const x=await integrated(),r=await x.reserve(),p=certProof(x.s,r.nonce),other=await scope();
  await denyIntegrated(x.complete(p,jwt(other)));
  await denyIntegrated(x.flow.complete(x.token,other.environmentId,x.s.installationId,p));
  assert.equal((await row(x.s)).state,'RESERVED');await x.complete(p);
});
test('integrated signed challenge mismatch burns the claimed attempt',async()=>{
  const x=await integrated(),r=await x.reserve(),p=certProof(x.s,r.nonce,{signedNonce:nonce()});
  await denyIntegrated(x.complete(p));assert.equal((await row(x.s)).state,'REJECTED');
  await denyIntegrated(x.complete(certProof(x.s,r.nonce)));
});
test('integrated invalid proof signature cannot authorize a valid attestation',async()=>{
  const x=await integrated(),r=await x.reserve(),p=certProof(x.s,r.nonce);
  await denyIntegrated(x.complete({...p,signatureHex:'00'.repeat(64)}));assert.equal((await row(x.s)).state,'REJECTED');
});
test('integrated revoked leaf arriving during final session verification rejects durably',async()=>{
  const x=await integrated(),r=await x.reserve(),p=certProof(x.s,r.nonce);
  const serial=new X509Certificate(p.chainPem[0]).serialNumber.toLowerCase().replace(/^0+/,'')||'0';
  x.setHook(async calls=>{if(calls===3){x.setEntries({[serial]:{status:'REVOKED'}});await x.sources.refreshRevocation();}});
  await denyIntegrated(x.complete(p));assert.equal((await row(x.s)).state,'REJECTED');
});
test('integrated JWT key rotation during final session verification denies retired token',async()=>{
  const x=await integrated(),r=await x.reserve(),p=certProof(x.s,r.nonce);
  x.setHook(async calls=>{if(calls===3){x.setKeys([jwtB.jwk]);await x.sources.refreshJwks();}});
  await denyIntegrated(x.complete(p));assert.equal((await row(x.s)).state,'REJECTED');
  await denyIntegrated(x.complete(p,jwt(x.s,jwtB)));
});
test('integrated logout during final session verification denies and retires attempt',async()=>{
  const x=await integrated(),r=await x.reserve(),p=certProof(x.s,r.nonce);
  x.setHook(async calls=>{if(calls===3)await logout(x.s);});
  await denyIntegrated(x.complete(p));assert.equal((await row(x.s)).state,'REJECTED');
});
test('integrated concurrent completion has a single durable winner',async()=>{
  const x=await integrated(),r=await x.reserve(),p=certProof(x.s,r.nonce);
  const out=await Promise.allSettled(Array.from({length:8},()=>x.complete(p)));
  assert.equal(out.filter(v=>v.status==='fulfilled').length,1);
  assert.equal(out.filter(v=>v.status==='rejected'&&v.reason.message==='I14_DIAGNOSTIC_DENIED').length,7);
  assert.equal((await row(x.s)).state,'DIAGNOSTIC_VERIFIED');
});

test('fenced reservation cannot bypass the new gate through the original finalizer',async()=>{
  const x=await integrated(),r=await x.reserve(),k=key(),a=randomUUID();
  assert.equal(await claim(x.s,r.nonce,k,a),'t');
  assert.equal(await finish(x.s,k,a,true),'DENIED');
  assert.equal((await row(x.s)).state,'VERIFYING');
  assert.equal(await finishFenced(x.s,k,a,true,x.sources.captureFence(),Math.floor(Date.now()/1000)+60),'DIAGNOSTIC_VERIFIED');
  const done=await row(x.s);assert.equal(String(done.crl_revision),x.sources.captureFence().crl);assert.equal(String(done.jwks_revision),x.sources.captureFence().jwks);
});
test('superseded publisher cannot resurrect an older generation or extend a published generation',async()=>{
  const s=await scope(),f=fenceFor(s),a=await f.begin('crl'),b=await f.begin('crl');
  assert.notEqual(a,b);assert.equal(await f.publish('crl',a,Date.now()+60000),false);
  assert.equal(await f.publish('crl',b,Date.now()+60000),true);
  assert.equal(await f.publish('crl',b,Date.now()+120000),false);
});
test('independent CRL refresh after the last local verification rejects at SQL commit',async()=>{
  const x=await integrated(),r=await x.reserve(),p=certProof(x.s,r.nonce);
  x.setBeforeFinish(async(_s,_k,_a,verified,stamp)=>{
    assert.equal(verified,true);const rev=await x.fence.begin('crl');assert.notEqual(rev,stamp.crl);
    assert.equal(await x.fence.publish('crl',rev,Date.now()+60000),true);
  });
  await denyIntegrated(x.complete(p));assert.equal((await row(x.s)).state,'REJECTED');
});
test('independent JWKS refresh left in progress after the last local verification denies',async()=>{
  const x=await integrated(),r=await x.reserve(),p=certProof(x.s,r.nonce);
  x.setBeforeFinish(async(_s,_k,_a,verified,stamp)=>{assert.equal(verified,true);assert.notEqual(await x.fence.begin('jwks'),stamp.jwks);});
  await denyIntegrated(x.complete(p));assert.equal((await row(x.s)).state,'REJECTED');
});
test('SQL uses the source deadline at finalization independently of local cache',async()=>{
  const x=await integrated(),r=await x.reserve(),p=certProof(x.s,r.nonce);
  x.setBeforeFinish(async(_s,_k,_a,verified)=>{
    assert.equal(verified,true);await psql("UPDATE sct_i14_ci.trust_sources SET expires_at=clock_timestamp()-interval '1 second' WHERE environment_id="+q(x.s.environmentId)+" AND kind='crl'",{as:null});
  });
  await denyIntegrated(x.complete(p));assert.equal((await row(x.s)).state,'REJECTED');
});
test('SQL rejects expired authenticated JWT deadline despite current source epochs',async()=>{
  const x=await integrated(),r=await x.reserve(),k=key(),a=randomUUID();
  assert.equal(await claim(x.s,r.nonce,k,a),'t');
  assert.equal(await finishFenced(x.s,k,a,true,x.sources.captureFence(),Math.floor(Date.now()/1000)-1),'REJECTED');
  assert.equal((await row(x.s)).state,'REJECTED');
});
test('source revision change in another environment does not invalidate rightful finalization',async()=>{
  const x=await integrated(),y=await integrated(),r=await x.reserve(),p=certProof(x.s,r.nonce);
  x.setBeforeFinish(async()=>{await y.fence.begin('crl');await y.fence.begin('jwks');});
  // Equal numeric epochs in two environments are not interchangeable.
  assert.equal(x.sources.captureFence().crl,'1');
  assert.equal(x.sources.captureFence().environmentId,x.s.environmentId);
  const foreign={...x.s,environmentId:y.s.environmentId,installationId:randomUUID()};
  await psql('INSERT INTO sct_i14_ci.scopes(account_id,environment_id,session_id) VALUES('+ids(foreign).slice(0,3).join(',')+')',{as:null});
  await denyIntegrated(x.flow.reserve(x.token,foreign.environmentId,foreign.installationId));
  assert.equal(await row(foreign),null);
  assert.equal((await x.complete(p)).status,'DIAGNOSTIC_VERIFIED');
  assert.equal((await row(x.s)).state,'DIAGNOSTIC_VERIFIED');
});
test('fence table and refresh/finalization functions remain unavailable to client and service roles',async()=>{
  for(const r of ['anon','authenticated','service_role','authenticator']){
    assert.equal(await psql("SELECT has_table_privilege('"+r+"','sct_i14_ci.trust_sources','SELECT')",{as:null}),'f');
    assert.equal(await psql("SELECT has_function_privilege('"+r+"','sct_i14_ci.begin_trust_refresh(uuid,text)','EXECUTE')",{as:null}),'f');
    assert.equal(await psql("SELECT has_function_privilege('"+r+"','sct_i14_ci.finish_fenced(uuid,uuid,uuid,uuid,uuid,text,boolean,bigint,bigint,bigint)','EXECUTE')",{as:null}),'f');
  }
  assert.equal(await psql("SELECT has_table_privilege('sct_attestation_fixture','sct_i14_ci.trust_sources','UPDATE')",{as:null}),'f');
  await assert.rejects(psql('SELECT * FROM sct_i14_ci.trust_sources'),e=>/42501/.test(e.stderr));
});
