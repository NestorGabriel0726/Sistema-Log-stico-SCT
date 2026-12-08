// Trusted disposable fixture setup. Owner is used only for setup and assertions.
import {spawnSync} from 'node:child_process';
import {randomBytes,randomUUID} from 'node:crypto';
import {readFileSync,realpathSync,statSync} from 'node:fs';
import {join} from 'node:path';
const T='sct_enroll_trust_ci',V='sct_enroll_verify_ci',base='http://127.0.0.1:54321';
const check=(v,reason='FIXTURE_ASSERTION')=>{if(v!==true)throw Error(reason);};
const uuid=v=>{check(/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(v));return "'"+v+"'::uuid";};
const hex=()=>randomBytes(32).toString('hex');
const env={PATH:process.env.PATH,LC_ALL:'C',PGCONNECT_TIMEOUT:'3'};
const roles=[];
let phase='BOOTSTRAP';
function execute(cmd,args,options={}){
 check(['supabase','psql'].includes(cmd),'FIXTURE_COMMAND_DENIED');
 const r=spawnSync(cmd,args,{env,encoding:'utf8',timeout:15000,maxBuffer:262144,...options});
 if(r.status!==0){
  // Fixed labels only; do not emit command arguments, SQL, stdout or stderr.
  const kind=r.error?.code==='ETIMEDOUT'?'TIMEOUT':r.error?.code==='ENOENT'?'UNAVAILABLE':r.signal?'SIGNAL':'EXIT';
  const code=cmd==='psql'?String(r.stderr??'').match(/\b(?:42501|28P01|28000|57014|55P03|23505|23503|23514|42601|42P01)\b/)?.[0]??'UNKNOWN':'UNKNOWN';
  console.error('FIXTURE_COMMAND_DIAGNOSTIC '+phase+' '+cmd+' '+kind+' '+code);
  throw Error('FIXTURE_COMMAND_FAILED');
 }
 return r.stdout.trim();
}
function owner(s){
 check(process.env.GITHUB_ACTIONS==='true'&&process.env.SCT_I14_DISPOSABLE_CI==='1');
 return execute('psql',['-X','-w','-q','-t','-A','-h','127.0.0.1','-p','54322','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1','-v','VERBOSITY=sqlstate'],{env:{...env,PGPASSWORD:'postgres'},input:"BEGIN; SET LOCAL statement_timeout='8s'; "+s+"; COMMIT;\n"}).split('\n').at(-1);
}
async function auth(key,path,options={}){
 const r=await fetch(base+path,{...options,redirect:'error',signal:AbortSignal.timeout(12000),headers:{apikey:key,'content-type':'application/json',...options.headers}});
 check(r.ok,'LOCAL_AUTH_FAILED');return r.json();
}
async function account(key){
 const email=randomUUID()+'@example.test',password=randomUUID()+'Aa1!',opts={method:'POST',body:JSON.stringify({email,password})};
 let v=await auth(key,'/auth/v1/signup',opts);
 if(!v.access_token)v=await auth(key,'/auth/v1/token?grant_type=password',opts);
 const user=await auth(key,'/auth/v1/user',{headers:{authorization:'Bearer '+v.access_token}});
 const c=JSON.parse(Buffer.from(v.access_token.split('.')[1],'base64url').toString('utf8'));
 check(user.id===c.sub&&c.role==='authenticated'&&Number.isSafeInteger(c.exp)&&c.exp>Math.floor(Date.now()/1000));
 check(owner('SELECT EXISTS(SELECT 1 FROM auth.sessions WHERE id='+uuid(c.session_id)+' AND user_id='+uuid(c.sub)+')')==='t');
 const s={accountId:c.sub,sessionId:c.session_id,environmentId:randomUUID()};
 owner("INSERT INTO public.profiles(id,email,full_name) SELECT id,email,'Deno driver CI' FROM auth.users WHERE id="+uuid(s.accountId)+" ON CONFLICT(id) DO NOTHING; INSERT INTO public.congregations(id,name,city,state) VALUES ("+uuid(s.environmentId)+",'Deno driver fixture','Salvador','BA'); INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES ("+uuid(s.environmentId)+","+uuid(s.accountId)+",'ADMIN','ACTIVE')");
 return s;
}
function make(role){
 check([T,V].includes(role));
 const l={name:'ci_enroll_'+randomBytes(8).toString('hex'),password:hex()};
 roles.push(l.name);
 owner("SET LOCAL createrole_self_grant=''; CREATE ROLE "+l.name+" LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOBYPASSRLS NOREPLICATION PASSWORD '"+l.password+"'; GRANT "+role+" TO "+l.name+" WITH ADMIN FALSE, INHERIT FALSE, SET TRUE");
 return l;
}
function noConnections(){
 check(owner("SELECT count(*) FROM pg_catalog.pg_stat_activity WHERE application_name IN ('sct-f4-deno-probe','sct-f4-deno-integration') OR usename IN ("+roles.map(n=>"'"+n+"'").join(',')+")")==='0','FIXTURE_CONNECTION_LEAK');
}
function run(f,expected,script='probe.mjs'){
 check(['probe.mjs','integration.mjs'].includes(script));
 const kind=script==='probe.mjs'?'driver':'integration';
 const denoArgs=['run','--no-prompt','--no-config','--no-lock','--cached-only','--node-modules-dir=manual','--allow-net=127.0.0.1:54322','--allow-env=PGAPPNAME,PGTARGETSESSIONATTRS',script];
 const r=spawnSync(kind==='driver'?'deno':process.execPath,kind==='driver'?denoArgs:[script],{
  env:{PATH:process.env.PATH,HOME:process.env.HOME,DENO_DIR:process.env.DENO_DIR,NO_COLOR:'1',LC_ALL:'C'},input:JSON.stringify(f),encoding:'utf8',timeout:kind==='driver'?45000:90000,maxBuffer:16384});
 const out=(r.stdout??'').trim().split(/\r?\n/).filter(Boolean);
 const want=expected.map(n=>'PASS: R3.6-F4 Deno '+kind+' case '+n);
 if(r.status!==0||JSON.stringify(out)!==JSON.stringify(want)){
  // Never emit untrusted driver/loader output or credentials. Preserve only the
  // deliberately sanitized fixture marker, if one was emitted.
  const safe=(r.stderr??'').split(/\r?\n/).find(x=>/^FAIL: R3\.6-F4 Deno driver case (?:INPUT|[1-9]) (?:42501|28P01|28000|57014|55P03|CONNECT_TIMEOUT|PROBE_ASSERTION|PROBE_DEADLINE|TLS_CERTIFICATE|OTHER)$/.test(x));
  const integrationSafe=(r.stderr??'').split(/\r?\n/).find(x=>/^FAIL: R3\.6-F4 Deno integration case [0-4] [A-Z0-9_]+$/.test(x));
  throw Error(safe??integrationSafe??'DENO_DRIVER_PROBE_FAILED');
 }
 for(const line of want)console.log(line);
 noConnections();
}
async function main(){
 check(process.env.GITHUB_ACTIONS==='true'&&process.env.SCT_I14_DISPOSABLE_CI==='1');
 // CLI must resolve the original checkout's local config, not the isolated npm directory.
 phase='LOCAL_STACK_STATUS';
 const root=realpathSync(process.env.SCT_F4_DRIVER_REPO_ROOT??'');
 check(root===realpathSync(process.env.GITHUB_WORKSPACE??'')&&root!==process.cwd()&&statSync(join(root,'supabase','config.toml')).isFile(),'FIXTURE_REPO_ROOT_DENIED');
 const output=execute('supabase',['status','-o','env'],{cwd:root});
 const vals={};for(const line of output.split('\n')){const m=line.trim().match(/^([A-Z_]+)=(?:"([^"]*)"|([^\s]+))$/);if(m)vals[m[1]]=m[2]??m[3];}
 check(vals.API_URL===base);const key=vals.ANON_KEY||vals.PUBLISHABLE_KEY;check(!!key);
 console.log('PASS: R3.6-F4 Deno driver fixture local stack status');
 phase='AUTH_ACCOUNT_A';const a=await account(key);
 phase='AUTH_ACCOUNT_B';const b=await account(key);
 phase='PUBLISHER_LOGIN';const publisher=make(T);
 phase='VERIFIER_LOGIN';const verifier=make(V);
 console.log('PASS: R3.6-F4 Deno driver fixture independent logins');
 phase='CA_FIXTURE';
 const ca=readFileSync(join(process.env.SCT_F4_DRIVER_CA_DIR,'ca.pem'),'utf8'),wrongCa=readFileSync(join(process.env.SCT_F4_DRIVER_CA_DIR,'wrong-ca.pem'),'utf8');
 const f={a,b,publisher,verifier,ca,wrongCa};
 phase='DRIVER_MAIN';run({...f,mode:'main'},[1,2,3,4,5,6]);
 phase='INTEGRATION';
 const installation=randomUUID(),blockedInstallation=randomUUID();
 owner("UPDATE sct_enrollment_private.trust_sources SET ready=false,document_hash=NULL,expires_at=NULL,source_url=CASE WHEN kind='jwks' THEN 'https://abcdefghijklmnopqrst.supabase.co/auth/v1/.well-known/jwks.json' ELSE source_url END");
 run({...f,installation,blockedInstallation},[1,2,3,4],'integration.mjs');
 check(owner('SELECT state FROM sct_enrollment_private.reservations WHERE installation_id='+uuid(installation))==='REJECTED','FIXTURE_INTEGRATION_STATE');
 check(owner('SELECT count(*) FROM sct_enrollment_private.reservations WHERE installation_id='+uuid(blockedInstallation))==='0','FIXTURE_INTEGRATION_UNEXPECTED_RESERVATION');
 check(owner("SELECT NOT ready FROM sct_enrollment_private.trust_sources WHERE kind='jwks'")==='t','FIXTURE_INTEGRATION_SOURCE_STATE');
 console.log('PASS: R3.6-F4 Deno integration persisted rejection and source invalidation');
 phase='ROTATION';
 const rotated={name:verifier.name,password:hex()};
 owner("ALTER ROLE "+verifier.name+" PASSWORD '"+rotated.password+"'");
 run({...f,mode:'rotation',verifier:rotated,oldVerifier:verifier},[7]);
 phase='MEMBERSHIP_REVOCATION';owner('REVOKE '+V+' FROM '+verifier.name);
 run({...f,mode:'revoke',verifier:rotated},[8]);
 phase='LOGIN_REVOCATION';owner('ALTER ROLE '+verifier.name+' NOLOGIN');
 run({...f,mode:'nologin',verifier:rotated},[9]);
 phase='DESTINATION_ASSERTION';check(owner('SELECT count(*) FROM sct_fid_private.real_destinations')==='0');
}
try{await main();}catch(e){const msg=String(e?.message??'');console.error(/^(?:FIXTURE_[A-Z_]+|LOCAL_AUTH_FAILED|DENO_DRIVER_PROBE_FAILED|FAIL: R3\.6-F4 Deno (?:driver case (?:INPUT|[1-9])|integration case [0-4]) [A-Z0-9_]+)$/.test(msg)?msg:'DRIVER_FIXTURE_FAILED');process.exitCode=1;}
finally{
 phase='CLEANUP';
 try{for(const n of roles)owner('DROP ROLE IF EXISTS '+n);if(roles.length)owner("UPDATE sct_enrollment_private.trust_sources SET ready=false,document_hash=NULL,expires_at=NULL,source_url=CASE WHEN kind='jwks' THEN NULL ELSE source_url END");}
 catch{console.error('FIXTURE_CLEANUP_FAILED');process.exitCode=1;}
}
