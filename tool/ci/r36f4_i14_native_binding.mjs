// Native I14 diagnostic only: actual certificate signatures, nonce and key possession.
// Deliberately NOT a trust decision: the AVD root is not a production trust anchor.
import assert from 'node:assert/strict';
import {readFileSync,statSync} from 'node:fs';
import {X509Certificate,verify} from 'node:crypto';
import {extractExtensionValue} from '../../supabase/functions/fid-proof/attestation_x509.mjs';
import {transcript} from '../../prototypes/i14/enrollment.mjs';
import {parseStrictJson} from '../../prototypes/shared/strict_json.mjs';
import {pathToFileURL} from 'node:url';
const OID='1.3.6.1.4.1.11129.2.1.17';
const fixedScope=Object.freeze({accountId:'00000000-0000-4000-8000-000000000003',environmentId:'00000000-0000-4000-8000-000000000004',sessionId:'00000000-0000-4000-8000-000000000002'});
// Read only the signed challenge from the DER KeyDescription envelope.
// The separate I6 verifier evaluates all authorization and hardware fields.
function tlv(b,p,tag){
  assert.ok(p+2<=b.length&&b[p]===tag,'DER tag');
  let size=b[p+1],start=p+2;
  if(size>=128){
    const n=size&127;assert.ok(n>=1&&n<=3&&start+n<=b.length&&b[start]!==0,'DER length');
    size=0;for(let j=0;j<n;j++)size=size*256+b[start++];
    assert.ok(size>=128,'noncanonical length');
  }
  const end=start+size;assert.ok(end<=b.length,'truncated DER');
  return {body:b.subarray(start,end),end};
}
export function readSignedChallenge(raw){
  const b=Buffer.from(raw),outer=tlv(b,0,0x30);assert.equal(outer.end,b.length);
  let p=0;const fields=[];
  for(const tag of [2,10,2,10,4,4,0x30,0x30]){
    const t=tlv(outer.body,p,tag);fields.push(t.body);p=t.end;
  }
  assert.equal(p,outer.body.length);assert.equal(fields[4].length,32);
  return fields[4];
}
export function verifyNativeBinding(v,expectedNonce){
  assert.match(expectedNonce,/^[0-9a-f]{64}$/);
  assert.equal(v.productionAcceptance,false);assert.equal(v.operationalAuthorization,false);
  assert.equal(v.nonce,expectedNonce);
  assert.match(v.scope.installationId,/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/);
  assert.deepEqual(v.scope,{...fixedScope,installationId:v.scope.installationId});
  assert.match(v.keyHex,/^04[0-9a-f]{128}$/);assert.match(v.signatureHex,/^[0-9a-f]{128}$/);
  assert.ok(Array.isArray(v.chainDer)&&v.chainDer.length>=2&&v.chainDer.length<=8);
  const certs=v.chainDer.map(s=>{
    assert.ok(typeof s==='string'&&s.length<=21848&&/^[A-Za-z0-9+/]+={0,2}$/.test(s));
    const b=Buffer.from(s,'base64');assert.equal(b.toString('base64'),s);assert.ok(b.length<=16384);
    const c=new X509Certificate(b);assert.ok(c.raw.equals(b),'no trailing DER');return c;
  });
  assert.equal(new Set(certs.map(c=>c.fingerprint256)).size,certs.length);
  for(let j=0;j<certs.length-1;j++){
    assert.ok(certs[j].checkIssued(certs[j+1])&&certs[j].verify(certs[j+1].publicKey),'certificate link');
  }
  const ext=extractExtensionValue(certs[0].raw,OID);
  assert.ok(ext,'leaf attestation extension missing');
  for(const c of certs.slice(1))assert.equal(extractExtensionValue(c.raw,OID),null,'unexpected issuer attestation extension');
  assert.equal(readSignedChallenge(ext.value).toString('hex'),expectedNonce);
  const key=certs[0].publicKey,jwk=key.export({format:'jwk'});
  assert.equal(jwk.kty,'EC');assert.equal(jwk.crv,'P-256');
  assert.equal('04'+Buffer.from(jwk.x,'base64url').toString('hex')+Buffer.from(jwk.y,'base64url').toString('hex'),v.keyHex);
  assert.ok(verify('sha256',transcript(v.scope,expectedNonce,v.keyHex),{key,dsaEncoding:'ieee-p1363'},Buffer.from(v.signatureHex,'hex')));
  return Object.freeze({diagnosticVerified:true,productionAcceptance:false,operationalAuthorization:false});
}
if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href){
  const path=process.argv[2];assert.ok(statSync(path).size<=180000);
  const v=parseStrictJson(readFileSync(path,'utf8'),{maxBytes:180000});
  verifyNativeBinding(v,process.argv[3]);
  console.log('PASS: R3.6-F4 I14 native pending alias signed challenge and same-key possession (diagnostic only)');
}
