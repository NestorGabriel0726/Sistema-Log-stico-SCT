// Private disposable CI profile. No configurable remote endpoint or real secret provider.
export const PROFILE=Object.freeze({id:'direct-tls-ci-v1',host:'127.0.0.1',port:54322,database:'postgres',servername:'sct-db.test'});
const deny=()=>Object.assign(Error('RESTRICTED_PG_DENIED'),{code:'CONFIG'});
const exact=(v,keys)=>v!==null&&typeof v==='object'&&!Array.isArray(v)&&Object.keys(v).length===keys.length&&keys.every(k=>Object.hasOwn(v,k));
export const validLogin=v=>exact(v,['name','password'])&&typeof v.name==='string'&&/^ci_enroll_[0-9a-f]{16}$/.test(v.name)&&typeof v.password==='string'&&/^[0-9a-f]{64}$/.test(v.password);
export const validCa=v=>typeof v==='string'&&v.length<=8192&&v.startsWith('-----BEGIN CERTIFICATE-----');
const validKind=k=>k==='publisher'||k==='verifier';
export function captureCredentials(config){
 if(!exact(config,['publisher','verifier','ca'])||!validLogin(config.publisher)||!validLogin(config.verifier)||!validCa(config.ca)||config.publisher.name===config.verifier.name||config.publisher.password===config.verifier.password)throw deny();
 return Object.freeze({publisher:Object.freeze({...config.publisher}),verifier:Object.freeze({...config.verifier}),ca:config.ca});
}
export function validateEnvelope(v){
 if(!validKind(v?.kind)||!exact(v,v.kind==='publisher'?['profile','kind','credential','ca','statement','args']:['profile','kind','credential','ca','statement','args','id'])||v.profile!==PROFILE.id||!validLogin(v.credential)||!validCa(v.ca)||typeof v.statement!=='string'||!Array.isArray(v.args)||(v.kind==='verifier'&&!exact(v.id,['accountId','sessionId'])))throw deny();
 return v;
}
export function operationEnvelope(config,kind,statement,args,id){
 if(!validKind(kind))throw deny();
 const v={profile:PROFILE.id,kind,credential:config[kind],ca:config.ca,statement,args};
 if(kind==='verifier')v.id=id;else if(id!==undefined)throw deny();
 return JSON.stringify(validateEnvelope(v));
}
