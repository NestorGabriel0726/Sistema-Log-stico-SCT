// Local-only I14 contract model. Not a DB, Android adapter, or production verifier.
import {randomBytes,createHash,createPublicKey,verify,ECDH} from 'node:crypto';
const fail=()=>{throw new Error('I14_ENROLLMENT_DENIED')};
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const hash=v=>createHash('sha256').update(v).digest('hex');
function identity(s){
  if(!s||!['accountId','environmentId','sessionId','installationId'].every(k=>typeof s[k]==='string'&&uuid.test(s[k]))) fail();
  return Object.freeze({accountId:s.accountId,environmentId:s.environmentId,sessionId:s.sessionId,installationId:s.installationId});
}
const same=(a,b)=>JSON.stringify(a)===JSON.stringify(b);
const slot=s=>JSON.stringify([s.accountId,s.environmentId,s.installationId]);
function publicKey(hex){
  if(typeof hex!=='string'||!/^04[0-9a-f]{128}$/.test(hex))fail();
  const raw=Buffer.from(hex,'hex');
  try{ECDH.convertKey(raw,'prime256v1',undefined,undefined,'uncompressed');return createPublicKey({key:{kty:'EC',crv:'P-256',x:raw.subarray(1,33).toString('base64url'),y:raw.subarray(33).toString('base64url')},format:'jwk'});}catch{fail();}
}
export function transcript(scope,nonce,keyHex){
  return Buffer.from(JSON.stringify(['SCT-I14-ENROLLMENT-FIXTURE-V1',identity(scope),nonce,keyHex]));
}
export function createEnrollmentFixture({verifyFixtureAttestation,checkLiveScope,now=Date.now,ttlMs=300000}={}){
  if(typeof verifyFixtureAttestation!=='function'||typeof checkLiveScope!=='function'||!Number.isSafeInteger(ttlMs)||ttlMs<1||ttlMs>300000)fail();
  const rows=new Map();let lastTime=-Infinity;
  function time(){const t=now();if(!Number.isSafeInteger(t)||t<lastTime)fail();lastTime=t;return t;}
  function current(s,nonce){const row=rows.get(slot(s));if(!row||!same(row.scope,s)||row.nonce!==nonce||time()>=row.expiresAt)fail();return row;}
  async function live(s){try{if(await checkLiveScope(s)!==true)fail();}catch{fail();}}
  return Object.freeze({
    mode:'FIXTURE_ONLY',productionAcceptance:false,persistence:'single-process-memory',
    async reserve(scope){const s=identity(scope);await live(s);const t=time();if(rows.has(slot(s)))fail();const row={scope:s,nonce:randomBytes(32).toString('hex'),expiresAt:t+ttlMs,state:'RESERVED',keyHex:null};rows.set(slot(s),row);return Object.freeze({nonce:row.nonce,expiresAt:row.expiresAt});},
    async complete(scope,{nonce,keyHex,signatureHex,fixtureEvidence}={}, {beforeCommit}={}){
      const s=identity(scope);if(typeof nonce!=='string'||!/^\w{64}$/.test(nonce)||!/^([0-9a-f]{64})$/.test(nonce))fail();
      await live(s);const row=current(s,nonce);if(row.state!=='RESERVED')fail();
      // Synchronous compare-and-set, local model only. Burn reservation on failed proof.
      row.state='VERIFYING';
      try{
        const key=publicKey(keyHex);row.keyHex=keyHex;
        if(typeof signatureHex!=='string'||!/^([0-9a-f]{128})$/.test(signatureHex)||!verify('sha256',transcript(s,nonce,keyHex),{key,dsaEncoding:'ieee-p1363'},Buffer.from(signatureHex,'hex')))fail();
        const result=await verifyFixtureAttestation({scope:s,nonce,keyHex,fixtureEvidence});
        if(!result||result.fixtureOnly!==true||result.nonce!==nonce||result.keyHex!==keyHex)fail();
        await live(s);
        // Trusted fixture orchestration hook; never a client-supplied callback.
        if(beforeCommit!==undefined){if(typeof beforeCommit!=='function'||await beforeCommit(s)!==true)fail();}
        if(current(s,nonce)!==row||row.state!=='VERIFYING')fail();
        row.state='DIAGNOSTIC_VERIFIED';
        return Object.freeze({status:'DIAGNOSTIC_VERIFIED',publicKeyHash:hash(Buffer.from(keyHex,'hex')),productionAcceptance:false,operationalAuthorization:false});
      }catch{if(row.state==='VERIFYING')row.state='REJECTED';fail();}
    },
    // Trusted fixture controller only; not a client API. Session-specific reservation.
    revoke(scope){const s=identity(scope);const row=rows.get(slot(s));if(!row||!same(row.scope,s))fail();row.state='REVOKED';},
  });
}
