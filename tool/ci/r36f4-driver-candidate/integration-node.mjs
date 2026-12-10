// Offline composition fixture only. No external fetch, listener or operational authorization.
import {createDisposableBridge} from './transport-bridge-node.mjs';
import {createRestrictedDiagnosticFixture,RESTRICTED_SQL as SQL} from './repo/tool/ci/r36f4_restricted_official_diagnostic.mjs';
import {createHash,generateKeyPairSync,createSign,X509Certificate} from 'node:crypto';
import {Buffer} from 'node:buffer';
const projectRef='abcdefghijklmnopqrst',issuer='https://'+projectRef+'.supabase.co/auth/v1';
const jwks=issuer+'/.well-known/jwks.json',crl='https://android.googleapis.com/attestation/status';
const check=v=>{if(v!==true)throw Error('INTEGRATION_ASSERTION');};
let stage=0,substep='INPUT';
async function denied(fn,predicate){let error;try{await fn();}catch(e){error=e;}check(!!error&&predicate(error));}
const pg=code=>e=>e?.message==='RESTRICTED_PG_DENIED'&&e.code===code;
const flow=e=>e?.message==='I14_DIAGNOSTIC_DENIED';
async function input(){
 const chunks=[];let size=0;
 for await(const b of process.stdin){size+=b.length;check(size<=16384);chunks.push(b);}
 return JSON.parse(Buffer.concat(chunks).toString('utf8'));
}
async function main(){
 const f=await input();
 substep='CRYPTO_RUNTIME';const root=new X509Certificate(f.ca);
 check(root.toString().includes('BEGIN CERTIFICATE')&&root.raw.length>0&&root.verify(root.publicKey));
 const c=createDisposableBridge({publisher:f.publisher,verifier:f.verifier,ca:f.ca});
 const a=f.a,b=f.b,id={accountId:a.accountId,sessionId:a.sessionId},args=[a.accountId,a.environmentId,a.sessionId];
 const mark=n=>console.log('PASS: R3.6-F4 Node integration case '+n);
 stage=1;substep='ALLOWLIST';
 await denied(()=>c.publisherQuery('SELECT 1',[]),pg('QUERY'));
 await denied(()=>c.publisherQuery(SQL.session,args),pg('QUERY'));
 await denied(()=>c.verifierQuery(SQL.begin,['crl',crl],id),pg('QUERY'));
 await denied(()=>c.verifierQuery(SQL.session,args,{accountId:b.accountId,sessionId:b.sessionId}),pg('IDENTITY'));
 check(await c.verifierQuery(SQL.session,args,id)==='t');mark(1);
 stage=2;substep='JWT_KEY';
 const pair=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),jwk={...pair.publicKey.export({format:'jwk'}),kid:'fixture',alg:'ES256',use:'sig'};
 const enc=x=>Buffer.from(JSON.stringify(x)).toString('base64url');
 const t=Math.floor(Date.now()/1000),header=enc({alg:'ES256',kid:'fixture',typ:'JWT'}),payload=enc({iss:issuer,aud:'authenticated',role:'authenticated',sub:a.accountId,session_id:a.sessionId,iat:t-1,exp:t+3600});
 const signed=header+'.'+payload,signature=createSign('sha256').update(Buffer.from(signed)).sign({key:pair.privateKey,dsaEncoding:'ieee-p1363'});
 check(signature.length===64);
 const token='Bearer '+signed+'.'+signature.toString('base64url');
 let invalid=false,calls=0;substep='COMPOSITION';
 const service=createRestrictedDiagnosticFixture({projectRef,environmentId:a.environmentId,trustAnchorPem:f.ca,
 expectedPackageName:'com.sct.fixture',expectedSigningCertDigest:createHash('sha256').update('sct-fixture-signer').digest(),
 publisherQuery:c.publisherQuery,verifierQuery:async(...q)=>{if(q[0]===SQL.session)calls++;return c.verifierQuery(...q);}},async(url,options)=>{
  check([jwks,crl].includes(url)&&options.credentials==='omit'&&options.redirect==='error');
  const body=invalid?'{"keys": [':JSON.stringify(url===jwks?{keys:[jwk]}:{entries:{}});
  const res=new Response(body,{headers:{'content-type':'application/json','cache-control':'max-age=60',date:new Date().toUTCString()}});
  Object.defineProperties(res,{url:{value:url},redirected:{value:false}});return res;
 });
 check(service.productionAcceptance===false&&service.operationalAuthorization===false);
 substep='JWKS_REFRESH';await service.refreshJwks();substep='CRL_REFRESH';await service.refreshRevocation();
 substep='TOKEN_NEGATIVES';const tampered=signature.slice();tampered[0]^=1;
 await denied(()=>service.reserve('Bearer '+signed+'.'+tampered.toString('base64url'),a.environmentId,f.installation),flow);check(calls===0);
 await denied(()=>service.reserve(token,b.environmentId,f.installation),flow);
 substep='RESERVATION';const reservation=await service.reserve(token,a.environmentId,f.installation);
 check(reservation.scope.accountId===a.accountId&&reservation.scope.sessionId===a.sessionId&&reservation.scope.installationId===f.installation&&/^[0-9a-f]{64}$/.test(reservation.nonce));
 await denied(()=>service.reserve(token,a.environmentId,f.installation),flow);mark(2);
 stage=3;substep='INVALID_PROOF';
 // Structurally valid proof with intentionally invalid signature and chain.
 const key=pair.publicKey.export({format:'jwk'}),keyHex='04'+Buffer.from(key.x,'base64url').toString('hex')+Buffer.from(key.y,'base64url').toString('hex');
 const proof={nonce:reservation.nonce,keyHex,signatureHex:'00'.repeat(64),chainPem:[f.ca,f.ca]};
 await denied(()=>service.complete(token,a.environmentId,f.installation,proof),flow);
 await denied(()=>service.complete(token,a.environmentId,f.installation,proof),flow);mark(3);
 stage=4;substep='SOURCE_INVALIDATION';invalid=true;
 await denied(()=>service.refreshJwks(),e=>e?.message==='OFFICIAL_PREFLIGHT_DENIED');
 await denied(()=>service.reserve(token,a.environmentId,f.blockedInstallation),flow);mark(4);
}
try{await main();}catch(e){
 const code=['42501','28P01','28000','57014','55P03','QUERY','IDENTITY','RESULT','TIMEOUT','DATABASE','CLOSE'].includes(e?.code)?e.code:['INTEGRATION_ASSERTION','OFFICIAL_PREFLIGHT_DENIED','I14_DIAGNOSTIC_DENIED','RESTRICTED_ENROLLMENT_DENIED'].includes(e?.message)?e.message:'OTHER';
 console.error('FAIL: R3.6-F4 Node integration case '+stage+' '+substep+'_'+code);process.exitCode=1;
}
