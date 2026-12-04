import test from 'node:test';
import assert from 'node:assert/strict';
import {createSessionGate} from '../../functions/fid-proof/session_gate.mjs';
const issuer='https://fixture.invalid/auth/v1';
const userId='00000000-0000-4000-8000-000000000001';
const sessionId='00000000-0000-4000-8000-000000000002';
const t=1800000000;
const b64=v=>Buffer.from(v).toString('base64url');
const key=await crypto.subtle.generateKey({name:'ECDSA',namedCurve:'P-256'},true,['sign','verify']);
const other=await crypto.subtle.generateKey({name:'ECDSA',namedCurve:'P-256'},true,['sign','verify']);
const jwk={...await crypto.subtle.exportKey('jwk',key.publicKey),kid:'fixture',alg:'ES256',use:'sig'};
const claims={iss:issuer,aud:'authenticated',role:'authenticated',sub:userId,session_id:sessionId,iat:t-1,exp:t+60};
async function token(payload={},head={},signing=key.privateKey) {
  const a=b64(JSON.stringify({alg:'ES256',kid:'fixture',typ:'JWT',...head}));
  const b=b64(JSON.stringify({...claims,...payload}));
  const s=await crypto.subtle.sign({name:'ECDSA',hash:'SHA-256'},signing,new TextEncoder().encode(a+'.'+b));
  return 'Bearer '+a+'.'+b+'.'+b64(s);
}
const gate=async(checkLiveSession=async()=>true,now=()=>t*1000)=>createSessionGate({issuer,jwks:[jwk],checkLiveSession,now});
const rejected=async(g,v)=>assert.rejects(g.authenticate(v),{message:'FID_GATEWAY_DENIED'});
test('valid signature and exact active session; only trusted identifiers returned',async()=>{
  let called=0;
  const g=await gate(async identity=>{called++;assert.deepEqual(identity,{userId,sessionId});return true;});
  const identity=await g.authenticate(await token({user_metadata:{role:'service_role',session_id:'forged'}}));
  assert.deepEqual(identity,{userId,sessionId}); assert.ok(Object.isFrozen(identity)); assert.equal(called,1);
});
test('invalid signatures and JOSE headers never reach session lookup',async()=>{
  let calls=0;
  const g=await gate(async()=>{calls++;return true;});
  for(const v of [await token({}, {},other.privateKey),await token({}, {kid:'unknown'}),
    await token({}, {alg:'none'}),await token({}, {alg:'HS256'}),await token({}, {jku:'https://attacker.invalid'}),
    await token({}, {crit:['exp']}),await token({}, {typ:'other'}),'Bearer a.b.c','Basic abc',
    (await token())+'=',(await token()).replace('Bearer ','Bearer  '), 'Bearer '+'a'.repeat(9000)]) await rejected(g,v);
  assert.equal(calls,0);
});
test('wrong issuer, audience, role, time or session claims rejected before lookup',async()=>{
  let calls=0;
  const g=await gate(async()=>{calls++;return true;});
  for(const p of [{iss:'https://other.invalid/auth/v1'},{aud:'anon'},{role:'service_role'},
    {sub:'invalid'},{session_id:null},{session_id:'invalid'},{exp:t},{exp:t-1},{iat:t+1},
    {exp:'9999999999'},{nbf:t+1},{is_anonymous:true},{iat:null}]) await rejected(g,await token(p));
  assert.equal(calls,0);
});
test('revoked or foreign live session and lookup failure fail closed',async()=>{
  const v=await token();
  for(const lookup of [async()=>false,async()=>null,async()=>({active:true}),async()=>{throw new Error('sensitive detail');}])
    await rejected(await gate(lookup),v);
  await rejected(await gate(async identity=>identity.sessionId==='another'),v);
});
test('token expiring during session verification is denied',async()=>{
  let time=t*1000;
  const g=await gate(async()=>{time=(t+61)*1000;return true;},()=>time);
  await rejected(g,await token());
});
test('key config rejects duplicates, private material, wrong algorithm and insecure issuer',async()=>{
  for(const keys of [[],[jwk,jwk],[{...jwk,d:'private'}],[{...jwk,alg:'HS256'}]]) {
    await assert.rejects(createSessionGate({issuer,jwks:keys,checkLiveSession:async()=>true}));
  }
  await assert.rejects(createSessionGate({issuer:'http://fixture.invalid/auth/v1',jwks:[jwk],checkLiveSession:async()=>true}));
});
