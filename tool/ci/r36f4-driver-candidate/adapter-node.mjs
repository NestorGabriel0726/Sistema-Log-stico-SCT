// Diagnostic candidate for the isolated Node.js 24.24.0 CI process only.
// Parity target: adapter.mjs (Deno 2.5.6). Requires effective netns (SCT_F4_NETNS=1).
import postgres from './node_modules/postgres/src/index.js';
import {PROFILE,validLogin,validCa} from './custody.mjs';
import {RESTRICTED_SQL as SQL} from './repo/tool/ci/r36f4_restricted_official_diagnostic.mjs';
import net from 'node:net';
const T='sct_enroll_trust_ci',V='sct_enroll_verify_ci';
const deny=code=>Object.assign(Error('RESTRICTED_PG_DENIED'),{code});
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(v);
const allowT=new Set([SQL.begin,SQL.publish]),allowV=new Set([SQL.session,SQL.reserve,SQL.claim,SQL.finish]);
const types=new Map(Object.values(SQL).map(s=>[s,[...s.matchAll(/\$\d+::(uuid|text|bigint|integer|boolean|timestamptz)/g)].map(m=>m[1])]));
const valid=(v,t,i,statement)=>{
 if(v===null)return statement===SQL.finish&&i>=7;
 if(t==='uuid')return uuid(v);
 if(t==='boolean')return typeof v==='boolean';
 if(t==='integer')return Number.isSafeInteger(v)&&v>=1&&v<=300000;
 if(t==='bigint')return (typeof v==='string'&&/^[1-9][0-9]{0,18}$/.test(v)||Number.isSafeInteger(v)&&v>0)&&BigInt(v)<=9223372036854775807n;
 return typeof v==='string'&&v.length>0&&v.length<=8192;
};
async function assertEffectiveNetns(){
 if(process.env.SCT_F4_NETNS!=='1'||typeof Deno!=='undefined'||process.versions.node!=='24.24.0')throw deny('CONFIG');
 // Effective isolation: off-host TCP must fail inside this namespace.
 await new Promise((resolve,reject)=>{
  const socket=net.connect({host:'1.1.1.1',port:443,family:4});
  const finish=code=>{socket.destroy();if(code)reject(deny(code));else resolve();};
  socket.setTimeout(750,()=>finish('CONFIG'));
  socket.once('connect',()=>finish('CONFIG'));
  socket.once('error',error=>{
   if(error&&(error.code==='ENETUNREACH'||error.code==='EHOSTUNREACH'||error.code==='ECONNREFUSED'))finish(null);
   else finish('CONFIG');
  });
 });
}
export async function createDisposableNodeExecutor({kind,credential:login,ca,maxConcurrent=4}={}){
 if(!['publisher','verifier'].includes(kind)||!validLogin(login)||!validCa(ca)||!Number.isSafeInteger(maxConcurrent)||maxConcurrent<1||maxConcurrent>8)throw deny('CONFIG');
 await assertEffectiveNetns();
 function executor(l,role,allowed,needsId){
  const credential=Object.freeze({name:l.name,password:l.password});let active=0;
  return async(statement,args,id)=>{
   if(!allowed.has(statement)||!Array.isArray(args)||args.length!==types.get(statement).length)throw deny('QUERY');
   if(needsId?(!uuid(id?.accountId)||!uuid(id?.sessionId)||args[0]!==id.accountId||args[2]!==id.sessionId):id!==undefined)throw deny('IDENTITY');
   const values=[...args];if(!values.every((v,i)=>valid(v,types.get(statement)[i],i,statement)))throw deny('PARAMETER');
   const identity=needsId?Object.freeze({accountId:id.accountId,sessionId:id.sessionId}):null;
   if(active>=maxConcurrent)throw deny('BUSY');active++;
   let sql,timer;
   try{
    // Endpoint is immutable PROFILE only; never accept host/port from callers.
    sql=postgres({host:PROFILE.host,port:PROFILE.port,database:PROFILE.database,username:credential.name,password:credential.password,
     ssl:{ca,servername:PROFILE.servername,rejectUnauthorized:true,minVersion:'TLSv1.2'},sslnegotiation:null,
     max:1,max_pipeline:1,prepare:false,fetch_types:false,debug:false,idle_timeout:2,max_lifetime:10,
     connect_timeout:2,keep_alive:0,backoff:0,publications:'alltables',target_session_attrs:'read-write',onnotice:()=>{},
     connection:{application_name:'sct-f4-node-integration',search_path:'',statement_timeout:'1500',lock_timeout:'750',idle_in_transaction_session_timeout:'1500',transaction_timeout:'2700'}});
    return await Promise.race([sql.begin(async tx=>{
     const [before]=await tx.unsafe("SELECT session_user::text AS login,current_setting('transaction_isolation') AS isolation,coalesce(current_setting('request.jwt.claim.sub',true),'') AS old_claim,EXISTS(SELECT 1 FROM pg_catalog.pg_stat_ssl WHERE pid=pg_catalog.pg_backend_pid() AND ssl AND version IN ('TLSv1.2','TLSv1.3')) AS tls");
     if(before?.login!==credential.name||before.isolation!=='read committed'||before.old_claim!==''||before.tls!==true)throw deny('TLS');
     await tx.unsafe(role===T?'SET LOCAL ROLE sct_enroll_trust_ci':'SET LOCAL ROLE sct_enroll_verify_ci');
     if((await tx.unsafe('SELECT current_user::text AS role'))[0]?.role!==role)throw deny('IDENTITY');
     if(identity)await tx.unsafe("SELECT pg_catalog.set_config('request.jwt.claim.sub',$1::text,true),pg_catalog.set_config('request.jwt.claims',$2::text,true)",[identity.accountId,JSON.stringify({sub:identity.accountId,session_id:identity.sessionId,role:'authenticated'})]);
     const rows=await tx.unsafe(statement,values);
     if(rows.length!==1||Object.keys(rows[0]).length!==1)throw deny('RESULT');
     const result=Object.values(rows[0])[0];
     if(statement===SQL.begin){const s=String(result);if(!/^[1-9][0-9]{0,18}$/.test(s)||BigInt(s)>9223372036854775807n)throw deny('RESULT');return s;}
     if(statement===SQL.finish){if(!['DIAGNOSTIC_VERIFIED','DENIED','REJECTED','REVOKED'].includes(result))throw deny('RESULT');return result;}
     if(typeof result!=='boolean')throw deny('RESULT');return result?'t':'f';
    }),new Promise((_,reject)=>{timer=setTimeout(()=>reject(deny('TIMEOUT')),3500);})]);
   }catch(e){
    const code=['42501','28P01','28000','57014','55P03','22P02','23514','TLS','IDENTITY','RESULT','TIMEOUT'].includes(e?.code)?e.code:'DATABASE';
    throw deny(code);
   }finally{
    clearTimeout(timer);
    try{if(sql)await sql.end({timeout:1});}catch{throw deny('CLOSE');}finally{active--;}
   }
  };
 }
 return kind==='publisher'?executor(login,T,allowT,false):executor(login,V,allowV,true);
}
