part of 'realtime_private_r21_live_test.dart';

// CI-only fault boundary. A successful real upstream response is drained
// before the SDK sees a failure. StateError deliberately is not a retryable
// HTTP status. Count every matching request, including unexpected retries.
class _R54WriteBoundary extends http.BaseClient {
  final http.Client _inner = http.Client();
  String? _path;
  bool _beforeSend = false;
  String _method = 'POST';
  int attempts = 0;
  int successfulUpstream = 0;

  void arm(String path, {bool beforeSend = false, String method = 'POST'}) {
    if (_path != null) throw StateError('R54 fault already armed');
    _path = path;
    _method = method;
    _beforeSend = beforeSend;
    attempts = 0;
    successfulUpstream = 0;
  }

  void verifyAndDisarm({required int commits}) {
    try {
      expect(attempts, 1, reason: 'R54 exactly one write attempt');
      expect(successfulUpstream, commits, reason: 'R54 actual upstream success');
    } finally {
      _path = null;
      _beforeSend = false;
    }
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.method != _method || request.url.path != _path) {
      // Emit only fixed endpoint labels, not URLs, claims, IDs or bodies.
      final path=request.url.path;
      const reads={
        '/rest/v1/passages':'passages',
        '/rest/v1/passage_passengers':'links',
        '/rest/v1/payments':'payments',
        '/rest/v1/payment_allocations':'allocations',
        '/rest/v1/passage_financial_summary':'summary',
        '/rest/v1/rpc/has_event_permission':'authority',
        '/rest/v1/events':'events',
      };
      final label=reads[path];
      if(label==null || !(request.method=='GET' ||
          (request.method=='POST' && label=='authority'))) {
        return _inner.send(request);
      }
      final timer=Stopwatch()..start();
      final response=await _inner.send(request);
      timer.stop();
      // Server/transport to headers; the original response is unchanged.
      if(timer.elapsedMilliseconds>=100) {
        stdout.writeln('R54_LEGACY_HTTP endpoint=$label status=${response.statusCode} headers_ms=${timer.elapsedMilliseconds}');
      }
      return response;
    }
    attempts++;
    if (attempts != 1 || _beforeSend) {
      throw StateError('R54 injected pre-forward failure');
    }
    final response = await _inner.send(request);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      // Sanitize diagnostics: expose only status and an allowlisted code,
      // never request/response payloads, credentials, paths or identities.
      final body=await response.stream.toBytes();
      var code='other';
      try {
        final decoded=jsonDecode(utf8.decode(body));
        if(decoded is Map) {
          for(final allowed in ['SNAPSHOT_PAYER_NAME_MISMATCH',
            'PERMISSION_DENIED','INVALID_PAYMENT_AMOUNT',
            'PASSAGE_NOT_ACTIVE','PAYMENT_ALREADY_VOIDED',
            'PASSENGER_DAY_ALLOCATION_EXCEEDS_DAILY_FARE',
            'PAYMENT_ALLOCATION_EXCEEDS_PAYMENT_AMOUNT','57014','55P03',
            '40P01','40001','PGRST003']) {
            if(decoded['message']==allowed || decoded['code']==allowed) {
              code=allowed;
              break;
            }
          }
        }
      } catch (_) {
        // Non-JSON response: retain status only.
      }
      stdout.writeln('R54 upstream rejected status=${response.statusCode} code=$code');
      return http.StreamedResponse(Stream.value(body),response.statusCode,
        contentLength:body.length,request:response.request,
        headers:response.headers,isRedirect:response.isRedirect,
        persistentConnection:response.persistentConnection,
        reasonPhrase:response.reasonPhrase);
    }
    await response.stream.drain<void>();
    successfulUpstream++;
    throw StateError('R54 injected loss of committed response');
  }

  @override
  void close() => _inner.close();
}

// R5.4 J05/J06-A: same canonical event, passage and real actors from J03/J04.
// SQL is read-only, independent oracle. No service_role, no retries of writes,
// no credentials or payloads in output. The later J06 fault/cleanup gate is
// intentionally not claimed by these initial Storage proofs.
Future<void> _verifyR5FinancialJourney({
  required _R5Actor coordinator,
  required _R5Actor helper,
  required _R5Actor captain,
  required _R5Actor assistant,
  required _R5Actor member,
  required _R5Actor external,
  required TransportEvent event,
  required String passage,
  required Map<String, Passenger> pax,
  required List<EventDay> days,
  required List<Vehicle> vehicles,
}) async {
  final eid = _r5Uuid(event.id);
  final pid = _r5Uuid(passage);
  final guardian = pax['R5 guardian']!;
  final student = pax['R5 student']!;
  final guardianId = _r5Uuid(guardian.id);
  final payer = _r5Uuid(student.personId!);
  final d1 = _r5Uuid(days.first.id);
  final d2 = _r5Uuid(days.last.id);
  expect(d1, isNot(d2));
  expect(payer, isNot(guardian.personId));
  const expectedCents = 74070;
  final repo = coordinator.container.read(passagesRepositoryProvider);
  final maintenance = repo as RemotePaymentMaintenance;
  final readers = [coordinator, helper];
  final date1 = CivilDate.fromLocalDateTime(DateTime(2027, 6, 2));
  final date2 = CivilDate.fromLocalDateTime(DateTime(2027, 6, 3));
  final date3 = CivilDate.fromLocalDateTime(DateTime(2027, 6, 4));
  final firstDestination = PaymentAllocationSpec(
    passengerId: guardianId, dayId: d1, amountCents: 3000);
  final secondDestination = PaymentAllocationSpec(
    passengerId: guardianId, dayId: d1, amountCents: 4000);
  var stage = 'initial';
  var firstSlowReadReported = false;
  Future<void> reportSlowReadPlan(String actor) async {
    // Plan-only observation, not a replacement read or a fallback. Capture
    // the first transition into a slow read before later writes change stats.
    final source = actor == 'helper' ? helper : coordinator;
    final jwt = source.jwt;
    final claims = utf8.decode(base64Url.decode(base64Url.normalize(jwt.split('.')[1]))).replaceAll("'", "''");
    try {
      for (final mode in ['force_custom_plan', 'force_generic_plan']) {
        final raw = await _sql("BEGIN READ ONLY; SET LOCAL ROLE authenticated; "
          "SET LOCAL statement_timeout='8s'; SET LOCAL plan_cache_mode='$mode'; "
          "SET LOCAL request.jwt.claim.sub=''; SET LOCAL request.jwt.claims='$claims'; "
          "PREPARE r612_j05(uuid) AS SELECT passage_id,event_id,total_expected_cents,total_paid_cents "
          "FROM public.passage_financial_summary WHERE event_id=\$1 AND passage_status<>'CANCELLED' "
          "ORDER BY passage_id LIMIT 200; "
          "EXPLAIN (FORMAT JSON, SETTINGS) EXECUTE r612_j05('$eid'); ROLLBACK;");
        final plan = (jsonDecode(raw) as List).single as Map;
        final scans = <String,int>{};
        void visit(Map node) {
          final relation = node['Relation Name'];
          if (relation is String && ['passages','payments','passage_passengers','event_passengers','passenger_days','events'].contains(relation)) {
            final key = '$relation:${node['Node Type']}';
            scans[key] = (scans[key] ?? 0) + 1;
          }
          for (final child in (node['Plans'] as List? ?? const [])) {
            visit(child as Map);
          }
        }
        visit(plan['Plan'] as Map);
        stdout.writeln('R612_J05_SLOW_PLAN actor=$actor mode=$mode scans=$scans');
      }
    } catch (error) {
      stdout.writeln('R612_J05_SLOW_PLAN outcome=error category=${_safeError(error)}');
    }
  }
  Future<T> timed<T>(String path,String actor,Future<T> Function() action) async {
    final timer=Stopwatch()..start();
    stdout.writeln('R54_J05_TIMING_BEGIN stage=$stage path=$path actor=$actor');
    var completed=false;
    try {
      final result=await action();
      completed=true;
      if (!firstSlowReadReported && path.startsWith('legacy_') && timer.elapsedMilliseconds >= 500) {
        firstSlowReadReported = true;
        // Stop the operation timer before the diagnostic. The existing overall
        // journey timeout remains in force and no mandatory read is skipped.
        timer.stop();
        await reportSlowReadPlan(actor);
      }
      return result;
    } finally {
      timer.stop();
      stdout.writeln('R54_J05_TIMING stage=$stage path=$path actor=$actor elapsed_ms=${timer.elapsedMilliseconds} completed=$completed');
    }
  }
  Future<String> ledger() => _sql("""
    SELECT jsonb_build_object(
      'payments',(SELECT coalesce(jsonb_agg(to_jsonb(y) ORDER BY y.id),'[]'::jsonb) FROM public.payments y WHERE y.passage_id='$pid'),
      'allocations',(SELECT coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.id),'[]'::jsonb) FROM public.payment_allocations a JOIN public.payments y ON y.id=a.payment_id WHERE y.passage_id='$pid'),
      'receipts',(SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY r.id),'[]'::jsonb) FROM public.payment_receipts r JOIN public.payments y ON y.id=r.payment_id WHERE y.passage_id='$pid')
    )::text
  """);
  Future<String> storedPaths() => _sql("SELECT coalesce(jsonb_agg(name ORDER BY name),'[]'::jsonb)::text "
    "FROM storage.objects WHERE bucket_id='payment-receipts' AND split_part(name,'/',1)='$eid'");
  Future<PassageGroup> read(_R5Actor actor) async {
    final r = actor.container.read(passagesRepositoryProvider);
    final role=identical(actor,helper)?'helper':'coordinator';
    final groups = await timed('legacy_list',role,()=>r.listPassages(eid));
    expect(groups.map((g) => g.id).toList(), [pid]);
    final detail = (await timed('legacy_detail',role,()=>r.getPassage(pid)))!;
    expect(detail.id, pid);
    expect(detail.passengerIds.toSet(), pax.values.map((p) => p.id).toSet());
    String signature(PassageGroup group) => jsonEncode([
      group.id, group.paidCents,
      for (final record in [...group.paymentRecords, ...group.voidedPaymentRecords]
        ..sort((a,b) => a.id!.compareTo(b.id!))) [
          record.id, record.amountCents, record.method.name, record.paymentDate?.value,
          record.payerId, record.payerNameSnapshot, record.voidReason,
          record.allocations?.map((a) => [a.passengerId,a.dayId,a.amountCents,a.eventDate.value]).toList(),
        ],
    ]);
    expect(signature(groups.single), signature(detail));
    return detail;
  }

  Future<void> assertState({
    required int paid, required int pix, required int cash,
    required Map<String, int> active, required Map<String, int> voided,
    required Map<String, int> destinations,
  }) async {
    expect(await _sql("SELECT total_expected_cents::text||':'||total_paid_cents::text "
      "FROM public.passage_financial_summary WHERE passage_id='$pid' AND event_id='$eid'"), '$expectedCents:$paid');
    final sqlRows = jsonDecode(await _sql("SELECT coalesce(jsonb_agg(jsonb_build_array(id,amount_cents,status) ORDER BY id),'[]'::jsonb)::text "
      "FROM public.payments WHERE passage_id='$pid'")) as List;
    expect({for (final row in sqlRows.where((r)=>r[2]=='ACTIVE')) row[0]:row[1]}, active);
    expect({for (final row in sqlRows.where((r)=>r[2]=='VOIDED')) row[0]:row[1]}, voided);
    final sqlAllocations = jsonDecode(await _sql("SELECT coalesce(jsonb_agg(jsonb_build_array(y.id,pd.event_passenger_id,pd.event_day_id,a.amount_cents) ORDER BY a.id),'[]'::jsonb)::text "
      "FROM public.payment_allocations a JOIN public.payments y ON y.id=a.payment_id "
      "JOIN public.passenger_days pd ON pd.id=a.passenger_day_id WHERE y.passage_id='$pid' AND y.status='ACTIVE'")) as List;
    final sqlDestinations = <String,int>{};
    for (final row in sqlAllocations) {
      final k = '${row[1]}|${row[2]}';
      sqlDestinations[k] = (sqlDestinations[k]??0)+(row[3] as int);
    }
    expect(sqlDestinations, destinations);
    for (final actor in readers) {
      final group = await read(actor);
      expect(group.paidCents, paid);
      expect({for (final r in group.paymentRecords) r.id!:r.amountCents}, active);
      expect({for (final r in group.voidedPaymentRecords) r.id!:r.amountCents}, voided);
      expect(PaymentAllocationTotals.byPassengerDay(group.paymentRecords), destinations);
      final totals = await timed('legacy_totals',identical(actor,helper)?'helper':'coordinator',
        ()=>loadSupabaseFinancialTotals(actor.scope!, eid));
      final overview = OverviewSnapshot.fromData(event:event, days:days,
        passengers:pax.values.toList(), vehicles:vehicles, allocations:const [],
        passages:[group], serverTotals:totals);
      expect(overview.finance.expectedCents, expectedCents);
      expect(overview.finance.paidCents, paid);
      expect(overview.finance.pendingCents, max(0,expectedCents-paid));
      expect(overview.byMethod.pixCents,pix);
      expect(overview.byMethod.cashCents,cash);
      expect(overview.byMethod.unknownCents,0);
      final history = FinancialReceiptsQuery.query(passages:[group]);
      expect(history.periodTotalCents,paid);
      expect(history.periodPixCents,pix);
      expect(history.periodCashCents,cash);
      expect(history.periodTransactionCount,active.length);
      expect(history.days.expand((d)=>d.transactions).map((t)=>t.record.id).toSet(),active.keys.toSet());
    }
  }

  Future<String> receive(int amount, PaymentMethod method, CivilDate date,
      String payerName, List<PaymentAllocationSpec>? specs, {String? payerId}) async {
    final before = (await read(helper)).paymentRecords.map((r)=>r.id!).toSet();
    final result = await timed('record_payment','coordinator',()=>repo.addPayment(passageId:pid, extraCents:amount,
      method:method, paymentDate:date,payerId:payerId,
      payerNameSnapshot:payerName,paymentAllocations:specs));
    expect(result.ok,isTrue,reason:'R54 actual repository payment; do not retry');
    final records = (await read(helper)).paymentRecords;
    final added = records.where((r)=>!before.contains(r.id)).toList();
    expect(added,hasLength(1));
    final record=added.single;
    expect(records.length,before.length+1);
    expect(record.amountCents,amount);
    expect(record.method,method);
    expect(record.paymentDate?.value,date.value);
    expect(record.payerNameSnapshot,payerName);
    expect(record.payerId,payerId);
    expect(record.hasUnknownAllocations,specs==null);
    expect(record.allocations?.length,specs?.length);
    final id=_r5Uuid(record.id!);
    expect(await _sql("SELECT count(*) FROM public.payments WHERE id='$id' AND passage_id='$pid' AND status='ACTIVE' AND amount_cents=$amount AND payment_date='${date.value}'"),'1');
    return id;
  }

  try {
    await _betaAssertFailClosedState();
    expect(await _r5Allowed(helper,eid,'view_financial_data'),isTrue);
    await assertState(paid:0,pix:0,cash:0,active:{},voided:{},destinations:{});
    stage='partial';
    final pix=await receive(3000,PaymentMethod.pix,date1,'R5 student',[firstDestination],payerId:payer);
    await assertState(paid:3000,pix:3000,cash:0,active:{pix:3000},voided:{},destinations:{'$guardianId|$d1':3000});
    stage='ambiguous';
    final cash=await receive(4000,PaymentMethod.cash,date2,'R54 cash payer',null);
    await assertState(paid:7000,pix:3000,cash:4000,active:{pix:3000,cash:4000},voided:{},destinations:{'$guardianId|$d1':3000});
    stage='denials';
    final beforeDenials=await ledger();
    final helperRepo=helper.container.read(passagesRepositoryProvider);
    expect((await (helperRepo as RemotePaymentMaintenance).reconcilePaymentAllocations(
      paymentId:cash,paymentAllocations:[secondDestination])).ok,isFalse);
    expect((await (helperRepo as RemotePaymentMaintenance).voidPayment(paymentId:pix,reason:'R54 denied')).ok,isFalse);
    for(final actor in [helper,captain,assistant,member,external]) {
      final denied=await actor.container.read(passagesRepositoryProvider).addPayment(
        passageId:pid,extraCents:1,method:PaymentMethod.pix,paymentDate:date1,
        payerNameSnapshot:'R54 denied',paymentAllocations:const []);
      expect(denied.ok,isFalse);
      expect(denied.errorCode,'PERMISSION_DENIED');
    }
    for(final actor in [captain,assistant,member,external]) {
      final rows=await actor.client.from('payments').select('id').eq('passage_id',pid);
      expect(rows,isEmpty);
    }
    expect(await ledger(),beforeDenials);
    stdout.writeln('PASS: R54 J05 read-only helper and unauthorized actors rejected without mutation');
    stage='reconcile';
    expect((await maintenance.reconcilePaymentAllocations(paymentId:cash,
      paymentAllocations:[secondDestination])).ok,isTrue);
    await assertState(paid:7000,pix:3000,cash:4000,active:{pix:3000,cash:4000},voided:{},destinations:{'$guardianId|$d1':7000});
    final reconciled=(await read(helper)).paymentRecords.singleWhere((r)=>r.id==cash);
    expect(reconciled.allocations!.single.amountCents,4000);
    expect(reconciled.allocations!.single.eventDate.value,'2027-07-10');
    stage='excess';
    final excess=await receive(80000,PaymentMethod.pix,date3,'R54 excess payer',[]);
    await assertState(paid:87000,pix:83000,cash:4000,active:{pix:3000,cash:4000,excess:80000},voided:{},destinations:{'$guardianId|$d1':7000});
    expect((await read(helper)).paymentRecords.singleWhere((r)=>r.id==excess).unallocatedCents,80000);
    expect(87000-expectedCents,12930);
    stdout.writeln('PASS: R54 J05 exact partial ambiguous reconciliation and excess');
    stage='storage_roundtrip';
    final upload=coordinator.container.read(receiptsRepositoryProvider);
    final helperUpload=helper.container.read(receiptsRepositoryProvider);
    final bytes=base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=');
    final digest=sha256.convert(bytes).toString();
    final beforePaths=await storedPaths();
    expect(beforePaths,'[]');
    final beforeReceipt=await ledger();
    expect((await helperUpload.uploadReceipt(eventId:eid,paymentId:excess,
      fileName:'r54-denied.png',bytes:bytes,mimeType:'image/png')).ok,isFalse);
    expect(await storedPaths(),beforePaths);
    expect(await ledger(),beforeReceipt);
    final result=await upload.uploadReceipt(eventId:eid,paymentId:excess,
      fileName:'r54-synthetic.png',bytes:bytes,mimeType:'image/png');
    expect(result.ok,isTrue,reason:'R54 real private receipt upload; do not retry');
    final path=result.message;
    expect(path,startsWith('$eid/$excess/'));
    expect(RegExp(r'^[0-9a-f-]+/[0-9a-f-]+/[0-9a-f-]+\.png$').hasMatch(path),isTrue);
    expect(jsonDecode(await storedPaths()),[path]);
    expect(await _sql("SELECT count(*) FROM storage.buckets WHERE id='payment-receipts' AND NOT public"),'1');
    final attachments=await (helperUpload as RemoteReceiptAccess).listForPayment(excess);
    expect(attachments,hasLength(1));
    final receipt=attachments.single;
    final receiptId=_r5Uuid(receipt.id);
    expect(receipt.paymentId,excess);
    expect(receipt.storagePath,path);
    expect(receipt.fileName,'r54-synthetic.png');
    expect(receipt.mimeType,'image/png');
    expect(await _sql("SELECT count(*) FROM public.payment_receipts WHERE id='$receiptId' AND payment_id='$excess' AND storage_path='$path' AND uploaded_by='${coordinator.id}'"),'1');
    expect(sha256.convert(await (helperUpload as RemoteReceiptAccess).download(receipt)).toString(),digest);
    expect(await (helperUpload as RemoteReceiptAccess).download(receipt),bytes);
    for(final actor in [captain,assistant,member,external]) {
      expect(await actor.client.from('payment_receipts').select('id').eq('payment_id',excess),isEmpty);
      var denied=false;
      try {
        await actor.client.storage.from(SupabaseReceiptsRepository.bucket).download(path);
      } on StorageException catch(error) {
        denied=['400','401','403','404'].contains(error.statusCode.toString());
      }
      expect(denied,isTrue,reason:'R54 actual Storage read denial');
    }
    stdout.writeln('PASS: R54 J06 private Storage real bytes digest metadata and role denial');
    stage='logical_reversal';
    expect((await maintenance.voidPayment(paymentId:excess,reason:'R54 synthetic correction')).ok,isTrue);
    await assertState(paid:7000,pix:3000,cash:4000,active:{pix:3000,cash:4000},voided:{excess:80000},destinations:{'$guardianId|$d1':7000});
    for(final actor in readers) {
      final record=(await read(actor)).voidedPaymentRecords.single;
      expect(record.id,excess);
      expect(record.voidReason,'R54 synthetic correction');
      expect(record.voidedAt,isNotNull);
      expect(record.paymentDate?.value,date3.value);
      expect(record.payerNameSnapshot,'R54 excess payer');
    }
    expect((await (helperUpload as RemoteReceiptAccess).listForPayment(excess)).single.id,receiptId);
    expect(await (helperUpload as RemoteReceiptAccess).download(receipt),bytes);
    expect(jsonDecode(await storedPaths()),[path]);
    stdout.writeln('PASS: R54 J05 independent SQL identities cents and Dashboard history parity');
    stdout.writeln('PASS: R54 J05 logical reversal and R54 J06 historical receipt preserved');

    // C: independent post-commit failures on the same authenticated actor.
    // Never repeat the mutation: use an independently read exact identity.
    stage='payment_response_loss';
    final boundary=coordinator.financialBoundary;
    final beforeFault=(await read(helper)).paymentRecords.map((r)=>r.id!).toSet();
    final faultDate=CivilDate.fromLocalDateTime(DateTime(2027,6,5));
    // Negative control: the canonical payer contract must reject a conflicting
    // snapshot without any ledger mutation, before arming response loss.
    final officialPayerName=await _sql("SELECT btrim(full_name) FROM public.people WHERE id='$payer'");
    expect(officialPayerName,'R5 student');
    final beforeInvalidPayer=await ledger();
    await _r5Denied(() async => await coordinator.client.rpc('record_payment',params:{
      'p_passage_id':pid,'p_amount_cents':123,'p_payment_method':'CASH',
      'p_payment_date':faultDate.value,'p_payer_person_id':payer,
      'p_payer_name_snapshot':'R54 fault payer','p_allocations_known':false,
      'p_allocations':null,
    }),'SNAPSHOT_PAYER_NAME_MISMATCH');
    expect(await ledger(),beforeInvalidPayer);
    boundary.arm('/rest/v1/rpc/record_payment');
    final lostPayment=await repo.addPayment(passageId:pid,extraCents:123,
      method:PaymentMethod.cash,paymentDate:faultDate,
      payerId:payer,payerNameSnapshot:officialPayerName);
    boundary.verifyAndDisarm(commits:1);
    expect(lostPayment.ok,isFalse,reason:'lost response must not claim success');
    final faultRecords=(await read(helper)).paymentRecords
      .where((r)=>!beforeFault.contains(r.id)).toList();
    expect(faultRecords,hasLength(1));
    final faultRecord=faultRecords.single;
    final faultId=_r5Uuid(faultRecord.id!);
    expect(faultRecord.amountCents,123);
    expect(faultRecord.payerId,payer);
    expect(faultRecord.payerNameSnapshot,officialPayerName);
    expect(faultRecord.paymentDate?.value,faultDate.value);
    expect(faultRecord.hasUnknownAllocations,isTrue);
    await assertState(paid:7123,pix:3000,cash:4123,
      active:{pix:3000,cash:4000,faultId:123},voided:{excess:80000},
      destinations:{'$guardianId|$d1':7000});
    expect(await _sql("SELECT count(*) FROM public.payments WHERE id='$faultId' AND passage_id='$pid' AND amount_cents=123 AND status='ACTIVE'"),'1');
    stdout.writeln('PASS: R54 C committed payment response lost one write exact independent reconciliation');

    stage='allocation_response_loss';
    boundary.arm('/rest/v1/rpc/reconcile_payment_allocations');
    final lostAllocation=await maintenance.reconcilePaymentAllocations(
      paymentId:faultId,paymentAllocations:[
        PaymentAllocationSpec(passengerId:guardianId,dayId:d2,amountCents:123)]);
    boundary.verifyAndDisarm(commits:1);
    expect(lostAllocation.ok,isFalse);
    await assertState(paid:7123,pix:3000,cash:4123,
      active:{pix:3000,cash:4000,faultId:123},voided:{excess:80000},
      destinations:{'$guardianId|$d1':7000,'$guardianId|$d2':123});
    final exactAllocation=await _sql("SELECT jsonb_agg(jsonb_build_array(a.id,pd.event_passenger_id,pd.event_day_id,a.amount_cents) ORDER BY a.id)::text FROM public.payment_allocations a JOIN public.passenger_days pd ON pd.id=a.passenger_day_id WHERE a.payment_id='$faultId'");
    final faultAllocations=jsonDecode(exactAllocation) as List;
    expect(faultAllocations,hasLength(1));
    _r5Uuid(faultAllocations.single[0] as String);
    expect(faultAllocations.single.sublist(1),[guardianId,d2,123]);
    stdout.writeln('PASS: R54 C committed allocation response lost one write exact destination');

    // E1: metadata committed but HTTP response lost; repository reconciles
    // the exact immutable path. E2: genuine Storage upload, metadata never
    // forwarded; identify orphan without unsafe client-side deletion.
    stage='receipt_metadata_response_loss';
    boundary.arm('/rest/v1/payment_receipts');
    final recovered=await upload.uploadReceipt(eventId:eid,paymentId:faultId,
      fileName:'r54-recovered.png',bytes:bytes,mimeType:'image/png');
    boundary.verifyAndDisarm(commits:1);
    expect(recovered.ok,isTrue);
    final recoveredPath=recovered.message;
    final recoveredAttachment=(await (helperUpload as RemoteReceiptAccess)
      .listForPayment(faultId)).single;
    expect(recoveredAttachment.storagePath,recoveredPath);
    expect(recoveredAttachment.fileName,'r54-recovered.png');
    expect(await _sql("SELECT count(*) FROM public.payment_receipts WHERE storage_path='$recoveredPath' AND payment_id='$faultId'"),'1');
    expect(await (helperUpload as RemoteReceiptAccess).download(recoveredAttachment),bytes);
    expect(sha256.convert(await (helperUpload as RemoteReceiptAccess)
      .download(recoveredAttachment)).toString(),digest);
    stdout.writeln('PASS: R54 E committed receipt metadata response lost one write exact path and bytes');

    stage='receipt_orphan_detection';
    final pathsBeforeFault=(jsonDecode(await storedPaths()) as List).cast<String>().toSet();
    final ledgerBeforeOrphan=await ledger();
    boundary.arm('/rest/v1/payment_receipts',beforeSend:true);
    final orphanResult=await upload.uploadReceipt(eventId:eid,paymentId:faultId,
      fileName:'r54-orphan.png',bytes:bytes,mimeType:'image/png');
    boundary.verifyAndDisarm(commits:0);
    expect(orphanResult.ok,isFalse);
    final pathsAfterFault=(jsonDecode(await storedPaths()) as List).cast<String>().toSet();
    expect(pathsAfterFault.containsAll(pathsBeforeFault),isTrue);
    final orphanPaths=pathsAfterFault.difference(pathsBeforeFault);
    expect(orphanPaths,hasLength(1));
    final orphanPath=orphanPaths.single;
    expect(orphanPath,startsWith('$eid/$faultId/'));
    expect(RegExp(r'^[0-9a-f-]+/[0-9a-f-]+/[0-9a-f-]+\.png$').hasMatch(orphanPath),isTrue);
    expect(await _sql("SELECT count(*) FROM public.payment_receipts WHERE storage_path='$orphanPath'"),'0');
    expect(await ledger(),ledgerBeforeOrphan);
    expect(await coordinator.client.storage.from(SupabaseReceiptsRepository.bucket)
      .download(orphanPath),bytes);
    // No privileged deletion claimed: global race-safe reference fencing
    // is a separate required E gate. The disposable stack owns final teardown.
    stdout.writeln('PASS: R54 E genuine orphan detected no metadata mutation or client deletion');

    stage='reversal_response_loss';
    boundary.arm('/rest/v1/rpc/void_payment');
    final lostVoid=await maintenance.voidPayment(paymentId:faultId,
      reason:'R54 fault reversal');
    boundary.verifyAndDisarm(commits:1);
    expect(lostVoid.ok,isFalse);
    await assertState(paid:7000,pix:3000,cash:4000,
      active:{pix:3000,cash:4000},voided:{excess:80000,faultId:123},
      destinations:{'$guardianId|$d1':7000});
    expect(await _sql("SELECT jsonb_agg(jsonb_build_array(a.id,pd.event_passenger_id,pd.event_day_id,a.amount_cents) ORDER BY a.id)::text FROM public.payment_allocations a JOIN public.passenger_days pd ON pd.id=a.passenger_day_id WHERE a.payment_id='$faultId'"),exactAllocation);
    final faultHistory=(await read(helper)).voidedPaymentRecords
      .singleWhere((r)=>r.id==faultId);
    expect(faultHistory.voidReason,'R54 fault reversal');
    expect(faultHistory.payerId,payer);
    expect(faultHistory.payerNameSnapshot,officialPayerName);
    expect(faultHistory.amountCents,123);
    expect((await (helperUpload as RemoteReceiptAccess).listForPayment(faultId)).single.id,
      recoveredAttachment.id);
    expect(await (helperUpload as RemoteReceiptAccess).download(recoveredAttachment),bytes);
    expect(await (helperUpload as RemoteReceiptAccess).download(receipt),bytes);
    expect((jsonDecode(await storedPaths()) as List).toSet(),pathsAfterFault);
    stdout.writeln('PASS: R54 C committed reversal response lost one write exact historical identities');
    stage='receipt_gc_candidate';
    await _verifyR54GcCandidate(coordinator:coordinator,helper:helper,eventId:eid,
      activePayment:pix,orphanPath:orphanPath,historicalPaths:[path,recoveredPath],
      bytes:bytes,digest:digest,ledger:ledger);
    await _betaAssertFailClosedState();
  } catch(error,stack) {
    final line=RegExp(r'r5_financial_journey\.dart(?::|\s+)(\d+):\d+').firstMatch(stack.toString())?.group(1)??'unavailable';
    stdout.writeln('R54 failed stage=$stage category=${_safeError(error)} line=$line');
    rethrow;
  }
}
