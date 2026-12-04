import { classify, loopbackAdapter, runWorker } from './worker.mjs';
function eq(actual, expected) { if (JSON.stringify(actual) !== JSON.stringify(expected)) throw new Error('assertion mismatch'); }
function ok(value) { if (!value) throw new Error('assertion false'); }
function fixture(overrides = {}) {
  const calls = [];
  let jobs = 2;
  const repo = { acquire: async () => { calls.push('acquire'); return 'run'; }, maintain: async () => { calls.push('maintain'); }, claim: async () => jobs-- > 0 ? { id: 'opaque', lease: 'fence' } : null, begin: async () => { calls.push('begin'); return 1; }, finish: async (_, __, result) => { calls.push(result.kind); return ({accepted:'simulated_completed',transient:'retry_wait',ambiguous:'ambiguous'})[result.kind] ?? 'permanent_failure'; }, release: async () => { calls.push('release'); }, ...overrides };
  return { repo, calls };
}
Deno.test('R3.6-D classification and Retry-After', () => {
  const zero = () => 0;
  eq(classify({status:200}, 1), {kind:'accepted',delay:null});
  eq(classify({status:401}, 1).kind,'configuration');
  eq(classify({status:403}, 1).kind,'configuration');
  eq(classify({status:404,code:'UNREGISTERED'}, 1).kind,'unregistered');
  eq(classify({status:400,code:'INVALID_ARGUMENT'}, 1).kind,'invalid_argument');
  eq(classify({status:404}, 1).kind,'ambiguous');
  eq(classify({status:500}, 1).kind,'ambiguous');
  for (let i=1;i<=4;i++) eq(classify({status:503},i,0,zero).delay,60*2**(i-1));
  eq(classify({status:429,retryAfter:'700'},1,0,zero).delay,700);
  eq(classify({status:429,retryAfter:'9999999'},1,0,zero).delay,900);
  eq(classify({status:503,retryAfter:'Thu, 01 Jan 1970 00:02:00 GMT'},1,0,zero).delay,120);
  eq(classify({status:429},1,0,()=>0.9).delay,87);
});
Deno.test('R3.6-D disabled and denied begin never invoke adapter', async () => {
  const {repo,calls}=fixture({begin:async()=>null});
  let sent=0;
  const adapter=async()=>{sent++;return {status:200};};
  eq((await runWorker({repo,adapter})).status,'disabled');
  eq(calls,[]);
  const result=await runWorker({repo,adapter,enabled:true});
  eq(result.metrics.suppressed,2);eq(sent,0);
});
Deno.test('R3.6-D circuit stops immediately and releases', async () => {
  const {repo,calls}=fixture();let sent=0;
  const result=await runWorker({repo,enabled:true,adapter:async()=>{sent++;return {status:403};}});
  eq(result.status,'circuit_open');eq(sent,1);eq(calls,['acquire','maintain','begin','configuration','release']);
});
Deno.test('R3.6-D timeout and exception ambiguous, redacted summary', async () => {
  const {repo,calls}=fixture();
  const result=await runWorker({repo,enabled:true,limit:1,timeoutMs:5,adapter:async(signal)=>{await new Promise(resolve=>signal.addEventListener('abort',resolve,{once:true}));throw new Error('synthetic-secret');}});
  eq(result.metrics.ambiguous,1);eq(calls,['acquire','maintain','begin','ambiguous','release']);
  ok(!JSON.stringify(result).includes('synthetic-secret'));
  const bad=fixture({finish:async()=>{throw new Error('secret');}});
  const failed=await runWorker({repo:bad.repo,enabled:true,adapter:async()=>({status:200})});
  eq(failed.status,'failed');ok(!JSON.stringify(failed).includes('secret'));
});
Deno.test('R3.6-D stale completion and budget fence', async () => {
  const {repo}=fixture({finish:async()=>false});
  eq((await runWorker({repo,enabled:true,limit:1,adapter:async()=>({status:200})})).metrics.stale,1);
  let sent=0, ticks=0;
  const late=fixture();
  await runWorker({repo:late.repo,enabled:true,clock:()=>ticks++===0?0:44000,adapter:async()=>{sent++;return {status:200};}});
  eq(sent,0);
});
Deno.test('R3.6-D loopback restriction', () => {
  for(const endpoint of ['https://127.0.0.1:80/simulate','http://example.test:80/simulate','http://127.0.0.1:1234/else','http://user@127.0.0.1:1234/simulate']) {
    let denied=false;try{loopbackAdapter(endpoint);}catch(_){denied=true;}ok(denied);
  }
});

Deno.test('R3.6-D repository uses fixed parameterized restricted contracts', async () => {
  const {createRestrictedWorkerRepository}=await import('./repository.mjs');
  const calls=[];
  const repo=createRestrictedWorkerRepository(async(sql,params)=>{calls.push([sql,params]);return 1;});
  const id='e3650000-0000-4000-8000-000000000001';
  await repo.begin(id,{id,lease:id});
  ok(calls[0][0].includes('worker_begin($1::uuid,$2::uuid,$3::uuid)'));
  eq(calls[0][1],[id,id,id]);
  let denied=false;try{await repo.claim("x'); DROP TABLE jobs; --");}catch(_){denied=true;}ok(denied);
  denied=false;try{await repo.finish(id,{id,lease:id},{kind:'transient',delay:10});}catch(_){denied=true;}ok(denied);
  eq(calls.length,1);
});
