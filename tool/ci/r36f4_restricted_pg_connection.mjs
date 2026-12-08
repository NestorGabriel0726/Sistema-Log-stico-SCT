// F4 local disposable transport only: no hosted host, owner login, service key,
// shell, connection pool, arbitrary SQL, or reuse of identity across requests.
// psql >=16 extended query protocol, with bounded independent transactions.
import {spawn} from 'node:child_process';
import {lstatSync,realpathSync,mkdtempSync,openSync,closeSync,unlinkSync,rmdirSync,writeFileSync,fstatSync,constants,rmSync} from 'node:fs';
import {resolve,dirname,join} from 'node:path';
import {RESTRICTED_SQL as SQL} from './r36f4_restricted_official_diagnostic.mjs';
const reject=code=>Object.assign(new Error('RESTRICTED_PG_DENIED'),{code});
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(v);
const loginOk=l=>l&&typeof l.name==='string'&&/^ci_enroll_[0-9a-f]{16}$/.test(l.name)&&typeof l.password==='string'&&/^[0-9a-f]{64}$/.test(l.password);
const integer=(n,min,max)=>Number.isSafeInteger(n)&&n>=min&&n<=max;
const allowT=new Set([SQL.begin,SQL.publish]),allowV=new Set([SQL.session,SQL.reserve,SQL.claim,SQL.finish]);
const types=new Map(Object.values(SQL).map(s=>[s,[...s.matchAll(/\$\d+::(uuid|text|bigint|integer|boolean|timestamptz)/g)].map(m=>m[1])]));
// Hex encoding avoids psql meta-command interpolation (quotes, slashes, shell
// substitutions); actual values are transmitted using PostgreSQL Bind, not SQL.
function bind(v){
 if(v===null)return "''";
 if(!(typeof v==='string'&&v.length>0&&v.length<=8192||Number.isSafeInteger(v)||typeof v==='boolean'))throw reject('PARAMETER');
 return "'"+Buffer.from(String(v),'utf8').toString('hex')+"'";
}
const decode=n=>"NULLIF(pg_catalog.convert_from(pg_catalog.decode($"+n+"::text,'hex'),'UTF8'),'')";
function bound(s,args){
 return s.replace(/\$(\d+)::(uuid|text|bigint|integer|boolean|timestamptz)/g,(_,n,t)=>"("+decode(n)+")::"+t)+" \\bind "+args.map(bind).join(' ')+" \\g\n";
}
// Linux disposable CI only. Remove the directory entry before writing a password.
// libpq receives a single exact-host passfile through an inherited descriptor;
// no password is present in TLS child argv/environment or a named file.
export function openDisposablePgPassfile(login,hostname){
 if(process.env.SCT_I14_DISPOSABLE_CI!=='1'||process.env.GITHUB_ACTIONS!=='true'||process.platform!=='linux'||
  !loginOk(login)||!['sct-db.test','sct-db-mismatch.test'].includes(hostname))throw reject('CUSTODY');
 let dir,fd;
 try{
  const root=process.env.SCT_I14_TLS_DIR,real=realpathSync(root),st=lstatSync(root);
  if(real!==resolve(root)||!st.isDirectory()||st.uid!==process.getuid()||(st.mode&0o077)!==0)throw reject('CUSTODY');
  dir=mkdtempSync(join(real,'pgpass-'));
  const file=join(dir,'pass');
  fd=openSync(file,constants.O_RDWR|constants.O_CREAT|constants.O_EXCL|constants.O_NOFOLLOW,0o600);
  unlinkSync(file);rmdirSync(dir);dir=undefined;
  const stat=fstatSync(fd);
  if(!stat.isFile()||stat.nlink!==0||stat.uid!==process.getuid()||(stat.mode&0o777)!==0o600)throw reject('CUSTODY');
  writeFileSync(fd,hostname+':54322:postgres:'+login.name+':'+login.password+'\n');
  return fd;
 }catch{
  if(fd!==undefined)try{closeSync(fd);}catch{}
  if(dir!==undefined)try{rmSync(dir,{recursive:true,force:true});}catch{}
  throw reject('CUSTODY');
 }
}
function run(l,role,statement,args,id,options){
 const {statementMs,clientMs,tls}=options;
 let script=statement===SQL.session?'BEGIN READ ONLY;\n':'BEGIN;\n';
 if(tls)script+="SELECT 1 / (EXISTS(SELECT 1 FROM pg_catalog.pg_stat_ssl WHERE pid=pg_catalog.pg_backend_pid() AND ssl AND version IN ('TLSv1.2','TLSv1.3'))::integer) AS sct_tls_verified \\gset\n";
 script+='SET LOCAL ROLE '+role+';\n';
 if(id){
  const claims=JSON.stringify({sub:id.accountId,session_id:id.sessionId,role:'authenticated'});
  script+="SELECT pg_catalog.set_config('request.jwt.claim.sub',"+decode(1)+",true) AS checked_sub, pg_catalog.set_config('request.jwt.claims',"+decode(2)+",true) AS checked_claims \\bind "+[id.accountId,claims].map(bind).join(' ')+" \\gset\n";
 }
 script+=bound(statement,args)+'COMMIT;\n';
 const env={PATH:process.env.PATH,LC_ALL:'C',...(tls?{}:{PGPASSWORD:l.password}),PGCONNECT_TIMEOUT:'2',PGSSLMODE:tls?'verify-full':'disable',PGGSSENCMODE:'disable',...(tls?{PGHOSTADDR:'127.0.0.1',PGSSLROOTCERT:tls.caFile,PGSSLMINPROTOCOLVERSION:'TLSv1.2'}:{}),PGPASSFILE:tls?'/proc/self/fd/3':'/dev/null',PGSERVICEFILE:'/dev/null',
  PGAPPNAME:role==='sct_enroll_trust_ci'?'sct-i14-publisher':'sct-i14-verifier',
  PGOPTIONS:'-csearch_path= -cstatement_timeout='+statementMs+' -clock_timeout='+Math.floor(statementMs/2)+' -cidle_in_transaction_session_timeout='+statementMs+' -ctransaction_timeout='+(clientMs-100)};
 const argv=['-X','-w','-q','-t','-A','-h',tls?tls.hostname:'127.0.0.1','-p','54322','-U',l.name,'-d','postgres','-v','ON_ERROR_STOP=1','-v','VERBOSITY=sqlstate','-P','null=__NULL__'];
 return new Promise((resolve,deny)=>{
  let child,passfd;
  if(tls)try{passfd=openDisposablePgPassfile(l,tls.hostname);}catch{deny(reject('CUSTODY'));return;}
  try{child=spawn('psql',argv,{env,stdio:tls?['pipe','pipe','pipe',passfd]:['pipe','pipe','pipe'],shell:false});}
  catch{deny(reject('CONNECT'));return;}
  finally{if(passfd!==undefined)closeSync(passfd);}
  let output='',errors='',expired=false,force,settled=false;
  function abort(){if(expired)return;expired=true;try{child.kill('SIGINT');}catch{}force=setTimeout(()=>{try{child.kill('SIGKILL');}catch{}},300);}
  const timer=setTimeout(abort,clientMs);
  function finish(error,value){if(settled)return;settled=true;clearTimeout(timer);clearTimeout(force);if(error)deny(error);else resolve(value);}
  child.stdout.on('data',v=>{output+=v.toString();if(output.length>4096){output='';abort();}});
  child.stderr.on('data',v=>{errors+=v.toString();if(errors.length>4096){errors='';abort();}});
  child.on('error',()=>finish(reject('CONNECT')));
  child.on('close',(code,signal)=>{
   if(expired)return finish(reject('TIMEOUT'));
   if(code!==0||signal){
    // Only allow known SQLSTATEs to escape. Never raw database errors or secrets.
    const state=errors.match(/\b(?:42501|57014|55P03|25P03|25P04|22P02|23514)\b/)?.[0]??'DATABASE';
    return finish(reject(state));
   }
   const result=output.trim();
   if(result==='__NULL__')return finish(null,null);
   if(!/^(?:t|f|[1-9][0-9]{0,18}|DIAGNOSTIC_VERIFIED|DENIED|REJECTED|REVOKED)$/.test(result))return finish(reject('RESULT'));
   finish(null,result);
  });
  child.stdin.on('error',()=>abort());
  child.stdin.end(script);
 });
}
function createExecutors({publisher,verifier,maxConcurrent=4,statementMs=1500,clientMs=2800}={},tls=null){
 if(process.env.SCT_I14_DISPOSABLE_CI!=='1'||!loginOk(publisher)||!loginOk(verifier)||publisher.name===verifier.name||publisher.password===verifier.password||
  !integer(maxConcurrent,1,8)||!integer(statementMs,200,2000)||!integer(clientMs,2300,2900)||clientMs<=statementMs+300)throw reject('CONFIG');
 function executor(l,role,allowed,needsIdentity){
  const credentials=Object.freeze({name:l.name,password:l.password});let active=0;
  return async(statement,args,id)=>{
   if(process.env.SCT_I14_DISPOSABLE_CI!=='1'||!allowed.has(statement)||!Array.isArray(args)||args.length!==types.get(statement).length)throw reject('QUERY');
   if(needsIdentity?(!uuid(id?.accountId)||!uuid(id?.sessionId)||args[0]!==id.accountId||args[2]!==id.sessionId):id!==undefined)throw reject('IDENTITY');
   // Copy inputs before any await; no caller can change identity or parameters in flight.
   const values=[...args];values.forEach(bind);
   const identity=needsIdentity?Object.freeze({accountId:id.accountId,sessionId:id.sessionId}):null;
   if(active>=maxConcurrent)throw reject('BUSY');
   active++;
   try{return await run(credentials,role,statement,values,identity,{statementMs,clientMs,tls});}
   finally{active--;}
  };
 }
 return Object.freeze({publisherQuery:executor(publisher,'sct_enroll_trust_ci',allowT,false),verifierQuery:executor(verifier,'sct_enroll_verify_ci',allowV,true)});
}

export function createRestrictedLocalPgExecutors(config={}){
 return createExecutors(config,null);
}
// No hosted endpoint or TLS opt-out is accepted by this factory. The alternate
// local hostname and CA exist solely for negative certificate tests.
export function createRestrictedTlsPgExecutors(config={}){
 if(process.env.SCT_I14_DISPOSABLE_CI!=='1'||process.env.GITHUB_ACTIONS!=='true')throw reject('CONFIG');
 const {caFile,hostname='sct-db.test',...connection}=config;
 const root=process.env.SCT_I14_TLS_DIR;
 if(!root||typeof caFile!=='string'||!['sct-db.test','sct-db-mismatch.test'].includes(hostname))throw reject('TLS_CONFIG');
 try{
  const dir=realpathSync(root),stat=lstatSync(caFile);
  if(dirname(resolve(caFile))!==dir||realpathSync(caFile)!==resolve(caFile)||!stat.isFile()||stat.size<1||stat.size>65536||!['ca.pem','wrong-ca.pem'].includes(caFile.split('/').at(-1)))throw reject('TLS_CONFIG');
 }catch{throw reject('TLS_CONFIG');}
 return createExecutors(connection,Object.freeze({caFile,hostname}));
}
