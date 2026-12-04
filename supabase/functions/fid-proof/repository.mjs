// Fixed parameterized private contracts. The caller must provide a
// verified-session-bound query function. F3 ships no real DB driver,
// login, HTTP gateway or claim verifier; only the isolated CI bridge.
export function createFixtureRepository(query) {
  if(typeof query!=='function')throw new Error('FID_PROOF_DENIED');
  const call=(name,types,args)=>query('SELECT pg_catalog.to_jsonb(sct_fid_private.'+name+'('+types.map((type,i)=>'$'+(i+1)+'::'+type).join(',')+'))',args);
  return Object.freeze({
    openScope:(...a)=>call('open_scope',['uuid','bigint','bigint','text','text','uuid','text','boolean'],a),
    readScope:(...a)=>call('read_scope',['uuid'],a),
    begin:(...a)=>call('begin_challenge',['uuid','uuid','text','text','jsonb','jsonb','text'],a),
    start:(...a)=>call('start_challenge',['uuid','uuid'],a),
    readChallenge:(...a)=>call('read_challenge',['uuid','uuid'],a),
    completeVerified:(...a)=>call('complete_verified',['uuid','uuid','text'],a),
    readProof:(...a)=>call('read_proof',['uuid','uuid'],a),
    rotateBox:(...a)=>call('rotate_box',['uuid','uuid','jsonb','jsonb'],a),
    revokeScope:(...a)=>call('revoke_scope',['uuid'],a),
  });
}
