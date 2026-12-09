// Trusted Node-only CI orchestration; Deno retains the locked driver and restricted network.
import {spawn} from 'node:child_process';
import {captureCredentials,operationEnvelope,PROFILE,validLogin,validCa} from './custody.mjs';
import {RESTRICTED_SQL as SQL} from './repo/tool/ci/r36f4_restricted_official_diagnostic.mjs';
const deny=code=>Object.assign(Error('RESTRICTED_PG_DENIED'),{code});
const codes=['CONFIG','QUERY','IDENTITY','PARAMETER','BUSY','42501','28P01','28000','57014','55P03','22P02','23514','TLS','RESULT','TIMEOUT','DATABASE','CLOSE'];
const allowed={publisher:new Set([SQL.begin,SQL.publish]),verifier:new Set([SQL.session,SQL.reserve,SQL.claim,SQL.finish])};
const resultValid=v=>typeof v==='string'&&(/^[1-9][0-9]{0,18}$/.test(v)||['t','f','DIAGNOSTIC_VERIFIED','DENIED','REJECTED','REVOKED'].includes(v));
// Each role closure receives only its own disposable credential. The composite
// helper below is retained solely for the trusted CI harness, not as a service.
function createRoleBridge(kind,options){
 if(!options||typeof options!=='object'||Array.isArray(options)||Object.keys(options).length!==2||
 !Object.hasOwn(options,'credential')||!Object.hasOwn(options,'ca')||
 !validLogin(options.credential)||!validCa(options.ca))throw deny('CONFIG');
 const config=Object.freeze({[kind]:Object.freeze({...options.credential}),ca:options.ca});
 let active=0;
 async function query(statement,args,id,abortSignal){
  if(abortSignal!==undefined&&!(abortSignal instanceof AbortSignal))throw deny('PARAMETER');
  if(abortSignal?.aborted)throw deny('CANCELLED');
  if(!allowed[kind].has(statement))throw deny('QUERY');
  if(!Array.isArray(args))throw deny('PARAMETER');
  const input=operationEnvelope(config,kind,statement,args,id);
  if(Buffer.byteLength(input)>16384)throw deny('PARAMETER');
  if(active>=4)throw deny('BUSY');active++;
  try{
   return await new Promise((resolve,reject)=>{
    let stdout='',size=0,failed=null,timer;
    const c=spawn('deno',['run','--no-prompt','--no-config','--no-lock','--cached-only','--node-modules-dir=manual','--allow-net='+PROFILE.host+':'+PROFILE.port,'--allow-env=PGAPPNAME,PGTARGETSESSIONATTRS','transport-child.mjs'],{
     env:{PATH:process.env.PATH,HOME:process.env.HOME,DENO_DIR:process.env.DENO_DIR,LC_ALL:'C',NO_COLOR:'1'},stdio:['pipe','pipe','pipe']});
    function stop(code){if(!failed)failed=code;c.kill('SIGKILL');}
    const onAbort=()=>stop('CANCELLED');
    abortSignal?.addEventListener('abort',onAbort,{once:true});
    c.stdout.on('data',b=>{size+=b.length;if(size>4096){stop('RESULT');return;}stdout+=b.toString('utf8');});
    c.stderr.on('data',b=>{size+=b.length;if(size>4096)stop('RESULT');});
    c.stdin.on('error',()=>stop('DATABASE'));
    c.on('error',()=>{failed??='DATABASE';});
    c.once('close',(code,exitSignal)=>{
     clearTimeout(timer);abortSignal?.removeEventListener('abort',onAbort);
     if(failed||code!==0||exitSignal){reject(deny(failed??'DATABASE'));return;}
     try{
      const v=JSON.parse(stdout);
      if(v?.ok===true&&Object.keys(v).length===2&&resultValid(v.result)){resolve(v.result);return;}
      if(v?.ok===false&&Object.keys(v).length===2&&codes.includes(v.code)){reject(deny(v.code));return;}
      reject(deny('RESULT'));
     }catch{reject(deny('RESULT'));}
    });
    timer=setTimeout(()=>stop('TIMEOUT'),4800);
    if(abortSignal?.aborted)onAbort();else c.stdin.end(input);
   });
  }finally{active--;}
 }
 return Object.freeze(kind==='publisher'?{publisherQuery:(s,a)=>query(s,a)}:{verifierQuery:(s,a,id,signal)=>query(s,a,id,signal)});
}
export function createDisposablePublisherBridge(options){return createRoleBridge('publisher',options);}
export function createDisposableVerifierBridge(options){return createRoleBridge('verifier',options);}
export function createDisposableBridge(options){
 const config=captureCredentials(options);
 const publisher=createDisposablePublisherBridge({credential:config.publisher,ca:config.ca});
 const verifier=createDisposableVerifierBridge({credential:config.verifier,ca:config.ca});
 return Object.freeze({...publisher,...verifier});
}
