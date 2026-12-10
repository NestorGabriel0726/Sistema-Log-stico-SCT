// Disposable signed X.509 fixture; never authenticates a real device or enables delivery.
import {createDisposableBridge} from './transport-bridge-node.mjs';
import {createRestrictedDiagnosticFixture,RESTRICTED_SQL as SQL} from './repo/tool/ci/r36f4_restricted_official_diagnostic.mjs';
import {transcript} from './repo/prototypes/i14/enrollment.mjs';
import {encodeKeyDescription} from './repo/supabase/functions/fid-proof/attestation_asn1.mjs';
import {createHash,generateKeyPairSync,createSign,X509Certificate} from 'node:crypto';
import {execFileSync} from 'node:child_process';
import {mkdtempSync,readFileSync,writeFileSync,rmSync,chmodSync} from 'node:fs';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {Buffer} from 'node:buffer';
const projectRef='abcdefghijklmnopqrst',issuer='https://'+projectRef+'.supabase.co/auth/v1';
const jwks=issuer+'/.well-known/jwks.json',crl='https://android.googleapis.com/attestation/status';
const packageName='com.sct.fixture',signerDigest=createHash('sha256').update('sct-fixture-signer').digest();
const check=v=>{if(v!==true)throw Error('POSITIVE_ASSERTION');};
const digest=x=>createHash('sha256').update(x).digest('hex');
const sign=(k,x)=>createSign('sha256').update(x).sign({key:k,dsaEncoding:'ieee-p1363'});
const flow=e=>e?.message==='I14_DIAGNOSTIC_DENIED';
let stage='INPUT',dir;
async function denied(fn){let e;try{await fn();}catch(x){e=x;}check(flow(e));}
async function main(){
 const chunks=[];let size=0;
 for await(const chunk of process.stdin){size+=chunk.length;check(size<=16384);chunks.push(chunk);}
 const f=JSON.parse(Buffer.concat(chunks).toString('utf8')),a=f.a;
 const c=createDisposableBridge({publisher:f.publisher,verifier:f.verifier,ca:f.ca});
 stage='ROOT';
 process.umask(0o077);
 dir=mkdtempSync(join(tmpdir(),'sct-f4-positive-'));chmodSync(dir,0o700);
 const openssl=(...args)=>execFileSync('openssl',args,{cwd:dir,env:{PATH:process.env.PATH,LC_ALL:'C'},stdio:['ignore','pipe','pipe'],timeout:10000,maxBuffer:65536});
 openssl('req','-x509','-newkey','ec','-pkeyopt','ec_paramgen_curve:P-256','-nodes','-keyout','root.key','-out','root.pem','-days','1','-subj','/CN=SCT Disposable F4 Attestation CA','-addext','basicConstraints=critical,CA:TRUE','-addext','keyUsage=critical,keyCertSign,cRLSign','-addext','subjectKeyIdentifier=hash');
 const rootPem=readFileSync(join(dir,'root.pem'),'utf8');
 const root=new X509Certificate(rootPem);check(root.verify(root.publicKey));
 stage='JWT';
 const pair=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),jwk={...pair.publicKey.export({format:'jwk'}),kid:'positive-fixture',alg:'ES256',use:'sig'};
 const enc=x=>Buffer.from(JSON.stringify(x)).toString('base64url'),t=Math.floor(Date.now()/1000);
 const signed=enc({alg:'ES256',kid:jwk.kid,typ:'JWT'})+'.'+enc({iss:issuer,aud:'authenticated',role:'authenticated',sub:a.accountId,session_id:a.sessionId,iat:t-1,exp:t+3600});
 const sig=sign(pair.privateKey,Buffer.from(signed));check(sig.length===64);
 const token='Bearer '+signed+'.'+sig.toString('base64url');
 const bodies=Object.freeze({[jwks]:JSON.stringify({keys:[jwk]}),[crl]:JSON.stringify({entries:{}})});
 let publications=0;
 const service=createRestrictedDiagnosticFixture({projectRef,environmentId:a.environmentId,trustAnchorPem:rootPem,expectedPackageName:packageName,expectedSigningCertDigest:signerDigest,
 publisherQuery:async(s,args)=>{if(s===SQL.publish){check(Object.hasOwn(bodies,args[1])&&args[3]===digest(bodies[args[1]]));publications++;}return c.publisherQuery(s,args);},
 verifierQuery:c.verifierQuery},async(url,options)=>{
  check(Object.hasOwn(bodies,url)&&options.credentials==='omit'&&options.redirect==='error');
  const res=new Response(bodies[url],{headers:{'content-type':'application/json','cache-control':'max-age=60',date:new Date().toUTCString()}});
  Object.defineProperties(res,{url:{value:url},redirected:{value:false}});return res;
 });
 stage='REFRESH';await service.refreshJwks();await service.refreshRevocation();check(publications===2);
 stage='RESERVE';const reserved=await service.reserve(token,a.environmentId,f.positiveInstallation);
 check(reserved.scope.accountId===a.accountId&&reserved.scope.environmentId===a.environmentId&&reserved.scope.sessionId===a.sessionId&&reserved.scope.installationId===f.positiveInstallation);
 stage='CERTIFICATE';
 // Generate the leaf key only after the server has committed the nonce reservation.
 const leaf=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),key=leaf.publicKey.export({format:'jwk'});
 const keyHex='04'+Buffer.from(key.x,'base64url').toString('hex')+Buffer.from(key.y,'base64url').toString('hex');
 writeFileSync(join(dir,'leaf.key'),leaf.privateKey.export({type:'pkcs8',format:'pem'}),{mode:0o600,flag:'wx'});
 openssl('req','-new','-key','leaf.key','-out','leaf.csr','-subj','/CN=SCT Disposable F4 Attestation Leaf');
 const ext=encodeKeyDescription({attestationChallenge:Buffer.from(reserved.nonce,'hex'),softwareEnforced:{purposes:[2],algorithm:3,keySize:256,digests:[4],ecCurve:1,origin:0,packageName,signatureDigest:signerDigest}});
 writeFileSync(join(dir,'leaf.ext'),'basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=clientAuth\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n1.3.6.1.4.1.11129.2.1.17=DER:'+ext.toString('hex').match(/../g).join(':')+'\n',{mode:0o600,flag:'wx'});
 openssl('x509','-req','-in','leaf.csr','-CA','root.pem','-CAkey','root.key','-set_serial','1','-days','1','-extfile','leaf.ext','-out','leaf.pem');
 const proof={nonce:reserved.nonce,keyHex,signatureHex:sign(leaf.privateKey,transcript(reserved.scope,reserved.nonce,keyHex)).toString('hex'),chainPem:[readFileSync(join(dir,'leaf.pem'),'utf8'),rootPem]};
 stage='COMPLETE';const result=await service.complete(token,a.environmentId,f.positiveInstallation,proof);
 check(result.status==='DIAGNOSTIC_VERIFIED'&&result.productionAcceptance===false&&result.operationalAuthorization===false&&Object.keys(result).length===3);
 stage='REPLAY';await denied(()=>service.complete(token,a.environmentId,f.positiveInstallation,proof));
 console.log('PASS: R3.6-F4 Node positive signed attestation and replay denial');
}
try{await main();}catch(e){
 const code=['POSITIVE_ASSERTION','I14_DIAGNOSTIC_DENIED','OFFICIAL_PREFLIGHT_DENIED','RESTRICTED_ENROLLMENT_DENIED'].includes(e?.message)?e.message:'OTHER';
 console.error('FAIL: R3.6-F4 Node positive '+stage+' '+code);process.exitCode=1;
}finally{if(dir)try{rmSync(dir,{recursive:true,force:true});}catch{console.error('FAIL: R3.6-F4 Node positive CLEANUP OTHER');process.exitCode=1;}}
