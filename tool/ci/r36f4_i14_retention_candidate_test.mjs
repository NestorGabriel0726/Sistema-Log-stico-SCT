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
  const user={accountId:p.sub,sessionId:p.session_id,email,password};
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

async function account(){
 const u=await signup();
 await sql("INSERT INTO public.profiles(id,email,full_name) SELECT id,email,'I14 quota CI' FROM auth.users WHERE id="+uuid(u.accountId)+" ON CONFLICT(id) DO NOTHING; INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES ("+uuid(envId)+","+uuid(u.accountId)+",'ADMIN','ACTIVE')");
 return u;
}
async function secondSession(u){
 const r=await fetch(base+'/auth/v1/token?grant_type=password',{method:'POST',redirect:'error',signal:AbortSignal.timeout(12000),headers:{apikey:apiKey,'content-type':'application/json'},body:JSON.stringify({email:u.email,password:u.password})});
 assert.ok(r.ok,'local login failed');const out=await r.json(),p=JSON.parse(Buffer.from(out.access_token.split('.')[1],'base64url').toString('utf8'));
 assert.equal(p.sub,u.accountId);assert.notEqual(p.session_id,u.sessionId);
 return {...u,sessionId:p.session_id};
}
const args=(s,h,ttl=60000)=>[...ids(s),q(h),String(ttl)].join(',');
const compact=n=>call('compact_expired',[String(n)]);
const count=u=>sql('SELECT count(*) FROM '+schema+'.reservations WHERE account_id='+uuid(u.accountId)+' AND environment_id='+uuid(envId));
async function fill(u,n){
 const entries=Array.from({length:n},()=>({s:scope(u),h:digest()}));
 const body=entries.map(({s,h})=>"IF NOT "+schema+".reserve("+args(s,h)+") THEN RAISE EXCEPTION 'QUOTA_FIXTURE_RESERVE'; END IF; IF NOT "+schema+".retire("+ids(s).join(',')+") THEN RAISE EXCEPTION 'QUOTA_FIXTURE_RETIRE'; END IF;").join('\n');
 await sql('DO $fill$ BEGIN '+body+' END $fill$');return entries;
}
async function age(s,hours=26){
 // Only disposable fixtures: a bounded integer and one server timestamp.
 assert.ok(Number.isInteger(hours)&&hours>=1&&hours<=168);
 const out=await sql('WITH fixture_time AS MATERIALIZED (SELECT clock_timestamp()-pg_catalog.make_interval(hours => '+String(hours)+') AS t) UPDATE '+schema+'.reservations r SET created_at=f.t,expires_at=f.t+interval \'1 minute\' FROM fixture_time f WHERE r.installation_id='+uuid(s.installationId)+' RETURNING (r.expires_at=r.created_at+interval \'1 minute\')');
 assert.equal(out,'t','exactly one fixture aged with the expected TTL');
}

test('historical issuance cap survives retirement, expiry and real same-account session rotation',async()=>{
 const u=await account(),u2=await secondSession(u);
 const entries=await fill(u,31),expired=scope(u);
 assert.equal(await reserve(expired,digest(),1),'t');await new Promise(r=>setTimeout(r,30));
 assert.equal(await reserve(scope(u2),digest()),'f');assert.equal(await count(u),'32');
 assert.equal(await call('retire',ids(expired)),'t');
 assert.equal(await reserve(scope(u),digest()),'f');
 await age(entries[0].s);
 assert.equal(await reserve(scope(u2),digest()),'t');
 assert.equal(await reserve(scope(u),digest()),'f');assert.equal(await count(u),'33');
});
test('concurrent final historical slot across sessions is serialized, active limit still enforced',async()=>{
 const u=await account(),u2=await secondSession(u);await fill(u,31);
 const out=await Promise.all([reserve(scope(u),digest()),reserve(scope(u2),digest())]);
 assert.equal(out.filter(x=>x==='t').length,1);assert.equal(out.filter(x=>x==='f').length,1);assert.equal(await count(u),'32');
 const v=await account();
 const active=await Promise.all(Array.from({length:9},()=>reserve(scope(v),digest(),300000)));
 assert.equal(active.filter(x=>x==='t').length,8);assert.equal(active.filter(x=>x==='f').length,1);
});
test('historical budget is independent across accounts and environments',async()=>{
 const u=await account(),v=await account();await fill(u,32);
 assert.equal(await reserve(scope(u),digest()),'f');assert.equal(await reserve(scope(v),digest()),'t');
 await sql("INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES ("+uuid(otherEnv)+","+uuid(u.accountId)+",'ADMIN','ACTIVE')");
 assert.equal(await reserve(scope(u,otherEnv),digest()),'t');
});
test('rollback consumes no issuance and unsupported transaction isolation fails closed',async()=>{
 const u=await account();await fill(u,31);const s=scope(u),h=digest();
 const out=await sql('SAVEPOINT quota_test; SELECT '+schema+'.reserve('+args(s,h)+'); ROLLBACK TO quota_test; SELECT count(*) FROM '+schema+'.reservations WHERE installation_id='+uuid(s.installationId));
 assert.equal(out,'t\n0');
 assert.equal(await sql('SET TRANSACTION ISOLATION LEVEL REPEATABLE READ; SELECT '+schema+'.reserve('+args(s,h)+')'),'f');
 assert.equal(await sql('SET TRANSACTION ISOLATION LEVEL SERIALIZABLE; SELECT '+schema+'.reserve('+args(s,h)+')'),'f');
 assert.equal(await reserve(s,h),'t');assert.equal(await count(u),'32');
});
test('compaction preserves unique installation nonce and attempt while clearing old evidence',async()=>{
 const u=await account(),s=scope(u),h=digest(),k=key(),a=randomUUID();
 await sql("UPDATE "+schema+".trust_sources SET ready=false,document_hash=NULL,expires_at=NULL,source_url=CASE WHEN kind='jwks' THEN NULL ELSE source_url END");
 const f=await fresh();assert.equal(await reserve(s,h),'t');assert.equal(await claim(s,h,k,a),'t');
 assert.equal(await finish(s,k,a,f),'DIAGNOSTIC_VERIFIED');
 await age(s,48);assert.ok(Number(await compact(100))>=1);
 assert.equal(await sql('SELECT state=\'REVOKED\' AND compacted_at IS NOT NULL AND public_key_hex IS NULL AND verified_at IS NULL AND crl_revision IS NULL AND jwks_revision IS NULL AND crl_document_hash IS NULL AND jwks_document_hash IS NULL AND nonce_hash='+q(h)+' AND attempt_id='+uuid(a)+' FROM '+schema+'.reservations WHERE installation_id='+uuid(s.installationId)),'t');
 assert.equal(await reserve(s,digest()),'f');assert.equal(await reserve(scope(u),h),'f');
 const next=scope(u),h2=digest();assert.equal(await reserve(next,h2),'t');assert.equal(await claim(next,h2,k,a),'f');assert.equal(await state(next),'RESERVED');
 assert.equal(await finish(s,k,a,f),'DENIED');assert.equal(await call('retire',ids(s)),'t');
});
test('compaction only processes past-retention rows in bounded batches, rollback leaves evidence',async()=>{
 const u=await account(),old=scope(u),recent=scope(u),h=digest(),k=key(),a=randomUUID();
 assert.equal(await reserve(old,h),'t');assert.equal(await claim(old,h,k,a),'t');await age(old,96);
 assert.equal(await reserve(recent,digest(),1),'t');await new Promise(r=>setTimeout(r,30));
 for(const invalid of [0,101,-1])assert.equal(await compact(invalid),'0');
 const r=await sql('SAVEPOINT cleanup_test; SELECT '+schema+'.compact_expired(1); ROLLBACK TO cleanup_test; SELECT public_key_hex IS NOT NULL AND compacted_at IS NULL FROM '+schema+'.reservations WHERE installation_id='+uuid(old.installationId));
 assert.equal(r,'1\nt');
 assert.equal(await compact(1),'1');assert.equal(await state(old),'REVOKED');
 assert.equal(await sql('SELECT compacted_at IS NULL FROM '+schema+'.reservations WHERE installation_id='+uuid(recent.installationId)),'t');
});
test('concurrent compaction workers retain all replay tombstones and avoid duplicate processing',async()=>{
 const u=await account(),entries=await fill(u,4);
 for(const {s} of entries)await age(s,120);
 // Drain any other aged rows; count is per target below, never assume shared fixture emptiness.
 const out=await Promise.all([compact(2),compact(2)]);
 assert.equal(out.map(Number).reduce((a,b)=>a+b,0),4);
 for(const {s,h} of entries){
  assert.equal(await sql('SELECT compacted_at IS NOT NULL AND nonce_hash='+q(h)+' FROM '+schema+'.reservations WHERE installation_id='+uuid(s.installationId)),'t');
  assert.equal(await reserve(s,digest()),'f');
 }
});
test('compaction is private and replay uniqueness constraints and RLS remain intact',async()=>{
 for(const role of ['anon','authenticated','service_role','authenticator','sct_attestation_fixture','sct_fid_proof_fixture','sct_enroll_trust_ci','sct_enroll_verify_ci']){
  assert.equal(await sql('SELECT has_function_privilege('+q(role)+','+q(schema+'.compact_expired(integer)')+','+q('EXECUTE')+')'),'f');
  assert.equal(await sql('SELECT has_table_privilege('+q(role)+','+q(schema+'.reservations')+','+q('SELECT,INSERT,UPDATE,DELETE')+')'),'f');
 }
 assert.equal(await sql("SELECT relrowsecurity FROM pg_class WHERE oid='"+schema+".reservations'::regclass"),'t');
 assert.equal(await sql("SELECT count(*) FROM pg_constraint WHERE conrelid='"+schema+".reservations'::regclass AND contype IN ('p','u')"),'3');
 assert.equal(await sql("SELECT prosecdef FROM pg_proc WHERE oid='"+schema+".compact_expired(integer)'::regprocedure"),'f');
});
