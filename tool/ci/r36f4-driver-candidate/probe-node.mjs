// Disposable, non-operational Node 24.24.0 proof only. Requires effective netns.
import postgres from './node_modules/postgres/src/index.js';
import {randomBytes,randomUUID} from 'node:crypto';
import net from 'node:net';
import {stdin} from 'node:process';
const fail=()=>{throw Error('PROBE_ASSERTION');};
const check=v=>{if(v!==true)fail();};
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(v);
const login=v=>v&&/^ci_enroll_[0-9a-f]{16}$/.test(v.name)&&/^[0-9a-f]{64}$/.test(v.password);
const T='sct_enroll_trust_ci',V='sct_enroll_verify_ci';
const crl='https://android.googleapis.com/attestation/status'; // SQL fixture identifier; never fetched.
let stage='INPUT';
async function input(){
 const chunks=[];let size=0;
 for await(const chunk of stdin){size+=chunk.length;check(size<=16384);chunks.push(chunk);}
 return JSON.parse(Buffer.concat(chunks).toString('utf8'));
}
function certError(e){
 return /^(?:ERR_TLS_CERT_ALTNAME_INVALID|UNABLE_TO_VERIFY_LEAF_SIGNATURE|UNABLE_TO_GET_ISSUER_CERT_LOCALLY|SELF_SIGNED_CERT_IN_CHAIN|DEPTH_ZERO_SELF_SIGNED_CERT|ERR_TLS_CERT_SIGNATURE_ALGORITHM_UNSUPPORTED)$/.test(e?.code??'')||
 /certificate|UnknownIssuer|NotValidForName|CertNotValidForName/i.test(String(e?.message??''));
}
async function denied(fn,predicate){let error;try{await fn();}catch(e){error=e;}check(!!error&&predicate(error));}
const state=code=>e=>e?.code===code;
async function assertNetns(){
 check(process.env.SCT_F4_NETNS==='1'&&process.versions.node==='24.24.0'&&typeof Deno==='undefined');
 await new Promise((resolve,reject)=>{
  const socket=net.connect({host:'1.1.1.1',port:443,family:4});
  const done=ok=>{socket.destroy();if(ok)resolve();else reject(Error('PROBE_ASSERTION'));};
  socket.setTimeout(750,()=>done(false));
  socket.once('connect',()=>done(false));
  socket.once('error',error=>done(error&&(error.code==='ENETUNREACH'||error.code==='EHOSTUNREACH'||error.code==='ECONNREFUSED')));
 });
}
async function main(){
 const f=await input();
 check(['main','rotation','revoke','nologin'].includes(f.mode)&&login(f.publisher)&&login(f.verifier)&&f.publisher.name!==f.verifier.name&&f.publisher.password!==f.verifier.password);
 check([f.a,f.b].every(s=>s&&[s.accountId,s.sessionId,s.environmentId].every(uuid)));
 check(f.a.accountId!==f.b.accountId&&f.a.environmentId!==f.b.environmentId);
 check([f.ca,f.wrongCa].every(x=>typeof x==='string'&&x.length<8192&&x.startsWith('-----BEGIN CERTIFICATE-----')));
 await assertNetns();
 async function transaction(l,role,s,operation,{ca=f.ca,servername='sct-db.test'}={}){
  check(login(l)&&[T,V].includes(role)&&[f.ca,f.wrongCa].includes(ca)&&['sct-db.test','sct-db-mismatch.test'].includes(servername));
  const sql=postgres({host:'127.0.0.1',port:54322,database:'postgres',username:l.name,password:l.password,
   ssl:{ca,servername,rejectUnauthorized:true,minVersion:'TLSv1.2'},sslnegotiation:null,
   max:1,max_pipeline:1,prepare:false,fetch_types:false,debug:false,idle_timeout:2,max_lifetime:10,
   connect_timeout:2,keep_alive:0,backoff:0,publications:'alltables',target_session_attrs:'read-write',onnotice:()=>{},
   connection:{application_name:'sct-f4-node-probe',search_path:'',statement_timeout:'1500',lock_timeout:'750',idle_in_transaction_session_timeout:'1500',transaction_timeout:'2700'}});
  let timer;
  try{
   return await Promise.race([sql.begin(async tx=>{
    const [before]=await tx.unsafe("SELECT session_user::text AS login,current_setting('transaction_isolation') AS isolation, coalesce(current_setting('request.jwt.claim.sub',true),'') AS old_claim, EXISTS(SELECT 1 FROM pg_catalog.pg_stat_ssl WHERE pid=pg_catalog.pg_backend_pid() AND ssl AND version IN ('TLSv1.2','TLSv1.3')) AS tls");
    check(before?.login===l.name&&before.isolation==='read committed'&&before.old_claim===''&&before.tls===true);
    await tx.unsafe(role===T?'SET LOCAL ROLE sct_enroll_trust_ci':'SET LOCAL ROLE sct_enroll_verify_ci');
    const [who]=await tx.unsafe('SELECT current_user::text AS role');
    check(who?.role===role);
    if(s){
     check(role===V&&uuid(s.accountId)&&uuid(s.sessionId));
     await tx.unsafe("SELECT pg_catalog.set_config('request.jwt.claim.sub',$1::text,true), pg_catalog.set_config('request.jwt.claims',$2::text,true)",[s.accountId,JSON.stringify({sub:s.accountId,session_id:s.sessionId,role:'authenticated'})]);
    }
    return await operation(tx);
   }),new Promise((_,reject)=>{timer=setTimeout(()=>reject(Error('PROBE_DEADLINE')),3500);})]);
  }finally{clearTimeout(timer);await sql.end({timeout:1});}
 }
 const lookup=(l,s,target=s,opts)=>transaction(l,V,s,async tx=>(await tx.unsafe('SELECT sct_enrollment_gateway_private.check_session($1::uuid,$2::uuid,$3::uuid) AS ok',[target.accountId,target.environmentId,target.sessionId]))[0]?.ok,opts);
 const publish=l=>transaction(l,T,null,async tx=>String((await tx.unsafe('SELECT sct_enrollment_gateway_private.begin_refresh($1::text,$2::text) AS rev',['crl',crl]))[0]?.rev));
 const marker=n=>console.log('PASS: R3.6-F4 Node driver case '+n);
 if(f.mode==='main'){
  stage='1';check(await lookup(f.verifier,f.a)===true);check(/^[1-9][0-9]*$/.test(await publish(f.publisher)));marker(1);
  stage='2';await denied(()=>lookup(f.verifier,f.a,f.a,{ca:f.wrongCa}),certError);check(await lookup(f.verifier,f.a)===true);marker(2);
  stage='3';await denied(()=>lookup(f.verifier,f.a,f.a,{servername:'sct-db-mismatch.test'}),certError);check(await lookup(f.verifier,f.a)===true);marker(3);
  stage='4';
  await denied(()=>transaction(f.publisher,T,null,tx=>tx.unsafe('SELECT sct_enrollment_gateway_private.check_session($1::uuid,$2::uuid,$3::uuid)',[f.a.accountId,f.a.environmentId,f.a.sessionId])),state('42501'));
  await denied(()=>transaction(f.verifier,V,f.a,tx=>tx.unsafe('SELECT sct_enrollment_gateway_private.begin_refresh($1::text,$2::text)',['crl',crl])),state('42501'));
  await denied(()=>transaction(f.verifier,V,f.a,tx=>tx.unsafe('SELECT count(*) FROM sct_enrollment_private.reservations')),state('42501'));marker(4);
  stage='5';
  const values=await Promise.all([lookup(f.verifier,f.a),lookup(f.verifier,f.b),lookup(f.verifier,f.a,{...f.a,environmentId:f.b.environmentId})]);
  check(values[0]===true&&values[1]===true&&values[2]===false);
  await denied(()=>lookup(f.verifier,f.a,f.b),state('42501'));
  const literal="fixture ' ; SELECT 1; --";
  check(await transaction(f.verifier,V,f.a,async tx=>(await tx.unsafe('SELECT $1::text AS value',[literal]))[0]?.value)===literal);marker(5);
  stage='6';
  const installation=randomUUID(),nonce=randomBytes(32).toString('hex');
  const reserve=tx=>tx.unsafe('SELECT sct_enrollment_gateway_private.reserve($1::uuid,$2::uuid,$3::uuid,$4::uuid,$5::text,$6::integer) AS ok',[f.a.accountId,f.a.environmentId,f.a.sessionId,installation,nonce,60000]);
  const rollback=Error('FIXTURE_ROLLBACK');
  await denied(()=>transaction(f.verifier,V,f.a,async tx=>{check((await reserve(tx))[0]?.ok===true);throw rollback;}),e=>e===rollback);
  check(await transaction(f.verifier,V,f.a,async tx=>(await reserve(tx))[0]?.ok)===true);
  check(await transaction(f.verifier,V,f.a,async tx=>(await reserve(tx))[0]?.ok)===false);marker(6);
 }else if(f.mode==='rotation'){
  stage='7';check(login(f.oldVerifier)&&f.oldVerifier.name===f.verifier.name&&f.oldVerifier.password!==f.verifier.password);
  await denied(()=>lookup(f.oldVerifier,f.a),state('28P01'));check(await lookup(f.verifier,f.a)===true);
  check(/^[1-9][0-9]*$/.test(await publish(f.publisher)));marker(7);
 }else if(f.mode==='revoke'){
  stage='8';await denied(()=>lookup(f.verifier,f.a),state('42501'));check(/^[1-9][0-9]*$/.test(await publish(f.publisher)));marker(8);
 }else{
  stage='9';await denied(()=>lookup(f.verifier,f.a),e=>['28000','28P01'].includes(e?.code));check(/^[1-9][0-9]*$/.test(await publish(f.publisher)));marker(9);
 }
}
try{await main();}catch(e){
 const known=['42501','28P01','28000','57014','55P03','CONNECT_TIMEOUT','PROBE_ASSERTION','PROBE_DEADLINE'];
 const code=known.includes(e?.code)?e.code:known.includes(e?.message)?e.message:certError(e)?'TLS_CERTIFICATE':'OTHER';
 console.error('FAIL: R3.6-F4 Node driver case '+stage+' '+code);process.exit(1);
}
