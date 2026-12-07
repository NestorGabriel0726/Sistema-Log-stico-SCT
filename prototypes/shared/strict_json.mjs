// Offline diagnostic parser. Reject duplicate decoded keys before interpretation.
export function parseStrictJson(text, {maxBytes=4194304, maxDepth=16, maxNodes=500000}={}) {
  const deny=()=>{throw new Error('INVALID_FIXTURE_JSON');};
  if(typeof text!=='string'||!Number.isSafeInteger(maxBytes)||maxBytes<1||maxBytes>4194304||!Number.isSafeInteger(maxDepth)||maxDepth<1||maxDepth>32||!Number.isSafeInteger(maxNodes)||maxNodes<1||maxNodes>500000||Buffer.byteLength(text,'utf8')>maxBytes)deny();
  let i=0,nodes=0;
  const ws=()=>{while(i<text.length&&(/[\x20\t\r\n]/).test(text[i]))i++;};
  function string(){
    if(text[i]!=='"')deny();const start=i++;
    while(i<text.length){const c=text[i++];if(c==='\\'){if(i>=text.length)deny();i++;continue;}if(c==='"')return JSON.parse(text.slice(start,i));}
    deny();
  }
  const primitive=/(?:true|false|null|-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?)/y;
  function value(depth){
    if(depth>maxDepth||++nodes>maxNodes)deny();ws();const c=text[i];
    if(c==='"'){string();return;}
    if(c==='{'||c==='['){
      const object=c==='{',end=object?'}':']',keys=new Set();i++;ws();if(text[i]===end){i++;return;}
      while(true){ws();if(object){const key=string();if(keys.has(key))deny();keys.add(key);ws();if(text[i++]!==':')deny();}
        value(depth+1);ws();const next=text[i++];if(next===end)return;if(next!==',')deny();}
    }
    primitive.lastIndex=i;const match=primitive.exec(text);if(!match)deny();i=primitive.lastIndex;
  }
  value(0);ws();if(i!==text.length)deny();return JSON.parse(text);
}
