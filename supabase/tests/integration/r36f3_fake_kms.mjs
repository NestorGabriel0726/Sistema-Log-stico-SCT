// Disposable KMS test double. Keys are generated in memory and never
// exported, logged, persisted, or taken from an environment variable.
import {hex,unhex} from '../../functions/fid-proof/contract.mjs';
export function fakeKms() {
  const keys=new Map(); let current=null; let unavailable=false;
  const get=id=>{if(unavailable||!keys.has(id))throw new Error('KMS_UNAVAILABLE'); return keys.get(id);};
  return {
    async add(id) { if(keys.has(id))throw new Error('KMS_DUPLICATE'); keys.set(id,await crypto.subtle.generateKey({name:'AES-GCM',length:256},false,['encrypt','decrypt'])); current=id; },
    retire(id){keys.delete(id);},
    unavailable(value){unavailable=value;},
    async currentKeyId(){get(current);return current;},
    async wrap(id,dek,aad){const iv=crypto.getRandomValues(new Uint8Array(12));
      return {iv:hex(iv),ciphertext:hex(await crypto.subtle.encrypt({name:'AES-GCM',iv,additionalData:aad,tagLength:128},get(id),dek))};},
    async unwrap(id,box,aad){return new Uint8Array(await crypto.subtle.decrypt({name:'AES-GCM',iv:unhex(box.iv,12),additionalData:aad,tagLength:128},get(id),unhex(box.ciphertext,48)));},
  };
}
