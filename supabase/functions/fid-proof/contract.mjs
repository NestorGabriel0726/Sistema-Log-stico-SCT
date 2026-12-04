// F3 only: pure WebCrypto contracts. No environment, network, Firebase,
// DB access, logging, or credential loader. The injected custody adapter
// owns wrapping keys; the database never sees a KEK or clear DEK.
const utf8 = new TextEncoder();
const decoder = new TextDecoder('utf-8', {fatal:true});
const deny = () => new Error('FID_PROOF_DENIED');
export const hex = bytes => Array.from(new Uint8Array(bytes), b=>b.toString(16).padStart(2,'0')).join('');
export function unhex(value, size) {
  if(typeof value!=='string' || !/^(?:[0-9a-f]{2})+$/.test(value) || (size!==undefined && value.length!==size*2)) throw deny();
  return Uint8Array.from(value.match(/../g), v=>parseInt(v,16));
}
export const digest = async bytes => hex(await crypto.subtle.digest('SHA-256', bytes));
export const randomHex = size => hex(crypto.getRandomValues(new Uint8Array(size)));
const uuid = value => typeof value==='string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(value);
const fidOk = fid => typeof fid==='string' && /^[c-f][A-Za-z0-9_-]{21}$/.test(fid);
const idOk = id => typeof id==='string' && /^[A-Za-z0-9_.-]{1,80}$/.test(id);
const canonical = value => utf8.encode(JSON.stringify(value));
function scopeFields(s) {
  if(!s || ![s.id,s.session_id,s.user_id,s.congregation_id,s.device_id,s.installation_id].every(uuid)
   || !Number.isSafeInteger(s.generation) || s.generation<1 || !Number.isSafeInteger(s.revision) || s.revision<0
   || typeof s.project!=='string' || !/^[a-z][a-z0-9-]{5,62}$/.test(s.project)
   || typeof s.app!=='string' || !/^[a-zA-Z][a-zA-Z0-9_]+(?:\.[a-zA-Z][a-zA-Z0-9_]+)+$/.test(s.app) || s.app.length>200
   || typeof s.public_key!=='string' || !/^04[0-9a-f]{128}$/.test(s.public_key)
   || typeof s.key_hash!=='string' || !/^[0-9a-f]{64}$/.test(s.key_hash)) throw deny();
  return [s.id,s.session_id,s.user_id,s.congregation_id,s.device_id,String(s.generation),String(s.revision),
    'FCM','ANDROID','FID',s.project,s.app,s.installation_id,s.key_hash];
}
export async function fidHash(scope,fid) {
  scopeFields(scope);
  if(!fidOk(fid)) throw deny();
  return digest(canonical(['SCT-FID-INDEX-v1','FCM',scope.project,scope.app,fid]));
}
function context(scope,id,hash,label) {
  if(!uuid(id) || !/^[0-9a-f]{64}$/.test(hash) || !['fid','nonce','signature'].includes(label)) throw deny();
  return ['SCT-FID-PROOF-v1',...scopeFields(scope),id,hash,label];
}
export function transcript(scope,id,hash,nonce) {
  unhex(nonce,32);
  return canonical([...context(scope,id,hash,'signature'),nonce]);
}
async function importInstallationKey(key) {
  if(!/^04[0-9a-f]{128}$/.test(key)) throw deny();
  return await crypto.subtle.importKey('raw',unhex(key,65),{name:'ECDSA',namedCurve:'P-256'},false,['verify']);
}
async function checkScopeKey(scope) {
  scopeFields(scope);
  if(await digest(unhex(scope.public_key,65))!==scope.key_hash) throw deny();
  return await importInstallationKey(scope.public_key);
}
async function aes(raw, usages) {
  if(!(raw instanceof Uint8Array)||raw.length!==32) throw deny();
  return await crypto.subtle.importKey('raw',raw,{name:'AES-GCM'},false,usages);
}
const dataAad = ctx => canonical(['SCT-FID-DATA-v1',...ctx]);
const wrapAad = (ctx,keyId) => canonical(['SCT-FID-WRAP-v1',keyId,...ctx]);
function validBox(box) {
  if(!box || Object.keys(box).sort().join(',')!=='ciphertext,iv,keyId,v,wrapIv,wrappedKey'
    || box.v!==1 || !idOk(box.keyId)) throw deny();
  unhex(box.iv,12); unhex(box.wrapIv,12); unhex(box.wrappedKey,48);
  const c=unhex(box.ciphertext); if(c.length<17||c.length>256) throw deny();
}
async function wrap(kms,dek,ctx) {
  const keyId=await kms.currentKeyId();
  if(!idOk(keyId)) throw deny();
  const w=await kms.wrap(keyId,dek,wrapAad(ctx,keyId));
  if(!w) throw deny();
  unhex(w.iv,12); unhex(w.ciphertext,48);
  return {keyId,wrapIv:w.iv,wrappedKey:w.ciphertext};
}
async function unwrap(kms,box,ctx) {
  validBox(box);
  const raw=await kms.unwrap(box.keyId,{iv:box.wrapIv,ciphertext:box.wrappedKey},wrapAad(ctx,box.keyId));
  if(!(raw instanceof Uint8Array)||raw.length!==32) throw deny();
  return raw;
}
export async function seal(kms,ctx,text) {
  const bytes=utf8.encode(text);
  if(bytes.length<1||bytes.length>240) throw deny();
  const dek=crypto.getRandomValues(new Uint8Array(32));
  try {
    const key=await aes(dek,['encrypt']);
    const iv=crypto.getRandomValues(new Uint8Array(12));
    const cipher=await crypto.subtle.encrypt({name:'AES-GCM',iv,additionalData:dataAad(ctx),tagLength:128},key,bytes);
    return {v:1,...await wrap(kms,dek,ctx),iv:hex(iv),ciphertext:hex(cipher)};
  } finally { dek.fill(0); bytes.fill(0); }
}
export async function unseal(kms,ctx,box) {
  const dek=await unwrap(kms,box,ctx);
  try {
    const key=await aes(dek,['decrypt']);
    const plain=new Uint8Array(await crypto.subtle.decrypt({name:'AES-GCM',iv:unhex(box.iv,12),additionalData:dataAad(ctx),tagLength:128},key,unhex(box.ciphertext)));
    try { return decoder.decode(plain); } finally { plain.fill(0); }
  } finally { dek.fill(0); }
}
export async function rewrap(kms,ctx,box) {
  // Authenticate payload first, not merely the wrapped DEK. Never rotate
  // corrupted ciphertext into a new apparently valid envelope.
  await unseal(kms,ctx,box);
  const dek=await unwrap(kms,box,ctx);
  try {
    const next=await wrap(kms,dek,ctx);
    if(next.keyId===box.keyId) throw deny();
    return {...box,...next};
  } finally { dek.fill(0); }
}
function assertRow(scope,id,row) {
  if(!row || row.id!==id || row.scope_id!==scope.id || !/^[0-9a-f]{64}$/.test(row.fid_hash)) throw deny();
}
async function readSecrets(kms,scope,row) {
  assertRow(scope,row.id,row);
  const fid=await unseal(kms,context(scope,row.id,row.fid_hash,'fid'),row.fid_box);
  const nonce=await unseal(kms,context(scope,row.id,row.fid_hash,'nonce'),row.nonce_box);
  if(await fidHash(scope,fid)!==row.fid_hash || await digest(unhex(nonce,32))!==row.nonce_hash) throw deny();
  return {fid,nonce};
}
// Methods deliberately take a trusted repository bound to verified claims
// and a fake-only provider. No client-supplied verification boolean, raw
// callback SQL, external HTTP endpoint or actual provider adapter.
export function createProofFixture({repo,kms,provider}) {
  if(!repo||!kms||!provider||provider.kind!=='FIXTURE_ONLY') throw deny();
  async function scope(id) { if(!uuid(id))throw deny(); const s=await repo.readScope(id); if(s.id!==id)throw deny(); await checkScopeKey(s); return s; }
  // Redact ALL exception details at the trust boundary.
  const safe = fn => async (...args) => { try { return await fn(...args); } catch { throw deny(); } };
  return Object.freeze({
    open:safe(async (env,gen,rev,project,app,installation,key,consent)=>{
      if(consent!==true)throw deny(); await importInstallationKey(key);
      const s=await repo.openScope(env,gen,rev,project,app,installation,key,true);
      await checkScopeKey(s); return s.id;
    }),
    begin:safe(async (scopeId,fid,ipHash)=>{
      const s=await scope(scopeId);
      if(!/^[0-9a-f]{64}$/.test(ipHash))throw deny();
      const hash=await fidHash(s,fid), id=crypto.randomUUID(), nonce=randomHex(32);
      const fidBox=await seal(kms,context(s,id,hash,'fid'),fid);
      const nonceBox=await seal(kms,context(s,id,hash,'nonce'),nonce);
      const saved=await repo.begin(scopeId,id,hash,await digest(unhex(nonce,32)),fidBox,nonceBox,ipHash);
      if(saved!==id)throw deny(); return id; // only opaque ID, never nonce
    }),
    deliverFake:safe(async (scopeId,id)=>{
      const s=await scope(scopeId);
      // Durable start BEFORE provider call; no automatic retry even if
      // KMS, fake HTTP or response fails after this point.
      const row=await repo.start(scopeId,id); assertRow(s,id,row);
      const {fid,nonce}=await readSecrets(kms,s,row);
      // Recheck after external custody I/O; this is not a guarantee
      // against revocation after the last committed check.
      const current=await repo.readChallenge(scopeId,id); assertRow(s,id,current);
      if(current.fid_hash!==row.fid_hash || current.nonce_hash!==row.nonce_hash)throw deny();
      await provider.deliver({project:s.project,app:s.app,fid,challengeId:id,nonce});
      return true;
    }),
    complete:safe(async (scopeId,id,nonce,signature)=>{
      const s=await scope(scopeId), key=await checkScopeKey(s);
      const row=await repo.readChallenge(scopeId,id); assertRow(s,id,row);
      const secrets=await readSecrets(kms,s,row);
      const nonceHash=await digest(unhex(nonce,32));
      if(nonce!==secrets.nonce || nonceHash!==row.nonce_hash)throw deny();
      const ok=await crypto.subtle.verify({name:'ECDSA',hash:'SHA-256'},key,unhex(signature,64),
        transcript(s,id,row.fid_hash,nonce));
      if(!ok)throw deny();
      return await repo.completeVerified(scopeId,id,nonceHash);
    }),
    rotate:safe(async (scopeId,id)=>{
      const s=await scope(scopeId), row=await repo.readProof(scopeId,id); assertRow(s,id,row);
      const ctx=context(s,id,row.fid_hash,'fid');
      const fid=await unseal(kms,ctx,row.fid_box);
      if(await fidHash(s,fid)!==row.fid_hash)throw deny();
      const next=await rewrap(kms,ctx,row.fid_box);
      return await repo.rotateBox(scopeId,id,row.fid_box,next);
    }),
    revoke:safe(async scopeId=>await repo.revokeScope(scopeId)),
  });
}
