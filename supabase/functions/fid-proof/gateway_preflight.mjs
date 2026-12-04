// F4 preflight only: a request boundary, not a deployed listener.
// No network, provider dispatch, DB credentials or public route registration.
const MAX=2048;
const deny=()=>new Error('FID_GATEWAY_DENIED');
const uuid=x=>typeof x==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(x);
const hex=(x,n)=>typeof x==='string'&&x.length===n&&/^[0-9a-f]+$/.test(x);
const int=(x,min)=>Number.isSafeInteger(x)&&x>=min;
const shape=(x,keys)=>x!==null&&typeof x==='object'&&!Array.isArray(x)&&Object.keys(x).sort().join(',')===keys.split(',').sort().join(',');
const response=(status,body)=>new Response(JSON.stringify(body),{status,headers:{
  'content-type':'application/json; charset=utf-8','cache-control':'no-store','x-content-type-options':'nosniff'
}});
async function read(req){
  const len=req.headers.get('content-length');
  if(len!==null&&(!/^\d{1,4}$/.test(len)||Number(len)>MAX))throw deny();
  if(!req.body)throw deny();
  const reader=req.body.getReader(), chunks=[];
  let size=0;
  try{
    while(true){
      const {done,value}=await reader.read();
      if(done)break;
      size+=value.byteLength;
      if(size>MAX){void reader.cancel().catch(()=>{});throw deny();}
      chunks.push(value);
    }
  }finally{reader.releaseLock();}
  if(len!==null&&Number(len)!==size)throw deny();
  const data=new Uint8Array(size);
  let offset=0;
  for(const c of chunks){data.set(c,offset);offset+=c.length;}
  try{return JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(data));}
  finally{data.fill(0);}
}
function validate(x){
  if(shape(x,'op,environmentId,generation,revision,project,app,installationId,publicKey,consent')&&x.op==='open'&&uuid(x.environmentId)&&int(x.generation,1)&&int(x.revision,0)&&
    typeof x.project==='string'&&/^[a-z][a-z0-9-]{5,62}$/.test(x.project)&&typeof x.app==='string'&&x.app.length<=200&&/^[a-zA-Z][a-zA-Z0-9_]+(?:\.[a-zA-Z][a-zA-Z0-9_]+)+$/.test(x.app)&&
    uuid(x.installationId)&&hex(x.publicKey,130)&&x.publicKey.startsWith('04')&&x.consent===true)return;
  if(shape(x,'op,scopeId,fid')&&x.op==='begin'&&uuid(x.scopeId)&&typeof x.fid==='string'&&/^[c-f][A-Za-z0-9_-]{21}$/.test(x.fid))return;
  if(shape(x,'op,scopeId,challengeId,nonce,signature')&&x.op==='complete'&&uuid(x.scopeId)&&uuid(x.challengeId)&&hex(x.nonce,64)&&hex(x.signature,128))return;
  if(shape(x,'op,scopeId')&&x.op==='revoke'&&uuid(x.scopeId))return;
  throw deny();
}
export function createFixtureGateway({sessionGate,proofForIdentity,ipDigestForTransport}){
  if(typeof sessionGate?.authenticate!=='function'||typeof proofForIdentity!=='function'||typeof ipDigestForTransport!=='function')throw deny();
  return async(req,transport)=>{
    try{
      const url=new URL(req.url);
      if(req.method!=='POST'||url.pathname!=='/fid-proof'||url.search||url.hash||
        req.headers.get('content-type')!=='application/json'||req.headers.has('content-encoding'))throw deny();
      const body=await read(req);validate(body);
      const identity=await sessionGate.authenticate(req.headers.get('authorization'));
      if(!shape(identity,'userId,sessionId')||!uuid(identity.userId)||!uuid(identity.sessionId))throw deny();
      let ip;
      if(body.op==='begin'){
        // Transport metadata is supplied by trusted server code, never JSON or forwarded headers.
        ip=await ipDigestForTransport(transport);
        if(!hex(ip,64))throw deny();
      }
      const proof=await proofForIdentity(Object.freeze({userId:identity.userId,sessionId:identity.sessionId}));
      if(proof?.kind!=='FIXTURE_ONLY')throw deny();
      switch(body.op){
        case 'open':{
          const id=await proof.open(body.environmentId,body.generation,body.revision,body.project,body.app,body.installationId,body.publicKey,true);
          if(!uuid(id))throw deny();return response(200,{scopeId:id});
        }
        case 'begin':{
          const id=await proof.begin(body.scopeId,body.fid,ip);
          if(!uuid(id))throw deny();return response(200,{challengeId:id});
        }
        case 'complete':{
          const id=await proof.complete(body.scopeId,body.challengeId,body.nonce,body.signature);
          if(id!==body.challengeId)throw deny();return response(200,{challengeId:id});
        }
        case 'revoke':{
          if(await proof.revoke(body.scopeId)!==true)throw deny();return response(200,{revoked:true});
        }
      }
      throw deny();
    }catch{return response(403,{error:'FID_GATEWAY_DENIED'});}
  };
}
