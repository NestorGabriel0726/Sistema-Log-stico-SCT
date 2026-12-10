// Host-netns Unix→TCP proxy for disposable Node children in empty netns.
// Private 0700 directory + 0600 socket under /var/tmp (survives netns /tmp cover).
// Per-operation stage publish/reclaim for bridge and harness after SIGKILL of sudo.
import {spawn,spawnSync} from 'node:child_process';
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
export function createHostPgProxy(){
 const dir=mkdtempSync(join(relayBaseDir(),'sct-f4-relay-'));
 chmodSync(dir,0o700);
 const st=statSync(dir);
 if((st.mode & 0o777)!==0o700)throw Error('HOST_PROXY_DIR_MODE');
 const sockPath=join(dir,'pg.sock');
 if(existsSync(sockPath))unlinkSync(sockPath);
 const child=spawn('python3',[isolateScript,'--host-proxy',sockPath],{
  env:{PATH:process.env.PATH,LC_ALL:'C'},stdio:['ignore','pipe','pipe']});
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
}
/**
 * Per-operation exclusive stage identity for the real bridge/harness lifecycle.
 * Isolation limit: publish slots live under /var/tmp (shared host dir, outside
 * /tmp|/run|/var/run covers). Reclaim only removes the stage path published for
 * THIS slot — never a sweep of sibling operations.
 */
export function createOperationStage(){
 const slot=mkdtempSync(join(relayBaseDir(),'sct-f4-op-'));
 chmodSync(slot,0o700);
 const publishPath=join(slot,'stage.path');
 // Pre-create empty publish file so the operation identity exists even if init fails
 // before supervise writes the stage path.
 writeFileSync(publishPath,'',{encoding:'utf8',mode:0o600});
 chmodSync(publishPath,0o600);
 let done=false;
 function readPublished(){
  if(!existsSync(publishPath))return '';
  const raw=readFileSync(publishPath,'utf8').replace(/\s+/g,'');
  return raw;
 }
 function reclaimSync(){
  if(done)return;
  const stage=readPublished();
  if(stage){
   if(!stagePathOk(stage))throw Error('STAGE_PUBLISH_INVALID');
   // Privileged reclaim: kill holders of this stage only, then remove_stage_verified.
   const r=spawnSync('sudo',['-n','python3',isolateScript,'--cleanup-stage',stage],{
    encoding:'utf8',env:{PATH:process.env.PATH,LC_ALL:'C'}});
   if(r.status!==0||existsSync(stage))throw Error('STAGE_CLEANUP');
  }
  try{rmSync(slot,{recursive:true,force:true});}catch{}
  if(existsSync(slot))throw Error('STAGE_SLOT_CLEANUP');
  done=true;
 }
 return {
  publishPath,
  slotPath:slot,
  /** sudo argv assignment so env_reset cannot drop the publish path. */
  sudoAssign:'SCT_F4_STAGE_PUBLISH='+publishPath,
  readPublished,
  reclaimSync,
  async reclaim(){reclaimSync();}
 };
}
export function isolatePythonPath(){return realpathSync(isolateScript);}
export function unshareIsolateArgs(isolatePath,sockPath,innerArgs,stageAssign){
 // sudo → isolate --supervise → unshare -n -m -p (signalable cancel path for the bridge).
 const assigns=stageAssign?[stageAssign]:[];
 return ['-n',...assigns,'python3',isolatePath,'--supervise','--pg-proxy-sock',sockPath,'--',...innerArgs];
}
export function unshareSelftestArgs(isolatePath,innerArgs,stageAssign){
 const assigns=stageAssign?[stageAssign]:[];
 return ['-n',...assigns,'python3',isolatePath,'--supervise','--',...innerArgs];
}
