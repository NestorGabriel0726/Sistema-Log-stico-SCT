// Host-netns Unix→TCP proxy for disposable Node children in empty netns.
// Private 0700 directory + 0600 socket under /var/tmp (survives netns /tmp cover).
// Per-operation stage publish/reclaim for bridge and harness after SIGKILL of sudo.
import {spawn,spawnSync} from 'node:child_process';
import {randomBytes} from 'node:crypto';
import {chmodSync,existsSync,mkdirSync,readFileSync,rmSync,unlinkSync,realpathSync,mkdtempSync,statSync,writeFileSync} from 'node:fs';
import {join,dirname} from 'node:path';
import {fileURLToPath} from 'node:url';
const isolateScript=join(dirname(fileURLToPath(import.meta.url)),'network-isolate-exec.py');
function relayBaseDir(){
 // Prefer /var/tmp so the live socket dir is not under the netns /tmp tmpfs cover.
 const preferred='/var/tmp';
 try{
  if(existsSync(preferred)){mkdirSync(preferred,{recursive:true});return preferred;}
 }catch{}
 return '/tmp';
}
function stagePathOk(path){
 return typeof path==='string'&&/^\/var\/tmp\/sct-f4-stage-[A-Za-z0-9_]+$/.test(path);
}
function expectedStageForOp(opId){
 return '/var/tmp/sct-f4-stage-'+opId;
}
function sweepDir(path){
 try{if(path&&existsSync(path))rmSync(path,{recursive:true,force:true});}catch{}
}
export function createHostPgProxy(){
 let dir='',child=null;
 try{
  dir=mkdtempSync(join(relayBaseDir(),'sct-f4-relay-'));
  chmodSync(dir,0o700);
  const st=statSync(dir);
  if((st.mode & 0o777)!==0o700)throw Error('HOST_PROXY_DIR_MODE');
  const sockPath=join(dir,'pg.sock');
  if(existsSync(sockPath))unlinkSync(sockPath);
  const env={PATH:process.env.PATH,LC_ALL:'C'};
  // Optional CI-only ready gate (see network-isolate-exec run_host_proxy).
  if(typeof process.env.SCT_F4_HOST_PROXY_READY_GATE==='string'&&process.env.SCT_F4_HOST_PROXY_READY_GATE){
   env.SCT_F4_HOST_PROXY_READY_GATE=process.env.SCT_F4_HOST_PROXY_READY_GATE;
  }
  child=spawn('python3',[isolateScript,'--host-proxy',sockPath],{
   env,stdio:['ignore','pipe','pipe']});
  let ready=false,failed=null;
  const closed=new Promise(resolve=>child.once('close',(code,signal)=>resolve({code,signal})));
  child.once('error',error=>{failed=error;});
  const readyPromise=new Promise((resolve,reject)=>{
   const timer=setTimeout(()=>reject(Error('HOST_PROXY_TIMEOUT')),5000);
   let buf='';
   child.stdout.on('data',chunk=>{
    buf+=chunk.toString('utf8');
    if(buf.includes('READY\n')){
     const sock=statSync(sockPath);
     if((sock.mode & 0o777)!==0o600){clearTimeout(timer);reject(Error('HOST_PROXY_SOCK_MODE'));return;}
     ready=true;clearTimeout(timer);resolve();
    }
   });
   child.stderr.on('data',()=>{});
   child.once('close',(code,signal)=>{
    clearTimeout(timer);
    if(!ready)reject(failed??Error('HOST_PROXY_EXIT_'+String(code??signal??'?')));
   });
  });
  return {
   sockPath,
   dirPath:dir,
   async ready(){await readyPromise;},
   async close(){
    try{child.kill('SIGTERM');}catch{}
    const killer=setTimeout(()=>{try{child.kill('SIGKILL');}catch{}},500);
    await closed;
    clearTimeout(killer);
    try{if(existsSync(sockPath))unlinkSync(sockPath);}catch{}
    try{rmSync(dir,{recursive:true,force:true});}catch{}
    if(existsSync(sockPath)||existsSync(dir))throw Error('HOST_PROXY_CLEANUP');
   }
  };
 }catch(e){
  // Partial acquisition must not leak relay dir or host-proxy child.
  try{if(child)child.kill('SIGKILL');}catch{}
  sweepDir(dir);
  throw e;
 }
}
/**
 * Per-operation exclusive stage identity for the real bridge/harness lifecycle.
 * Isolation limit: publish slots live under /var/tmp (shared host dir, outside
 * /tmp|/run|/var/run covers). Reclaim only removes the stage bound to THIS op id —
 * never a sweep of sibling operations. Deterministic stage path from opId allows
 * reclaim even when publish is interrupted before completion.
 */
export function createOperationStage(){
 let slot='';
 try{
  const opId=randomBytes(8).toString('hex');
  const expectedStage=expectedStageForOp(opId);
  slot=mkdtempSync(join(relayBaseDir(),'sct-f4-op-'));
  chmodSync(slot,0o700);
  const publishPath=join(slot,'stage.path');
  const opPath=join(slot,'op.id');
  writeFileSync(opPath,opId,{encoding:'utf8',mode:0o600});
  chmodSync(opPath,0o600);
  // Pre-create empty publish file so the operation identity exists even if init fails
  // before supervise writes the stage path.
  writeFileSync(publishPath,'',{encoding:'utf8',mode:0o600});
  chmodSync(publishPath,0o600);
  let done=false;
  function readPublished(){
   if(!existsSync(publishPath))return '';
   return readFileSync(publishPath,'utf8').replace(/\s+/g,'');
  }
  function reclaimSync(){
   if(done)return;
   const published=readPublished();
   // Prefer published path when present; otherwise reclaim deterministic op-bound path
   // (covers interruption after mkdir/bind but before publish rename).
   const stage=published||(existsSync(expectedStage)?expectedStage:'');
   if(stage){
    if(!stagePathOk(stage))throw Error('STAGE_PUBLISH_INVALID');
    if(stage!==expectedStage)throw Error('STAGE_OP_MISMATCH');
    // Idempotent: supervise finally may already have removed the stage on clean exit.
    if(existsSync(stage)){
     const r=spawnSync('sudo',['-n','python3',isolateScript,'--cleanup-stage',stage,'--op-id',opId],{
      encoding:'utf8',env:{PATH:process.env.PATH,LC_ALL:'C'}});
     if(r.status!==0||existsSync(stage))throw Error('STAGE_CLEANUP');
    }
   }
   try{rmSync(slot,{recursive:true,force:true});}catch{}
   if(existsSync(slot))throw Error('STAGE_SLOT_CLEANUP');
   done=true;
  }
  return {
   opId,
   expectedStage,
   publishPath,
   slotPath:slot,
   /** sudo argv assignments so env_reset cannot drop publish/op binding. */
   sudoAssigns:[
    'SCT_F4_STAGE_PUBLISH='+publishPath,
    'SCT_F4_STAGE_OP='+opId
   ],
   /** @deprecated use sudoAssigns — kept as first assign for older call sites */
   get sudoAssign(){return this.sudoAssigns[0];},
   readPublished,
   reclaimSync,
   async reclaim(){reclaimSync();}
  };
 }catch(e){
  sweepDir(slot);
  throw e;
 }
}
export function isolatePythonPath(){return realpathSync(isolateScript);}
export function unshareIsolateArgs(isolatePath,sockPath,innerArgs,stageAssigns){
 // sudo → isolate --supervise → unshare -n -m -p (signalable cancel path for the bridge).
 const assigns=Array.isArray(stageAssigns)?stageAssigns:(stageAssigns?[stageAssigns]:[]);
 return ['-n',...assigns,'python3',isolatePath,'--supervise','--pg-proxy-sock',sockPath,'--',...innerArgs];
}
export function unshareSelftestArgs(isolatePath,innerArgs,stageAssigns){
 const assigns=Array.isArray(stageAssigns)?stageAssigns:(stageAssigns?[stageAssigns]:[]);
 return ['-n',...assigns,'python3',isolatePath,'--supervise','--',...innerArgs];
}
