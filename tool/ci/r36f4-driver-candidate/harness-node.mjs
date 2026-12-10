// Trusted disposable Node fixture setup. Owner is used only for setup and assertions.
// Parity harness for Node.js 24.24.0 native transport; Deno gate remains independent and untouched.
import {spawn,spawnSync} from 'node:child_process';
import {getEventListeners} from 'node:events';
import {captureCredentials,operationEnvelope,PROFILE} from './custody.mjs';
import {createDisposableBridge,createDisposablePublisherBridge,createDisposableVerifierBridge} from './transport-bridge-node.mjs';
import {createHostPgProxy,createOperationStage,isolatePythonPath,unshareIsolateArgs} from './netns-host-proxy.mjs';
import {RESTRICTED_SQL as SQL} from './repo/tool/ci/r36f4_restricted_official_diagnostic.mjs';
import {randomBytes,randomUUID} from 'node:crypto';
import {readFileSync,realpathSync,statSync,unlinkSync} from 'node:fs';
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
 owner("INSERT INTO public.profiles(id,email,full_name) SELECT id,email,'Node driver CI' FROM auth.users WHERE id="+uuid(s.accountId)+" ON CONFLICT(id) DO NOTHING; INSERT INTO public.congregations(id,name,city,state) VALUES ("+uuid(s.environmentId)+",'Node driver fixture','Salvador','BA'); INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES ("+uuid(s.environmentId)+","+uuid(s.accountId)+",'ADMIN','ACTIVE')");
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
 check(owner("SELECT count(*) FROM pg_catalog.pg_stat_activity WHERE application_name IN ('sct-f4-node-probe','sct-f4-node-integration') OR usename IN ("+roles.map(n=>"'"+n+"'").join(',')+")")==='0','FIXTURE_CONNECTION_LEAK');
}
function nodeBin(){
 check(typeof process.env.SCT_F4_NODE24_BIN==='string'&&process.env.SCT_F4_NODE24_BIN.length>0);
 return realpathSync(process.env.SCT_F4_NODE24_BIN);
}
async function run(f,expected,script='probe-node.mjs'){
 check(['probe-node.mjs','integration-node.mjs','positive-node.mjs'].includes(script));
 const kind=script==='probe-node.mjs'?'driver':script==='integration-node.mjs'?'integration':'positive';
 const node=nodeBin();
 // Probe talks to Postgres from inside the disposable netns via host Unix proxy.
 // Integration/positive use the Node bridge which already isolates each child.
 let r,proxy;
 if(kind==='driver'){
  let stage;
  try{
   proxy=createHostPgProxy();
   stage=createOperationStage();
   await proxy.ready();
   r=spawnSync('sudo',unshareIsolateArgs(isolatePythonPath(),proxy.sockPath,[node,'--permission','--allow-fs-read='+process.cwd(),'--allow-fs-read='+join(process.cwd(),'node_modules'),'--allow-fs-read='+join(process.cwd(),'repo'),'--allow-fs-read=/proc',script],stage.sudoAssigns),{
    env:{PATH:process.env.PATH,HOME:process.env.HOME,NO_COLOR:'1',LC_ALL:'C',SCT_F4_NODE24_BIN:node},input:JSON.stringify(f),encoding:'utf8',timeout:45000,maxBuffer:16384,killSignal:'SIGTERM'});
  }finally{
   let cleanupErr;
   try{stage?.reclaimSync();}catch(e){cleanupErr=e;}
   try{if(proxy)await proxy.close();}catch(e){cleanupErr??=e;}
   if(cleanupErr)throw cleanupErr;
  }
 }else{
  r=spawnSync(node,[script],{
   env:{PATH:process.env.PATH,HOME:process.env.HOME,NO_COLOR:'1',LC_ALL:'C',SCT_F4_NODE24_BIN:node},input:JSON.stringify(f),encoding:'utf8',timeout:90000,maxBuffer:16384});
 }
 const out=(r.stdout??'').trim().split(/\r?\n/).filter(Boolean);
 const want=kind==='positive'?['PASS: R3.6-F4 Node positive signed attestation and replay denial']:expected.map(n=>'PASS: R3.6-F4 Node '+kind+' case '+n);
 if(r.status!==0||JSON.stringify(out)!==JSON.stringify(want)){
  const safe=(r.stderr??'').split(/\r?\n/).find(x=>/^FAIL: R3\.6-F4 Node driver case (?:INPUT|[1-9]) (?:42501|28P01|28000|57014|55P03|CONNECT_TIMEOUT|PROBE_ASSERTION|PROBE_DEADLINE|TLS_CERTIFICATE|OTHER)$/.test(x));
  const integrationSafe=(r.stderr??'').split(/\r?\n/).find(x=>/^FAIL: R3\.6-F4 Node integration case [0-4] [A-Z0-9_]+$/.test(x));
  const positiveSafe=(r.stderr??'').split(/\r?\n/).find(x=>/^FAIL: R3\.6-F4 Node positive (?:INPUT|ROOT|JWT|REFRESH|RESERVE|CERTIFICATE|COMPLETE|REPLAY|CLEANUP) (?:POSITIVE_ASSERTION|I14_DIAGNOSTIC_DENIED|OFFICIAL_PREFLIGHT_DENIED|RESTRICTED_ENROLLMENT_DENIED|OTHER)$/.test(x));
  throw Error(safe??integrationSafe??positiveSafe??'NODE_DRIVER_PROBE_FAILED');
 }
 for(const line of want)console.log(line);
 noConnections();
}
const sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
async function waitNoConnections(){
 for(let i=0;i<40;i++){
  if(owner("SELECT count(*) FROM pg_catalog.pg_stat_activity WHERE application_name IN ('sct-f4-node-probe','sct-f4-node-integration') OR usename IN ("+roles.map(n=>"'"+n+"'").join(',')+")")==='0')return;
  await sleep(50);
 }
 throw Error('FIXTURE_CONNECTION_LEAK');
}
async function lockAuth(){
 const c=spawn('psql',['-X','-w','-q','-t','-A','-h','127.0.0.1','-p','54322','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1'],{env:{...env,PGPASSWORD:'postgres'},stdio:['pipe','pipe','pipe']});
 let ready=false,out='';
 const closed=new Promise(resolve=>c.once('close',resolve));
 c.stderr.resume();c.stdin.on('error',()=>{});
 try{
  await new Promise((resolve,reject)=>{
   const timer=setTimeout(()=>reject(Error('FIXTURE_LOCK_TIMEOUT')),5000);
   c.on('error',()=>{clearTimeout(timer);reject(Error('FIXTURE_LOCK_FAILED'));});
   c.on('close',()=>{clearTimeout(timer);if(!ready)reject(Error('FIXTURE_LOCK_FAILED'));});
   c.stdout.on('data',x=>{out+=x;if(out.includes('LOCKED\n')){ready=true;clearTimeout(timer);resolve();}});
   c.stdin.write("BEGIN; SET LOCAL idle_in_transaction_session_timeout='10s'; LOCK TABLE auth.sessions IN ACCESS EXCLUSIVE MODE; SELECT 'LOCKED';\n");
  });
  return async()=>{c.stdin.end('ROLLBACK;\n');const t=setTimeout(()=>c.kill('SIGKILL'),1500);try{await closed;}finally{clearTimeout(t);}};
 }catch(e){c.kill('SIGKILL');await closed;throw e;}
}
async function acquisitionLifecycleGates(f){
 // Real bridge API: readiness/acquisition failure must deny CLOSE, free active, then recover.
 const pub=createDisposablePublisherBridge({credential:f.publisher,ca:f.ca});
 const ver=createDisposableVerifierBridge({credential:f.verifier,ca:f.ca});
 const s=f.a,id={accountId:s.accountId,sessionId:s.sessionId},scope=[s.accountId,s.environmentId,s.sessionId];
 const trustArgs=['crl','https://android.googleapis.com/attestation/status'];
 const denied=async(p,code)=>{let e;try{await p;}catch(x){e=x;}check(e?.message==='RESTRICTED_PG_DENIED'&&e.code===code,'FIXTURE_ACQUIRE_RESULT');};
 const gate=join(process.env.SCT_F4_DRIVER_CA_DIR,'host-proxy.ready.gate');
 try{unlinkSync(gate);}catch{}
 process.env.SCT_F4_HOST_PROXY_READY_GATE=gate;
 try{
  await denied(pub.publisherQuery(SQL.begin,trustArgs),'CLOSE');
  // Four parallel acquire failures must recover the concurrency counter (not stick BUSY).
  await Promise.all([0,1,2,3].map(()=>denied(pub.publisherQuery(SQL.begin,trustArgs),'CLOSE')));
 }finally{delete process.env.SCT_F4_HOST_PROXY_READY_GATE;try{unlinkSync(gate);}catch{}}
 check(await ver.verifierQuery(SQL.session,scope,id)==='t','FIXTURE_ACQUIRE_RECOVERY');
 check(BigInt(await pub.publisherQuery(SQL.begin,trustArgs))>=0n,'FIXTURE_ACQUIRE_RECOVERY');
 await waitNoConnections();
 console.log('PASS: R3.6-F4 Node bridge acquisition failure cleanup and recovery');
}
async function cancelAndClose(f){
 const c=createDisposableBridge({publisher:f.publisher,verifier:f.verifier,ca:f.ca});
 const s=f.a,id={accountId:s.accountId,sessionId:s.sessionId},scope=[s.accountId,s.environmentId,s.sessionId];
 const install=randomUUID(),hash=hex(),args=[...scope,install,hash,60000];
 const noRow=()=>check(owner('SELECT count(*) FROM sct_enrollment_private.reservations WHERE installation_id='+uuid(install))==='0','FIXTURE_CANCEL_MUTATION');
 // A pre-aborted operation must not create a connection or mutate.
 const pre=new AbortController();pre.abort();
 const denied=async(p,code)=>{let e;try{await p;}catch(x){e=x;}check(e?.message==='RESTRICTED_PG_DENIED'&&e.code===code,'FIXTURE_CANCEL_RESULT');};
 await denied(c.verifierQuery(SQL.reserve,args,id,pre.signal),'CANCELLED');
 check(getEventListeners(pre.signal,'abort').length===0,'FIXTURE_CANCEL_LISTENER_LEAK');noRow();await waitNoConnections();
 console.log('PASS: R3.6-F4 Node pre-aborted operation denied');
 // Real server lock timeout, independent of bridge abort.
 let unlock=await lockAuth();
 try{
  await denied(c.verifierQuery(SQL.reserve,args,id),'55P03');
  noRow();await waitNoConnections();
 }finally{await unlock();}
 const normal=new AbortController();
 check(await c.verifierQuery(SQL.session,scope,id,normal.signal)==='t','FIXTURE_CANCEL_RECOVERY');
 check(getEventListeners(normal.signal,'abort').length===0,'FIXTURE_CANCEL_LISTENER_LEAK');normal.abort();
 await waitNoConnections();
 console.log('PASS: R3.6-F4 Node real lock timeout and connection closure');
 // Observe a blocked backend, then explicitly cancel its child. Keep the lock
 // held until all service backends disappear so the blocked write cannot proceed.
 unlock=await lockAuth();
 const ac=new AbortController();
 const pending=c.verifierQuery(SQL.reserve,args,id,ac.signal).then(v=>({v}),e=>({e}));
 try{
  let observed=false;
  for(let i=0;i<60;i++){
   if(owner("SELECT count(*) FROM pg_catalog.pg_stat_activity WHERE application_name='sct-f4-node-integration' AND usename='"+f.verifier.name+"' AND wait_event_type='Lock'")==='1'){observed=true;break;}
   await sleep(20);
  }
  check(observed,'FIXTURE_CANCEL_NOT_BLOCKED');
  ac.abort();
  const result=await pending;
  check(result.e?.message==='RESTRICTED_PG_DENIED'&&result.e.code==='CANCELLED','FIXTURE_CANCEL_RESULT');
  check(getEventListeners(ac.signal,'abort').length===0,'FIXTURE_CANCEL_LISTENER_LEAK');
  await waitNoConnections();noRow();
 }finally{ac.abort();await pending;await unlock();}
 check(await c.verifierQuery(SQL.session,scope,id)==='t','FIXTURE_CANCEL_RECOVERY');
 check(await c.verifierQuery(SQL.reserve,args,id)==='t','FIXTURE_CANCEL_RECOVERY');
 check(await c.verifierQuery(SQL.reserve,args,id)==='f','FIXTURE_CANCEL_REPLAY');
 await waitNoConnections();
 console.log('PASS: R3.6-F4 Node observed blocked cancellation no mutation and recovery');
}
async function custodyGates(f){
 // Extend the existing envelope gate for the independent composition boundary.
 const pub=createDisposablePublisherBridge({credential:f.publisher,ca:f.ca});
 const ver=createDisposableVerifierBridge({credential:f.verifier,ca:f.ca});
 check(Object.isFrozen(pub)&&Object.isFrozen(ver)&&Object.keys(pub).join(',')==='publisherQuery'&&Object.keys(ver).join(',')==='verifierQuery','FIXTURE_CUSTODY_ROLE_API');
 for(const create of [createDisposablePublisherBridge,createDisposableVerifierBridge]){
  let denied=false;
  try{create({credential:f.publisher,ca:f.ca,otherCredential:f.verifier});}catch(e){denied=e?.message==='RESTRICTED_PG_DENIED'&&e.code==='CONFIG';}
  check(denied,'FIXTURE_CUSTODY_ROLE_CONFIG');
 }
 const config=captureCredentials({publisher:f.publisher,verifier:f.verifier,ca:f.ca}),s=f.a;
 const id={accountId:s.accountId,sessionId:s.sessionId},args=[s.accountId,s.environmentId,s.sessionId];
 const trustArgs=['crl','https://android.googleapis.com/attestation/status'];
 const verify=operationEnvelope(config,'verifier',SQL.session,args,id),publish=operationEnvelope(config,'publisher',SQL.begin,trustArgs);
 for(const [wire,expected,excluded] of [[verify,f.verifier,f.publisher],[publish,f.publisher,f.verifier]]){
  const v=JSON.parse(wire);
  check(v.profile===PROFILE.id&&v.credential.name===expected.name&&v.credential.password===expected.password&&!wire.includes(excluded.name)&&!wire.includes(excluded.password),'FIXTURE_CUSTODY_ENVELOPE');
 }
 console.log('PASS: R3.6-F4 Node single-role credential envelope');
 const raw=async(v,expected)=>{
  const node=nodeBin();
  let proxy,stage,r;
  try{
   proxy=createHostPgProxy();
   stage=createOperationStage();
   await proxy.ready();
   r=spawnSync('sudo',unshareIsolateArgs(isolatePythonPath(),proxy.sockPath,[node,'--permission','--allow-fs-read='+process.cwd(),'--allow-fs-read='+join(process.cwd(),'node_modules'),'--allow-fs-read='+join(process.cwd(),'repo'),'--allow-fs-read=/proc','transport-child-node.mjs'],stage.sudoAssigns),{
   env:{PATH:process.env.PATH,HOME:process.env.HOME,LC_ALL:'C',NO_COLOR:'1',SCT_F4_NODE24_BIN:node},input:JSON.stringify(v),encoding:'utf8',timeout:10000,maxBuffer:4096,killSignal:'SIGTERM'});
  }finally{
   let cleanupErr;
   try{stage?.reclaimSync();}catch(e){cleanupErr=e;}
   try{if(proxy)await proxy.close();}catch(e){cleanupErr??=e;}
   if(cleanupErr)throw cleanupErr;
  }
  check(r.status===0&&!r.signal,'FIXTURE_CUSTODY_CHILD');
  let result;try{result=JSON.parse(r.stdout);}catch{throw Error('FIXTURE_CUSTODY_RESULT');}
  check(JSON.stringify(result)===JSON.stringify(expected),'FIXTURE_CUSTODY_RESULT');
  noConnections();
 };
 const v=JSON.parse(verify),t=JSON.parse(publish);
 for(const invalid of [{...v,endpoint:'example.invalid'},{...v,profile:'remote'},{...v,publisher:f.publisher},{...v,credential:{...v.credential,host:'example.invalid'}}]){
  await raw(invalid,{ok:false,code:'CONFIG'});
 }
 await raw({...t,statement:SQL.session,args},{ok:false,code:'QUERY'});
 await raw({...v,statement:SQL.begin,args:trustArgs},{ok:false,code:'QUERY'});
 console.log('PASS: R3.6-F4 Node immutable endpoint and closed IPC schema');
 await raw({...v,credential:f.publisher},{ok:false,code:'42501'});
 await raw({...t,credential:f.verifier},{ok:false,code:'42501'});
 await raw(v,{ok:true,result:'t'});
 console.log('PASS: R3.6-F4 Node swapped credential denied by PostgreSQL and recovery');
}
// Prove the exact integrated bridge, not only the independent driver probe.
// Never renew a rejected operation implicitly; a fresh bridge is explicitly supplied
// with the rotated credential by this trusted disposable owner harness.
function lifecycleGates(f){
 const s=f.a,scope=[s.accountId,s.environmentId,s.sessionId],id={accountId:s.accountId,sessionId:s.sessionId};
 const options={publisher:{...f.publisher},verifier:{...f.verifier},ca:f.ca};
 const original=createDisposableBridge(options);
 const trustArgs=['crl','https://android.googleapis.com/attestation/status'];
 const revision=()=>owner("SELECT revision FROM sct_enrollment_private.trust_sources WHERE kind='crl'");
 const denied=async(p,codes)=>{let e;try{await p;}catch(x){e=x;}check(e?.message==='RESTRICTED_PG_DENIED'&&codes.includes(e.code),'FIXTURE_BRIDGE_LIFECYCLE_DENIAL');await waitNoConnections();};
 const lookup=async c=>{check(await c.verifierQuery(SQL.session,scope,id)==='t','FIXTURE_BRIDGE_LIFECYCLE_SESSION');await waitNoConnections();};
 const advance=async c=>{const before=BigInt(revision());check(BigInt(await c.publisherQuery(SQL.begin,trustArgs))===before+1n,'FIXTURE_BRIDGE_LIFECYCLE_REVISION');check(BigInt(revision())===before+1n,'FIXTURE_BRIDGE_LIFECYCLE_REVISION');await waitNoConnections();};
 const rejectedReservation=async(c,codes)=>{
  const install=randomUUID();
  await denied(c.verifierQuery(SQL.reserve,[...scope,install,hex(),60000],id),codes);
  check(owner('SELECT count(*) FROM sct_enrollment_private.reservations WHERE installation_id='+uuid(install))==='0','FIXTURE_BRIDGE_LIFECYCLE_MUTATION');
 };
 let rotatedBridge;
 return Object.freeze({
  async beforeRotation(){await lookup(original);},
  async afterRotation(rotated){
   options.verifier.password=rotated.password;
   await rejectedReservation(original,['28P01']);
   rotatedBridge=createDisposableBridge(options);
   await lookup(rotatedBridge);await advance(rotatedBridge);
   console.log('PASS: R3.6-F4 Node integrated bridge rotation rejects captured old credential');
  },
  async expirePublisher(){
   // The expired login is only temporary; no global policy or persistent grant changes.
   const before=revision();
   owner("ALTER ROLE "+f.publisher.name+" VALID UNTIL '2000-01-01 00:00:00+00'");
   try{
    await denied(rotatedBridge.publisherQuery(SQL.begin,trustArgs),['28P01']);
    check(revision()===before,'FIXTURE_BRIDGE_LIFECYCLE_MUTATION');
    await lookup(rotatedBridge);
   }finally{owner("ALTER ROLE "+f.publisher.name+" VALID UNTIL 'infinity'");}
   await advance(rotatedBridge);
   console.log('PASS: R3.6-F4 Node integrated bridge publisher expiry and independent verifier');
  },
  async afterRevoke(){
   await rejectedReservation(rotatedBridge,['42501']);
   await advance(rotatedBridge);
   console.log('PASS: R3.6-F4 Node integrated bridge membership revocation and independent publisher');
  },
  async afterNoLogin(){
   await rejectedReservation(rotatedBridge,['28000','28P01']);
   await advance(rotatedBridge);
   console.log('PASS: R3.6-F4 Node integrated bridge NOLOGIN denial and independent publisher');
  }
 });
}
// The independent probe already rejects wrong CA/hostname. Also exercise
// the actual integrated bridge with a wrong CA, never disabling verification.
async function integratedTlsGate(f){
 const s=f.a,scope=[s.accountId,s.environmentId,s.sessionId],id={accountId:s.accountId,sessionId:s.sessionId};
 const trustArgs=['crl','https://android.googleapis.com/attestation/status'];
 const before=owner("SELECT revision FROM sct_enrollment_private.trust_sources WHERE kind='crl'");
 const installation=randomUUID(),reserveArgs=[...scope,installation,hex(),60000];
 const options={publisher:f.publisher,verifier:f.verifier,ca:f.ca};
 const good=createDisposableBridge(options);
 check(await good.verifierQuery(SQL.session,scope,id)==='t','FIXTURE_BRIDGE_TLS_CONTROL');
 await waitNoConnections();
 // Capture a syntactically valid but unrelated disposable CA.
 const wrong=createDisposableBridge({...options,ca:f.wrongCa});
 const denied=async(operation)=>{
  let error;try{await operation();}catch(e){error=e;}
  // The adapter deliberately sanitizes certificate errors as DATABASE.
  // Never infer the exact TLS alert from the sanitized code alone.
  check(error?.message==='RESTRICTED_PG_DENIED'&&['DATABASE','TLS'].includes(error.code),'FIXTURE_BRIDGE_TLS_DENIAL');
  await waitNoConnections();
 };
 await denied(()=>wrong.verifierQuery(SQL.reserve,reserveArgs,id));
 await denied(()=>wrong.publisherQuery(SQL.begin,trustArgs));
 check(owner('SELECT count(*) FROM sct_enrollment_private.reservations WHERE installation_id='+uuid(installation))==='0','FIXTURE_BRIDGE_TLS_MUTATION');
 check(owner("SELECT revision FROM sct_enrollment_private.trust_sources WHERE kind='crl'")===before,'FIXTURE_BRIDGE_TLS_MUTATION');
 console.log('PASS: R3.6-F4 Node integrated bridge wrong CA denied for both roles without mutation');
 // A successful, explicitly re-created bridge demonstrates recovery, not fallback.
 const recovered=createDisposableBridge(options);
 check(await recovered.verifierQuery(SQL.session,scope,id)==='t','FIXTURE_BRIDGE_TLS_RECOVERY');
 check(BigInt(await recovered.publisherQuery(SQL.begin,trustArgs))===BigInt(before)+1n,'FIXTURE_BRIDGE_TLS_RECOVERY');
 check(BigInt(owner("SELECT revision FROM sct_enrollment_private.trust_sources WHERE kind='crl'"))===BigInt(before)+1n,'FIXTURE_BRIDGE_TLS_RECOVERY');
 await waitNoConnections();
 console.log('PASS: R3.6-F4 Node integrated bridge explicit verified TLS recovery');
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
 console.log('PASS: R3.6-F4 Node driver fixture local stack status');
 phase='AUTH_ACCOUNT_A';const a=await account(key);
 phase='AUTH_ACCOUNT_B';const b=await account(key);
 phase='PUBLISHER_LOGIN';const publisher=make(T);
 phase='VERIFIER_LOGIN';const verifier=make(V);
 console.log('PASS: R3.6-F4 Node driver fixture independent logins');
 phase='CA_FIXTURE';
 const ca=readFileSync(join(process.env.SCT_F4_DRIVER_CA_DIR,'ca.pem'),'utf8'),wrongCa=readFileSync(join(process.env.SCT_F4_DRIVER_CA_DIR,'wrong-ca.pem'),'utf8');
 const f={a,b,publisher,verifier,ca,wrongCa};
 phase='DRIVER_MAIN';await run({...f,mode:'main'},[1,2,3,4,5,6]);
 phase='CUSTODY_GATES';await custodyGates(f);
 phase='INTEGRATED_TLS';await integratedTlsGate(f);
 phase='INTEGRATION';
 const installation=randomUUID(),blockedInstallation=randomUUID();
 owner("UPDATE sct_enrollment_private.trust_sources SET ready=false,document_hash=NULL,expires_at=NULL,source_url=CASE WHEN kind='jwks' THEN 'https://abcdefghijklmnopqrst.supabase.co/auth/v1/.well-known/jwks.json' ELSE source_url END");
 await run({...f,installation,blockedInstallation},[1,2,3,4],'integration-node.mjs');
 check(owner('SELECT state FROM sct_enrollment_private.reservations WHERE installation_id='+uuid(installation))==='REJECTED','FIXTURE_INTEGRATION_STATE');
 check(owner('SELECT count(*) FROM sct_enrollment_private.reservations WHERE installation_id='+uuid(blockedInstallation))==='0','FIXTURE_INTEGRATION_UNEXPECTED_RESERVATION');
 check(owner("SELECT NOT ready FROM sct_enrollment_private.trust_sources WHERE kind='jwks'")==='t','FIXTURE_INTEGRATION_SOURCE_STATE');
 console.log('PASS: R3.6-F4 Node integration persisted rejection and source invalidation');
 phase='POSITIVE_ATTESTATION';
 const positiveInstallation=randomUUID();
 await run({...f,positiveInstallation},[],'positive-node.mjs');
 check(owner("SELECT EXISTS(SELECT 1 FROM sct_enrollment_private.reservations r JOIN sct_enrollment_private.trust_sources c ON c.kind='crl' JOIN sct_enrollment_private.trust_sources j ON j.kind='jwks' WHERE r.installation_id="+uuid(positiveInstallation)+" AND r.account_id="+uuid(a.accountId)+" AND r.environment_id="+uuid(a.environmentId)+" AND r.session_id="+uuid(a.sessionId)+" AND r.state='DIAGNOSTIC_VERIFIED' AND r.public_key_hex IS NOT NULL AND r.attempt_id IS NOT NULL AND r.verified_at IS NOT NULL AND r.crl_revision=c.revision AND r.jwks_revision=j.revision AND r.crl_document_hash=c.document_hash AND r.jwks_document_hash=j.document_hash)")==='t','FIXTURE_POSITIVE_PERSISTENCE');
 console.log('PASS: R3.6-F4 Node positive persisted exact scope and source fences');
 phase='ACQUIRE_LIFECYCLE';await acquisitionLifecycleGates(f);
 phase='CANCEL_AND_CLOSE';await cancelAndClose(f);
 phase='ROTATION';
 const lifecycle=lifecycleGates(f);await lifecycle.beforeRotation();
 const rotated={name:verifier.name,password:hex()};
 owner("ALTER ROLE "+verifier.name+" PASSWORD '"+rotated.password+"'");
 await run({...f,mode:'rotation',verifier:rotated,oldVerifier:verifier},[7]);
 await lifecycle.afterRotation(rotated);
 phase='PUBLISHER_EXPIRY';await lifecycle.expirePublisher();
 phase='MEMBERSHIP_REVOCATION';owner('REVOKE '+V+' FROM '+verifier.name);
 await run({...f,mode:'revoke',verifier:rotated},[8]);
 await lifecycle.afterRevoke();
 phase='LOGIN_REVOCATION';owner('ALTER ROLE '+verifier.name+' NOLOGIN');
 await run({...f,mode:'nologin',verifier:rotated},[9]);
 await lifecycle.afterNoLogin();
 phase='DESTINATION_ASSERTION';check(owner('SELECT count(*) FROM sct_fid_private.real_destinations')==='0');
}
try{await main();}catch(e){const msg=String(e?.message??'');console.error(/^(?:FIXTURE_[A-Z_]+|LOCAL_AUTH_FAILED|NODE_DRIVER_PROBE_FAILED|FAIL: R3\.6-F4 Node (?:driver case (?:INPUT|[1-9])|integration case [0-4]|positive (?:INPUT|ROOT|JWT|REFRESH|RESERVE|CERTIFICATE|COMPLETE|REPLAY|CLEANUP)) [A-Z0-9_]+)$/.test(msg)?msg:'DRIVER_FIXTURE_FAILED');process.exitCode=1;}
finally{
 phase='CLEANUP';
 try{for(const n of roles)owner('DROP ROLE IF EXISTS '+n);if(roles.length)owner("UPDATE sct_enrollment_private.trust_sources SET ready=false,document_hash=NULL,expires_at=NULL,source_url=CASE WHEN kind='jwks' THEN NULL ELSE source_url END");}
 catch{console.error('FIXTURE_CLEANUP_FAILED');process.exitCode=1;}
}
