// Trusted Node orchestration; each role operation runs in a disposable netns child.
import {spawn} from 'node:child_process';
import {realpathSync} from 'node:fs';
import {dirname,join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {captureCredentials,operationEnvelope,PROFILE,validLogin,validCa} from './custody.mjs';
import {RESTRICTED_SQL as SQL} from './repo/tool/ci/r36f4_restricted_official_diagnostic.mjs';
import {createHostPgProxy,createOperationStage,isolatePythonPath,unshareIsolateArgs} from './netns-host-proxy.mjs';
const deny=code=>Object.assign(Error('RESTRICTED_PG_DENIED'),{code});
const codes=['CONFIG','QUERY','IDENTITY','PARAMETER','BUSY','42501','28P01','28000','57014','55P03','22P02','23514','TLS','RESULT','TIMEOUT','DATABASE','CLOSE'];
const allowed={publisher:new Set([SQL.begin,SQL.publish]),verifier:new Set([SQL.session,SQL.reserve,SQL.claim,SQL.finish])};
const resultValid=v=>typeof v==='string'&&(/^[1-9][0-9]{0,18}$/.test(v)||['t','f','DIAGNOSTIC_VERIFIED','DENIED','REJECTED','REVOKED'].includes(v));
const here=dirname(fileURLToPath(import.meta.url));
function nodeBinary(){
 const path=process.env.SCT_F4_NODE24_BIN;
 if(typeof path!=='string'||path.length===0||path.length>512)throw deny('CONFIG');
 return realpathSync(path);
}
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
  const proxy=createHostPgProxy();
  const stage=createOperationStage();
  try{
   await proxy.ready();
   return await new Promise((resolve,reject)=>{
    let stdout='',size=0,failed=null,timer;
    const node=nodeBinary();
    // Empty netns + loopback-only egress; Postgres reaches host via Unix proxy.
    // Stage publish is bound to this operation so SIGKILL of sudo still reclaims.
    const c=spawn('sudo',unshareIsolateArgs(isolatePythonPath(),proxy.sockPath,[node,
     '--permission',
     '--allow-fs-read='+here,
     '--allow-fs-read='+join(here,'node_modules'),
     '--allow-fs-read='+join(here,'repo'),
     '--allow-fs-read=/proc',
     'transport-child-node.mjs'],stage.sudoAssign),{
     cwd:here,
     env:{PATH:process.env.PATH,HOME:process.env.HOME,LC_ALL:'C',NO_COLOR:'1',SCT_F4_NODE24_BIN:node},
     stdio:['pipe','pipe','pipe']});
    function stop(code){
     if(!failed)failed=code;
     try{c.kill('SIGTERM');}catch{}
     setTimeout(()=>{try{c.kill('SIGKILL');}catch{}},250);
    }
    const onAbort=()=>stop('CANCELLED');
    abortSignal?.addEventListener('abort',onAbort,{once:true});
    c.stdout.on('data',b=>{size+=b.length;if(size>4096){stop('RESULT');return;}stdout+=b.toString('utf8');});
    c.stderr.on('data',b=>{size+=b.length;if(size>4096)stop('RESULT');});
    c.stdin.on('error',()=>stop('DATABASE'));
    c.on('error',()=>{failed??='DATABASE';});
    c.once('close',(code,exitSignal)=>{
     clearTimeout(timer);abortSignal?.removeEventListener('abort',onAbort);
     // External reclaim after close (covers SIGKILL of sudo skipping supervise finally).
     try{stage.reclaimSync();}catch{failed??='CLOSE';}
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
  }finally{
   try{stage.reclaimSync();}catch(e){
    // Fail-closed: leftover stage must surface even if the query already settled.
    try{await proxy.close();}catch{}
    active--;
    throw e?.message==='STAGE_CLEANUP'||e?.message==='STAGE_PUBLISH_INVALID'||e?.message==='STAGE_SLOT_CLEANUP'
     ?deny('CLOSE'):e;
   }
   active--;
   await proxy.close();
  }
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
export {PROFILE};
