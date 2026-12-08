// Preflight-only official transport: no operational authorizations or hosted writes.
// Bootstrap configuration is trusted server input, NEVER HTTP request input.
import {createHash} from 'node:crypto';
import {performance} from 'node:perf_hooks';
import {parseStrictJson} from '../shared/strict_json.mjs';
import {parseAttestationStatusDocument,assertCertificatesNotRevoked} from '../../supabase/functions/fid-proof/attestation_revocation.mjs';
import {createSessionGate} from '../../supabase/functions/fid-proof/session_gate.mjs';
const CRL='https://android.googleapis.com/attestation/status';
const deny=()=>new Error('OFFICIAL_PREFLIGHT_DENIED');
function endpoint(projectRef){
  if(typeof projectRef!=='string'||! /^[a-z0-9]{20}$/.test(projectRef))throw deny();
  const issuer='https://'+projectRef+'.supabase.co/auth/v1';
  return {issuer,url:issuer+'/.well-known/jwks.json'};
}
function ttl(headers,receivedAt,maxAgeMs){
  const cc=headers.get('cache-control')??'';
  if(/(?:^|,)\s*(?:no-cache|no-store)(?:\s*[,=]|\s*$)/i.test(cc))throw deny();
  const ages=[...cc.matchAll(/(?:^|,)\s*(?:s-maxage|max-age)\s*=\s*(\d+)\s*(?=,|$)/gi)].map(m=>Number(m[1])*1000);
  if(!ages.length||ages.some(n=>!Number.isSafeInteger(n)||n<=0))throw deny();
  const ageHeader=headers.get('age');
  if(ageHeader!==null&&!/^\d+$/.test(ageHeader))throw deny();
  const age=Number(ageHeader??0)*1000;
  const date=Date.parse(headers.get('date')??'');
  if(!Number.isSafeInteger(age)||!Number.isFinite(date)||date>receivedAt+5000)throw deny();
  const remaining=Math.min(maxAgeMs,...ages)-Math.max(age,receivedAt-date,0);
  if(!Number.isSafeInteger(remaining)||remaining<=0)throw deny();
  return remaining;
}
// Even small or empty chunks consume processing resources. This is a hard
// preflight ceiling, independent of the byte and elapsed-time ceilings.
const MAX_RESPONSE_CHUNKS=8192;
function discard(target){try{Promise.resolve(target?.cancel()).catch(()=>{});}catch{}}
async function boundedJson({url,fetcher,now,timeoutMs,maxBytes,maxAgeMs}){
  const start=now(),started=performance.now(),ctrl=new AbortController();let timer,reader;
  const checkTime=()=>{if(ctrl.signal.aborted||performance.now()-started>=timeoutMs||now()-start>=timeoutMs)throw deny();};
  try{
    const work=(async()=>{
      const r=await fetcher(url,{method:'GET',redirect:'error',credentials:'omit',cache:'no-store',referrerPolicy:'no-referrer',headers:{accept:'application/json'},signal:ctrl.signal});
      // A fetch implementation may ignore AbortSignal and return after the
      // race has ended. Discard that body here; the outer finally already ran.
      if(ctrl.signal.aborted){discard(r?.body);throw deny();}
      // Take ownership before checking headers so rejected bodies are canceled.
      reader=r?.body?.getReader();if(!reader)throw deny();
      checkTime();
      if(r.status!==200||r.redirected!==false||r.url!==url||!/^application\/json(?:\s*;\s*charset=utf-8)?$/i.test(r.headers.get('content-type')??''))throw deny();
      const length=r.headers.get('content-length');
      if(length!==null&&(!/^\d+$/.test(length)||Number(length)>maxBytes))throw deny();
      let bytes=0,count=0;const documentHash=createHash('sha256');const decoder=new TextDecoder('utf-8',{fatal:true}),chunks=[];
      while(true){checkTime();const {value,done}=await reader.read();checkTime();if(done)break;
        if(++count>MAX_RESPONSE_CHUNKS||!(value instanceof Uint8Array))throw deny();bytes+=value.byteLength;if(bytes>maxBytes)throw deny();
        if(value.byteLength){documentHash.update(value);chunks.push(decoder.decode(value,{stream:true}));}}
      chunks.push(decoder.decode());
      checkTime();const received=now();
      const deadline=received+ttl(r.headers,received,maxAgeMs);
      const doc=parseStrictJson(chunks.join(''),{maxBytes});
      checkTime();
      return {doc,deadline,documentHash:documentHash.digest('hex')};
    })();
    return await Promise.race([work,new Promise((_,reject)=>{timer=setTimeout(()=>{ctrl.abort();reject(deny());},timeoutMs);})]);
  }catch{throw deny();}finally{clearTimeout(timer);ctrl.abort();discard(reader);}
}
function revocations(doc,t,maxAgeMs){
  if(!doc||!Object.hasOwn(doc,'entries')||!doc.entries||typeof doc.entries!=='object'||Array.isArray(doc.entries))throw deny();
  const seen=new Set();for(const serial of Object.keys(doc.entries)){
    // Official canonical lowercase hex; no aliases, prefixes or leading zeroes.
    if(!/^(?:0|[1-9a-f][0-9a-f]*)$/.test(serial)||seen.has(serial))throw deny();seen.add(serial);
  }
  return parseAttestationStatusDocument(doc,{fetchedAt:t,now:t,maxAgeMs});
}
async function gateFrom(doc,issuer,checkLiveSession,clock){
  if(!doc||Object.keys(doc).length!==1||!Array.isArray(doc.keys)||doc.keys.length<1||doc.keys.length>16)throw deny();
  for(const k of doc.keys){if(!k||typeof k!=='object'||Array.isArray(k)||Object.keys(k).some(x=>!['kty','crv','alg','kid','use','x','y','key_ops','ext'].includes(x))||(k.key_ops!==undefined&&(!Array.isArray(k.key_ops)||k.key_ops.length!==1||k.key_ops[0]!=='verify'))||(k.ext!==undefined&&typeof k.ext!=='boolean'))throw deny();}
  return createSessionGate({issuer,jwks:doc.keys,checkLiveSession,now:clock});
}
function build({projectRef,checkLiveSession,now=Date.now,timeoutMs=3000,maxAgeMs=60000,fence=null},fetcher){
  const {issuer,url}=endpoint(projectRef);
  if(typeof checkLiveSession!=='function'||typeof now!=='function'||!Number.isSafeInteger(timeoutMs)||timeoutMs<1||timeoutMs>10000||!Number.isSafeInteger(maxAgeMs)||maxAgeMs<1||maxAgeMs>3600000)throw deny();
  if(fence!==null&&(!fence||typeof fence.environmentId!=='string'||!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(fence.environmentId)||typeof fence.begin!=='function'||typeof fence.publish!=='function'))throw deny();
  const fenceEnvironment=fence===null?null:fence.environmentId;
  const revisionOk=r=>typeof r==='string'&&/^[1-9][0-9]{0,18}$/.test(r);
  let last=-1;const slots={crl:{current:null,pending:null},jwks:{current:null,pending:null}};
  function clock(){const t=now();if(!Number.isSafeInteger(t)||t<0||t<last){for(const s of Object.values(slots))s.current=null;throw deny();}last=t;return t;}
  function current(name){const s=slots[name],t=clock();if(!s.current||t>=s.current.deadline){s.current=null;throw deny();}return s.current;}
  function refresh(name){const s=slots[name];if(s.pending)return s.pending;s.current=null;
    s.pending=(async()=>{try{
      const revision=fence===null?null:await fence.begin(name);
      if(fence!==null&&!revisionOk(revision))throw deny();
      const {doc,deadline,documentHash}=await boundedJson({url:name==='crl'?CRL:url,fetcher,now:clock,timeoutMs,maxAgeMs,maxBytes:name==='crl'?4194304:32768});
      const t=clock();if(t>=deadline)throw deny();
      const value=name==='crl'?revocations(doc,t,deadline-t):await gateFrom(doc,issuer,checkLiveSession,clock);
      if(clock()>=deadline)throw deny();
      if(fence!==null&&await fence.publish(name,revision,deadline,documentHash)!==true)throw deny();
      if(clock()>=deadline)throw deny();
      s.current=Object.freeze({value,deadline,revision,documentHash});
    }catch{s.current=null;throw deny();}finally{s.pending=null;}})();return s.pending;
  }
  return Object.freeze({mode:'OFFICIAL_DIAGNOSTIC',productionAcceptance:false,operationalAuthorization:false,
    refreshRevocation:()=>refresh('crl'),refreshJwks:()=>refresh('jwks'),
    captureFence(){
      if(fence===null)throw deny();
      const c=current('crl'),j=current('jwks');
      if(!revisionOk(c.revision)||!revisionOk(j.revision))throw deny();
      return Object.freeze({environmentId:fenceEnvironment,crl:c.revision,jwks:j.revision,...(fence.bindDocumentHash===true?{crlHash:c.documentHash,jwksHash:j.documentHash}:{})});
    },
    assertNotRevoked(certs){if(!Array.isArray(certs)||!certs.length)throw deny();assertCertificatesNotRevoked(certs,current('crl').value);return true;},
    async authenticate(token){
      try{const slot=current('jwks');if(typeof token!=='string'||token.length>8192||!/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(token))throw deny();
        // Guard both JWT JSON segments against duplicate decoded members before the original verifier.
        for(const segment of token.slice(7).split('.').slice(0,2))parseStrictJson(new TextDecoder('utf-8',{fatal:true}).decode(Buffer.from(segment,'base64url')),{maxBytes:8192});
        const identity=await slot.value.authenticate(token);if(current('jwks')!==slot)throw deny();return identity;
      }catch{throw deny();}
    },
  });
}
// Explicit opt-in at trusted bootstrap; default fails before any network access.
// Global Fetch is used only here. No credential headers or caller-supplied URLs.
export function createOfficialPreflightSources({enabled=false,...options}={}){
  if(enabled!==true)throw deny();return build(options,globalThis.fetch.bind(globalThis));
}
// Offline deterministic tests only. Never an operational adapter.
export function createOfficialSourcesFixture(options,fetcher){if(typeof fetcher!=='function')throw deny();return build(options,fetcher);}
