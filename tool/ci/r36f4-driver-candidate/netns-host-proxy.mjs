// Host-netns Unix→TCP proxy for disposable Node children in empty netns.
// Private 0700 directory + 0600 socket under /var/tmp (survives netns /tmp cover).
import {spawn} from 'node:child_process';
import {chmodSync,existsSync,mkdirSync,rmSync,unlinkSync,realpathSync,mkdtempSync,statSync} from 'node:fs';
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
export function isolatePythonPath(){return realpathSync(isolateScript);}
export function unshareIsolateArgs(isolatePath,sockPath,innerArgs){
 // sudo → isolate --supervise → unshare -n -m -p (signalable cancel path for the bridge).
 return ['-n','python3',isolatePath,'--supervise','--pg-proxy-sock',sockPath,'--',...innerArgs];
}
export function unshareSelftestArgs(isolatePath,innerArgs){
 return ['-n','python3',isolatePath,'--supervise','--',...innerArgs];
}
