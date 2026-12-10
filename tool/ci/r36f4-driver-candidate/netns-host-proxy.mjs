// Host-netns Unix→TCP proxy for disposable Node children in empty netns.
// Keeps PROFILE host/port immutable while preserving off-host ENETUNREACH.
import {spawn} from 'node:child_process';
import {existsSync,unlinkSync,realpathSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,dirname} from 'node:path';
import {randomBytes} from 'node:crypto';
import {fileURLToPath} from 'node:url';
const isolateScript=join(dirname(fileURLToPath(import.meta.url)),'network-isolate-exec.py');
export function createHostPgProxy(){
 const sockPath=join(tmpdir(),'sct-f4-pg-'+randomBytes(8).toString('hex')+'.sock');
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
   if(buf.includes('READY\n')){ready=true;clearTimeout(timer);resolve();}
  });
  child.stderr.on('data',()=>{});
  child.once('close',(code,signal)=>{
   clearTimeout(timer);
   if(!ready)reject(failed??Error('HOST_PROXY_EXIT_'+String(code??signal??'?')));
  });
 });
 return {
  sockPath,
  async ready(){await readyPromise;},
  async close(){
   try{child.kill('SIGKILL');}catch{}
   await closed;
   try{if(existsSync(sockPath))unlinkSync(sockPath);}catch{}
  }
 };
}
export function isolatePythonPath(){return realpathSync(isolateScript);}
