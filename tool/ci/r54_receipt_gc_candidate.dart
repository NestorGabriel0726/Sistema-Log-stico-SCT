part of 'realtime_private_r21_live_test.dart';

// Disposable E2 acceptance. Privileged credentials are sourced only from
// the fixed loopback CLI stack and never emitted, persisted or shipped.
Future<String> _r54LocalStorageKey() async {
  if (Platform.environment['GITHUB_ACTIONS']!='true' ||
      Platform.environment['SCT_R21_LIVE_TEST']!='1' ||
      Platform.environment['SCT_R5_INTEGRATED']!='1') {
    throw StateError('R54 isolated CI required');
  }
  final result=await Process.run('supabase',['status','-o','env']);
  if(result.exitCode!=0) throw StateError('R54 local status failed');
  final values=<String,String>{};
  for(final line in (result.stdout as String).split('\n')) {
    final match=RegExp(r'^([A-Z_]+)=(?:"([^"]*)"|([^\s]+))$').firstMatch(line.trim());
    if(match!=null) values[match.group(1)!]=match.group(2)??match.group(3)!;
  }
  if(values['API_URL']!=_url) throw StateError('R54 nonlocal storage denied');
  final key=values['SERVICE_ROLE_KEY'];
  if(key==null || key.isEmpty) throw StateError('R54 local service key missing');
  return key;
}

// Force real lock contention in both orders, not sequential simulations.
// No timeout is enlarged and no process survives an assertion failure.
Future<Object> _r54GcRace(String first,String second) async {
  final holder=await Process.start('psql',[
    '-XAtq','-w','-h','127.0.0.1','-p','54322','-U','postgres','-d','postgres',
    '-v','ON_ERROR_STOP=1',
  ],environment:{'PGPASSWORD':'postgres'});
  final output=StreamIterator(holder.stdout.transform(utf8.decoder).transform(const LineSplitter()));
  final stderrDone=holder.stderr.drain<void>();
  Future<Object>? pending;
  try {
    holder.stdin.writeln("BEGIN; $first; SELECT 'R54_GC_READY';");
    await holder.stdin.flush();
    var ready=false;
    for(var i=0;i<3;i++) {
      if(!await output.moveNext().timeout(const Duration(seconds:3))) break;
      if(output.current=='R54_GC_READY') {ready=true;break;}
    }
    expect(ready,isTrue);
    pending=_sql("SET application_name='r54_gc_contender'; $second")
      .then<Object>((v)=>v,onError:(Object e,StackTrace _)=>e);
    final watch=Stopwatch()..start();
    var blocked=false;
    while(watch.elapsed<const Duration(seconds:4)) {
      if(await _sql("SELECT count(*) FROM pg_stat_activity WHERE application_name='r54_gc_contender' AND wait_event_type='Lock'")=='1') {
        blocked=true;break;
      }
      await Future<void>.delayed(const Duration(milliseconds:40));
    }
    expect(blocked,isTrue,reason:'R54 real independent lock contention');
    holder.stdin.writeln("COMMIT; SELECT 'R54_GC_COMMITTED';");
    await holder.stdin.flush();
    expect(await output.moveNext().timeout(const Duration(seconds:3)),isTrue);
    expect(output.current,'R54_GC_COMMITTED');
  } finally {
    try {
      await holder.stdin.close();
      await holder.exitCode.timeout(const Duration(seconds:5));
    } finally {
      holder.kill();
      await output.cancel();
      await stderrDone;
    }
  }
  return await pending;
}

Future<void> _verifyR54GcCandidate({
  required _R5Actor coordinator, required _R5Actor helper,
  required String eventId, required String activePayment,
  required String orphanPath, required List<String> historicalPaths,
  required List<int> bytes, required String digest,
  required Future<String> Function() ledger,
}) async {
  final key=await _r54LocalStorageKey();
  // The release migration is installed by the disposable CLI before this journey.
  expect(await _sql('SELECT count(*) FROM supabase_migrations.schema_migrations'),'83');
  expect(await _sql("SELECT count(*) FROM supabase_migrations.schema_migrations "
    "WHERE version='20261213005021'"),'1');
  expect(await _sql("SELECT count(*) FROM supabase_migrations.schema_migrations "
    "WHERE version IN ('20261212151320','20261212212959')"),'2');
  expect(await _sql("SELECT count(*) FROM pg_policies WHERE schemaname='public' "
    "AND tablename IN ('passages','event_passengers','passage_passengers','passenger_days') "
    "AND qual LIKE '%sct_financial_snapshot_executor%' AND qual LIKE '%events%'"),'4');
  stdout.writeln('PASS: R54 receipt GC M81 and M82 installed exact history and optimized policies');
  const schema='sct_receipt_gc_private';
  expect(await _sql("SELECT count(*) FROM pg_namespace WHERE nspname='$schema' AND NOT has_schema_privilege('authenticated',oid,'USAGE') AND NOT has_schema_privilege('anon',oid,'USAGE') AND NOT has_schema_privilege('service_role',oid,'USAGE')"),'1');
  expect(await _sql("SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='$schema' AND p.proname IN ('claim','ready','complete','touch','reference_guard') AND (has_function_privilege('authenticated',p.oid,'EXECUTE') OR has_function_privilege('anon',p.oid,'EXECUTE') OR has_function_privilege('service_role',p.oid,'EXECUTE'))"),'0');
  Future<String> claim(String path,{bool grace=true})=>_sql(
    grace?"SELECT $schema.claim('$path')":"SELECT $schema.claim('$path',interval '0 seconds')");
  Future<String> ready(String path)=>_sql("SELECT $schema.ready('$path')::int");
  Future<String> complete(String path)=>_sql("SELECT $schema.complete('$path')::int");
  Future<String> countRefs(String path)=>_sql("SELECT count(*) FROM public.payment_receipts WHERE storage_path='$path'");
  final bucket=coordinator.client.storage.from(SupabaseReceiptsRepository.bucket);
  final reader=helper.client.storage.from(SupabaseReceiptsRepository.bucket);
  Future<void> sameBytes(String path) async {
    final data=await reader.download(path);
    expect(data,bytes);
    expect(sha256.convert(data).toString(),digest);
  }
  Future<void> put(String path)=>bucket.uploadBinary(path,base64Decode(base64Encode(bytes)),
    fileOptions:const FileOptions(contentType:'image/png',upsert:false)).then<void>((_) {});
  Map<String,dynamic> metadata(String path)=>{'payment_id':activePayment,
    'storage_path':path,'file_name':'r54-gc.png','mime_type':'image/png','uploaded_by':coordinator.id};
  String insertSql(String path)=>"INSERT INTO public.payment_receipts(payment_id,storage_path,file_name,mime_type,uploaded_by) VALUES ('$activePayment','$path','r54-gc.png','image/png','${coordinator.id}')";
  final before=await ledger();
  expect(await claim(orphanPath),'too_young');
  expect(await countRefs(orphanPath),'0');
  expect(await ready(orphanPath),'0');
  expect(await complete(orphanPath),'0');
  for(final path in historicalPaths) {
    expect(await claim(path,grace:false),'referenced');
    expect(await ready(path),'0');
    await sameBytes(path);
  }
  // An ordinary authenticated client must not be able to remove bytes.
  try {await bucket.remove([orphanPath]);} on StorageException catch (_) {}
  await sameBytes(orphanPath);
  expect(await ledger(),before);
  stdout.writeln('PASS: R54 E2 grace ACL client deletion denied and historical references protected');

  final firstPath='$eventId/$activePayment/54000000-0000-4000-8000-000000000001.png';
  final secondPath='$eventId/$activePayment/54000000-0000-4000-8000-000000000002.png';
  await put(firstPath);
  await put(secondPath);
  final first=await _r54GcRace(insertSql(firstPath),
    "SELECT $schema.claim('$firstPath',interval '0 seconds')");
  expect(first,'referenced');
  // Shared path, two distinct actual metadata rows; no reference is discarded.
  await coordinator.client.from('payment_receipts').insert(metadata(firstPath));
  expect(await countRefs(firstPath),'2');
  final sharedIds=await _sql("SELECT jsonb_agg(id ORDER BY id)::text FROM public.payment_receipts WHERE storage_path='$firstPath'");
  expect(await claim(firstPath,grace:false),'referenced');
  await sameBytes(firstPath);
  stdout.writeln('PASS: R54 E2 reference first concurrent claim denied and shared identities preserved');

  final second=await _r54GcRace("SELECT $schema.claim('$secondPath',interval '0 seconds')",
    insertSql(secondPath));
  expect(second,isA<_FixtureSqlFailure>());
  expect((second as _FixtureSqlFailure).state,'P0001');
  expect(await ready(secondPath),'1');
  expect(await countRefs(secondPath),'0');
  await _r5Denied(() async=>await coordinator.client.from('payment_receipts').insert(metadata(secondPath)),
    'R54_RECEIPT_PATH_RETIRED');
  expect(await claim(secondPath,grace:false),'already_retired');
  expect(await complete(secondPath),'0');
  stdout.writeln('PASS: R54 E2 claim first concurrent and authenticated late references denied');

  // Only the isolated privileged process sends the deletion, once per claim.
  // No SQL DELETE against storage.objects. On ambiguous response the fence
  // stays retired; no blind replay and no re-opening of the path.
  Future<void> removeClaimed(String path) async {
    stdout.writeln('R54_GC_STAGE remove_ready');
    expect(await ready(path),'1');
    final response=await http.delete(Uri.parse('$_url/storage/v1/object/payment-receipts'),
      headers:{'apikey':key,'Authorization':'Bearer $key','Content-Type':'application/json'},
      body:jsonEncode({'prefixes':[path]}));
    stdout.writeln('R54_GC_STAGE remove_http status=${response.statusCode}');
    expect(response.statusCode>=200 && response.statusCode<300,isTrue,
      reason:'R54 isolated Storage delete status');
    expect(await _sql("SELECT count(*) FROM storage.objects WHERE bucket_id='payment-receipts' AND name='$path'"),'0');
    var absent=false;
    try {await reader.download(path);} on StorageException catch(error) {
      absent=['400','404'].contains(error.statusCode.toString());
    }
    stdout.writeln('R54_GC_STAGE remove_absence');
    expect(absent,isTrue);
    expect(await complete(path),'1');
    expect(await complete(path),'0');
    expect(await claim(path,grace:false),'already_retired');
    expect(await countRefs(path),'0');
  }
  final preDeleteLedger=await ledger();
  expect(await claim(orphanPath,grace:false),'claimed');
  await removeClaimed(orphanPath);
  await removeClaimed(secondPath);
  var uploadDenied=false;
  try {await put(secondPath);} on StorageException catch(error) {
    final status=error.statusCode.toString();
    stdout.writeln('R54_GC_STAGE retired_upload status=$status');
    uploadDenied=['400','401','403'].contains(status);
  }
  expect(uploadDenied,isTrue,reason:'R54 retired upload path denied');
  expect(await _sql("SELECT count(*) FROM storage.objects WHERE bucket_id='payment-receipts' AND name='$secondPath'"),'0');
  stdout.writeln('R54_GC_STAGE protected_ledger');
  expect(await ledger(),preDeleteLedger);
  expect(await _sql("SELECT jsonb_agg(id ORDER BY id)::text FROM public.payment_receipts WHERE storage_path='$firstPath'"),sharedIds);
  stdout.writeln('R54_GC_STAGE protected_bytes');
  for(final path in [...historicalPaths,firstPath]) {await sameBytes(path);}
  stdout.writeln('PASS: R54 E2 real Storage deletion retired path no reuse and exact protected bytes history');

  // Real dedicated Auth identity, without service_role for E3.
  final authKey=await _localKey();
  final secret=List.generate(40,(_)=>Random.secure().nextInt(16).toRadixString(16)).join();
  final worker=SupabaseClient(_url,authKey,authOptions:AuthClientOptions(
    authFlowType:AuthFlowType.pkce,pkceAsyncStorage:_MemoryPkceStorage(),autoRefreshToken:false));
  try {
    final suffix=DateTime.now().microsecondsSinceEpoch;
    final email='r54-gc-$suffix@example.test';
    await worker.auth.signUp(email:email,password:secret);
    if(worker.auth.currentSession==null) {
      await worker.auth.signInWithPassword(email:email,password:secret);
    }
    final workerId=_r5Uuid(worker.auth.currentUser!.id);
    final workerBucket=worker.storage.from(SupabaseReceiptsRepository.bucket);
    final recoveryPath='$eventId/$activePayment/54000000-0000-4000-8000-000000000003.png';
    final uncertainPath='$eventId/$activePayment/54000000-0000-4000-8000-000000000004.png';
    await put(recoveryPath);
    await put(uncertainPath);
    final recoveryLedger=await ledger();
    await _sql("UPDATE $schema.worker_identity SET user_id='$workerId' WHERE singleton");
    var unverifiedDenied=false;
    try {await _sql("UPDATE $schema.worker_identity SET enabled=true WHERE singleton");}
    on _FixtureSqlFailure catch(error) {unverifiedDenied=error.state=='23514';}
    expect(unverifiedDenied,isTrue);
    // Synthetic activation evidence for the local native-expiry fixture only.
    await _sql("UPDATE $schema.worker_identity SET native_expiry_verified=true WHERE singleton");
    stdout.writeln('PASS: R54 M81 unverified expiry activation denied');
    expect(await claim(recoveryPath,grace:false),'claimed');
    expect(await claim(uncertainPath,grace:false),'claimed');
    Future<String> dispatch(String p)=>_sql("SELECT $schema.begin_dispatch('$p')::int");
    Future<String> recover(String p)=>_sql("SELECT $schema.recover('$p')");
    expect(await recover(recoveryPath),'awaiting_dispatch');
    expect(await dispatch(recoveryPath),'0');
    try {await workerBucket.remove([recoveryPath]);} on StorageException catch (_) {}
    await sameBytes(recoveryPath);
    await _sql("UPDATE $schema.worker_identity SET enabled=true WHERE singleton");
    expect(await recover(recoveryPath),'awaiting_dispatch');
    expect(await dispatch(recoveryPath),'1');
    expect(await dispatch(recoveryPath),'0');
    expect(await recover(recoveryPath),'quarantined');
    expect(await dispatch(uncertainPath),'1');
    expect(await dispatch(uncertainPath),'0');
    // No DELETE for uncertainPath: interruption after durable intent.
    expect(await recover(uncertainPath),'quarantined');
    await sameBytes(uncertainPath);
    // Revocation using the original JWT.
    await _sql("UPDATE $schema.worker_identity SET enabled=false WHERE singleton");
    try {await workerBucket.remove([recoveryPath]);} on StorageException catch (_) {}
    await sameBytes(recoveryPath);
    await _sql("UPDATE $schema.worker_identity SET enabled=true WHERE singleton");
    for(final p in [...historicalPaths,firstPath]) {
      try {await workerBucket.remove([p]);} on StorageException catch (_) {}
      await sameBytes(p);
    }
    // Deliver failure to the caller only after upstream committed success.
    final token=worker.auth.currentSession!.accessToken;
    final transport=_R54WriteBoundary();
    try {
      transport.arm('/storage/v1/object/payment-receipts',method:'DELETE');
      var lost=false;
      try {
        await transport.delete(Uri.parse('$_url/storage/v1/object/payment-receipts'),
          headers:{'apikey':authKey,'Authorization':'Bearer $token','Content-Type':'application/json'},
          body:jsonEncode({'prefixes':[recoveryPath]}));
      } on StateError catch(error) {
        lost=error.message=='R54 injected loss of committed response';
      }
      expect(lost,isTrue,reason:'R54 caller saw committed response loss');
      transport.verifyAndDisarm(commits:1);
    } finally {transport.close();}
    expect(await _sql("SELECT count(*) FROM storage.objects WHERE bucket_id='payment-receipts' AND name='$recoveryPath'"),'0');
    var missing=false;
    try {await reader.download(recoveryPath);} on StorageException catch(error) {
      missing=['400','404'].contains(error.statusCode.toString());
    }
    expect(missing,isTrue);
    expect(await recover(recoveryPath),'deleted');
    expect(await recover(recoveryPath),'deleted');
    expect(await dispatch(recoveryPath),'0');
    expect(await recover(uncertainPath),'quarantined');
    await sameBytes(uncertainPath);
    expect(await ledger(),recoveryLedger);
    for(final p in [...historicalPaths,firstPath]) {await sameBytes(p);}
    stdout.writeln('PASS: R54 E3 restricted real Auth identity default off revocation protected paths and recovery without replay');

    const executor='sct_receipt_gc_executor';
    expect(await _sql("SELECT count(*) FROM pg_roles WHERE rolname='$executor' AND NOT rolcanlogin AND NOT rolinherit AND NOT rolbypassrls AND NOT rolsuper AND NOT rolcreaterole AND NOT rolcreatedb"),'1');
    expect(await _sql("SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='$schema' AND has_function_privilege('$executor',p.oid,'EXECUTE')"),'3');
    expect(await _sql("SELECT (NOT has_table_privilege('$executor','$schema.paths','SELECT') AND NOT has_table_privilege('$executor','$schema.worker_identity','UPDATE') AND NOT has_table_privilege('$executor','public.payment_receipts','INSERT') AND NOT has_table_privilege('$executor','storage.objects','DELETE'))::int"),'1');
    Future<String> executorCall(String expression)=>_sql("BEGIN; SET LOCAL ROLE $executor; SELECT $expression; COMMIT;");
    final freshPath='$eventId/$activePayment/54000000-0000-4000-8000-000000000005.png';
    await put(freshPath);
    expect(await executorCall("$schema.executor_claim('$freshPath')"),'too_young');
    expect(await executorCall("$schema.executor_dispatch('$freshPath')::int"),'0');
    expect(await executorCall("$schema.executor_recover('$recoveryPath')"),'deleted');
    expect(await executorCall("$schema.executor_recover('$uncertainPath')"),'quarantined');
    var rawDenied=false;
    try {await executorCall("$schema.claim('$freshPath',interval '0 seconds')");}
    on _FixtureSqlFailure catch(error) {rawDenied=error.state=='42501';}
    expect(rawDenied,isTrue);
    await _sql("UPDATE $schema.worker_identity SET enabled=false WHERE singleton");
    expect(await executorCall("$schema.executor_claim('$freshPath')"),'disabled');
    await _sql("UPDATE $schema.worker_identity SET enabled=true WHERE singleton");
    stdout.writeln('PASS: R54 E4 restricted SQL executor fixed grace and actual HTTP DELETE response loss no replay');

    // Authorize before a separate upload/claim/deletion; prove old signed
    // capability cannot recreate the retired key. Real positive control.
    final signedPath='$eventId/$activePayment/54000000-0000-4000-8000-000000000006.png';
    final signedControl='$eventId/$activePayment/54000000-0000-4000-8000-000000000007.png';
    final coordinatorToken=coordinator.client.auth.currentSession!.accessToken;
    final userHeaders={'apikey':authKey,'Authorization':'Bearer $coordinatorToken'};
    Future<Uri> sign(String p) async {
      final result=await http.post(Uri.parse('$_url/storage/v1/object/upload/sign/payment-receipts/$p'),
        headers:userHeaders);
      expect(result.statusCode,200);
      final signed=jsonDecode(result.body) as Map;
      final signedToken=signed['token'];
      expect(signedToken is String && signedToken.isNotEmpty,isTrue);
      return Uri.parse('$_url/storage/v1/object/upload/sign/payment-receipts/$p')
        .replace(queryParameters:{'token':signedToken as String});
    }
    Future<int> uploadSigned(Uri uri) async {
      final result=await http.put(uri,headers:{'apikey':authKey,'Content-Type':'image/png'},body:bytes);
      return result.statusCode;
    }
    final controlUrl=await sign(signedControl);
    final oldUrl=await sign(signedPath);
    final controlStatus=await uploadSigned(controlUrl);
    expect(controlStatus>=200 && controlStatus<300,isTrue);
    await sameBytes(signedControl);
    await put(signedPath);
    expect(await claim(signedPath,grace:false),'claimed');
    await removeClaimed(signedPath);
    final lateStatus=await uploadSigned(oldUrl);
    expect(lateStatus>=400 && lateStatus<500,isTrue,reason:'R54 signed retired upload denied');
    expect(await _sql("SELECT count(*) FROM storage.objects WHERE bucket_id='payment-receipts' AND name='$signedPath'"),'0');
    expect(await recover(signedPath),'deleted');
    await sameBytes(signedControl);
    stdout.writeln('PASS: R54 E4 signed upload authorized before claim denied after retirement positive control exact bytes');

    // Actual TUS creation before claim, completion after retirement.
    final tusPath='$eventId/$activePayment/54000000-0000-4000-8000-000000000008.png';
    final tusControl='$eventId/$activePayment/54000000-0000-4000-8000-000000000009.png';
    String encodeMeta(String value)=>base64Encode(utf8.encode(value));
    Future<Uri> createTus(String p) async {
      final b=encodeMeta('payment-receipts'),n=encodeMeta(p),m=encodeMeta('image/png');
      final metadata='bucketName $b,objectName $n,contentType $m';
      final result=await http.post(Uri.parse('$_url/storage/v1/upload/resumable'),
        headers:{...userHeaders,'Tus-Resumable':'1.0.0','Upload-Length':bytes.length.toString(),
          'Upload-Metadata':metadata});
      expect(result.statusCode,201,reason:'R54 real TUS creation');
      final location=result.headers['location'];
      expect(location,isNotNull);
      final uri=Uri.parse(_url).resolve(location!);
      expect(uri.host,'127.0.0.1');
      expect(uri.port,54321);
      expect(uri.path.startsWith('/storage/v1/upload/resumable/'),isTrue);
      return uri;
    }
    Future<int> finishTus(Uri uri) async {
      final result=await http.patch(uri,headers:{...userHeaders,'Tus-Resumable':'1.0.0',
        'Upload-Offset':'0','Content-Type':'application/offset+octet-stream'},body:bytes);
      return result.statusCode;
    }
    // Prior path-bound capability for a disposable native termination proof.
    // Never provision a new signature on a retired object.
    final terminationSignature=(await sign(tusPath)).queryParameters['token']!;
    final goodTus=await createTus(tusControl);
    final oldTus=await createTus(tusPath);
    expect(await finishTus(goodTus),204);
    await sameBytes(tusControl);
    await put(tusPath);
    expect(await claim(tusPath,grace:false),'claimed');
    await removeClaimed(tusPath);
    final tusStatus=await finishTus(oldTus);
    expect(tusStatus>=400 && tusStatus<600,isTrue,reason:'R54 prior TUS authorization denied at finish');
    expect(await _sql("SELECT count(*) FROM storage.objects WHERE bucket_id='payment-receipts' AND name='$tusPath'"),'0');
    expect(await recover(tusPath),'deleted');
    await sameBytes(tusControl);
    expect(await ledger(),recoveryLedger);
    for(final p in [...historicalPaths,firstPath]) {await sameBytes(p);}
    stdout.writeln('PASS: R54 E4 resumable upload authorized before claim denied after retirement positive control exact bytes');

    // E5: separately authenticated local PostgreSQL connection, with
    // random disposable credential and no inherited executor privileges.
    final login='sct_r54_gc_ci_login';
    final sqlSecret=List.generate(48,(_)=>Random.secure().nextInt(16).toRadixString(16)).join();
    var loginCreated=false;
    Future<ProcessResult> loginQuery(String sql)=>Process.run('psql',[
      '-XAtqw','-h','127.0.0.1','-p','54322','-U',login,'-d','postgres',
      '-v','ON_ERROR_STOP=1','-v','VERBOSITY=verbose','-c',sql],
      environment:{'PGPASSWORD':sqlSecret},includeParentEnvironment:false);
    Future<String> loginOk(String sql) async {
      final result=await loginQuery(sql);
      expect(result.exitCode,0,reason:'R54 independent restricted SQL positive');
      return (result.stdout as String).trim();
    }
    Future<void> loginDenied(String sql) async {
      final result=await loginQuery(sql);
      expect(result.exitCode,isNot(0));
      expect((result.stderr as String).contains('42501'),isTrue,
        reason:'R54 independent SQL privilege denial');
    }
    try {
      await _sql("CREATE ROLE $login LOGIN NOINHERIT NOBYPASSRLS NOSUPERUSER NOCREATEROLE NOCREATEDB NOREPLICATION PASSWORD '$sqlSecret'");
      loginCreated=true;
      await _sql("GRANT $executor TO $login WITH INHERIT FALSE, SET TRUE");
      expect(await loginOk("SELECT session_user||':'||current_user"),'$login:$login');
      await loginDenied("SELECT $schema.executor_recover('$recoveryPath')");
      await loginDenied('SET ROLE postgres');
      await loginDenied('SET ROLE authenticated');
      await loginDenied('SET ROLE service_role');
      expect(await loginOk("BEGIN; SET LOCAL ROLE $executor; SELECT session_user||':'||current_user; SELECT $schema.executor_recover('$recoveryPath'); SELECT $schema.executor_recover('$uncertainPath'); SELECT $schema.executor_claim('$freshPath'); COMMIT;"),'$login:$executor\ndeleted\nquarantined\ntoo_young');
      await loginDenied("SET ROLE $executor; SELECT $schema.claim('$freshPath',interval '0 seconds')");
      await loginDenied("SET ROLE $executor; SELECT count(*) FROM $schema.paths");
      await loginDenied("SET ROLE $executor; UPDATE $schema.worker_identity SET enabled=true");
      await loginDenied("SET ROLE $executor; DELETE FROM storage.objects WHERE false");
      await _sql("REVOKE $executor FROM $login");
      await loginDenied("SET ROLE $executor");
      stdout.writeln('PASS: R54 E5 independent SQL login restricted role exact recovery and revocation');
    } finally {
      if(loginCreated) {await _sql("DROP ROLE $login");}
    }

    // Read-only physical backend oracle: only the pinned disposable
    // Storage container, only synthetic receipt keys, count output only.
    final containers=await Process.run('docker',['ps','--format','{{.Names}}']);
    expect(containers.exitCode,0);
    final names=(containers.stdout as String).split('\n').where((n)=>n.startsWith('supabase_storage_')).toList();
    expect(names,hasLength(1));
    final container=names.single;
    final image=await Process.run('docker',['inspect','--format','{{.Config.Image}}',container]);
    expect(image.exitCode,0);
    expect((image.stdout as String).trim(),'public.ecr.aws/supabase/storage-api:v1.96.0');
    Future<int> physicalCount(String p,{String phase='probe'}) async {
      expect(RegExp(r'^[0-9a-f-]{36}/[0-9a-f-]{36}/[0-9a-f-]{36}\.png$').hasMatch(p),isTrue);
      final result=await Process.run('docker',['exec',container,'sh','-c',
        r'set -eu; test "$STORAGE_BACKEND" = file; test -d "$FILE_STORAGE_BACKEND_PATH"; files=$(find "$FILE_STORAGE_BACKEND_PATH" -type f -path "*/payment-receipts/$1*"); if [ -z "$files" ]; then echo 0; else printf "%s\n" "$files" | wc -l; fi',
        'r54-physical',p]);
      stdout.writeln('R54_E5_PHYSICAL phase=$phase exit=${result.exitCode}');
      expect(result.exitCode,0,reason:'R54 local physical backend oracle');
      final count=int.parse((result.stdout as String).trim());
      stdout.writeln('R54_E5_PHYSICAL phase=$phase count=$count');
      return count;
    }
    Future<void> physicalAbsent(String p,{required String phase}) async {
      final clock=Stopwatch()..start();
      var count=await physicalCount(p,phase:phase);
      while(count!=0 && clock.elapsed<const Duration(seconds:4)) {
        await Future<void>.delayed(const Duration(milliseconds:100));
        count=await physicalCount(p,phase:phase);
      }
      if(count!=0) {
        // Classify residue without printing paths, IDs, content or credentials.
        final residue=await Process.run('docker',['exec',container,'sh','-c',
          r"""set -eu; find "$FILE_STORAGE_BACKEND_PATH" -type f -path "*/payment-receipts/$1*" -exec stat -c "%s %n" {} + | awk '{n++; if ($0 ~ /\.info$/) side++; else if ($1 == 0) empty++; else payload++;} END {printf "files=%d sidecars=%d empty=%d payload=%d\n",n,side,empty,payload}'""",
          'r54-physical',p]);
        if(residue.exitCode==0) {
          final counts=(residue.stdout as String).trim();
          if(RegExp(r'^files=\d+ sidecars=\d+ empty=\d+ payload=\d+$').hasMatch(counts)) {
            stdout.writeln('R54_E5_RESIDUE phase=$phase $counts');
          }
        }
      }
      expect(count,0,reason:'R54 no physical object version or TUS sidecar');
    }
    expect(await physicalCount(signedControl,phase:'signed_control'),greaterThan(0));
    expect(await physicalCount(tusControl,phase:'tus_control'),greaterThan(0));
    await physicalAbsent(signedPath,phase:'signed_rejected');
    await physicalAbsent(recoveryPath,phase:'delete_recovered');
    // POST creates a body and configuration metadata. A denied ordinary
    // PATCH does not reach onUploadFinish or remove the unfinished resource.
    expect(await physicalCount(tusPath,phase:'tus_before_termination'),greaterThan(0));
    final pendingHead=await http.head(oldTus,headers:{...userHeaders,'Tus-Resumable':'1.0.0'});
    expect(pendingHead.statusCode,200);
    expect(pendingHead.headers['upload-offset'],'0');
    expect(pendingHead.headers['upload-length'],bytes.length.toString());
    expect(await _sql("SELECT count(*) FROM storage.objects WHERE bucket_id='payment-receipts' AND name='$tusPath'"),'0');
    expect(await countRefs(tusPath),'0');
    expect(await recover(tusPath),'deleted');
    final resource=oldTus.pathSegments.last;
    final decoded=utf8.decode(base64Url.decode(base64Url.normalize(resource)));
    final prefix='payment-receipts/$tusPath';
    expect(decoded.startsWith(prefix),isTrue);
    final tail=decoded.substring(prefix.length);
    expect(RegExp(r'^[^0-9a-f]+[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$').hasMatch(tail),isTrue);
    final cancelUri=Uri.parse('$_url/storage/v1/upload/resumable/sign/$resource');
    final cancelled=await http.delete(cancelUri,headers:{'apikey':authKey,
      'x-signature':terminationSignature,'Tus-Resumable':'1.0.0'});
    final cancelStatus=cancelled.statusCode;
    stdout.writeln('R54_E5_TUS_TERMINATION status=$cancelStatus');
    expect(cancelStatus,204,reason:'R54 native termination of exact unfinished resource');
    final gone=await http.head(oldTus,headers:{...userHeaders,'Tus-Resumable':'1.0.0'});
    expect([404,410].contains(gone.statusCode),isTrue);
    await physicalAbsent(tusPath,phase:'tus_terminated');
    expect(await recover(tusPath),'deleted');
    await sameBytes(tusControl);
    stdout.writeln('PASS: R54 E5 native TUS termination exact retired unfinished resource without filesystem mutation');
    stdout.writeln('PASS: R54 E5 physical backend positive controls and rejected versions absent');

    // Signed resumable path uses x-signature only, not the original Auth
    // header. It skips ordinary TUS caller RLS and exercises final fence.
    final signedTusPath='$eventId/$activePayment/54000000-0000-4000-8000-000000000010.png';
    final signedTusControl='$eventId/$activePayment/54000000-0000-4000-8000-000000000011.png';
    Future<Uri> createSignedTus(String p,String signature) async {
      final b=encodeMeta('payment-receipts'),n=encodeMeta(p),m=encodeMeta('image/png');
      final result=await http.post(Uri.parse('$_url/storage/v1/upload/resumable/sign'),
        headers:{'apikey':authKey,'x-signature':signature,'Tus-Resumable':'1.0.0',
          'Upload-Length':bytes.length.toString(),'Upload-Metadata':'bucketName $b,objectName $n,contentType $m'});
      expect(result.statusCode,201,reason:'R54 signed TUS creation');
      final location=result.headers['location'];
      expect(location,isNotNull);
      final uri=Uri.parse(_url).resolve(location!);
      expect(uri.host,'127.0.0.1');
      expect(uri.port,54321);
      expect(uri.path.startsWith('/storage/v1/upload/resumable/'),isTrue);
      return uri;
    }
    Future<int> finishSignedTus(Uri uri,String signature) async {
      final result=await http.patch(uri,headers:{'apikey':authKey,'x-signature':signature,
        'Tus-Resumable':'1.0.0','Upload-Offset':'0','Content-Type':'application/offset+octet-stream'},body:bytes);
      return result.statusCode;
    }
    final controlSignature=(await sign(signedTusControl)).queryParameters['token']!;
    final retiredSignature=(await sign(signedTusPath)).queryParameters['token']!;
    final signedGood=await createSignedTus(signedTusControl,controlSignature);
    final signedOld=await createSignedTus(signedTusPath,retiredSignature);
    expect(await finishSignedTus(signedGood,controlSignature),204);
    await sameBytes(signedTusControl);
    expect(await physicalCount(signedTusControl),greaterThan(0));
    await put(signedTusPath);
    expect(await claim(signedTusPath,grace:false),'claimed');
    await removeClaimed(signedTusPath);
    final signedTusStatus=await finishSignedTus(signedOld,retiredSignature);
    stdout.writeln('R54_E5 signed_tus_finish status=$signedTusStatus');
    expect(signedTusStatus>=400 && signedTusStatus<500,isTrue,reason:'R54 signed TUS final write denied');
    expect(await _sql("SELECT count(*) FROM storage.objects WHERE bucket_id='payment-receipts' AND name='$signedTusPath'"),'0');
    // Signed final rejection can remove the version body but leave native
    // configstore metadata. Prove cleanup by the Storage-owned expiry
    // implementation, not by a worker credential or filesystem mutation.
    Future<void> nativeExpiry(Uri uri,String p,String mode) async {
      expect(await _sql("SELECT count(*) FROM storage.objects WHERE bucket_id='payment-receipts' AND name='$p'"),'0');
      expect(await countRefs(p),'0');
      expect(await recover(p),'deleted');
      final source=await File('tool/ci/r54_tus_expiry_fixture.cjs').readAsString();
      final result=await Process.run('docker',['exec','-e','SCT_R54_NATIVE_EXPIRY_CI=1',
        container,'node','-e',source,'--',uri.pathSegments.last,p,mode]);
      final exit=result.exitCode;
      stdout.writeln('R54_E5_NATIVE_EXPIRY mode=$mode exit=$exit');
      expect(exit,0,reason:'R54 exact native Storage expiry proof');
      expect((result.stdout as String).trim().split('\n').last,
        'PASS: R54 native expiry $mode configured grace preserved exact resource');
      await physicalAbsent(p,phase:'native_expiry_$mode');
      expect(await recover(p),'deleted');
    }
    await nativeExpiry(signedOld,signedTusPath,'missing_body');
    // Independent abandoned ordinary TUS: no signed URL is minted or used.
    final abandonedPath='$eventId/$activePayment/54000000-0000-4000-8000-000000000012.png';
    final abandoned=await createTus(abandonedPath);
    await put(abandonedPath);
    expect(await claim(abandonedPath,grace:false),'claimed');
    await removeClaimed(abandonedPath);
    expect(await physicalCount(abandonedPath,phase:'abandoned_before_expiry'),greaterThan(0));
    await nativeExpiry(abandoned,abandonedPath,'unfinished');
    stdout.writeln('PASS: R54 E5 native expiry without user signature exact abandoned resource and metadata cleanup');
    expect(await recover(signedTusPath),'deleted');
    await sameBytes(signedTusControl);
    expect(await ledger(),recoveryLedger);
    for(final p in [...historicalPaths,firstPath]) {await sameBytes(p);}
    expect(await _sql("SELECT jsonb_agg(id ORDER BY id)::text FROM public.payment_receipts WHERE storage_path='$firstPath'"),sharedIds);
    stdout.writeln('PASS: R54 E5 signed TUS prior capability denied final bytes absent history preserved');
    stdout.writeln('PASS: R54 M81 installed migration real Storage concurrency and E5 proofs');


  } finally {
    await _sql("UPDATE $schema.worker_identity SET enabled=false WHERE singleton");
    try {await worker.auth.signOut();} finally {await worker.dispose();}
  }

}
