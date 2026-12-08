// Independent restricted logins are created and removed only in the disposable CI database.
import test,{before,after} from 'node:test';
import assert from 'node:assert/strict';
import {spawn,execFile} from 'node:child_process';
import {promisify} from 'node:util';
import {randomUUID,randomBytes,createHash,generateKeyPairSync} from 'node:crypto';
const exec=promisify(execFile);
const roleT='sct_enroll_trust_ci',roleV='sct_enroll_verify_ci',schema='sct_enrollment_gateway_private',priv='sct_enrollment_private';
const base='http://127.0.0.1:54321';
const logins={};
const env={PATH:process.env.PATH,LC_ALL:'C',PGCONNECT_TIMEOUT:'3'};
const uuid=v=>{assert.match(v,/^[0-9a-f-]{36}$/);return "'"+v+"'::uuid";};
const q=v=>"pg_catalog.convert_from(pg_catalog.decode('"+Buffer.from(v).toString('hex')+"','hex'),'UTF8')";
const hash=()=>createHash('sha256').update(randomBytes(32)).digest('hex');
let apiKey,a,b,envA,envB;
function run(statement,login=null,{role=null,identity=null}={}){
 assert.equal(process.env.SCT_I14_DISPOSABLE_CI,'1');
 return new Promise((resolve,reject)=>{
  const args=['-X','-w','-q','-t','-A','-h','127.0.0.1','-p','54322','-U',login?.name??'postgres','-d','postgres','-v','ON_ERROR_STOP=1','-v','VERBOSITY=verbose'];
  const child=spawn('psql',args,{env:{...env,PGPASSWORD:login?.password??'postgres'},stdio:['pipe','pipe','pipe']});
  let stdout='',stderr='';const timer=setTimeout(()=>child.kill('SIGKILL'),15000);
  child.stdout.on('data',x=>{stdout+=x;});child.stderr.on('data',x=>{stderr+=x;});
  child.on('error',e=>{clearTimeout(timer);reject(e);});
  child.on('close',code=>{clearTimeout(timer);resolve({code,out:stdout.trim(),denied:stderr.includes('42501')});});
  child.stdin.on('error',()=>{});
  let s="BEGIN; SET LOCAL statement_timeout='8s'; ";
  if(role){assert.ok([roleT,roleV,'postgres','service_role','authenticated','authenticator','sct_fid_proof_fixture','sct_attestation_fixture'].includes(role));s+='SET LOCAL ROLE '+role+'; ';}
  if(identity){
   const claims=JSON.stringify({sub:identity.accountId,session_id:identity.sessionId,role:'authenticated'});
   s+="SELECT set_config('request.jwt.claim.sub',"+q(identity.accountId)+",true) IS NOT NULL; SELECT set_config('request.jwt.claims',"+q(claims)+",true) IS NOT NULL; ";
  }
  child.stdin.end(s+statement+'; COMMIT;\n');
 });
}
async function sql(s,l=null,opts={}){const r=await run(s,l,opts);assert.equal(r.code,0,'SQL failed');return r.out.split('\n').at(-1);}
async function denied(s,l,opts={}){const r=await run(s,l,opts);assert.ok(r.code!==0&&r.denied,'expected ACL/identity denial');}
async function auth(path,options={}){
 const r=await fetch(base+path,{...options,redirect:'error',signal:AbortSignal.timeout(12000),headers:{apikey:apiKey,'content-type':'application/json',...options.headers}});
 if(!r.ok)throw Error('LOCAL_AUTH_DENIED');return r.json();
}
async function signup(){
 const email=randomUUID()+'@example.test',password=randomUUID()+'Aa1!';
 const opts={method:'POST',body:JSON.stringify({email,password})};
 let result=await auth('/auth/v1/signup',opts);if(!result.access_token)result=await auth('/auth/v1/token?grant_type=password',opts);
 return result.access_token;
}
async function verified(token){
 const user=await auth('/auth/v1/user',{headers:{authorization:'Bearer '+token}});
 const claims=JSON.parse(Buffer.from(token.split('.')[1],'base64url').toString('utf8'));
 assert.equal(user.id,claims.sub);assert.equal(claims.role,'authenticated');
 assert.ok(Number.isSafeInteger(claims.exp)&&claims.exp>Math.floor(Date.now()/1000));
 assert.equal(await sql('SELECT EXISTS(SELECT 1 FROM auth.sessions WHERE id='+uuid(claims.session_id)+' AND user_id='+uuid(user.id)+' AND (not_after IS NULL OR not_after>clock_timestamp()))'),'t');
 return {accountId:user.id,sessionId:claims.session_id,exp:claims.exp,token};
}
before(async()=>{
 const r=await exec('supabase',['status','-o','env'],{encoding:'utf8',timeout:15000});
 const vals={};for(const line of r.stdout.split('\n')){const m=line.trim().match(/^([A-Z_]+)=(?:"([^"]*)"|([^\s]+))$/);if(m)vals[m[1]]=m[2]??m[3];}
 assert.equal(vals.API_URL,base);apiKey=vals.ANON_KEY||vals.PUBLISHABLE_KEY;assert.ok(apiKey);
 a=await verified(await signup());b=await verified(await signup());envA=randomUUID();envB=randomUUID();
 await sql("INSERT INTO public.profiles(id,email,full_name) SELECT id,email,'restricted enrollment CI' FROM auth.users WHERE id IN ("+uuid(a.accountId)+","+uuid(b.accountId)+") ON CONFLICT(id) DO NOTHING; INSERT INTO public.congregations(id,name,city,state) VALUES ("+uuid(envA)+",'Gateway A','Salvador','BA'),("+uuid(envB)+",'Gateway B','Salvador','BA'); INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES ("+uuid(envA)+","+uuid(a.accountId)+",'ADMIN','ACTIVE'),("+uuid(envB)+","+uuid(b.accountId)+",'ADMIN','ACTIVE')");
 for(const role of [roleT,roleV]){
  const name='ci_enroll_'+randomBytes(8).toString('hex'),password=randomBytes(32).toString('hex');
  await sql("SET LOCAL createrole_self_grant=''; CREATE ROLE "+name+" LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOBYPASSRLS NOREPLICATION PASSWORD '"+password+"'; GRANT "+role+" TO "+name+" WITH ADMIN FALSE, INHERIT FALSE, SET TRUE");
  logins[role]={name,password};
 }
});
after(async()=>{
 for(const l of Object.values(logins))await sql('DROP ROLE IF EXISTS '+l.name);
 if(apiKey)await sql("UPDATE "+priv+".trust_sources SET ready=false,document_hash=NULL,expires_at=NULL,source_url=CASE WHEN kind='jwks' THEN NULL ELSE source_url END");
});
const opts=(id=a)=>({role:roleV,identity:id});
const tOpts={role:roleT};
const invoke=(n,args)=>'SELECT '+schema+'.'+n+'('+args.join(',')+')';
const scope=(id=a,environmentId=envA)=>({...id,environmentId,installationId:randomUUID()});
const ids=s=>[s.accountId,s.environmentId,s.sessionId,s.installationId].map(uuid);
const reserve=(s,h,id=s)=>sql(invoke('reserve',[...ids(s),q(h),'60000']),logins[roleV],opts(id));
const claim=(s,h,k,attempt)=>sql(invoke('claim',[...ids(s),q(h),q(k),uuid(attempt)]),logins[roleV],opts(s));
const crl='https://android.googleapis.com/attestation/status',jwks='https://abcdefghijklmnopqrst.supabase.co/auth/v1/.well-known/jwks.json';
async function refresh(kind,url){
 const rev=await sql(invoke('begin_refresh',[q(kind),q(url)]),logins[roleT],tOpts),h=hash();assert.match(rev,/^[1-9]\d*$/);
 assert.equal(await sql(invoke('publish_refresh',[q(kind),q(url),rev,q(h),"clock_timestamp()+interval '1 minute'"]),logins[roleT],tOpts),'t');return {rev,h};
}
async function fresh(){
 await sql('UPDATE '+priv+'.trust_sources SET source_url='+q(jwks)+" WHERE kind='jwks' AND NOT ready");
 return {c:await refresh('crl',crl),j:await refresh('jwks',jwks)};
}
function key(){const {publicKey}=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),j=publicKey.export({format:'jwk'});return '04'+Buffer.from(j.x,'base64url').toString('hex')+Buffer.from(j.y,'base64url').toString('hex');}
const finish=(s,k,attempt,f)=>sql(invoke('finish',[...ids(s),uuid(attempt),q(k),'true',f.c.rev,q(f.c.h),f.j.rev,q(f.j.h),String(s.exp)]),logins[roleV],opts(s));
test('permanent roles have no login, escalation attributes or inherited memberships; independent login identities',async()=>{
 for(const role of [roleT,roleV]){
  assert.equal(await sql("SELECT NOT (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolinherit OR rolbypassrls OR rolreplication) FROM pg_roles WHERE rolname="+q(role)),'t');
  assert.equal(await sql("SELECT session_user||':'||current_user",logins[role],{role}),logins[role].name+':'+role);
  assert.equal(await sql("SELECT count(*) FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.member WHERE r.rolname="+q(role)),'0');
  // Only the immutable bootstrap ADMIN-only grant and the exact temporary SET-only login.
  const allowed="((m.member=(SELECT oid FROM pg_roles WHERE rolname='postgres') AND m.grantor=10::oid AND m.admin_option AND NOT m.inherit_option AND NOT m.set_option) OR (m.member=(SELECT oid FROM pg_roles WHERE rolname="+q(logins[role].name)+") AND NOT m.admin_option AND NOT m.inherit_option AND m.set_option))";
  assert.equal(await sql("SELECT count(*) FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid WHERE r.rolname="+q(role)+" AND NOT "+allowed),'0');
  assert.equal(await sql("SELECT count(*) FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid JOIN pg_roles l ON l.oid=m.member WHERE r.rolname="+q(role)+" AND l.rolname="+q(logins[role].name)+" AND NOT m.admin_option AND NOT m.inherit_option AND m.set_option"),'1');
 }
});
test('client, existing fixtures and service_role cannot access the new gateway',async()=>{
 for(const role of ['anon','authenticated','authenticator','service_role','sct_fid_proof_fixture','sct_attestation_fixture']){
  assert.equal(await sql('SELECT has_schema_privilege('+q(role)+','+q(schema)+",'USAGE')"),'f');
  assert.equal(await sql("SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname="+q(schema)+" AND has_function_privilege("+q(role)+",p.oid,'EXECUTE')"),'0');
 }
});
test('both independent logins deny escalation, direct table access and owner-only functions',async()=>{
 for(const role of [roleT,roleV]){
  const l=logins[role];
  for(const other of ['postgres','service_role','authenticated','authenticator','sct_fid_proof_fixture','sct_attestation_fixture',role===roleT?roleV:roleT])await denied('SELECT 1',l,{role:other});
  await denied('GRANT '+role+' TO '+logins[role===roleT?roleV:roleT].name,l,{role});
  await denied('SELECT * FROM auth.sessions',l,{role});
  await denied('SELECT * FROM '+priv+'.reservations',l,{role});
  await denied('UPDATE '+priv+'.trust_sources SET ready=true',l,{role});
  await denied('SELECT '+priv+".begin_refresh('crl',"+q(crl)+')',l,{role});
  await denied('SELECT * FROM sct_fid_private.real_destinations',l,{role});
 }
});
test('role separation: trust cannot reserve and verifier cannot publish',async()=>{
 const s=scope();
 await denied(invoke('reserve',[...ids(s),q(hash()),'60000']),logins[roleT],{role:roleT,identity:a});
 await denied(invoke('begin_refresh',[q('crl'),q(crl)]),logins[roleV],opts());
 await denied(invoke('begin_refresh',[q('crl'),q(crl)]),logins[roleT]); // no explicit SET ROLE
});
test('actual local JWT validation and identity binding deny missing, wrong account and wrong session claims',async()=>{
 const s=scope(),h=hash();const statement=invoke('reserve',[...ids(s),q(h),'60000']);
 const pieces=a.token.split('.');pieces[2]=(pieces[2][0]==='A'?'B':'A')+pieces[2].slice(1);
 await assert.rejects(verified(pieces.join('.')));
 await denied(statement,logins[roleV],{role:roleV});
 await denied(statement,logins[roleV],opts(b));
 await denied(statement,logins[roleV],opts({...a,sessionId:b.sessionId}));
 assert.equal(await reserve({...s,environmentId:envB},h),'f');
 assert.equal(await reserve(s,h),'t');
});
test('independent publisher and verifier complete diagnostic, never activate or deliver',async()=>{
 const f=await fresh(),s=scope(),h=hash(),k=key(),attempt=randomUUID();
 assert.equal(await reserve(s,h),'t');assert.equal(await claim(s,h,k,attempt),'t');
 assert.equal(await finish(s,k,attempt,f),'DIAGNOSTIC_VERIFIED');
 assert.equal(await finish(s,k,attempt,f),'DENIED');
 assert.equal(await sql('SELECT count(*) FROM sct_fid_private.real_destinations'),'0');
});
test('trust rotation committed by independent publisher fences verifier finalization',async()=>{
 const f=await fresh(),s=scope(),h=hash(),k=key(),attempt=randomUUID();
 assert.equal(await reserve(s,h),'t');assert.equal(await claim(s,h,k,attempt),'t');
 const next=await sql(invoke('begin_refresh',[q('crl'),q(crl)]),logins[roleT],tOpts);assert.notEqual(next,f.c.rev);
 assert.equal(await finish(s,k,attempt,f),'REJECTED');
});
test('authoritative session removal rejects verified-claim replay and allows exact retirement only',async()=>{
 const f=await fresh(),s=scope(),h=hash(),k=key(),attempt=randomUUID();
 assert.equal(await reserve(s,h),'t');assert.equal(await claim(s,h,k,attempt),'t');
 await sql('DELETE FROM auth.sessions WHERE id='+uuid(a.sessionId));
 assert.equal(await finish(s,k,attempt,f),'REJECTED');
 await denied(invoke('retire',ids(s)),logins[roleV],opts(b));
 assert.equal(await sql(invoke('retire',ids(s)),logins[roleV],opts(s)),'t');
 assert.equal(await reserve(s,hash()),'f');
});
