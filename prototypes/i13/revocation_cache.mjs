// Offline prototype. Not a production adapter. No fetch, credentials or network.
import {parseAttestationStatusDocument, assertCertificatesNotRevoked} from '../../supabase/functions/fid-proof/attestation_revocation.mjs';
import {parseStrictJson} from '../shared/strict_json.mjs';
const officialUrl='https://android.googleapis.com/attestation/status';
export const I13_PROTOTYPE=Object.freeze({mode:'FIXTURE_ONLY',liveFeedWired:false,productionAllowed:false,officialUrl});
const deny=()=>new Error('I13_REVOCATION_UNAVAILABLE');
export function createFixtureRevocationCache({simulateResponse, now=Date.now, maxAgeMs=60_000, timeoutMs=1000, maxBytes=1024*1024}={}) {
  if(typeof simulateResponse!=='function'||typeof now!=='function'||![maxAgeMs,timeoutMs,maxBytes].every(Number.isSafeInteger)||maxAgeMs<1||maxAgeMs>86400000||timeoutMs<1||timeoutMs>10000||maxBytes<1||maxBytes>4194304) throw deny();
  let cache=null, pending=null, lastClock=-Infinity;
  function clock(){const t=now();if(!Number.isSafeInteger(t)||t<0||t<lastClock){cache=null;throw deny();}lastClock=t;return t;}
  function current(){const t=clock();if(!cache||t>=cache.deadline){cache=null;throw deny();}return cache;}
  async function load(){
    cache=null; const start=clock(); const ctrl=new AbortController();let timer;
    try{
      const r=await Promise.race([Promise.resolve().then(()=>simulateResponse({url:officialUrl,redirect:'error',signal:ctrl.signal})),new Promise((_,reject)=>{timer=setTimeout(()=>{ctrl.abort();reject(deny());},timeoutMs);})]);
      const received=clock();
      if(ctrl.signal.aborted||received-start>=timeoutMs||r?.status!==200||r.url!==officialUrl||r.redirected!==false||typeof r.contentType!=='string'||!/^application\/json(?:\s*;\s*charset=utf-8)?$/i.test(r.contentType)||typeof r.body!=='string'||Buffer.byteLength(r.body,'utf8')>maxBytes)throw deny();
      // Reject ambiguous documents before passing the object to the existing I9 parser.
      const doc=parseStrictJson(r.body,{maxBytes});
      if(!doc||typeof doc!=='object'||Array.isArray(doc)||!Object.hasOwn(doc,'entries')||!doc.entries||typeof doc.entries!=='object'||Array.isArray(doc.entries))throw deny();
      const serials=new Set();
      for(const serial of Object.keys(doc.entries)){
        // Match I9 serial normalization; distinct strings must not alias the same certificate.
        const raw=serial.toLowerCase().replace(/^0x/,'');
        if(!/^[0-9a-f]+$/.test(raw))throw deny();
        const normalized=raw.replace(/^0+/,'')||'0';
        if(serials.has(normalized))throw deny();serials.add(normalized);
      }
      const parsed=parseAttestationStatusDocument(doc,{fetchedAt:start,now:received,maxAgeMs});
      if(!parsed.fresh||received>=start+maxAgeMs)throw deny();
      cache=Object.freeze({deadline:start+maxAgeMs,parsed});
    }catch{cache=null;throw deny();}finally{clearTimeout(timer);ctrl.abort();}
  }
  return Object.freeze({
    refresh(){if(!pending)pending=load().finally(()=>{pending=null;});return pending;},
    assertAllowed(certs){if(!Array.isArray(certs)||certs.length<1)throw deny();const c=current();assertCertificatesNotRevoked(certs,c.parsed);return true;},
    status(){try{const c=current();return Object.freeze({available:true,expiresAtMs:c.deadline,mode:'FIXTURE_ONLY'});}catch{return Object.freeze({available:false,mode:'FIXTURE_ONLY'});}}
  });
}
