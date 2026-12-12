'use strict';
// Disposable native Storage expiry proof. Run only inside the pinned local
// Storage service container; never a worker command or hosted maintenance job.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
async function main() {
  assert.equal(process.env.SCT_R54_NATIVE_EXPIRY_CI,'1');
  assert.equal(process.env.STORAGE_BACKEND,'file');
  const [resource, receipt, mode] = process.argv.slice(1);
  assert.match(receipt,/^[0-9a-f-]{36}\/[0-9a-f-]{36}\/54000000-0000-4000-8000-00000000001[02]\.png$/);
  assert.match(resource,/^[A-Za-z0-9_-]+$/);
  assert.ok(['missing_body','unfinished'].includes(mode));
  const decoded = Buffer.from(resource,'base64url').toString('utf8');
  const base = 'payment-receipts/'+receipt;
  assert.ok(decoded.startsWith(base));
  assert.match(decoded.slice(base.length),/^(?:\/|-\$v-)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/);
  const {getConfig} = require('/app/dist/config.js');
  const {FileStore} = require('/app/dist/storage/protocols/tus/file-store.js');
  const {storageFilePath,storageS3Bucket,tusUrlExpiryMs} = getConfig();
  assert.ok(path.isAbsolute(storageFilePath));
  assert.ok(Number.isSafeInteger(tusUrlExpiryMs) && tusUrlExpiryMs>0);
  const directory=path.join(storageFilePath,storageS3Bucket);
  const store=new FileStore({directory,expirationPeriodInMilliseconds:tusUrlExpiryMs});
  // Only inspect tenant directory names to resolve this exact synthetic ID.
  // Never list or sweep unrelated sessions.
  const matches=[];
  for(const entry of fs.readdirSync(directory,{withFileTypes:true})) {
    if(!entry.isDirectory() || !/^[A-Za-z0-9_-]+$/.test(entry.name)) continue;
    const id=entry.name+'/'+decoded;
    const body=path.join(directory,id);
    if(fs.existsSync(body+'.json')) matches.push({id,body});
  }
  assert.equal(matches.length,1);
  const {id,body}=matches[0];
  const meta=await store.configstore.get(id);
  assert.equal(meta.id,id);
  assert.ok(Number.isSafeInteger(meta.size) && meta.size>0);
  const created=Date.parse(meta.creation_date);
  const RealDate=Date;
  const now=RealDate.now();
  assert.ok(Number.isFinite(created) && created<=now && now-created<tusUrlExpiryMs);
  const actualBody=fs.existsSync(body);
  if(mode==='missing_body') assert.equal(actualBody,false);
  else {
    assert.equal(actualBody,true);
    assert.ok(fs.statSync(body).size<meta.size);
  }
  // Scope the native method to one existing record. Keep its actual
  // configstore get/delete and file backend intact.
  store.configstore.list=async()=>[id];
  assert.equal(await store.deleteExpired(),0);
  assert.ok(fs.existsSync(body+'.json'));
  assert.equal(fs.existsSync(body),actualBody);
  // Simulated future clock ONLY in this disposable child; the configured
  // expiry interval is not shortened and the service clock is unchanged.
  const future=created+tusUrlExpiryMs+1;
  global.Date=class extends RealDate {
    constructor(...args) {super(...(args.length?args:[future]));}
    static now(){return future;}
  };
  try {
    assert.equal(await store.deleteExpired(),mode==='unfinished'?1:0);
  } finally {global.Date=RealDate;}
  assert.equal(fs.existsSync(body),false);
  assert.equal(fs.existsSync(body+'.json'),false);
  console.log('PASS: R54 native expiry '+mode+' configured grace preserved exact resource');
}
main().then(()=>process.exit(0),()=>{console.error('R54_NATIVE_EXPIRY_FAILURE');process.exit(1);});
