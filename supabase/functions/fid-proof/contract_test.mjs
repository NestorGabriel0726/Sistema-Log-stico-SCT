import {createProofFixture,seal,unseal,rewrap,randomHex,unhex,hex,digest,fidHash,transcript} from './contract.mjs';
import {fakeKms} from '../../tests/integration/r36f3_fake_kms.mjs';
function ok(v,m){if(!v)throw new Error(m);}
async function denied(fn){try{await fn();}catch{return;}throw new Error('expected failure');}
const test=globalThis.Deno ? Deno.test : (await import('node:test')).test;
test('AEAD encrypt/decrypt, independent random DEK and IV, no plaintext fields',async()=>{
  const k=fakeKms();await k.add('key-1');const ctx=['fixture','scope-a','fid'],plain='c'+'1'.repeat(21);
  const a=await seal(k,ctx,plain),b=await seal(k,ctx,plain);
  ok(await unseal(k,ctx,a)===plain,'roundtrip');
  ok(a.iv!==b.iv&&a.wrappedKey!==b.wrappedKey,'randomness');
  ok(!JSON.stringify(a).includes(plain),'no plaintext');
});
test('authenticated data and key wrapping reject tampering, substitution and missing keys',async()=>{
  const k=fakeKms();await k.add('key-1');const ctx=['fixture','scope-a','fid'],box=await seal(k,ctx,'secret');
  await denied(()=>unseal(k,['fixture','scope-b','fid'],box));
  await denied(()=>unseal(k,['fixture','scope-a','nonce'],box));
  for(const field of ['iv','wrapIv','wrappedKey','ciphertext']){
    const bad={...box,[field]:(box[field][0]==='0'?'1':'0')+box[field].slice(1)};
    await denied(()=>unseal(k,ctx,bad));
  }
  await denied(()=>unseal(k,ctx,{...box,extra:'plaintext'}));
  k.retire('key-1');await denied(()=>unseal(k,ctx,box));
});
test('KEK rotation authenticates payload and preserves DEK ciphertext',async()=>{
  const k=fakeKms();await k.add('key-1');const ctx=['fixture','scope-a','fid'],box=await seal(k,ctx,'secret');
  await denied(()=>rewrap(k,ctx,box));await k.add('key-2');
  const next=await rewrap(k,ctx,box);ok(next.keyId==='key-2'&&next.iv===box.iv&&next.ciphertext===box.ciphertext,'rewrap only');
  k.retire('key-1');ok(await unseal(k,ctx,next)==='secret','new version works');await denied(()=>unseal(k,ctx,box));
  k.unavailable(true);await denied(()=>seal(k,ctx,'secret'));await denied(()=>unseal(k,ctx,next));
});
test('FID namespace and exact transcript bind session, generation, application and key',async()=>{
  const uuid=i=>'e36f3000-0000-4000-8000-'+String(i).padStart(12,'0');
  const pair=await crypto.subtle.generateKey({name:'ECDSA',namedCurve:'P-256'},true,['sign','verify']);
  const pub=hex(await crypto.subtle.exportKey('raw',pair.publicKey));
  const s={id:uuid(1),session_id:uuid(2),user_id:uuid(3),congregation_id:uuid(4),device_id:uuid(5),installation_id:uuid(6),generation:1,revision:0,project:'fixture-project',app:'com.sct.fixture',public_key:pub,key_hash:await digest(unhex(pub,65))};
  const fid='c'+'1'.repeat(21),hash=await fidHash(s,fid),id=uuid(7),n=randomHex(32);
  ok(hash!==await fidHash({...s,project:'other-project'},fid),'namespace');
  await denied(()=>fidHash(s,'legacy-token'));
  const sig=await crypto.subtle.sign({name:'ECDSA',hash:'SHA-256'},pair.privateKey,transcript(s,id,hash,n));
  ok(await crypto.subtle.verify({name:'ECDSA',hash:'SHA-256'},pair.publicKey,sig,transcript(s,id,hash,n)),'valid signature');
  for(const altered of [{...s,generation:2},{...s,session_id:uuid(9)},{...s,app:'com.other.fixture'},{...s,congregation_id:uuid(9)}]){
    ok(!await crypto.subtle.verify({name:'ECDSA',hash:'SHA-256'},pair.publicKey,sig,transcript(altered,id,hash,n)),'scope bound');
  }
  ok(!await crypto.subtle.verify({name:'ECDSA',hash:'SHA-256'},pair.publicKey,sig,transcript(s,uuid(8),hash,n)),'challenge bound');
  await denied(()=>createProofFixture({repo:{},kms:{},provider:{kind:'FCM'}}));
});
