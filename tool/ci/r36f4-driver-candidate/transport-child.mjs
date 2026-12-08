// One private operation per process; no listener, file or external network.
import {createDisposableDenoExecutor} from './adapter.mjs';
import {validateEnvelope} from './custody.mjs';
const codes=['CONFIG','QUERY','IDENTITY','PARAMETER','BUSY','42501','28P01','28000','57014','55P03','22P02','23514','TLS','RESULT','TIMEOUT','DATABASE','CLOSE'];
try{
 const chunks=[];let size=0;const b=new Uint8Array(4096);
 for(;;){const n=await Deno.stdin.read(b);if(n===null)break;size+=n;if(size>16384)throw Error('INPUT');chunks.push(b.slice(0,n));}
 const bytes=new Uint8Array(size);let off=0;for(const c of chunks){bytes.set(c,off);off+=c.length;}
 const f=validateEnvelope(JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bytes)));
 const c=await createDisposableDenoExecutor({kind:f.kind,credential:f.credential,ca:f.ca});
 const result=await c(f.statement,f.args,f.id);
 console.log(JSON.stringify({ok:true,result}));
}catch(e){
 console.log(JSON.stringify({ok:false,code:codes.includes(e?.code)?e.code:'DATABASE'}));
}
