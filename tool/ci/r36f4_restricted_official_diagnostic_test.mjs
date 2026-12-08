// Independent restricted logins are created and removed only in the disposable CI database.
import test,{before,after} from 'node:test';
import assert from 'node:assert/strict';
import {spawn,execFile} from 'node:child_process';
import {promisify} from 'node:util';
import {randomUUID,randomBytes,createHash,generateKeyPairSync,sign,X509Certificate} from 'node:crypto';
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

import {createRestrictedDiagnosticFixture,createRestrictedOfficialDiagnostic,RESTRICTED_SQL} from './r36f4_restricted_official_diagnostic.mjs';
import {createRestrictedLocalPgExecutors,createRestrictedTlsPgExecutors,openDisposablePgPassfile} from './r36f4_restricted_pg_connection.mjs';
import {transcript} from '../../prototypes/i14/enrollment.mjs';
function key(){const pair=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),j=pair.publicKey.export({format:'jwk'});return {...pair,hex:'04'+Buffer.from(j.x,'base64url').toString('hex')+Buffer.from(j.y,'base64url').toString('hex')};}
import {encodeKeyDescription} from '../../supabase/functions/fid-proof/attestation_asn1.mjs';
import {mkdtempSync,readFileSync,writeFileSync,rmSync,fstatSync,closeSync,readdirSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {execFileSync} from 'node:child_process';

const projectRef='abcdefghijklmnopqrst',issuer='https://'+projectRef+'.supabase.co/auth/v1';
const jwksUrl=jwks,crlUrl=crl;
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

async function restricted(s=scope(),transportOverride=null){
 let entries={},beforeFinish=null,lastBodies={},invalid=false,sessionHook=null,sessionCalls=0;
 const transport=transportOverride??createRestrictedLocalPgExecutors({publisher:logins[roleT],verifier:logins[roleV]});
 await sql('UPDATE '+priv+'.trust_sources SET source_url='+q(jwks)+" WHERE kind='jwks' AND NOT ready");
 const config={projectRef,environmentId:s.environmentId,trustAnchorPem:rootPem,expectedPackageName:packageName,expectedSigningCertDigest:signerDigest,
  publisherQuery:transport.publisherQuery,
  verifierQuery:async(text,args,id)=>{
   if(text.includes('.check_session(')){sessionCalls++;if(sessionHook)return sessionHook(text,args,id);}
   if(text.includes('.finish(')&&beforeFinish)await beforeFinish(args);
   return transport.verifierQuery(text,args,id);
  }};
 const service=createRestrictedDiagnosticFixture(config,async(url,options)=>{
  assert.ok([crlUrl,jwksUrl].includes(url));assert.equal(options.credentials,'omit');assert.equal(options.redirect,'error');
  const body=invalid?'{"keys": [':JSON.stringify(url===crlUrl?{entries}:{keys:[jwtA.jwk]});lastBodies[url]=body;
  const r=new Response(body,{headers:{'content-type':'application/json','cache-control':'max-age=60',date:new Date().toUTCString()}});
  Object.defineProperties(r,{url:{value:url},redirected:{value:false}});return r;
 });
 await service.refreshJwks();await service.refreshRevocation();
 const token=jwt(s);
 return {s,service,token,lastBodies,sessionCalls:()=>sessionCalls,setSessionHook:v=>sessionHook=v,setEntries:v=>entries=v,setInvalid:v=>invalid=v,setBeforeFinish:v=>beforeFinish=v,reserve:()=>service.reserve(token,s.environmentId,s.installationId),complete:(p,t=token)=>service.complete(t,s.environmentId,s.installationId,p)};
}
const row=s=>sql("SELECT row_to_json(r)::text FROM "+priv+".reservations r WHERE installation_id="+uuid(s.installationId)).then(v=>v?JSON.parse(v):null);
const deniedFlow=p=>assert.rejects(p,{message:'I14_DIAGNOSTIC_DENIED'});
test('trusted bootstrap is disabled by default and cannot share executor identity',async()=>{
 assert.throws(()=>createRestrictedOfficialDiagnostic(),{message:'RESTRICTED_ENROLLMENT_DENIED'});
 const same=async()=>{throw Error('unexpected call');};
 assert.throws(()=>createRestrictedDiagnosticFixture({projectRef,environmentId:envA,publisherQuery:same,verifierQuery:same},same),{message:'RESTRICTED_ENROLLMENT_DENIED'});
});
test('signed ES256 and synthetic I6 certificate traverse independent restricted logins and persist exact source bytes',async()=>{
 const x=await restricted(),r=await x.reserve(),p=certProof(x.s,r.nonce);
 assert.equal((await row(x.s)).nonce_hash,createHash('sha256').update(Buffer.from(r.nonce,'hex')).digest('hex'));
 assert.deepEqual(await x.complete(p),{status:'DIAGNOSTIC_VERIFIED',productionAcceptance:false,operationalAuthorization:false});
 const stored=await row(x.s);
 assert.equal(stored.crl_document_hash,createHash('sha256').update(x.lastBodies[crlUrl]).digest('hex'));
 assert.equal(stored.jwks_document_hash,createHash('sha256').update(x.lastBodies[jwksUrl]).digest('hex'));
 assert.equal(await sql('SELECT count(*) FROM sct_fid_private.real_destinations'),'0');
 await deniedFlow(x.complete(p));
});
test('tampered JWT and foreign environment cannot consume rightful reservation',async()=>{
 const x=await restricted(),r=await x.reserve(),p=certProof(x.s,r.nonce),parts=x.token.split('.');
 parts[2]=(parts[2][0]==='A'?'B':'A')+parts[2].slice(1);
 await deniedFlow(x.complete(p,parts.join('.')));await deniedFlow(x.service.complete(x.token,envB,x.s.installationId,p));
 assert.equal((await row(x.s)).state,'RESERVED');await x.complete(p);
});
test('revoked certificate and invalid proof fail durably with restricted verifier',async()=>{
 const x=await restricted(),r=await x.reserve(),p=certProof(x.s,r.nonce);
 const serial=new X509Certificate(p.chainPem[0]).serialNumber.toLowerCase().replace(/^0+/,'')||'0';
 x.setEntries({[serial]:{status:'REVOKED'}});await x.service.refreshRevocation();
 await deniedFlow(x.complete(p));assert.equal((await row(x.s)).state,'REJECTED');
 const y=await restricted(),rr=await y.reserve(),pp=certProof(y.s,rr.nonce);
 await deniedFlow(y.complete({...pp,signatureHex:'00'.repeat(64)}));assert.equal((await row(y.s)).state,'REJECTED');
});
test('independent global CRL refresh after final verification fences commit',async()=>{
 const x=await restricted(),r=await x.reserve(),p=certProof(x.s,r.nonce);
 x.setBeforeFinish(async args=>{assert.equal(args[6],true);const next=await sql(invoke('begin_refresh',[q('crl'),q(crl)]),logins[roleT],tOpts);assert.notEqual(next,args[7]);});
 await deniedFlow(x.complete(p));assert.equal((await row(x.s)).state,'REJECTED');
});
test('invalid refresh invalidates source in SQL and prevents new reservations',async()=>{
 const x=await restricted();x.setInvalid(true);
 await assert.rejects(x.service.refreshJwks(),{message:'OFFICIAL_PREFLIGHT_DENIED'});
 assert.equal(await sql("SELECT ready FROM "+priv+".trust_sources WHERE kind='jwks'"),'f');
 await deniedFlow(x.reserve());assert.equal(await row(x.s),null);
});
const sessionStatement=(s)=>invoke('check_session',[uuid(s.accountId),uuid(s.environmentId),uuid(s.sessionId)]);
const checkSession=(s,id=s)=>sql(sessionStatement(s),logins[roleV],opts(id));
test('restricted session function is verifier-only, no direct auth read or public execution',async()=>{
 const s=scope();
 for(const role of ['anon','authenticated','authenticator','service_role','sct_fid_proof_fixture','sct_attestation_fixture',roleT]){
  assert.equal(await sql("SELECT has_function_privilege("+q(role)+","+q(schema+'.check_session(uuid,uuid,uuid)')+",'EXECUTE')"),'f');
 }
 assert.equal(await sql("SELECT has_function_privilege("+q(roleV)+","+q(schema+'.check_session(uuid,uuid,uuid)')+",'EXECUTE')"),'t');
 await denied(sessionStatement(s),logins[roleT],tOpts);
 await denied(sessionStatement(s),logins[roleV],{role:roleV});
 await denied('SELECT * FROM auth.sessions',logins[roleV],opts(s));
 assert.equal(await checkSession(s),'t');
});
test('session boolean checks exact account, session and active membership',async()=>{
 const s=scope();
 await denied(sessionStatement(s),logins[roleV],opts(b));
 await denied(sessionStatement(s),logins[roleV],opts({...a,sessionId:b.sessionId}));
 assert.equal(await checkSession({...s,sessionId:b.sessionId}),'f');
 assert.equal(await checkSession({...s,environmentId:envB}),'f');
 assert.equal(await checkSession({...s,sessionId:randomUUID()}),'f');
 assert.equal(await checkSession(s),'t');
});
test('session expiry and membership removal are observed without a cached positive result',async()=>{
 const s=scope(b,envB);
 assert.equal(await checkSession(s),'t');
 await sql("UPDATE auth.sessions SET not_after=clock_timestamp()-interval '1 second' WHERE id="+uuid(s.sessionId));
 try{assert.equal(await checkSession(s),'f');}finally{await sql('UPDATE auth.sessions SET not_after=NULL WHERE id='+uuid(s.sessionId));}
 assert.equal(await checkSession(s),'t');
 await sql('DELETE FROM public.congregation_members WHERE congregation_id='+uuid(envB)+' AND user_id='+uuid(b.accountId));
 try{assert.equal(await checkSession(s),'f');}finally{await sql("INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES ("+uuid(envB)+","+uuid(b.accountId)+",'ADMIN','ACTIVE')");}
 assert.equal(await checkSession(s),'t');
});
test('unverified token cannot reach session adapter and injected owner callback is rejected',async()=>{
 const x=await restricted();
 const parts=x.token.split('.');parts[2]=(parts[2][0]==='A'?'B':'A')+parts[2].slice(1);
 await deniedFlow(x.service.reserve(parts.join('.'),x.s.environmentId,x.s.installationId));
 assert.equal(x.sessionCalls(),0);
 assert.throws(()=>createRestrictedDiagnosticFixture({projectRef,environmentId:envA,publisherQuery:async()=>null,verifierQuery:async()=>null,checkLiveSession:async()=>true},async()=>null),{message:'RESTRICTED_ENROLLMENT_DENIED'});
 assert.equal(await row(x.s),null);
});
const makeTransport=(options={})=>createRestrictedLocalPgExecutors({publisher:logins[roleT],verifier:logins[roleV],...options});
const transportScope=s=>[s.accountId,s.environmentId,s.sessionId];
const identityOf=s=>({accountId:s.accountId,sessionId:s.sessionId});
const pgDenied=(p,code)=>assert.rejects(p,e=>e.message==='RESTRICTED_PG_DENIED'&&(!code||e.code===code));
test('connection bootstrap rejects owner, repeated identity and invalid concurrency',async()=>{
 assert.throws(()=>makeTransport({publisher:{name:'postgres',password:logins[roleT].password}}),{message:'RESTRICTED_PG_DENIED'});
 assert.throws(()=>makeTransport({publisher:logins[roleV]}),{message:'RESTRICTED_PG_DENIED'});
 assert.throws(()=>makeTransport({maxConcurrent:100}),{message:'RESTRICTED_PG_DENIED'});
});
test('bound queries reject arbitrary SQL, cross-role calls and mismatched identities',async()=>{
 const c=makeTransport(),s=scope();
 await pgDenied(c.publisherQuery('SELECT 1',[]),'QUERY');
 await pgDenied(c.publisherQuery(RESTRICTED_SQL.session,transportScope(s)),'QUERY');
 await pgDenied(c.verifierQuery(RESTRICTED_SQL.begin,['crl',crl],identityOf(s)),'QUERY');
 await pgDenied(c.verifierQuery(RESTRICTED_SQL.session,transportScope(s),identityOf(scope(b,envB))),'IDENTITY');
 await pgDenied(c.verifierQuery(RESTRICTED_SQL.session,transportScope(s)),'IDENTITY');
 assert.equal(await c.verifierQuery(RESTRICTED_SQL.session,transportScope(s),identityOf(s)),'t');
});
test('actual bound query handles injection-shaped values as data, never executable SQL',async()=>{
 const c=makeTransport(),s=scope(),invalid="x'\\g\nSELECT 1; --";
 await pgDenied(c.verifierQuery(RESTRICTED_SQL.session,[s.accountId,invalid,s.sessionId],identityOf(s)),'22P02');
 assert.equal(await c.verifierQuery(RESTRICTED_SQL.session,transportScope(s),identityOf(s)),'t');
});
async function noServiceConnections(){
 for(let i=0;i<40;i++){
  if(await sql("SELECT count(*) FROM pg_stat_activity WHERE application_name IN ('sct-i14-publisher','sct-i14-verifier')")==='0')return;
  await new Promise(resolve=>setTimeout(resolve,50));
 }
 assert.fail('service backend did not close');
}
test('separate transactions isolate accounts and do not reuse a previous JWT context',async()=>{
 const c=makeTransport(),s=scope(),other=scope(b,envB);
 const results=await Promise.all([c.verifierQuery(RESTRICTED_SQL.session,transportScope(s),identityOf(s)),c.verifierQuery(RESTRICTED_SQL.session,transportScope(other),identityOf(other)),c.verifierQuery(RESTRICTED_SQL.session,[s.accountId,envB,s.sessionId],identityOf(s))]);
 assert.deepEqual(results,['t','t','f']);
 await noServiceConnections();
});
async function lockAuth(){
 const child=spawn('psql',['-X','-w','-q','-t','-A','-h','127.0.0.1','-p','54322','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1'],{env:{...env,PGPASSWORD:'postgres'},stdio:['pipe','pipe','pipe']});
 let out='',ready=false;const closed=new Promise(resolve=>child.once('close',resolve));child.stderr.resume();child.stdin.on('error',()=>{});
 try{
  await new Promise((resolve,reject)=>{
   const timer=setTimeout(()=>reject(Error('LOCK_SETUP_TIMEOUT')),5000);
   child.on('error',()=>{clearTimeout(timer);reject(Error('LOCK_SETUP_FAILED'));});
   child.on('close',()=>{clearTimeout(timer);if(!ready)reject(Error('LOCK_SETUP_FAILED'));});
   child.stdout.on('data',x=>{out+=x; if(out.includes('LOCKED\n')){ready=true;clearTimeout(timer);resolve();}});
   child.stdin.write("BEGIN; SET LOCAL idle_in_transaction_session_timeout='10s'; LOCK TABLE auth.sessions IN ACCESS EXCLUSIVE MODE; SELECT 'LOCKED';\n");
  });
  return async()=>{child.stdin.end('ROLLBACK;\n');const timer=setTimeout(()=>child.kill('SIGKILL'),1500);try{await closed;}finally{clearTimeout(timer);}};
 }catch(e){child.kill('SIGKILL');await closed;throw e;}
}
test('real PostgreSQL lock timeout cancels blocked lookup and releases bounded connection slot',async()=>{
 const c=makeTransport({maxConcurrent:1,statementMs:1000,clientMs:2600}),s=scope(),unlock=await lockAuth();
 try{
  const blocked=c.verifierQuery(RESTRICTED_SQL.session,transportScope(s),identityOf(s));
  const outcome=pgDenied(blocked,'55P03');
  await pgDenied(c.verifierQuery(RESTRICTED_SQL.session,transportScope(s),identityOf(s)),'BUSY');
  await outcome;
  await noServiceConnections();
 }finally{await unlock();}
 assert.equal(await c.verifierQuery(RESTRICTED_SQL.session,transportScope(s),identityOf(s)),'t');
});
const makeTls=(options={})=>createRestrictedTlsPgExecutors({publisher:logins[roleT],verifier:logins[roleV],caFile:join(process.env.SCT_I14_TLS_DIR,'ca.pem'),...options});
test('TLS verifies the real local PostgreSQL certificate and preserves the complete diagnostic flow',async()=>{
 const c=makeTls(),x=await restricted(scope(),c),r=await x.reserve(),p=certProof(x.s,r.nonce);
 assert.deepEqual(await x.complete(p),{status:'DIAGNOSTIC_VERIFIED',productionAcceptance:false,operationalAuthorization:false});
 assert.equal((await row(x.s)).state,'DIAGNOSTIC_VERIFIED');
 assert.equal(await sql('SELECT count(*) FROM sct_fid_private.real_destinations'),'0');
 await noServiceConnections();
});
test('TLS fails closed on a different certificate authority without plaintext retry',async()=>{
 const c=makeTls({caFile:join(process.env.SCT_I14_TLS_DIR,'wrong-ca.pem')}),s=scope();
 await pgDenied(c.verifierQuery(RESTRICTED_SQL.session,transportScope(s),identityOf(s)),'DATABASE');
 await pgDenied(c.publisherQuery(RESTRICTED_SQL.begin,['crl',crl]),'DATABASE');
 await noServiceConnections();
});
test('TLS verifies hostname even when the connection address is loopback',async()=>{
 const c=makeTls({hostname:'sct-db-mismatch.test'}),s=scope();
 await pgDenied(c.verifierQuery(RESTRICTED_SQL.session,transportScope(s),identityOf(s)),'DATABASE');
 await noServiceConnections();
});
test('TLS bootstrap cannot select a remote hostname or arbitrary trust file',()=>{
 assert.throws(()=>makeTls({hostname:'example.invalid'}),{message:'RESTRICTED_PG_DENIED'});
 assert.throws(()=>makeTls({caFile:'/etc/ssl/certs/ca-certificates.crt'}),{message:'RESTRICTED_PG_DENIED'});
 assert.throws(()=>makeTls({caFile:join(process.env.SCT_I14_TLS_DIR,'missing.pem')}),{message:'RESTRICTED_PG_DENIED'});
});
test('TLS custody passes an unlinked owner-only exact-scope descriptor without a named password file',()=>{
 const l=logins[roleV],root=process.env.SCT_I14_TLS_DIR,before=readdirSync(root).sort();
 const fd=openDisposablePgPassfile(l,'sct-db.test');
 try{
  const st=fstatSync(fd);
  assert.ok(st.isFile()&&st.nlink===0&&st.uid===process.getuid()&&(st.mode&0o777)===0o600);
  assert.deepEqual(readdirSync(root).sort(),before);
  // Compare as a boolean so a failure cannot print either credential.
  assert.ok(readFileSync('/proc/self/fd/'+fd,'utf8')==='sct-db.test:54322:postgres:'+l.name+':'+l.password+'\n');
 }finally{closeSync(fd);}
});
test('TLS custody rejects remote scope, invalid credentials and execution outside disposable CI',()=>{
 const l=logins[roleV],err={message:'RESTRICTED_PG_DENIED',code:'CUSTODY'};
 assert.throws(()=>openDisposablePgPassfile(l,'example.invalid'),err);
 assert.throws(()=>openDisposablePgPassfile({...l,password:'invalid'},'sct-db.test'),err);
 const flag=process.env.SCT_I14_DISPOSABLE_CI;
 try{delete process.env.SCT_I14_DISPOSABLE_CI;assert.throws(()=>openDisposablePgPassfile(l,'sct-db.test'),err);}
 finally{process.env.SCT_I14_DISPOSABLE_CI=flag;}
});
test('TLS custody ignores ambient password and passfile overrides and authenticates both roles',async()=>{
 const prior=[process.env.PGPASSWORD,process.env.PGPASSFILE],s=scope();
 try{
  process.env.PGPASSWORD=randomBytes(32).toString('hex');process.env.PGPASSFILE='/dev/null';
  const c=makeTls();
  assert.equal(await c.verifierQuery(RESTRICTED_SQL.session,transportScope(s),identityOf(s)),'t');
  assert.match(await c.publisherQuery(RESTRICTED_SQL.begin,['crl',crl]),/^[1-9][0-9]*$/);
 }finally{
  for(const [i,k] of ['PGPASSWORD','PGPASSFILE'].entries())if(prior[i]===undefined)delete process.env[k];else process.env[k]=prior[i];
 }
 await noServiceConnections();
});
test('TLS custody denies wrong temporary password with sanitized error and preserves recovery',async()=>{
 const s=scope(),bad=makeTls({verifier:{...logins[roleV],password:randomBytes(32).toString('hex')}});
 await pgDenied(bad.verifierQuery(RESTRICTED_SQL.session,transportScope(s),identityOf(s)),'DATABASE');
 assert.equal(await makeTls().verifierQuery(RESTRICTED_SQL.session,transportScope(s),identityOf(s)),'t');
 await noServiceConnections();
});

 // All lifecycle cases create independent ephemeral roles in the same disposable
 // stack. Never mutate or provision any hosted identity.
async function withLifecycleLogin(role,fn){
 assert.ok([roleT,roleV].includes(role));
 assert.equal(process.env.SCT_I14_DISPOSABLE_CI,'1');
 assert.equal(process.env.GITHUB_ACTIONS,'true');
 const name='ci_enroll_'+randomBytes(8).toString('hex'),password=randomBytes(32).toString('hex');
 try{
  await sql("SET LOCAL createrole_self_grant=''; CREATE ROLE "+name+" LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOBYPASSRLS NOREPLICATION PASSWORD '"+password+"'; GRANT "+role+" TO "+name+" WITH ADMIN FALSE, INHERIT FALSE, SET TRUE");
  await fn(Object.freeze({name,password}));
 }finally{await sql('DROP ROLE IF EXISTS '+name);}
}
test('temporary verifier password rotation rejects stale custody and preserves publisher independence',async()=>{
 await withLifecycleLogin(roleV,async l=>{
  const s=scope(),old=makeTls({verifier:l});
  const lookup=c=>c.verifierQuery(RESTRICTED_SQL.session,transportScope(s),identityOf(s));
  assert.equal(await lookup(old),'t');
  const next=randomBytes(32).toString('hex');
  await sql("ALTER ROLE "+l.name+" PASSWORD '"+next+"'");
  await pgDenied(lookup(old),'DATABASE');
  const rotated=makeTls({verifier:{name:l.name,password:next}});
  assert.equal(await lookup(rotated),'t');
  assert.match(await rotated.publisherQuery(RESTRICTED_SQL.begin,['crl',crl]),/^[1-9][0-9]*$/);
  await noServiceConnections();
 });
});
test('temporary publisher password expiry denies new TLS connections without affecting verifier',async()=>{
 await withLifecycleLogin(roleT,async l=>{
  const c=makeTls({publisher:l}),s=scope();
  assert.match(await c.publisherQuery(RESTRICTED_SQL.begin,['crl',crl]),/^[1-9][0-9]*$/);
  await sql("ALTER ROLE "+l.name+" VALID UNTIL '2000-01-01 00:00:00+00'");
  await pgDenied(c.publisherQuery(RESTRICTED_SQL.begin,['crl',crl]),'DATABASE');
  assert.equal(await c.verifierQuery(RESTRICTED_SQL.session,transportScope(s),identityOf(s)),'t');
  await noServiceConnections();
 });
});
test('temporary verifier membership revocation and NOLOGIN prevent subsequent operations',async()=>{
 await withLifecycleLogin(roleV,async l=>{
  const c=makeTls({verifier:l}),s=scope();
  const lookup=()=>c.verifierQuery(RESTRICTED_SQL.session,transportScope(s),identityOf(s));
  assert.equal(await lookup(),'t');
  await sql('REVOKE '+roleV+' FROM '+l.name);
  await pgDenied(lookup(),'42501');
  await sql('GRANT '+roleV+' TO '+l.name+' WITH ADMIN FALSE, INHERIT FALSE, SET TRUE');
  assert.equal(await lookup(),'t');
  await sql('ALTER ROLE '+l.name+' NOLOGIN');
  await pgDenied(lookup(),'DATABASE');
  assert.equal(await makeTls().verifierQuery(RESTRICTED_SQL.session,transportScope(s),identityOf(s)),'t');
  await noServiceConnections();
 });
});

test('session adapter rejects nonboolean output, errors and revoked sessions before reservation',async()=>{
 const x=await restricted();
 for(const hook of [async()=>true,async()=>null,async()=>{throw Error('unavailable');},async()=>new Promise(()=>{})]){
  x.setSessionHook(hook);await deniedFlow(x.reserve());assert.equal(await row(x.s),null);
 }
 x.setSessionHook(null);
 const y=await restricted(scope(b,envB));
 await sql('DELETE FROM auth.sessions WHERE id='+uuid(b.sessionId));
 await deniedFlow(y.reserve());assert.equal(await row(y.s),null);
 assert.equal(await checkSession(y.s),'f');
});
test('authoritative logout between cryptographic verification and commit rejects diagnostic',async()=>{
 const x=await restricted(),r=await x.reserve(),p=certProof(x.s,r.nonce);
 x.setBeforeFinish(async args=>{assert.equal(args[6],true);await sql('DELETE FROM auth.sessions WHERE id='+uuid(x.s.sessionId));});
 await deniedFlow(x.complete(p));assert.equal((await row(x.s)).state,'REJECTED');
});
