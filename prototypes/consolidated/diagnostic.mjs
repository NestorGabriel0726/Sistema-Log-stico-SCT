// Offline integration harness: no network, hosted services or production authority.
// The synthetic certificate extension is NOT Android Key Attestation.
import {createHash,X509Certificate} from 'node:crypto';
import {createFixtureJwksCache} from '../i15/jwks_cache.mjs';
import {createFixtureRevocationCache} from '../i13/revocation_cache.mjs';
import {createEnrollmentFixture} from '../i14/enrollment.mjs';
import {validateCertificateChain,extractExtensionValue} from '../../supabase/functions/fid-proof/attestation_x509.mjs';
export const FIXTURE_OID='1.3.6.1.4.1.55555.42.1';
const deny=()=>{throw new Error('SCT_DIAGNOSTIC_DENIED');};
const fp=c=>createHash('sha256').update(c.raw).digest('hex');
const rawKey=c=>{const j=c.publicKey.export({format:'jwk'});if(j.kty!=='EC'||j.crv!=='P-256')deny();return '04'+Buffer.from(j.x,'base64url').toString('hex')+Buffer.from(j.y,'base64url').toString('hex');};
export function createDiagnosticFixture({fixtureRootPem,simulateJwks,simulateRevocation,checkLiveSession,checkLiveScope,now=Date.now,jwksMaxAgeMs=60000,revocationMaxAgeMs=60000,ttlMs=300000}={}){
  if(typeof checkLiveSession!=='function'||typeof checkLiveScope!=='function')deny();
  const rootFp=fp(new X509Certificate(fixtureRootPem));
  const jwks=createFixtureJwksCache({simulateResponse:simulateJwks,checkLiveSession,now,maxAgeMs:jwksMaxAgeMs});
  const revocation=createFixtureRevocationCache({simulateResponse:simulateRevocation,now,maxAgeMs:revocationMaxAgeMs});
  function verifyChain(chainPem,nonce,keyHex){
    if(!Array.isArray(chainPem)||chainPem.length!==2)deny();
    const certs=validateCertificateChain(chainPem); // wall clock for disposable X.509 certificates
    if(fp(certs[1])!==rootFp||rawKey(certs[0])!==keyHex)deny();
    const ext=extractExtensionValue(certs[0].raw,FIXTURE_OID);
    if(!ext||!ext.value.equals(Buffer.from(nonce,'hex'))||extractExtensionValue(certs[1].raw,FIXTURE_OID))deny();
    revocation.assertAllowed(certs);
    return certs;
  }
  const enrollment=createEnrollmentFixture({now,ttlMs,checkLiveScope,verifyFixtureAttestation:async({nonce,keyHex,fixtureEvidence})=>{
    verifyChain(fixtureEvidence,nonce,keyHex);
    return {fixtureOnly:true,nonce,keyHex};
  }});
  async function authorized(token,scope){
    const id=await jwks.authenticate(token);
    if(id.userId!==scope.accountId||id.sessionId!==scope.sessionId||await checkLiveScope(scope)!==true)deny();
  }
  return Object.freeze({mode:'FIXTURE_ONLY',productionAcceptance:false,
    refreshJwks:()=>jwks.refresh(),refreshRevocation:()=>revocation.refresh(),
    async reserve(token,scope){try{const s=Object.freeze({...scope});await authorized(token,s);if(!revocation.status().available)deny();return await enrollment.reserve(s);}catch{deny();}},
    async complete(token,scope,proof){try{
      // Snapshot untrusted mutable input before async work.
      const s=Object.freeze({...scope});const p=Object.freeze({...proof,fixtureEvidence:Object.freeze([...proof.fixtureEvidence])});
      await authorized(token,s);
      return await enrollment.complete(s,p,{beforeCommit:async()=>{
        await authorized(token,s);verifyChain(p.fixtureEvidence,p.nonce,p.keyHex);return true;
      }});
    }catch{deny();}},
    revoke:scope=>enrollment.revoke(scope), // trusted test controller only
  });
}
