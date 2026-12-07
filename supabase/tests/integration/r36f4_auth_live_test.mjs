// Disposable CI only. Actual GoTrue tokens; no remote hosts, provider or runtime role.
import {createFixtureGateway} from '../../functions/fid-proof/gateway_preflight.mjs';
import {createFixtureRepository} from '../../functions/fid-proof/repository.mjs';
import {createProofFixture,digest,hex,unhex} from '../../functions/fid-proof/contract.mjs';
import {createUnifiedKillSwitch} from '../../functions/fid-proof/kill_switch.mjs';
import {fakeKms} from './r36f3_fake_kms.mjs';
const BASE='http://127.0.0.1:54321', envA='e36f4000-0000-4000-8000-000000000001', envB='e36f4000-0000-4000-8000-000000000002';
const install='e36f4000-0000-4000-8000-000000000003', project='sct-f4-fixture', app='com.sct.fixture';
const enc=new TextEncoder(),dec=new TextDecoder(),uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(v);
const ok=(v,label)=>{if(!v)throw Error(label);};
const deny=()=>Error('FID_GATEWAY_DENIED');
const quote=v=>{ok(uuid(v),'invalid UUID');return "'"+v+"'";};
const lit=v=>typeof v==='boolean'?(v?'true':'false'):Number.isSafeInteger(v)?String(v):"pg_catalog.convert_from(pg_catalog.decode('"+hex(enc.encode(typeof v==='string'?v:JSON.stringify(v)))+"','hex'),'UTF8')";
// The login and its random secret exist only inside this disposable test.
// SQL is passed on stdin, not in process arguments. Error details stay private.
const login='sct_f4_ci_login', password=hex(crypto.getRandomValues(new Uint8Array(32)));
async function runSql(statement,prefix='',restricted=false){
  const child=new Deno.Command('psql',{args:['-X','-q','-t','-A','-v','ON_ERROR_STOP=1','-v','VERBOSITY=verbose','-h','127.0.0.1','-p','54322','-U',restricted?login:'postgres','-d','postgres'],env:{PGPASSWORD:restricted?password:'postgres',PGCONNECT_TIMEOUT:'3'},stdin:'piped',stdout:'piped',stderr:'piped',signal:AbortSignal.timeout(12000)}).spawn();
  const writer=child.stdin.getWriter();
  await writer.write(enc.encode("BEGIN; SET LOCAL statement_timeout='5s'; "+prefix+statement+'; COMMIT;'));
  await writer.close();
  return await child.output();
}
async function sql(statement,prefix='',restricted=false){
  const r=await runSql(statement,prefix,restricted);
  if(!r.success)throw Error('F4_DISPOSABLE_SQL_FAILED');
  return dec.decode(r.stdout).trim();
}
async function aclDenied(statement,prefix=''){
  const r=await runSql(statement,prefix,true);
  ok(!r.success&&dec.decode(r.stderr).includes('42501'),'expected restricted login ACL denial');
}
function claims(identity,role){
  ok(uuid(identity.userId)&&uuid(identity.sessionId),'invalid identity');
  ok(['authenticated','sct_fid_proof_fixture'].includes(role),'invalid role');
  return 'SET LOCAL ROLE '+role+"; SET LOCAL request.jwt.claim.sub="+quote(identity.userId)+"; SET LOCAL request.jwt.claims='"+JSON.stringify({sub:identity.userId,session_id:identity.sessionId,role:'authenticated'})+"'; ";
}
async function active(identity){
  return await sql('SELECT EXISTS(SELECT 1 FROM auth.sessions WHERE id='+quote(identity.sessionId)+' AND user_id='+quote(identity.userId)+' AND (not_after IS NULL OR not_after>clock_timestamp()))')==='t';
}
function parse(segment){return JSON.parse(dec.decode(Uint8Array.from(atob(segment.replaceAll('-','+').replaceAll('_','/')),c=>c.charCodeAt(0))));}
async function localKey(){
  const r=await new Deno.Command('supabase',{args:['status','-o','env'],stdout:'piped',stderr:'piped',signal:AbortSignal.timeout(15000)}).output();
  ok(r.success,'local status unavailable');
  const values={};
  for(const line of dec.decode(r.stdout).split('\n')){const m=line.trim().match(/^([A-Z_]+)=(?:"([^"]*)"|([^\s]+))$/);if(m)values[m[1]]=m[2]??m[3];}
  ok(values.API_URL===BASE,'wrong API address');const k=values.ANON_KEY||values.PUBLISHABLE_KEY;ok(k,'missing local API key');return k;
}
function client(key){
  return async(path,{token,body,method=body===undefined?'GET':'POST'}={})=>{
    const r=await fetch(BASE+path,{method,redirect:'error',signal:AbortSignal.timeout(12000),headers:{apikey:key,'content-type':'application/json',...(token?{authorization:'Bearer '+token}:{})},...(body===undefined?{}:{body:JSON.stringify(body)})});
    if(!r.ok){await r.body?.cancel();throw deny();}
    if(r.status===204||r.headers.get('content-length')==='0')return null;
    const raw=await r.text();return raw?JSON.parse(raw):null;
  };
}
async function signup(api){
  const email=crypto.randomUUID()+'@example.test',password=crypto.randomUUID()+'Aa1!';
  let x=await api('/auth/v1/signup',{body:{email,password}});
  if(!x.access_token)x=await api('/auth/v1/token?grant_type=password',{body:{email,password}});
  ok(typeof x.access_token==='string','no actual token');return {token:x.access_token,email,password};
}
// Auth validates the signature via its own fixed /user endpoint. Only then
// interpret signed claims; this does not expand the production ES256 gate.
function localAuthGate(api){
  return {async authenticate(authorization){
    try{
      if(typeof authorization!=='string'||authorization.length>8192||!/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(authorization))throw deny();
      const token=authorization.slice(7),user=await api('/auth/v1/user',{token});
      const p=parse(token.split('.')[1]),t=Math.floor(Date.now()/1000);
      if(!uuid(p.sub)||!uuid(p.session_id)||user?.id!==p.sub||p.role!=='authenticated'||p.aud!=='authenticated'||p.is_anonymous===true||
        ![BASE+'/auth/v1','http://localhost:54321/auth/v1'].includes(p.iss)||!Number.isSafeInteger(p.exp)||p.exp<=t)throw deny();
      const identity=Object.freeze({userId:p.sub,sessionId:p.session_id});
      if(!await active(identity)||p.exp<=Math.floor(Date.now()/1000))throw deny();
      return identity;
    }catch{throw deny();}
  }};
}
async function context(id,env){return JSON.parse(await sql('SELECT public.select_secure_notification_device_context('+quote(env)+',0,0)',claims(id,'authenticated')));}
Deno.test('R3.6-F4 actual local Auth token, restricted fixture DB and gateway revocation',async()=>{
  const api=client(await localKey()),gate=localAuthGate(api);
  const a=await signup(api),b=await signup(api);
  const ia=await gate.authenticate('Bearer '+a.token),ib=await gate.authenticate('Bearer '+b.token);
  const h=parse(a.token.split('.')[0]);
  ok(['HS256','ES256','RS256'].includes(h.alg),'unexpected local signing mode');
  console.log('F4 local Auth signing algorithm='+h.alg);
  ok(ia.userId!==ib.userId&&ia.sessionId!==ib.sessionId,'independent real sessions');
  ok(!await active({userId:ia.userId,sessionId:ib.sessionId}),'foreign owner denied');
  const second=await api('/auth/v1/token?grant_type=password',{body:{email:a.email,password:a.password}});
  const ia2=await gate.authenticate('Bearer '+second.access_token);
  ok(ia2.userId===ia.userId&&ia2.sessionId!==ia.sessionId,'same account independent session');
  const kp=await crypto.subtle.generateKey({name:'ECDSA',namedCurve:'P-256'},true,['sign','verify']);
  const pub=hex(await crypto.subtle.exportKey('raw',kp.publicKey)),kh=await digest(unhex(pub,65));
  const kms=fakeKms();await kms.add('f4-fixture-key');
  let factories=0,deliveries=0;
  const gateway=createFixtureGateway({sessionGate:gate,killSwitch:createUnifiedKillSwitch({enabled:true}),ipDigestForTransport:async peer=>{ok(peer==='fixture-loopback','unexpected transport');return 'c'.repeat(64);},
    proofForIdentity:async id=>{
      factories++;
      const repo=createFixtureRepository(async(statement,args)=>JSON.parse(await sql(statement.replace(/\$(\d+)/g,(_,i)=>lit(args[Number(i)-1])),claims(id,'sct_fid_proof_fixture'),true)));
      return {kind:'FIXTURE_ONLY',...createProofFixture({repo,kms,provider:{kind:'FIXTURE_ONLY',async deliver(){deliveries++;throw deny();}}})};
    }});
  const call=async(token,body)=>gateway(new Request('https://fixture.invalid/fid-proof',{method:'POST',headers:{authorization:'Bearer '+token,'content-type':'application/json'},body:JSON.stringify(body)}),'fixture-loopback');
  async function rejected(token,body){const r=await call(token,body);ok(r.status===403,'unexpected gateway approval');ok((await r.json()).error==='FID_GATEWAY_DENIED','unredacted denial');}
  try{
    await sql("CREATE ROLE "+login+" LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOBYPASSRLS NOREPLICATION PASSWORD '"+password+"'; GRANT sct_fid_proof_fixture TO "+login+" WITH INHERIT FALSE, SET TRUE");
    ok(await sql("SELECT session_user=current_user AND current_user='"+login+"'",'',true)==='t','restricted login not established');
    ok(await sql("SELECT current_user='sct_fid_proof_fixture' AND session_user='"+login+"'","SET LOCAL ROLE sct_fid_proof_fixture; ",true)==='t','restricted role not established');
    for(const role of ['postgres','service_role','authenticator','authenticated','sct_push_worker_simulated'])await aclDenied("SELECT 1","SET LOCAL ROLE "+role+"; ");
    await aclDenied("SELECT * FROM auth.sessions");
    await aclDenied("SELECT * FROM sct_fid_private.proofs");
    await aclDenied("SELECT * FROM sct_fid_private.proofs","SET LOCAL ROLE sct_fid_proof_fixture; ");
    await aclDenied("UPDATE sct_fid_private.control SET enabled=true","SET LOCAL ROLE sct_fid_proof_fixture; ");
    await aclDenied("SELECT sct_fid_private.read_scope("+quote(envA)+")");
    console.log("PASS: R3.6-F4 independent restricted login, no privilege escalation, direct table and control denial");
    await sql("INSERT INTO public.profiles(id,email,full_name) SELECT id,email,'F4 fixture' FROM auth.users WHERE id IN ("+quote(ia.userId)+","+quote(ib.userId)+") ON CONFLICT(id) DO NOTHING; INSERT INTO public.congregations(id,name,city,state) VALUES ("+quote(envA)+",'F4 A','Salvador','BA'),("+quote(envB)+",'F4 B','Salvador','BA'); INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES ("+quote(envA)+","+quote(ia.userId)+",'ADMIN','ACTIVE'),("+quote(envB)+","+quote(ib.userId)+",'ADMIN','ACTIVE')");
    await context(ia,envA);await context(ia2,envA);await context(ib,envB);
    await sql("INSERT INTO sct_fid_private.allowlist(user_id,congregation_id,project,app,installation_id,key_hash,enabled) VALUES ("+[quote(ia.userId),quote(envA),lit(project),lit(app),quote(install),lit(kh),'true'].join(',')+"); UPDATE sct_fid_private.control SET enabled=true WHERE singleton");
    const open={op:'open',environmentId:envA,generation:1,revision:0,project,app,installationId:install,publicKey:pub,consent:true};
    const r=await call(a.token,open);ok(r.status===200,'actual session open failed');const {scopeId}=await r.json();ok(uuid(scopeId),'scope ID');
    const begin={op:'begin',scopeId,fid:'c'+'4'.repeat(21)};
    const before=factories;
    const seg=a.token.split('.');seg[2]=(seg[2][0]==='A'?'B':'A')+seg[2].slice(1);
    await rejected(seg.join('.'),begin);ok(factories===before,'tamper reached service');
    await rejected(b.token,begin);await rejected(second.access_token,begin);
    const accepted=await call(a.token,begin);ok(accepted.status===200&&uuid((await accepted.json()).challengeId),'actual session begin failed');
    console.log('PASS: R3.6-F4 actual Auth token, tamper denial and cross-account/session PostgreSQL scope isolation');
    // Revocation in authoritative auth.sessions, not merely token expiry.
    await sql('DELETE FROM auth.sessions WHERE id='+quote(ia.sessionId));
    ok(!await active(ia),'session not deleted');
    const after=factories;await rejected(a.token,begin);ok(factories===after,'revoked token reached service');
    ok(await active(ia2)&&await active(ib),'independent sessions were revoked');
    ok(await sql('SELECT count(*) FROM sct_fid_private.scopes WHERE id='+quote(scopeId))==='0','revoked scope remained');
    ok(await sql('SELECT count(*) FROM sct_fid_private.real_destinations')==='0'&&deliveries===0,'unexpected delivery');
    console.log('PASS: R3.6-F4 authoritative session deletion, original token denial, scope retirement and zero real destinations');
  }finally{await sql('UPDATE sct_fid_private.control SET enabled=false WHERE singleton; DROP ROLE IF EXISTS '+login);}
});
