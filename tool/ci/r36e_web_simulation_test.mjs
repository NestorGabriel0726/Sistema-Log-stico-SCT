import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';

const sw=readFileSync(new URL('../../web/sct-push-simulation/sw.js',import.meta.url),'utf8');
const bridge=readFileSync(new URL('../../web/sct_push_simulator.js',import.meta.url),'utf8');
test('R3.6-E worker accepts only fixed same-origin local message',()=>{
  const handlers={}, responses=[];
  const self={location:{hostname:'127.0.0.1',origin:'http://127.0.0.1:8080'},addEventListener:(n,h)=>handlers[n]=h};
  runInNewContext(sw,{self,URL});
  assert.deepEqual(Object.keys(handlers).sort(),['install','message']);
  const send=(data,source={url:'http://127.0.0.1:8080/app'},ports=[{postMessage:v=>responses.push(v)}])=>handlers.message({data,source,ports});
  send({kind:'SCT_SIMULATE_WAKEUP',eventId:'forbidden'});
  send({kind:'SCT_SIMULATE_WAKEUP'},{url:'https://example.test'});
  send({kind:'SCT_SIMULATE_WAKEUP'},null);
  send({kind:'SCT_SIMULATE_WAKEUP'},undefined,[]);
  assert.equal(responses.length,0);
  send({kind:'SCT_SIMULATE_WAKEUP'});
  assert.equal(JSON.stringify(responses), '[{"kind":"SCT_WAKEUP_SIMULATED"}]');
});
test('R3.6-E hosted page cannot register simulator',async()=>{
  let registrations=0;
  const context={location:{hostname:'example.test'},isSecureContext:true,navigator:{serviceWorker:{register:()=>{registrations++;}}}};
  runInNewContext(bridge,context);
  assert.equal(await context.sctRequestSimulatedWakeup(),false);
  assert.equal(registrations,0);
});
test('R3.6-E loopback bridge narrow scope and unregister',async()=>{
  let registrationArgs, unregistered=0, posted;
  class Channel {
    constructor(){this.port1={close(){}};this.port2={close(){},send:value=>this.port1.onmessage({data:value})};}
  }
  const origin='http://127.0.0.1:8080';
  const active={scriptURL:origin+'/app/sct-push-simulation/sw.js',postMessage:(value,ports)=>{posted=value;ports[0].send({kind:'SCT_WAKEUP_SIMULATED'});}};
  const context={location:{hostname:'127.0.0.1',origin},isSecureContext:true,document:{baseURI:origin+'/app/'},URL,MessageChannel:Channel,setTimeout,clearTimeout,
    navigator:{serviceWorker:{register:async(...args)=>{registrationArgs=args;return {active,unregister:async()=>{unregistered++;}};}}}};
  runInNewContext(bridge,context);
  assert.equal(await context.sctRequestSimulatedWakeup(),true);
  assert.equal(registrationArgs[0],active.scriptURL);
  assert.equal(registrationArgs[1].scope,origin+'/app/sct-push-simulation/');
  assert.equal(JSON.stringify(posted),'{"kind":"SCT_SIMULATE_WAKEUP"}');
  assert.equal(unregistered,1);
});
