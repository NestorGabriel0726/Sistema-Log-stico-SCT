import test from 'node:test';
import assert from 'node:assert/strict';
import {parseStrictJson} from './strict_json.mjs';
import {createFixtureRevocationCache,I13_PROTOTYPE} from '../i13/revocation_cache.mjs';
const reply=body=>({status:200,url:I13_PROTOTYPE.officialUrl,redirected:false,contentType:'application/json',body});
function setup(){let body='{"entries":{}}';const cache=createFixtureRevocationCache({simulateResponse:async()=>reply(body)});return {cache,set:v=>body=v};}
const denied=async body=>{const s=setup();await s.cache.refresh();s.set(body);await assert.rejects(s.cache.refresh(),{message:'I13_REVOCATION_UNAVAILABLE'});assert.equal(s.cache.status().available,false);assert.throws(()=>s.cache.assertAllowed([{serialNumber:'ab'}]));};
test('valid JSON preserves structure and escaped strings',()=>{const raw='{"entries":{"ab":{"status":"REVOKED","comment":"a\\\"b\\\\c"}},"other":[true,false,null,1.25e-2]}';assert.deepEqual(parseStrictJson(raw),JSON.parse(raw));});
test('duplicate top-level entries cannot overwrite revocations',()=>denied('{"entries":{"ab":{"status":"REVOKED"}},"entries":{}}'));
test('duplicate escaped names also reject',()=>denied('{"entries":{"ab":{"status":"REVOKED"}},"entr\\u0069es":{}}'));
test('duplicate serial members reject rather than choose last',()=>denied('{"entries":{"ab":{"status":"REVOKED"},"ab":{"status":"UNREVOKED"}}}'));
test('duplicate status members reject',()=>denied('{"entries":{"ab":{"status":"REVOKED","st\\u0061tus":"UNREVOKED"}}}'));
test('different spelling of same serial is rejected even with equal status',async()=>{for(const alias of ['AB','00ab','0xAB'])await denied(JSON.stringify({entries:{ab:{status:'REVOKED'},[alias]:{status:'REVOKED'}}}));});
test('conflicting normalized serial status rejects',()=>denied('{"entries":{"0xAB":{"status":"REVOKED"},"000ab":{"status":"UNREVOKED"}}}'));
test('invalid syntax, invalid escape, trailing content and trailing comma reject',()=>{for(const raw of ['{"x":01}','{"x":"\\q"}','{}{}','{"x":1,}','[1,]','{"x":truefalse}','{"x":"\\u00zz"}'])assert.throws(()=>parseStrictJson(raw));});
test('depth, byte size, value count bounded',()=>{assert.throws(()=>parseStrictJson('[[[0]]]',{maxDepth:2}));assert.throws(()=>parseStrictJson('"é"',{maxBytes:3}));assert.throws(()=>parseStrictJson('[0,1,2]',{maxNodes:3}));});
test('distinct keys in distinct nested objects do not collide',()=>assert.deepEqual(parseStrictJson('{"a":{"x":1},"b":{"x":2}}'),{a:{x:1},b:{x:2}}));
test('valid normalized revoked and suspended certificate still denied',async()=>{const s=setup();s.set('{"entries":{"0xAB":{"status":"REVOKED"},"00cd":{"status":"SUSPENDED"}}}');await s.cache.refresh();for(const serialNumber of ['ab','CD'])assert.throws(()=>s.cache.assertAllowed([{serialNumber}]));assert.equal(s.cache.assertAllowed([{serialNumber:'ee'}]),true);});
test('invalid and absent entries deny',async()=>{for(const raw of ['{}','{"entries":null}','{"entries":[]}','{"entries":{"__proto__":{"status":"REVOKED"}}}'])await denied(raw);});
