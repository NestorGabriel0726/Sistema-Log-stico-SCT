// Offline I15 prototype; no fetch, live issuer, credentials or deployment.
import {createSessionGate} from '../../supabase/functions/fid-proof/session_gate.mjs';
export const I15_PROTOTYPE=Object.freeze({mode:'FIXTURE_ONLY',liveJwksWired:false,productionAllowed:false,issuer:'https://fixture.invalid/auth/v1',url:'https://fixture.invalid/auth/v1/.well-known/jwks.json'});
const deny=()=>new Error('FID_GATEWAY_DENIED');
// Strict JSON: reject duplicate decoded member names at every object level.
function strictJson(s){
  let i=0; const ws=()=>{while(/[\x20\t\r\n]/.test(s[i]??''))i++;};
  function str(){const start=i++;while(i<s.length){const c=s[i++];if(c==='\\'){i++;continue;}if(c==='"')return JSON.parse(s.slice(start,i));}throw deny();}
  function value(depth=0){if(depth>16)throw deny();ws();const c=s[i];if(c==='"')return str();if(c==='{'||c==='['){const object=c==='{',end=object?'}':']',seen=new Set();i++;ws();if(s[i]===end){i++;return;}while(true){ws();if(object){if(s[i]!=='"')throw deny();const k=str();if(seen.has(k))throw deny();seen.add(k);ws();if(s[i++]!==':')throw deny();}value(depth+1);ws();const next=s[i++];if(next===end)return;if(next!==',')throw deny();}}const m=/^(?:true|false|null|-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?)/.exec(s.slice(i));if(!m)throw deny();i+=m[0].length;}
  value();ws();if(i!==s.length)throw deny();return JSON.parse(s);
}
export function createFixtureJwksCache({simulateResponse,checkLiveSession,now=Date.now,maxAgeMs=60000,timeoutMs=1000,maxBytes=32768}={}){
  if(typeof simulateResponse!=='function'||typeof checkLiveSession!=='function'||typeof now!=='function'||![maxAgeMs,timeoutMs,maxBytes].every(Number.isSafeInteger)||maxAgeMs<1||maxAgeMs>86400000||timeoutMs<1||timeoutMs>10000||maxBytes<1||maxBytes>262144)throw deny();
  let cache=null,pending=null,last=-1;
  function clock(){const t=now();if(!Number.isSafeInteger(t)||t<0||t<last){cache=null;throw deny();}last=t;return t;}
  function current(){const t=clock();if(!cache||t>=cache.deadline){cache=null;throw deny();}return cache;}
  async function load(){cache=null;const start=clock();const ctrl=new AbortController();let timer;
    try{
      const r=await Promise.race([Promise.resolve().then(()=>simulateResponse({url:I15_PROTOTYPE.url,redirect:'error',signal:ctrl.signal})),new Promise((_,reject)=>{timer=setTimeout(()=>{ctrl.abort();reject(deny());},timeoutMs);})]);
      if(ctrl.signal.aborted||clock()-start>=timeoutMs||r?.status!==200||r.url!==I15_PROTOTYPE.url||r.redirected!==false||typeof r.contentType!=='string'||!/^application\/json(?:\s*;\s*charset=utf-8)?$/i.test(r.contentType)||typeof r.body!=='string'||Buffer.byteLength(r.body,'utf8')>maxBytes)throw deny();
      const doc=strictJson(r.body);
      if(!doc||typeof doc!=='object'||Array.isArray(doc)||Object.keys(doc).length!==1||!Array.isArray(doc.keys)||doc.keys.length<1||doc.keys.length>16)throw deny();
      for(const k of doc.keys){if(!k||typeof k!=='object'||Array.isArray(k)||Object.keys(k).some(x=>!['kty','crv','alg','kid','use','x','y','key_ops','ext'].includes(x))||(k.key_ops!==undefined&&(!Array.isArray(k.key_ops)||k.key_ops.length!==1||k.key_ops[0]!=='verify'))||(k.ext!==undefined&&typeof k.ext!=='boolean'))throw deny();}
      const gate=await createSessionGate({issuer:I15_PROTOTYPE.issuer,jwks:doc.keys,checkLiveSession,now:clock});
      if(ctrl.signal.aborted||clock()-start>=timeoutMs||clock()>=start+maxAgeMs)throw deny();
      cache=Object.freeze({gate,deadline:start+maxAgeMs});
    }catch{cache=null;throw deny();}finally{clearTimeout(timer);ctrl.abort();}
  }
  return Object.freeze({
    refresh(){if(!pending)pending=load().finally(()=>{pending=null;});return pending;},
    async authenticate(token){try{const c=current();const identity=await c.gate.authenticate(token);if(current()!==c)throw deny();return identity;}catch{throw deny();}},
    status(){try{return Object.freeze({available:true,expiresAtMs:current().deadline,mode:'FIXTURE_ONLY'});}catch{return Object.freeze({available:false,mode:'FIXTURE_ONLY'});}}
  });
}
