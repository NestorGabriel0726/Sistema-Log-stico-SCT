import { loopbackAdapter, runWorker } from '../../functions/push-notification/worker.mjs';
const U='e3660000-0000-4000-8000-000000000001';
const E='e3660000-0000-4000-8000-000000000003';
const S='e3660000-0000-4000-8000-000000000005';
const role='sct_push_worker_simulated';
const auth="SET LOCAL ROLE authenticated; SET LOCAL request.jwt.claim.sub='"+U+"'; SET LOCAL request.jwt.claims='"+JSON.stringify({sub:U,role:'authenticated',session_id:S})+"';";
const decoder=new TextDecoder();
function eq(a,b,label){if(JSON.stringify(a)!==JSON.stringify(b))throw new Error(label);}
function ok(v,label){if(!v)throw new Error(label);}
function qid(value){if(typeof value!=='string'||!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(value))throw new Error('invalid opaque handle');return "'"+value+"'";}
async function query(sql, asWorker=false, expectDenied=false){
  // Hard-coded disposable CI database only. Never read an external DSN.
  const result=await new Deno.Command('psql',{args:['-X','-q','-t','-A','-v','ON_ERROR_STOP=1','-v','VERBOSITY=verbose','-h','127.0.0.1','-p','54322','-U','postgres','-d','postgres','-c',"BEGIN; SET LOCAL statement_timeout='4s'; "+(asWorker?"SET LOCAL ROLE "+role+"; ":"")+sql+"; COMMIT;"],env:{PGPASSWORD:'postgres',PGCONNECT_TIMEOUT:'3'},stdout:'piped',stderr:'piped',signal:AbortSignal.timeout(8000)}).output();
  if(expectDenied){ok(!result.success&&decoder.decode(result.stderr).includes('42501'),'expected database ACL denial');return '';}
  if(!result.success)throw new Error('isolated database operation failed');
  return decoder.decode(result.stdout).trim();
}
async function wrapped(name,args=''){return JSON.parse(await query("SELECT coalesce(to_jsonb(sct_push_private."+name+"("+args+")),'null'::jsonb)",true));}
const repo={
  acquire:()=>wrapped('worker_acquire'),
  maintain:r=>wrapped('worker_maintain',qid(r)),
  claim:r=>wrapped('worker_claim',qid(r)),
  begin:(r,j)=>wrapped('worker_begin',[qid(r),qid(j.id),qid(j.lease)].join(',')),
  finish:(r,j,o)=>{if(!['accepted','transient','configuration','unregistered','invalid_argument','ambiguous'].includes(o.kind)||!(o.delay===null||Number.isInteger(o.delay)&&o.delay>=60&&o.delay<=900))throw new Error('invalid classification');
    return wrapped('worker_finish',[qid(r),qid(j.id),qid(j.lease),"'"+o.kind+"'",o.delay??'NULL'].join(','));},
  release:r=>wrapped('worker_release',qid(r)),
};
async function emit(key){if(!/^[a-z]+$/.test(key))throw new Error('invalid fixture key');await query("SELECT sct_notification_private.emit('"+E+"',NULL,'ACCESS_CHANGED','ACCESS','{}','r366:"+key+"','"+U+"')");}
async function state(key){return query("SELECT j.state FROM sct_push_private.jobs j JOIN public.notifications n ON n.id=j.notification_id WHERE n.occurrence_key='r366:"+key+"'");}
Deno.test('R3.6-D restricted PostgreSQL worker and actual loopback provider',async()=>{
  // All previous regression checks have completed in this disposable stack.
  // Clear only queue fixtures to make global worker ordering deterministic.
  await query("DELETE FROM sct_push_private.outbox; "+`INSERT INTO auth.users(id,email) VALUES ('e3660000-0000-4000-8000-000000000001','r366-a@example.test');
INSERT INTO public.profiles(id,email,full_name) SELECT id,email,email FROM auth.users WHERE id='e3660000-0000-4000-8000-000000000001' ON CONFLICT(id) DO NOTHING;
INSERT INTO public.congregations(id,name,city,state) VALUES ('e3660000-0000-4000-8000-000000000003','R36D fixture','Salvador','BA');
INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES ('e3660000-0000-4000-8000-000000000003','e3660000-0000-4000-8000-000000000001','ADMIN','ACTIVE');
INSERT INTO auth.sessions(id,user_id,created_at,updated_at) VALUES ('e3660000-0000-4000-8000-000000000005','e3660000-0000-4000-8000-000000000001',now(),now());`);
  await query(auth+"SELECT public.select_secure_notification_device_context('"+E+"',0,0); SELECT public.set_notification_device_consent('"+E+"',1,0,true)");
  const challenge=await query(auth+"SELECT public.begin_notification_device_proof('"+E+"',1,1,'ANDROID','r366-synthetic-endpoint')");
  const nonce=await query("SELECT sct_device_private.simulate_proof_delivery("+qid(challenge)+",'r366-synthetic-endpoint')");
  ok(/^[0-9a-f]{64}$/.test(nonce),'simulated nonce format');
  eq(await query(auth+"SELECT public.complete_notification_device_proof('"+E+"',1,1,"+qid(challenge)+",'"+nonce+"')"),'2','proof complete');
  await query("SELECT id FROM sct_push_private.jobs LIMIT 1",true,true);
  await query("SELECT token_cipher FROM sct_device_private.proven_simulated LIMIT 1",true,true);
  await query("SELECT * FROM sct_push_private.claim(1,NULL)",true,true);
  await query("UPDATE sct_push_private.worker_control SET circuit_open=false",true,true);
  const runs=await Promise.all([repo.acquire(),repo.acquire()]);
  const winners=runs.filter(x=>x!==null);
  eq(winners.length,1,'one concurrent worker run');
  ok(await repo.release(winners[0]),'release winner');
  console.log('PASS: R3.6-D concurrent restricted service identity and denied direct access');
  let status=200,header=null,calls=0,invalid=false,code=null;
  const server=Deno.serve({hostname:'127.0.0.1',port:0,onListen:()=>{}},async req=>{
    calls++;
    if(req.method!=='POST'||new URL(req.url).pathname!=='/simulate'||await req.text()!=='{"kind":"SCT_WAKEUP_SIMULATED"}'||req.headers.has('authorization'))invalid=true;
    const headers=new Headers();
    if(header!==null)headers.set('Retry-After',header);
    if(code!==null)headers.set('X-Simulated-Code',code);
    return new Response('synthetic-response-body-not-for-logs',{status,headers});
  });
  try{
    const adapter=loopbackAdapter('http://127.0.0.1:'+server.addr.port+'/simulate');
    const run=()=>runWorker({repo,adapter,enabled:true,limit:1,random:()=>0});
    await emit('accepted');
    eq((await run()).metrics.accepted,1,'positive simulated HTTP');
    eq(await state('accepted'),'simulated_completed','simulated completion persisted');
    eq(await query("SELECT (read_at IS NULL)::text FROM public.notifications WHERE occurrence_key='r366:accepted'"),'true','notice remains unread');
    status=429;header='700';
    await emit('retry');
    eq((await run()).metrics.transient,1,'HTTP quota retry');
    eq(await state('retry'),'retry_wait','retry persisted');
    eq(await query("SELECT (j.available_at>clock_timestamp()+interval '680 seconds')::text FROM sct_push_private.jobs j JOIN public.notifications n ON n.id=j.notification_id WHERE n.occurrence_key='r366:retry'"),'true','Retry-After not shortened');
    const before=calls;
    eq((await run()).metrics.started,0,'not due');
    eq(calls,before,'no early HTTP');
    status=503;header='9000';
    await emit('expired');
    eq((await run()).metrics.expired,1,'retry beyond TTL expires');
    eq(await state('expired'),'expired','expired persisted');
    status=400;header=null;code='INVALID_ARGUMENT';
    await emit('payload');
    eq((await run()).metrics.invalid_argument,1,'generic payload failure');
    eq(await query("SELECT count(*) FROM sct_device_private.simulated_verified_bindings WHERE session_id='"+S+"'"),'1','proof retained');
    status=403;code=null;
    await emit('breaker');
    eq((await run()).status,'circuit_open','configuration opens circuit');
    await emit('blocked');
    const stopped=calls;
    eq((await run()).status,'unavailable','breaker persists after run');
    eq(calls,stopped,'no HTTP after breaker');
    eq(await query("SELECT count(*) FROM sct_device_private.active_bindings"),'0','no real destinations');
    ok(!invalid,'fake endpoint received only fixed wakeup');
    console.log('PASS: R3.6-D live restricted worker, loopback HTTP, Retry-After, redacted payload and persistent circuit, zero real destinations');
  }finally{await server.shutdown();await server.finished;}
});
