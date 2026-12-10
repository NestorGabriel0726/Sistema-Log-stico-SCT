// One private Node operation per process; no listener, file write or off-host network.
import {createDisposableNodeExecutor} from './adapter-node.mjs';
import {validateEnvelope} from './custody.mjs';
import {stdin} from 'node:process';
const codes=['CONFIG','QUERY','IDENTITY','PARAMETER','BUSY','42501','28P01','28000','57014','55P03','22P02','23514','TLS','RESULT','TIMEOUT','DATABASE','CLOSE'];
try{
 const chunks=[];let size=0;
 for await(const chunk of stdin){size+=chunk.length;if(size>16384)throw Error('INPUT');chunks.push(chunk);}
 const f=validateEnvelope(JSON.parse(Buffer.concat(chunks).toString('utf8')));
 const c=await createDisposableNodeExecutor({kind:f.kind,credential:f.credential,ca:f.ca});
 const result=await c(f.statement,f.args,f.id);
 console.log(JSON.stringify({ok:true,result}));
}catch(e){
 console.log(JSON.stringify({ok:false,code:codes.includes(e?.code)?e.code:'DATABASE'}));
}
