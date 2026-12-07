// I14 isolated diagnostic orchestration. No listener, deployment, provider, or activation.
import {randomBytes,randomUUID,createHash,X509Certificate,verify} from 'node:crypto';
import {AttestationChallengeStore,verifyAndroidKeyAttestation} from '../../supabase/functions/fid-proof/attestation.mjs';
import {transcript} from '../../prototypes/i14/enrollment.mjs';
const denied=()=>new Error('I14_DIAGNOSTIC_DENIED');
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const noncePattern=/^[0-9a-f]{64}$/;
const keyPattern=/^04[0-9a-f]{128}$/;
const sigPattern=/^[0-9a-f]{128}$/;
export function createTransactionalDiagnostic({store,sources,trustAnchorPem,expectedPackageName,expectedSigningCertDigest}={}){
  // Dependencies are private trusted CI bootstrap inputs, not request arguments.
  if(!store||!['reserve','claim','finish'].every(k=>typeof store[k]==='function')||
     !sources||sources.mode!=='OFFICIAL_DIAGNOSTIC'||sources.productionAcceptance!==false||
     sources.operationalAuthorization!==false||typeof expectedPackageName!=='string')throw denied();
  const root=new X509Certificate(trustAnchorPem).toString(),digest=Buffer.from(expectedSigningCertDigest);
  if(digest.length!==32)throw denied();
  async function scope(token,environmentId,installationId){
    const id=await sources.authenticate(token);
    const s={accountId:id.userId,environmentId,sessionId:id.sessionId,installationId};
    if(!Object.values(s).every(v=>typeof v==='string'&&uuid.test(v)))throw denied();
    return Object.freeze(s);
  }
  function snapshot(proof){
    if(!proof||typeof proof.nonce!=='string'||!noncePattern.test(proof.nonce)||
       typeof proof.keyHex!=='string'||!keyPattern.test(proof.keyHex)||
       typeof proof.signatureHex!=='string'||!sigPattern.test(proof.signatureHex)||
       !Array.isArray(proof.chainPem)||proof.chainPem.length<2||proof.chainPem.length>8||
       !proof.chainPem.every(p=>typeof p==='string'&&p.length<=65536))throw denied();
    return Object.freeze({nonce:proof.nonce,keyHex:proof.keyHex,signatureHex:proof.signatureHex,chainPem:Object.freeze([...proof.chainPem])});
  }
  const same=(a,b)=>JSON.stringify(a)===JSON.stringify(b);
  return Object.freeze({mode:'TRANSACTIONAL_DIAGNOSTIC',productionAcceptance:false,operationalAuthorization:false,
    async reserve(token,environmentId,installationId){
      try{
        const s=await scope(token,environmentId,installationId),n=randomBytes(32).toString('hex');
        if(await store.reserve(s,n,60000)!=='t')throw denied();
        return Object.freeze({scope:s,nonce:n});
      }catch{throw denied();}
    },
    async complete(token,environmentId,installationId,proof){
      let s,p,attempt;
      try{
        p=snapshot(proof);s=await scope(token,environmentId,installationId);attempt=randomUUID();
        if(await store.claim(s,p.nonce,{hex:p.keyHex},attempt)!=='t')throw denied();
      }catch{throw denied();}
      let verified=false;
      try{
        const certs=p.chainPem.map(x=>new X509Certificate(x));
        sources.assertNotRevoked(certs);
        const challenge=Buffer.from(p.nonce,'hex'),pub=Buffer.from(p.keyHex,'hex');
        // The database has already consumed the one pre-key reservation by claim.
        // This single-attempt local store only adapts the unchanged I6 verifier.
        // It is not an independent source of enrollment authorization.
        const local=new AttestationChallengeStore();
        const binding={...s,publicKeyHex:p.keyHex};
        local.issue({challenge,binding,ttlMs:60000});
        const att=verifyAndroidKeyAttestation({mode:'experimental',chainPem:p.chainPem,
          expectedChallenge:challenge,expectedPublicKeyRaw:pub,expectedPackageName,
          expectedSigningCertDigest:digest,trustAnchorsPem:[root],challengeStore:local,binding});
        if(att.mode!=='experimental'||att.publicKeyHash!==createHash('sha256').update(pub).digest('hex'))throw denied();
        if(!verify('sha256',transcript(s,p.nonce,p.keyHex),{key:certs[0].publicKey,dsaEncoding:'ieee-p1363'},Buffer.from(p.signatureHex,'hex')))throw denied();
        if(!same(await scope(token,environmentId,installationId),s))throw denied();
        sources.assertNotRevoked(certs);
        verified=true;
      }catch{/* Persist rejection below, never a positive result. */}
      // Final SQL transaction independently checks the scope, expiry and fencing.
      // A lost DB response is ambiguous: do not automatically retry or reactivate.
      let result;
      try{result=await store.finish(s,{hex:p.keyHex},attempt,verified);}catch{throw denied();}
      if(!verified||result!=='DIAGNOSTIC_VERIFIED')throw denied();
      return Object.freeze({status:result,productionAcceptance:false,operationalAuthorization:false});
    }
  });
}
