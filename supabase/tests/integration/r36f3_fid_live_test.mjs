import { createProofFixture, digest, fidHash, hex, transcript, unhex } from '../../functions/fid-proof/contract.mjs';
import { createFixtureRepository } from '../../functions/fid-proof/repository.mjs';
import { fakeKms } from './r36f3_fake_kms.mjs';
const U='e36f3000-0000-4000-8000-000000000001', V='e36f3000-0000-4000-8000-000000000002';
const E='e36f3000-0000-4000-8000-000000000003', F='e36f3000-0000-4000-8000-000000000004';
const S='e36f3000-0000-4000-8000-000000000005', T='e36f3000-0000-4000-8000-000000000006', S2='e36f3000-0000-4000-8000-000000000007';
const I='e36f3000-0000-4000-8000-000000000008', J='e36f3000-0000-4000-8000-000000000009';
const project='sct-fixture-only', app='com.sct.fixture';
const fid=n=>'c'+String(n).padStart(21,'0'), ipA='a'.repeat(64), ipB='b'.repeat(64);
const enc=new TextEncoder(), dec=new TextDecoder();
function ok(value,label){if(!value)throw new Error(label);}
function eq(a,b,label){ok(a===b,label);}
async function denied(fn,label){try{await fn();}catch{return;}throw new Error(label);}
function lit(value){
  if(value===null)return 'NULL';
  if(typeof value==='boolean')return value?'true':'false';
  if(Number.isSafeInteger(value))return String(value);
  const text=typeof value==='string'?value:JSON.stringify(value);
  if(typeof text!=='string'||text.length>20000)throw new Error('INVALID_FIXTURE_PARAM');
  return "pg_catalog.convert_from(pg_catalog.decode('"+hex(enc.encode(text))+"','hex'),'UTF8')";
}
function quote(s){if(typeof s!=='string'||s.includes("'"))throw new Error('INVALID_FIXTURE_LITERAL');return "'"+s+"'";}
function claims(user,session,role){
  return 'SET LOCAL ROLE '+role+"; SET LOCAL request.jwt.claim.sub="+quote(user)+"; SET LOCAL request.jwt.claims="+quote(JSON.stringify({sub:user,role:'authenticated',session_id:session}))+"; ";
}
async function query(sql,prefix='',expectDenied=false){
  // Hard-coded disposable DB. Never read external DSNs or real secrets.
  const r=await new Deno.Command('psql',{args:['-X','-q','-t','-A','-v','ON_ERROR_STOP=1','-v','VERBOSITY=verbose','-h','127.0.0.1','-p','54322','-U','postgres','-d','postgres','-c',"BEGIN; SET LOCAL statement_timeout='5s'; "+prefix+sql+'; COMMIT;'],env:{PGPASSWORD:'postgres',PGCONNECT_TIMEOUT:'3'},stdout:'piped',stderr:'piped',signal:AbortSignal.timeout(12000)}).output();
  if(expectDenied){ok(!r.success&&dec.decode(r.stderr).includes('42501'),'expected SQL ACL denial');return '';}
  if(!r.success)throw new Error('DISPOSABLE_SQL_OPERATION_FAILED');
  return dec.decode(r.stdout).trim();
}
function repo(user,session){
  return createFixtureRepository(async(sql,args)=>JSON.parse(await query(sql.replace(/\$(\d+)/g,(_,i)=>lit(args[Number(i)-1])),claims(user,session,'sct_fid_proof_fixture'))));
}
const owner=sql=>query(sql);
async function context(user,session,env,g=0,r=0){
  return JSON.parse(await query("SELECT public.select_secure_notification_device_context("+quote(env)+","+g+","+r+")",claims(user,session,'authenticated')));
}
async function keyPair(){
  const k=await crypto.subtle.generateKey({name:'ECDSA',namedCurve:'P-256'},true,['sign','verify']);
  return {privateKey:k.privateKey,publicKey:hex(await crypto.subtle.exportKey('raw',k.publicKey))};
}
async function signature(k,s,id,f,n){return hex(await crypto.subtle.sign({name:'ECDSA',hash:'SHA-256'},k.privateKey,transcript(s,id,await fidHash(s,f),n)));}
async function allow(u,e,i,k){
  await owner("INSERT INTO sct_fid_private.allowlist(user_id,congregation_id,project,app,installation_id,key_hash,enabled) VALUES ("+[u,e,project,app,i,await digest(unhex(k.publicKey,65))].map(quote).join(',')+",true)");
}
async function expire(id){await owner("UPDATE sct_fid_private.challenges SET created_at=clock_timestamp()-interval '10 minutes',expires_at=clock_timestamp()-interval '1 second' WHERE id="+quote(id));}
async function rowCount(table){if(!['scopes','challenges','proofs','attempts','real_destinations'].includes(table))throw new Error('INVALID_FIXTURE_TABLE');return Number(await owner('SELECT count(*) FROM sct_fid_private.'+table));}
Deno.test('R3.6-F3 private PostgreSQL contracts, fake KMS and loopback proof',async()=>{
  const a=await keyPair(), b=await keyPair();
  await owner("INSERT INTO auth.users(id,email) VALUES ("+quote(U)+",'f3-a@example.test'),("+quote(V)+",'f3-b@example.test'); INSERT INTO public.profiles(id,email,full_name) SELECT id,email,email FROM auth.users WHERE id IN ("+quote(U)+","+quote(V)+") ON CONFLICT(id) DO NOTHING; INSERT INTO public.congregations(id,name,city,state) VALUES ("+quote(E)+",'F3 fixture A','Salvador','BA'),("+quote(F)+",'F3 fixture B','Salvador','BA'); INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES ("+quote(E)+","+quote(U)+",'ADMIN','ACTIVE'),("+quote(F)+","+quote(V)+",'ADMIN','ACTIVE'),("+quote(F)+","+quote(U)+",'ADMIN','ACTIVE'); INSERT INTO auth.sessions(id,user_id,created_at,updated_at) VALUES ("+quote(S)+","+quote(U)+",now(),now()),("+quote(T)+","+quote(V)+",now(),now()),("+quote(S2)+","+quote(U)+",now(),now())");
  await context(U,S,E);await context(V,T,F);await context(U,S2,E);
  await allow(U,E,I,a);await allow(V,F,J,b);
  const ka=fakeKms();await ka.add('fixture-kek-v1');
  const received=new Map();let calls=0,invalid=false;
  const server=Deno.serve({hostname:'127.0.0.1',port:0,onListen:()=>{}},async req=>{
    try{
      const body=await req.json();
      if(req.method!=='POST'||new URL(req.url).pathname!=='/proof'||req.headers.has('authorization')
      ||Object.keys(body).sort().join(',')!=='app,challengeId,fid,nonce,project'
      ||body.project!==project||body.app!==app||!/^c[0-9]{21}$/.test(body.fid)
      ||!/^[-0-9a-f]{36}$/.test(body.challengeId)||!(/^[0-9a-f]{64}$/.test(body.nonce)))throw new Error('invalid');
      calls++;received.set(body.challengeId,{fid:body.fid,nonce:body.nonce});return new Response(null,{status:204});
    }catch{invalid=true;return new Response(null,{status:400});}
  });
  const provider={kind:'FIXTURE_ONLY',async deliver(payload){
    const r=await fetch('http://127.0.0.1:'+server.addr.port+'/proof',{method:'POST',redirect:'error',headers:{'content-type':'application/json'},body:JSON.stringify(payload),signal:AbortSignal.timeout(3000)});
    if(r.status!==204)throw new Error('FAKE_PROVIDER_DENIED');
  }};
  const ra=repo(U,S),rb=repo(V,T),ra2=repo(U,S2);
  const A=createProofFixture({repo:ra,kms:ka,provider}),B=createProofFixture({repo:rb,kms:ka,provider}),A2=createProofFixture({repo:ra2,kms:ka,provider});
  try{
    await denied(()=>A.open(E,1,0,project,app,I,a.publicKey,true),'switch defaults off');
    await owner('UPDATE sct_fid_private.control SET enabled=true WHERE singleton');
    await denied(()=>A.open(E,1,0,project,app,I,a.publicKey,false),'explicit consent required');
    await denied(()=>A.open(E,1,0,'other-project',app,I,a.publicKey,true),'project isolation');
    await denied(()=>A.open(E,1,0,project,'com.other.app',I,a.publicKey,true),'application isolation');
    await denied(()=>A.open(E,1,0,project,app,I,b.publicKey,true),'allowlisted key required');
    const sa=await A.open(E,1,0,project,app,I,a.publicKey,true),sb=await B.open(F,1,0,project,app,J,b.publicKey,true);
    const ca=await ra.readScope(sa),cb=await rb.readScope(sb);
    await denied(()=>A2.begin(sa,fid(1),ipA),'same-account different session denied');
    await denied(()=>B.begin(sa,fid(1),ipB),'cross-account denied');
    await denied(()=>A.begin(sa,'legacy-token-not-a-fid',ipA),'legacy token denied');
    await query('SELECT * FROM sct_fid_private.proofs',claims(U,S,'authenticated'),true);
    await query('SELECT * FROM sct_fid_private.proofs',claims(U,S,'sct_fid_proof_fixture'),true);
    await query('SELECT sct_fid_private.complete_verified('+quote(sa)+','+quote(sa)+','+quote(ipA)+')',claims(U,S,'authenticated'),true);
    await query('SELECT sct_fid_private.read_scope('+quote(sa)+')','SET LOCAL ROLE service_role; ',true);
    await query('SELECT sct_fid_private.read_scope('+quote(sa)+')','SET LOCAL ROLE sct_push_worker_simulated; ',true);
    const [p,q]=await Promise.all([A.begin(sa,fid(1),ipA),B.begin(sb,fid(1),ipB)]);
    eq(await rowCount('challenges'),2,'pending claims coexist');
    eq(received.size,0,'begin never delivers nonce');
    await denied(()=>A.complete(sa,p,'0'.repeat(64),'0'.repeat(128)),'proof before start denied');
    await A.deliverFake(sa,p);await B.deliverFake(sb,q);
    await denied(()=>A.deliverFake(sa,p),'duplicate start denied');
    eq(calls,2,'one fake delivery per challenge');
    const n=received.get(p).nonce,wrong=await signature(b,ca,p,fid(1),n),good=await signature(a,ca,p,fid(1),n);
    await denied(()=>A.complete(sa,p,n,wrong),'wrong installation signature denied');
    await denied(()=>A.complete(sa,p,'0'.repeat(64),good),'wrong nonce denied');
    const race=await Promise.allSettled([A.complete(sa,p,n,good),A.complete(sa,p,n,good)]);
    eq(race.filter(x=>x.status==='fulfilled'&&x.value===p).length,1,'one CAS winner');
    eq(await rowCount('proofs'),1,'one proven binding');
    eq(await rowCount('challenges'),0,'competing pending invalidated');
    await denied(async()=>B.complete(sb,q,received.get(q).nonce,await signature(b,cb,q,fid(1),received.get(q).nonce)),'loser cannot replay even with valid signature');
    await denied(()=>A.complete(sa,p,n,good),'replay denied');
    await denied(()=>B.begin(sb,fid(1),ipB),'live foreign FID cannot be taken over');
    eq(await rowCount('real_destinations'),0,'no actual destinations');
    eq(await owner('SELECT count(*) FROM sct_device_private.active_bindings'),'0','legacy projection remains empty');
    console.log('PASS: R3.6-F3 isolated ACL, authenticated scope, signed proof, replay and competing FID CAS');
    const r=await A.begin(sa,fid(2),ipA);
    eq((await ra.readProof(sa,p)).id,p,'pending rotation preserves active proof');
    await A.deliverFake(sa,r);const nr=received.get(r).nonce;
    await denied(()=>A.complete(sa,r,nr,good),'old transcript denied');
    eq(await A.complete(sa,r,nr,await signature(a,ca,r,fid(2),nr)),r,'rotation succeeds');
    await denied(()=>ra.readProof(sa,p),'old proof retired');
    const old=(await ra.readProof(sa,r)).fid_box;
    await ka.add('fixture-kek-v2');
    const rewrapRace=await Promise.allSettled([A.rotate(sa,r),A.rotate(sa,r)]);
    eq(rewrapRace.filter(x=>x.status==='fulfilled'&&x.value===true).length,1,'one rewrap CAS');
    const current=(await ra.readProof(sa,r)).fid_box;
    eq(current.keyId,'fixture-kek-v2','key version changed');eq(current.ciphertext,old.ciphertext,'ciphertext unchanged');eq(current.iv,old.iv,'IV unchanged');
    ka.retire('fixture-kek-v1');await ka.add('fixture-kek-v3');ok(await A.rotate(sa,r),'rewrapped proof survives retirement');
    const goodBox=(await ra.readProof(sa,r)).fid_box,badBox={...goodBox,ciphertext:(goodBox.ciphertext[0]==='0'?'1':'0')+goodBox.ciphertext.slice(1)};
    await owner("UPDATE sct_fid_private.proofs SET fid_box="+lit(badBox)+"::jsonb WHERE id="+quote(r));
    await ka.add('fixture-kek-v4');await denied(()=>A.rotate(sa,r),'tampered ciphertext denied');
    await owner("UPDATE sct_fid_private.proofs SET fid_box="+lit(goodBox)+"::jsonb WHERE id="+quote(r));ok(await A.rotate(sa,r),'fixture restored');
    ka.unavailable(true);await denied(()=>A.begin(sa,fid(3),ipA),'missing KMS cannot reserve');ka.unavailable(false);
    const x=await A.begin(sa,fid(3),ipA);ka.unavailable(true);const before=calls;
    await denied(()=>A.deliverFake(sa,x),'missing KEK cannot send');ka.unavailable(false);
    eq(calls,before,'zero fake dispatch on KMS failure');await denied(()=>A.deliverFake(sa,x),'started attempt never retried');
    await expire(x);
    const y=await A.begin(sa,fid(4),ipA);await A.deliverFake(sa,y);const ny=received.get(y).nonce;
    await expire(y);await denied(async()=>A.complete(sa,y,ny,await signature(a,ca,y,fid(4),ny)),'expired proof denied');
    const z=await A.begin(sa,fid(5),ipA);
    eq(await rowCount('proofs'),1,'pending keeps active proof');ok(await A.revoke(sa),'explicit opt-out');
    eq(await rowCount('proofs'),0,'revoked proof removed');eq(await rowCount('challenges'),0,'revoked challenge removed');
    await denied(()=>A.deliverFake(sa,z),'retired context denied');
    const sa2=await A2.open(E,1,0,project,app,I,a.publicKey,true);
    await denied(()=>A2.begin(sa2,fid(6),ipB),'account rate persists through session and IP change');eq(await rowCount('attempts'),6,'five A and one B');
    await denied(()=>B.deliverFake(sb,q),'old competing claim stays retired');
    console.log('PASS: R3.6-F3 authenticated envelope, external fake custody rotation, tamper, expiry and retained rate fences');
    // Synthetic historical rows isolate each limiter from the account cap.
    const targetHash=await fidHash(cb,fid(9)), blockedIp='d'.repeat(64), seedUser='e36f3000-0000-4000-8000-000000000099';
    const seed=async (n,h,ip,age='0 hours')=>await owner("INSERT INTO sct_fid_private.attempts(id,session_id,user_id,congregation_id,fid_hash,ip_hash,created_at) SELECT gen_random_uuid(),gen_random_uuid(),"+quote(seedUser)+","+quote(F)+","+quote(h)+","+quote(ip)+",clock_timestamp()-"+quote(age)+"::interval FROM generate_series(1,"+n+")");
    const clearSeed=()=>owner('DELETE FROM sct_fid_private.attempts WHERE user_id='+quote(seedUser));
    await seed(5,targetHash,'e'.repeat(64));
    await denied(()=>B.begin(sb,fid(9),ipB),'cross-account FID rate cap');await clearSeed();
    await seed(5,'f'.repeat(64),blockedIp);
    await denied(()=>B.begin(sb,fid(9),blockedIp),'independent trusted IP rate cap');await clearSeed();
    await seed(194,'f'.repeat(64),'e'.repeat(64));
    await denied(()=>B.begin(sb,fid(9),ipB),'global 24-hour cap');await clearSeed();
    await seed(994,'f'.repeat(64),'e'.repeat(64),'48 hours');
    await denied(()=>B.begin(sb,fid(9),ipB),'global lifetime fixture cap');await clearSeed();
    const bp=await B.begin(sb,fid(7),ipB);await B.deliverFake(sb,bp);const bn=received.get(bp).nonce;
    eq(await B.complete(sb,bp,bn,await signature(b,cb,bp,fid(7),bn)),bp,'independent proof');
    await owner("UPDATE sct_fid_private.allowlist SET enabled=false WHERE installation_id="+quote(J));
    await denied(()=>rb.readProof(sb,bp),'allowlist retirement');
    await owner("UPDATE sct_fid_private.allowlist SET enabled=true WHERE installation_id="+quote(J));
    await denied(()=>rb.readProof(sb,bp),'no resurrection');
    const sb2=await B.open(F,1,0,project,app,J,b.publicKey,true),pending=await B.begin(sb2,fid(8),ipB);
    await owner('UPDATE sct_fid_private.control SET enabled=false WHERE singleton');eq(await rowCount('scopes'),0,'kill switch retires all');
    await owner('UPDATE sct_fid_private.control SET enabled=true WHERE singleton');
    await denied(()=>B.deliverFake(sb2,pending),'no resurrection on kill switch');
    const s3=await A.open(E,1,0,project,app,I,a.publicKey,true);
    await context(U,S,F,1,0);await context(U,S,E,2,0);await denied(()=>ra.readScope(s3),'A-B-A invalidates scope');
    const s4=await A.open(E,3,0,project,app,I,a.publicKey,true);
    await query('SELECT public.close_notification_device_session()',claims(U,S,'authenticated'));await denied(()=>ra.readScope(s4),'logout invalidates scope');
    const s5=await A2.open(E,1,0,project,app,I,a.publicKey,true);
    await owner("DELETE FROM public.congregation_members WHERE user_id="+quote(U)+" AND congregation_id="+quote(E));
    await denied(()=>ra2.readScope(s5),'membership revocation');
    const sb3=await B.open(F,1,0,project,app,J,b.publicKey,true);
    await owner("DELETE FROM auth.sessions WHERE id="+quote(T));await denied(()=>rb.readScope(sb3),'session deletion');
    eq(await rowCount('scopes'),0,'all retired');eq(await rowCount('real_destinations'),0,'zero real destinations');ok(!invalid,'only fixed loopback proof shape');
    console.log('PASS: R3.6-F3 consent, account/session/environment, allowlist, kill switch, logout and revocation; zero real destinations');
  }finally{
    await server.shutdown();await owner('UPDATE sct_fid_private.control SET enabled=false WHERE singleton');
  }
});
