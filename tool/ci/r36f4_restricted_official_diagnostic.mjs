// Private diagnostic composition only. No HTTP listener, runtime credentials, or activation.
// Separate trusted parameterized executors, never supplied by request input.
import {createHash} from 'node:crypto';
import {createOfficialPreflightSources,createOfficialSourcesFixture} from '../../prototypes/official/sources.mjs';
import {createTransactionalDiagnostic} from './r36f4_i14_transactional_diagnostic.mjs';
const deny=()=>Error('RESTRICTED_ENROLLMENT_DENIED');
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(v);
const hex=(v,n)=>typeof v==='string'&&v.length===n&&/^[0-9a-f]+$/.test(v);
const revision=v=>typeof v==='string'&&/^[1-9][0-9]{0,18}$/.test(v)&&BigInt(v)<=9223372036854775807n;
const crl='https://android.googleapis.com/attestation/status';
const prefix='SELECT sct_enrollment_gateway_private.';
export const RESTRICTED_SQL=Object.freeze({
 session:prefix+'check_session($1::uuid,$2::uuid,$3::uuid)',
 begin:prefix+'begin_refresh($1::text,$2::text)',
 publish:prefix+'publish_refresh($1::text,$2::text,$3::bigint,$4::text,$5::timestamptz)',
 reserve:prefix+'reserve($1::uuid,$2::uuid,$3::uuid,$4::uuid,$5::text,$6::integer)',
 claim:prefix+'claim($1::uuid,$2::uuid,$3::uuid,$4::uuid,$5::text,$6::text,$7::uuid)',
 finish:prefix+'finish($1::uuid,$2::uuid,$3::uuid,$4::uuid,$5::uuid,$6::text,$7::boolean,$8::bigint,$9::text,$10::bigint,$11::text,$12::bigint)'
});
const SQL=RESTRICTED_SQL;
function build({projectRef,environmentId,publisherQuery,verifierQuery,checkLiveSession,trustAnchorPem,expectedPackageName,expectedSigningCertDigest,now=Date.now,timeoutMs=3000,maxAgeMs=60000},sourceFactory){
 if(!uuid(environmentId)||typeof projectRef!=='string'||!/^[a-z0-9]{20}$/.test(projectRef)||typeof publisherQuery!=='function'||typeof verifierQuery!=='function'||publisherQuery===verifierQuery||checkLiveSession!==undefined||!Number.isSafeInteger(timeoutMs)||timeoutMs<1||timeoutMs>10000)throw deny();
 const jwks='https://'+projectRef+'.supabase.co/auth/v1/.well-known/jwks.json';
 const url=k=>{if(k==='crl')return crl;if(k==='jwks')return jwks;throw deny();};
 const fence=Object.freeze({environmentId,bindDocumentHash:true,
  async begin(k){const r=await publisherQuery(SQL.begin,[k,url(k)]);if(!revision(r))throw deny();return r;},
  async publish(k,r,deadline,h){
   if(!revision(r)||!hex(h,64)||!Number.isSafeInteger(deadline)||deadline<=0)throw deny();
   return await publisherQuery(SQL.publish,[k,url(k),r,h,new Date(deadline).toISOString()])==='t';
  }
 });
 // Only the session gate calls this after signature, issuer and temporal checks.
 // No caller-supplied live-session callback or owner connection is accepted.
 const live=async id=>{
  if(!uuid(id?.userId)||!uuid(id?.sessionId))return false;
  let timer;
  try{
   const identity=Object.freeze({accountId:id.userId,sessionId:id.sessionId});
   const args=Object.freeze([id.userId,environmentId,id.sessionId]);
   const result=await Promise.race([
    Promise.resolve().then(()=>verifierQuery(SQL.session,args,identity)),
    new Promise((_,reject)=>{timer=setTimeout(()=>reject(deny()),timeoutMs);})
   ]);
   return result==='t';
  }catch{return false;}finally{clearTimeout(timer);}
 };
 const sources=sourceFactory({projectRef,fence,checkLiveSession:live,now,timeoutMs,maxAgeMs});
 const ids=s=>{
  if(!s||s.environmentId!==environmentId||![s.accountId,s.environmentId,s.sessionId,s.installationId].every(uuid))throw deny();
  return [s.accountId,s.environmentId,s.sessionId,s.installationId];
 };
 const digest=n=>{if(!hex(n,64))throw deny();return createHash('sha256').update(Buffer.from(n,'hex')).digest('hex');};
 const query=(statement,args,s)=>verifierQuery(statement,Object.freeze(args),Object.freeze({accountId:s.accountId,sessionId:s.sessionId}));
 const store=Object.freeze({
  reserveFenced(s,n,ttl){if(!Number.isSafeInteger(ttl)||ttl<1||ttl>300000)throw deny();return query(SQL.reserve,[...ids(s),digest(n),ttl],s);},
  claim(s,n,k,a){if(!uuid(a)||!hex(k?.hex,130)||!k.hex.startsWith('04'))throw deny();return query(SQL.claim,[...ids(s),digest(n),k.hex,a],s);},
  finishFenced(s,k,a,verified,stamp,exp){
   if(!uuid(a)||!hex(k?.hex,130)||!k.hex.startsWith('04'))throw deny();
   const valid=verified===true&&stamp?.environmentId===environmentId&&revision(stamp.crl)&&revision(stamp.jwks)&&hex(stamp.crlHash,64)&&hex(stamp.jwksHash,64)&&Number.isSafeInteger(exp)&&exp>0;
   // Missing evidence becomes durable rejection. Never retry an ambiguous commit.
   return query(SQL.finish,[...ids(s),a,k.hex,valid,valid?stamp.crl:null,valid?stamp.crlHash:null,valid?stamp.jwks:null,valid?stamp.jwksHash:null,valid?exp:null],s);
  }
 });
 const flow=createTransactionalDiagnostic({store,sources,trustAnchorPem,expectedPackageName,expectedSigningCertDigest});
 return Object.freeze({mode:'RESTRICTED_DIAGNOSTIC',productionAcceptance:false,operationalAuthorization:false,refreshRevocation:sources.refreshRevocation,refreshJwks:sources.refreshJwks,reserve:flow.reserve,complete:flow.complete});
}
export function createRestrictedOfficialDiagnostic({enabled=false,...config}={}){
 if(enabled!==true)throw deny();
 return build(config,o=>createOfficialPreflightSources({enabled:true,...o}));
}
export function createRestrictedDiagnosticFixture(config,fetcher){
 if(typeof fetcher!=='function')throw deny();
 return build(config,o=>createOfficialSourcesFixture(o,fetcher));
}
