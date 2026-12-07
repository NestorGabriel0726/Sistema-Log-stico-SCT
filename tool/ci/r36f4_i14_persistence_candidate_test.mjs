// CI only, uses actual local Auth signup and the candidate migration. No remote URL.
import test,{before,after} from 'node:test';
import assert from 'node:assert/strict';
import {execFile} from 'node:child_process';
import {promisify} from 'node:util';
import {randomUUID,randomBytes,createHash,generateKeyPairSync} from 'node:crypto';
const exec=promisify(execFile),base='http://127.0.0.1:54321';
const schema='sct_enrollment_private';
const env={PATH:process.env.PATH,LC_ALL:'C',PGPASSWORD:'postgres',PGCONNECT_TIMEOUT:'3'};
async function sql(s){
  assert.equal(process.env.SCT_I14_DISPOSABLE_CI,'1');
  const r=await exec('psql',['-X','-w','-q','-t','-A','-v','ON_ERROR_STOP=1','-v','VERBOSITY=verbose','-h','127.0.0.1','-p','54322','-U','postgres','-d','postgres','-c',"BEGIN; SET LOCAL statement_timeout='8s'; "+s+"; COMMIT;"],{env,encoding:'utf8',timeout:15000,maxBuffer:1048576});
  return r.stdout.trim();
}
function q(v){assert.equal(typeof v,'string');return "pg_catalog.convert_from(pg_catalog.decode('"+Buffer.from(v).toString('hex')+"','hex'),'UTF8')";}
const uuid=v=>q(v)+'::uuid';
const call=(name,args)=>sql('SELECT '+schema+'.'+name+'('+args.join(',')+')');
const digest=()=>createHash('sha256').update(randomBytes(32)).digest('hex');
const crl='https://android.googleapis.com/attestation/status',jwks='https://abcdefghijklmnopqrst.supabase.co/auth/v1/.well-known/jwks.json';
let apiKey,users=[],envId,otherEnv;
async function signup(){
  const email=randomUUID()+'@example.test',password=randomUUID()+'Aa1!';
  async function req(path){const r=await fetch(base+path,{method:'POST',redirect:'error',signal:AbortSignal.timeout(12000),headers:{apikey:apiKey,'content-type':'application/json'},body:JSON.stringify({email,password})});assert.ok(r.ok,'local auth failed');return r.json();}
  let out=await req('/auth/v1/signup');if(!out.access_token)out=await req('/auth/v1/token?grant_type=password');
  const p=JSON.parse(Buffer.from(out.access_token.split('.')[1],'base64url').toString('utf8'));
  const user={accountId:p.sub,sessionId:p.session_id};
  assert.equal(await sql('SELECT EXISTS(SELECT 1 FROM auth.sessions WHERE id='+uuid(user.sessionId)+' AND user_id='+uuid(user.accountId)+')'),'t');
  users.push(user);return user;
}
before(async()=>{
  const r=await exec('supabase',['status','-o','env'],{encoding:'utf8',timeout:15000,maxBuffer:1048576});
  const values={};for(const line of r.stdout.split('\n')){const m=line.trim().match(/^([A-Z_]+)=(?:"([^"]*)"|([^\s]+))$/);if(m)values[m[1]]=m[2]??m[3];}
  assert.equal(values.API_URL,base);apiKey=values.ANON_KEY||values.PUBLISHABLE_KEY;assert.ok(apiKey);
  const a=await signup(),b=await signup();envId=randomUUID();otherEnv=randomUUID();
  await sql("INSERT INTO public.profiles(id,email,full_name) SELECT id,email,'I14 candidate CI' FROM auth.users WHERE id IN ("+uuid(a.accountId)+","+uuid(b.accountId)+") ON CONFLICT(id) DO NOTHING; INSERT INTO public.congregations(id,name,city,state) VALUES ("+uuid(envId)+",'I14 CI A','Salvador','BA'),("+uuid(otherEnv)+",'I14 CI B','Salvador','BA'); INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES ("+uuid(envId)+","+uuid(a.accountId)+",'ADMIN','ACTIVE'),("+uuid(otherEnv)+","+uuid(b.accountId)+",'ADMIN','ACTIVE')");
});
after(async()=>{if(apiKey){await sql("UPDATE "+schema+".trust_sources SET ready=false,document_hash=NULL,expires_at=NULL,source_url=CASE WHEN kind='jwks' THEN NULL ELSE source_url END");}});
const scope=(u=users[0],e=envId)=>({...u,environmentId:e,installationId:randomUUID()});
const ids=s=>[s.accountId,s.environmentId,s.sessionId,s.installationId].map(uuid);
const reserve=(s,h,ttl=60000)=>call('reserve',[...ids(s),q(h),String(ttl)]);
const claim=(s,h,k,a)=>call('claim',[...ids(s),q(h),q(k),uuid(a)]);
const state=s=>sql('SELECT state FROM '+schema+'.reservations WHERE installation_id='+uuid(s.installationId));
const key=()=>{const {publicKey}=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),j=publicKey.export({format:'jwk'});return '04'+Buffer.from(j.x,'base64url').toString('hex')+Buffer.from(j.y,'base64url').toString('hex');};
async function refresh(kind,url){
 const rev=await call('begin_refresh',[q(kind),q(url)]),hash=digest();assert.match(rev,/^[1-9]\d*$/);
 assert.equal(await call('publish_refresh',[q(kind),q(url),rev,q(hash),"clock_timestamp()+interval '1 minute'"]),'t');return {rev,hash};
}
async function fresh(){
 await sql('UPDATE '+schema+'.trust_sources SET source_url='+q(jwks)+" WHERE kind='jwks' AND NOT ready");
 return {c:await refresh('crl',crl),j:await refresh('jwks',jwks)};
}
const finish=(s,k,a,f,ok=true,exp=Math.floor(Date.now()/1000)+60)=>call('finish',[...ids(s),uuid(a),q(k),ok?'true':'false',f.c.rev,q(f.c.hash),f.j.rev,q(f.j.hash),String(exp)]);
test('candidate is private, RLS enabled, no runtime or fixture grants and no definer functions',async()=>{
  for(const role of ['anon','authenticated','service_role','authenticator','sct_attestation_fixture','sct_fid_proof_fixture']){
    assert.equal(await sql("SELECT has_schema_privilege("+q(role)+","+q(schema)+",'USAGE')"),'f');
    assert.equal(await sql("SELECT has_table_privilege("+q(role)+","+q(schema+'.reservations')+",'SELECT,INSERT,UPDATE,DELETE')"),'f');
    assert.equal(await sql("SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname="+q(schema)+" AND has_function_privilege("+q(role)+",p.oid,'EXECUTE')"),'0');
  }
  assert.equal(await sql("SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname="+q(schema)+" AND c.relkind='r' AND c.relrowsecurity"),'2');
  assert.equal(await sql("SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname="+q(schema)+" AND p.prosecdef"),'0');
  assert.equal(await sql("SELECT count(*) FROM "+schema+".trust_sources WHERE ready OR document_hash IS NOT NULL OR expires_at IS NOT NULL"),'0');
  assert.equal(await call('begin_refresh',[q('jwks'),q(jwks)]),'');
});
test('real session ownership and active environment membership required before reservation',async()=>{
  const s=scope(),b=users[1];assert.equal(await reserve({...s,sessionId:b.sessionId},digest()),'f');
  assert.equal(await reserve({...s,environmentId:otherEnv},digest()),'f');
  assert.equal(await reserve(s,digest()),'t');assert.equal(await state(s),'RESERVED');
});
test('pre-key hash reservation and one winning claim across connections',async()=>{
  const s=scope(),h=digest(),k=key(),a=randomUUID();
  assert.equal(await reserve(s,h),'t');
  assert.equal(await sql('SELECT public_key_hex IS NULL AND nonce_hash='+q(h)+' FROM '+schema+'.reservations WHERE installation_id='+uuid(s.installationId)),'t');
  const results=await Promise.all([claim(s,h,k,a),claim(s,h,key(),randomUUID())]);assert.equal(results.filter(v=>v==='t').length,1);
});
test('global trust revisions and document hashes fence finalization; no activation',async()=>{
  const s=scope(),h=digest(),k=key(),a=randomUUID(),f=await fresh();
  assert.equal(await reserve(s,h),'t');assert.equal(await claim(s,h,k,a),'t');
  const wrong={...f,c:{...f.c,hash:digest()}};
  assert.equal(await finish(s,k,a,wrong),'REJECTED');assert.equal(await state(s),'REJECTED');
  const s2=scope(),h2=digest();assert.equal(await reserve(s2,h2),'t');assert.equal(await claim(s2,h2,k,randomUUID()),'t');
  const a2=await sql('SELECT attempt_id FROM '+schema+'.reservations WHERE installation_id='+uuid(s2.installationId));
  assert.equal(await finish(s2,k,a2,f),'DIAGNOSTIC_VERIFIED');assert.equal(await finish(s2,k,a2,f),'DENIED');
  assert.equal(await sql('SELECT crl_document_hash='+q(f.c.hash)+' AND jwks_document_hash='+q(f.j.hash)+' AND verified_at IS NOT NULL FROM '+schema+'.reservations WHERE installation_id='+uuid(s2.installationId)),'t');
});
test('superseded source publication and late refresh deny stale evidence',async()=>{
  const s=scope(),h=digest(),k=key(),a=randomUUID(),f=await fresh();
  assert.equal(await reserve(s,h),'t');assert.equal(await claim(s,h,k,a),'t');
  const rev=await call('begin_refresh',[q('crl'),q(crl)]);assert.notEqual(rev,f.c.rev);
  assert.equal(await call('publish_refresh',[q('crl'),q(crl),f.c.rev,q(f.c.hash),"clock_timestamp()+interval '1 minute'"]),'f');
  assert.equal(await finish(s,k,a,f),'REJECTED');
});
test('real session deletion after claim denies finalization and preserves tombstone',async()=>{
  const u=await signup();await sql("INSERT INTO public.profiles(id,email,full_name) SELECT id,email,'I14 logout CI' FROM auth.users WHERE id="+uuid(u.accountId)+" ON CONFLICT(id) DO NOTHING; INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES ("+uuid(envId)+","+uuid(u.accountId)+",'ADMIN','ACTIVE')");
  const s=scope(u),h=digest(),k=key(),a=randomUUID(),f=await fresh();
  assert.equal(await reserve(s,h),'t');assert.equal(await claim(s,h,k,a),'t');
  await sql('DELETE FROM auth.sessions WHERE id='+uuid(u.sessionId));
  assert.equal(await finish(s,k,a,f),'REJECTED');assert.equal(await state(s),'REJECTED');
  assert.equal(await call('retire',ids(s)),'t');assert.equal(await state(s),'REVOKED');assert.equal(await reserve(s,digest()),'f');
});
test('bounded active reservations and exact expiry deny further claims',async()=>{
  const u=users[1],s=scope(u,otherEnv),h=digest();
  assert.equal(await reserve(s,h,1),'t');await new Promise(r=>setTimeout(r,30));assert.equal(await claim(s,h,key(),randomUUID()),'f');
  const out=await Promise.all(Array.from({length:9},()=>reserve(scope(u,otherEnv),digest())));
  assert.equal(out.filter(v=>v==='t').length,8);assert.equal(out.filter(v=>v==='f').length,1);
});
