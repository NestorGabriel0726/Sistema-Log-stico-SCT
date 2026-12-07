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
