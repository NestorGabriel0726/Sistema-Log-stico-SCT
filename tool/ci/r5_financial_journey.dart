part of 'realtime_private_r21_live_test.dart';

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
    final groups = await r.listPassages(eid);
    expect(groups.map((g) => g.id).toList(), [pid]);
    final detail = (await r.getPassage(pid))!;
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
      final totals = await loadSupabaseFinancialTotals(actor.scope!, eid);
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
    final result = await repo.addPayment(passageId:pid, extraCents:amount,
      method:method, paymentDate:date,payerId:payerId,
      payerNameSnapshot:payerName,paymentAllocations:specs);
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
    await _betaAssertFailClosedState();
  } catch(error,stack) {
    final line=RegExp(r'r5_financial_journey\.dart(?::|\s+)(\d+):\d+').firstMatch(stack.toString())?.group(1)??'unavailable';
    stdout.writeln('R54 failed stage=$stage category=${_safeError(error)} line=$line');
    rethrow;
  }
}
