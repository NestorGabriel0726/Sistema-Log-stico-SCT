part of 'realtime_private_r21_live_test.dart';

// R5.5 B/C initial J07: continue the exact authenticated J01-J06 event.
// Business mutations use the app repositories; SQL is an independent oracle.
Future<void> _verifyR55InitialAllocation({
  required _R5Actor admin,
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
  final eid = _r5Uuid(event.id), pid = _r5Uuid(passage);
  final d1 = _r5Uuid(days.first.id), d2 = _r5Uuid(days.last.id);
  final bus = vehicles.singleWhere((v) => v.name == 'R5 bus');
  final car = vehicles.singleWhere((v) => v.name == 'R5 car');
  final busId = _r5Uuid(bus.id), carId = _r5Uuid(car.id);
  final busStop = _r5Uuid(bus.stops.first.id), carStop = _r5Uuid(car.stops.single.id);
  final guardian = _r5Uuid(pax['R5 guardian']!.id);
  final minor = _r5Uuid(pax['R5 minor']!.id);
  final student = _r5Uuid(pax['R5 student']!.id);
  final under = _r5Uuid(pax['R5 under']!.id);
  final equal = _r5Uuid(pax['R5 equal']!.id);
  final above = _r5Uuid(pax['R5 above']!.id);
  final payer = _r5Uuid(pax['R5 student']!.personId!);
  final writer = coordinator.container.read(allocationsRepositoryProvider);
  final reader = helper.container.read(allocationsRepositoryProvider);
  var stage = 'preconditions';

  Future<String> persisted() => _sql("""
    SELECT coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.id),'[]'::jsonb)::text
    FROM public.passenger_allocations a
    JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
    JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
    WHERE ep.event_id='$eid'
  """);
  Future<String> finance() => _sql("""
    SELECT jsonb_build_object(
      'totals',(SELECT to_jsonb(s) FROM public.passage_financial_summary s
          WHERE s.passage_id='$pid'),
      'payments',(SELECT jsonb_agg(to_jsonb(p) ORDER BY p.id) FROM public.payments p WHERE p.passage_id='$pid'),
      'destinations',(SELECT jsonb_agg(to_jsonb(a) ORDER BY a.id) FROM public.payment_allocations a
          JOIN public.payments p ON p.id=a.payment_id WHERE p.passage_id='$pid'),
      'receipts',(SELECT jsonb_agg(to_jsonb(r) ORDER BY r.id) FROM public.payment_receipts r
          JOIN public.payments p ON p.id=r.payment_id WHERE p.passage_id='$pid')
    )::text
  """);
  Future<void> deny(Future<StoreResult> Function() action, String code) async {
    final before = await persisted(), beforeFinance = await finance();
    final result = await action();
    // Report only a closed allowlist of fixed domain codes, never raw SDK data.
    const knownCodes = {'FINANCIAL_COVERAGE_PENDING','PERMISSION_DENIED',
      'STOP_NOT_FOUND_FOR_VEHICLE','COLO_REQUIRES_RESPONSIBLE_ALLOCATION',
      'TRAVEL_GROUP_VEHICLE_MISMATCH','PASSENGER_ALREADY_ALLOCATED',
      'VEHICLE_FULL','INVALID_RPC_RESPONSE','TRAVEL_GROUP_CONFIRMATION_REQUIRED',
      'CANNOT_RELOCATE_TO_SAME_VEHICLE','ALLOCATION_NOT_FOUND_OR_INACTIVE',
      'TARGET_VEHICLE_NOT_FOUND'};
    final observed = knownCodes.contains(result.errorCode) ? result.errorCode : 'other';
    stdout.writeln('R55_J07_DENIAL stage=$stage expected=$code observed=$observed ok=${result.ok}');
    expect(result.ok, isFalse, reason: 'R55 denied allocation');
    expect(result.errorCode, code);
    expect(await persisted(), before);
    expect(await finance(), beforeFinance);
  }
  Future<void> allocate(String p, String d, String v, String stop) async {
    final result = await writer.allocate(passengerId:p, dayId:d, vehicleId:v, stopId:stop);
    expect(result.ok, isTrue, reason:'R55 authorized real allocation; no retry');
  }
  try {
    await _betaAssertFailClosedState();
    expect(await persisted(), '[]');
    expect(await _sql("SELECT total_expected_cents::text||':'||total_paid_cents::text FROM public.passage_financial_summary WHERE passage_id='$pid'"),'74070:7000');
    expect(await _r5Allowed(coordinator,eid,'allocate_passengers'),isTrue);
    stage = 'financial_pending';
    await deny(() => writer.allocate(passengerId:guardian, dayId:d1, vehicleId:carId, stopId:carStop),'FINANCIAL_COVERAGE_PENDING');
    stdout.writeln('PASS: R55 J07 partial explicit payment cannot allocate and exact state preserved');

    stage = 'explicit_coverage';
    // The existing 7000 cents cover only guardian/day 1. Add exactly the
    // remaining 67070 cents across six paying passenger-days, not the Colos
    // below threshold, via the real authenticated payment repository.
    final specs = [
      PaymentAllocationSpec(passengerId:guardian,dayId:d1,amountCents:5345),
      PaymentAllocationSpec(passengerId:guardian,dayId:d2,amountCents:12345),
      PaymentAllocationSpec(passengerId:minor,dayId:d1,amountCents:12345),
      PaymentAllocationSpec(passengerId:student,dayId:d2,amountCents:12345),
      PaymentAllocationSpec(passengerId:equal,dayId:d1,amountCents:12345),
      PaymentAllocationSpec(passengerId:above,dayId:d2,amountCents:12345),
    ];
    expect(specs.fold<int>(0,(sum,s)=>sum+s.amountCents),67070);
    final pay = await coordinator.container.read(passagesRepositoryProvider).addPayment(
      passageId:pid,extraCents:67070,method:PaymentMethod.pix,
      paymentDate:CivilDate.fromLocalDateTime(DateTime(2027,6,5)),
      payerId:payer,payerNameSnapshot:'R5 student',paymentAllocations:specs);
    expect(pay.ok,isTrue,reason:'R55 explicit financial coverage via repository');
    expect(await _sql("SELECT total_expected_cents::text||':'||total_paid_cents::text FROM public.passage_financial_summary WHERE passage_id='$pid'"),'74070:74070');
    final expectedDestinations = {
      '$guardian|$d1':12345,'$guardian|$d2':12345,
      '$minor|$d1':12345,'$student|$d2':12345,
      '$equal|$d1':12345,'$above|$d2':12345,
    };
    final destinations = jsonDecode(await _sql("""
      SELECT jsonb_object_agg(k,cents)::text FROM (
        SELECT pd.event_passenger_id::text||'|'||pd.event_day_id::text AS k,
          sum(a.amount_cents) AS cents
        FROM public.payment_allocations a JOIN public.payments p ON p.id=a.payment_id
        JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
        WHERE p.passage_id='$pid' AND p.status='ACTIVE' AND p.allocations_known GROUP BY 1
      ) q
    """));
    expect(destinations,expectedDestinations);
    final coveredFinance = await finance();
    stdout.writeln('PASS: R55 J07 exact six paying days covered without exempt Colo destination');

    stage = 'scope_and_family';
    for(final actor in [helper,captain,assistant,member,external]) {
      final repo=actor.container.read(allocationsRepositoryProvider);
      await deny(()=>repo.allocate(passengerId:guardian,dayId:d1,vehicleId:carId,stopId:carStop),'PERMISSION_DENIED');
    }
    await deny(()=>writer.allocate(passengerId:guardian,dayId:d1,vehicleId:carId,stopId:busStop),'STOP_NOT_FOUND_FOR_VEHICLE');
    await deny(()=>writer.allocate(passengerId:under,dayId:d1,vehicleId:carId,stopId:carStop),'COLO_REQUIRES_RESPONSIBLE_ALLOCATION');
    stdout.writeln('PASS: R55 J07 actor scope foreign stop and missing guardian denials exact');

    stage = 'allocation';
    // Day 1: 3 paid seats (including Colo exactly at threshold), 4 people.
    // Day 2: same guardian and under-threshold child, paid older Colo and student.
    await allocate(guardian,d1,carId,carStop);
    await allocate(equal,d1,carId,carStop);
    await allocate(minor,d1,carId,carStop);
    await allocate(under,d1,carId,carStop); // exempt child even when seats are full
    // The group wrapper checks the already allocated dependent Colos before
    // the inner allocate_passenger duplicate guard. Keep both exact denials.
    stage = 'family_vehicle_mismatch';
    await deny(()=>writer.allocate(passengerId:guardian,dayId:d1,vehicleId:busId,stopId:busStop),'TRAVEL_GROUP_VEHICLE_MISMATCH');
    stage = 'allocation_day2';
    await allocate(guardian,d2,busId,busStop);
    await allocate(above,d2,busId,busStop);
    await allocate(student,d2,busId,busStop);
    await allocate(under,d2,busId,busStop);
    // Same vehicle/day with spare seats isolates duplicate guard from
    // vehicle-full and family mismatch guards.
    stage = 'duplicate_same_vehicle';
    await deny(()=>writer.allocate(passengerId:guardian,dayId:d2,vehicleId:busId,stopId:busStop),'PASSENGER_ALREADY_ALLOCATED');

    stage = 'oracle';
    final expected = {
      '$guardian|$d1|$carId|$carStop',
      '$equal|$d1|$carId|$carStop',
      '$minor|$d1|$carId|$carStop',
      '$under|$d1|$carId|$carStop',
      '$guardian|$d2|$busId|$busStop',
      '$above|$d2|$busId|$busStop',
      '$student|$d2|$busId|$busStop',
      '$under|$d2|$busId|$busStop',
    };
    final rows = jsonDecode(await _sql("""
      SELECT jsonb_agg(jsonb_build_array(a.id,pd.event_passenger_id,pd.event_day_id,a.vehicle_id,a.stop_id,a.position,a.status) ORDER BY a.id)::text
      FROM public.passenger_allocations a
      JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
      JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
      WHERE ep.event_id='$eid'
    """)) as List;
    expect(rows,hasLength(8));
    expect(rows.map((r)=>r[0]).toSet(),hasLength(8));
    expect(rows.every((r)=>r[6]=='ACTIVE'),isTrue);
    expect(rows.map((r)=>[r[1],r[2],r[3],r[4]].join('|')).toSet(),expected);
    final actual=await reader.listForEvent(eid,activeOnly:false);
    final written=await writer.listForEvent(eid,activeOnly:false);
    expect(actual,hasLength(8));
    expect(written,hasLength(8));
    Map<String,String> signature(List<Allocation> values) => {
      for(final a in values) a.id:[a.passengerId,a.dayId,a.vehicleId,a.stopId,a.position,a.status.name].join('|')
    };
    final oracle={for(final r in rows) r[0] as String:[r[1],r[2],r[3],r[4],r[5],'active'].join('|')};
    expect(signature(actual),oracle);
    expect(signature(written),oracle);
    expect((await reader.listForVehicleDay(carId,d1)).map((a)=>a.id).toSet(),actual.where((a)=>a.vehicleId==carId && a.dayId==d1).map((a)=>a.id).toSet());
    expect((await reader.listForVehicleDay(busId,d2)).map((a)=>a.id).toSet(),actual.where((a)=>a.vehicleId==busId && a.dayId==d2).map((a)=>a.id).toSet());
    expect(await finance(),coveredFinance);
    stdout.writeln('PASS: R55 J07 exact eight active identities two days vehicles stops and financial invariance');

    stage = 'capacity_dashboard';
    final expectedCapacity = {
      '$carId|$d1':[3,4,2,0],
      '$carId|$d2':[0,0,0,3],
      '$busId|$d1':[0,0,0,35],
      '$busId|$d2':[3,4,2,32],
    };
    final capacities=jsonDecode(await _sql("""
      SELECT jsonb_object_agg(vehicle_id::text||'|'||event_day_id::text,
        jsonb_build_array(active_allocations_count,total_people_count,colo_allocations_count,available_seats))::text
      FROM public.vehicle_daily_capacity_summary WHERE event_id='$eid'
    """));
    expect(capacities,expectedCapacity);
    final group=(await helper.container.read(passagesRepositoryProvider).getPassage(pid))!;
    final totals=await loadSupabaseFinancialTotals(helper.scope!,eid);
    final overview=OverviewSnapshot.fromData(event:event,days:days,passengers:pax.values.toList(),
      vehicles:vehicles,allocations:actual,passages:[group],serverTotals:totals);
    expect(overview.finance.expectedCents,74070);
    expect(overview.finance.paidCents,74070);
    expect(overview.finance.pendingCents,0);
    expect(overview.stats,hasLength(4));
    expect({for(final s in overview.stats) '${s.vehicleId}|${s.dayId}':[s.occupied,s.peopleTransported,s.coloCount,s.capacity-s.occupied]},expectedCapacity);
    await _betaAssertFailClosedState();
    stdout.writeln('PASS: R55 J07 contextual seat people and Dashboard SQL parity four vehicle days');

    // J07 C/D continuation on the very same paid day and original IDs.
    // The original four capacity cells remain mandatory above; no fixture
    // reduction, no direct SQL business writes and no new payment.
    stage='family_relocation';
    final family=[guardian,equal,under].map((p)=>
      actual.singleWhere((a)=>a.passengerId==p && a.dayId==d1).id).toList();
    final originalById={for(final r in rows) r[0] as String:r as List};
    final originalFamily=family.toSet();
    expect(originalFamily,hasLength(3));
    final beforeGroup=await persisted();
    Future<String> audit()=>_sql("SELECT coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.id),'[]'::jsonb)::text FROM public.audit_logs a WHERE a.event_id='$eid'");
    Future<void> denyGroup(Future<StoreResult> Function() action,String code) async {
      final beforeAudit=await audit();
      await deny(action,code);
      expect(await audit(),beforeAudit);
    }
    await denyGroup(()=>writer.relocateGroup(allocationIds:[family.first],
      targetVehicleId:busId,targetStopId:busStop,confirmed:true),'TRAVEL_GROUP_CONFIRMATION_REQUIRED');
    await denyGroup(()=>writer.relocateGroup(allocationIds:family,
      targetVehicleId:carId,targetStopId:carStop,confirmed:true),'CANNOT_RELOCATE_TO_SAME_VEHICLE');
    await denyGroup(()=>writer.relocateGroup(allocationIds:family,
      targetVehicleId:busId,targetStopId:carStop,confirmed:true),'STOP_NOT_FOUND_FOR_VEHICLE');
    await denyGroup(()=>reader.relocateGroup(allocationIds:family,
      targetVehicleId:busId,targetStopId:busStop,confirmed:true),'PERMISSION_DENIED');
    expect(await persisted(),beforeGroup);
    stdout.writeln('PASS: R55 J07 incomplete group wrong stop same vehicle and read-only relocation denied without audit mutation');

    stage='family_atomic_commit';
    final moved=await writer.relocateGroup(allocationIds:family,
      targetVehicleId:busId,targetStopId:busStop,confirmed:true);
    expect(moved.ok,isTrue,reason:'R55 confirmed family relocation');
    final history=jsonDecode(await _sql("""
      SELECT coalesce(jsonb_agg(jsonb_build_object(
        'id',a.id,'passenger',pd.event_passenger_id,'day',pd.event_day_id,
        'vehicle',a.vehicle_id,'stop',a.stop_id,'position',a.position,
        'status',a.status,'from',a.relocated_from_allocation_id,
        'to',a.relocated_to_allocation_id) ORDER BY a.id),'[]'::jsonb)::text
      FROM public.passenger_allocations a
      JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
      JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
      WHERE ep.event_id='$eid'
    """)) as List;
    expect(history,hasLength(11));
    final byId={for(final r in history) r['id'] as String:r as Map};
    final newIds=<String>{};
    for(final oldId in family) {
      final old=byId[oldId]!, prior=originalById[oldId]!;
      expect([old['passenger'],old['day'],old['vehicle'],old['stop'],old['position']],
        [prior[1],prior[2],prior[3],prior[4],prior[5]]);
      expect(old['status'],'RELOCATED');
      final nextId=_r5Uuid(old['to'] as String);
      expect(newIds.add(nextId),isTrue);
      final next=byId[nextId]!;
      expect([next['passenger'],next['day'],next['vehicle'],next['stop'],next['status'],next['from']],
        [old['passenger'],d1,busId,busStop,'ACTIVE',oldId]);
      expect(next['to'],isNull);
    }
    expect(newIds,hasLength(3));
    for(final prior in rows.where((r)=>!originalFamily.contains(r[0]))) {
      final current=byId[prior[0]]!;
      expect([current['passenger'],current['day'],current['vehicle'],current['stop'],
        current['position'],current['status']],[prior[1],prior[2],prior[3],prior[4],prior[5],prior[6]]);
      expect(current['to'],isNull);
    }
    final movedCapacity={
      '$carId|$d1':[1,1,0,2],
      '$carId|$d2':[0,0,0,3],
      '$busId|$d1':[2,3,2,33],
      '$busId|$d2':[3,4,2,32],
    };
    Future<dynamic> capacityOracle()=>_sql("""
      SELECT jsonb_object_agg(vehicle_id::text||'|'||event_day_id::text,
        jsonb_build_array(active_allocations_count,total_people_count,colo_allocations_count,available_seats))::text
      FROM public.vehicle_daily_capacity_summary WHERE event_id='$eid'
    """).then(jsonDecode);
    expect(await capacityOracle(),movedCapacity);
    expect(await finance(),coveredFinance);
    final movedRead=await reader.listForEvent(eid,activeOnly:false);
    final movedWrite=await writer.listForEvent(eid,activeOnly:false);
    final movedOracle={for(final r in history) r['id'] as String:
      [r['passenger'],r['day'],r['vehicle'],r['stop'],r['position'],
       (r['status'] as String).toLowerCase()].join('|')};
    expect(signature(movedRead),movedOracle);
    expect(signature(movedWrite),movedOracle);
    final movedOverview=OverviewSnapshot.fromData(event:event,days:days,
      passengers:pax.values.toList(),vehicles:vehicles,allocations:movedRead,
      passages:[group],serverTotals:totals);
    expect({for(final s in movedOverview.stats)
      '${s.vehicleId}|${s.dayId}':[s.occupied,s.peopleTransported,s.coloCount,s.capacity-s.occupied]},movedCapacity);
    stdout.writeln('PASS: R55 J07 atomic three-person family relocation exact bidirectional history capacity Dashboard and finance');

    stage='stale_family_and_desist';
    await denyGroup(()=>writer.relocateGroup(allocationIds:family,
      targetVehicleId:carId,targetStopId:carStop,confirmed:true),'ALLOCATION_NOT_FOUND_OR_INACTIVE');
    final movedGuardian=byId[family.first]!['to'] as String;
    // Group guard may be raised by the deferred integrity trigger before
    // the wrapper's explicit check. Assert denial and exact rollback,
    // without choosing between these equivalent closed domain reasons.
    final beforeDesist=await persisted(), beforeDesistAudit=await audit();
    final partial=await writer.markDesisted(allocationId:movedGuardian);
    expect(partial.ok,isFalse);
    expect(partial.errorCode,isIn(['TRAVEL_GROUP_CONFIRMATION_REQUIRED','COLO_REQUIRES_RESPONSIBLE_ALLOCATION']));
    expect(await persisted(),beforeDesist);
    expect(await audit(),beforeDesistAudit);
    expect(await finance(),coveredFinance);
    final studentAllocation=actual.singleWhere((a)=>a.passengerId==student && a.dayId==d2).id;
    final studentDesist=await writer.markDesisted(allocationId:studentAllocation);
    expect(studentDesist.ok,isTrue,reason:'R55 standalone operational desist');
    final afterDesist=jsonDecode(await _sql("""
      SELECT jsonb_agg(jsonb_build_array(a.id,a.status) ORDER BY a.id)::text
      FROM public.passenger_allocations a JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
      JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
      WHERE ep.event_id='$eid'
    """)) as List;
    expect(afterDesist,hasLength(11));
    expect({for(final r in afterDesist) r[0]:r[1]},
      {for(final r in history) r['id']:r['id']==studentAllocation?'DESISTED':r['status']});
    final afterCapacity={...movedCapacity,'$busId|$d2':[2,3,2,33]};
    expect(await capacityOracle(),afterCapacity);
    expect(await finance(),coveredFinance);
    final afterRead=await reader.listForEvent(eid,activeOnly:false);
    expect(afterRead,hasLength(11));
    expect(afterRead.singleWhere((a)=>a.id==studentAllocation).status.name,'desisted');
    final finalOverview=OverviewSnapshot.fromData(event:event,days:days,
      passengers:pax.values.toList(),vehicles:vehicles,allocations:afterRead,
      passages:[group],serverTotals:totals);
    expect({for(final s in finalOverview.stats)
      '${s.vehicleId}|${s.dayId}':[s.occupied,s.peopleTransported,s.coloCount,s.capacity-s.occupied]},afterCapacity);
    expect(finalOverview.finance.expectedCents,74070);
    expect(finalOverview.finance.paidCents,74070);
    expect(finalOverview.finance.pendingCents,0);
    await _betaAssertFailClosedState();
    stdout.writeln('PASS: R55 J07 stale family partial guardian desist denied standalone desist preserves paid history and Dashboard');

    stage='independent_paid_roots';
    // New roots are additive: the original canonical group and 11 rows
    // above remain mandatory. A dedicated one-seat vehicle avoids changing
    // the original capacity fixture or the six paid days.
    final vehicleRepo=coordinator.container.read(vehiclesRepositoryProvider);
    final addedVehicle=await vehicleRepo.addVehicle(eventId:eid,name:'R55 last seat',
      type:VehicleType.car,physicalCapacity:1,localCapacity:1,stops:const [
        VehicleStop(id:'',name:'R55 last seat point',sequence:1),
      ]);
    expect(addedVehicle.ok,isTrue);
    final raceVehicle=_r5Uuid(addedVehicle.message);
    final raceStop=_r5Uuid((await vehicleRepo.getVehicle(raceVehicle))!.stops.single.id);
    final roots=<String>[], contestants=<String>[];
    final passRepo=coordinator.container.read(passagesRepositoryProvider);
    for(final name in ['R55 independent A','R55 independent B']) {
      final before=(await passRepo.listPassages(eid)).map((p)=>p.id).toSet();
      final created=await passRepo.createPassage(eventId:eid,buyerName:name,
        paidCents:12345,method:PaymentMethod.pix,
        passengers:[PassengerDraft(name:name,dayIds:[d1])],
        registrationDate:CivilDate.fromLocalDateTime(DateTime(2027,6,1)),
        paymentDate:CivilDate.fromLocalDateTime(DateTime(2027,6,1)),
        paymentAllocations:[PaymentAllocationSpec(passengerDraftIndex:0,dayId:d1,amountCents:12345)]);
      expect(created.ok,isTrue,reason:'R55 independently funded passage');
      final after=(await passRepo.listPassages(eid)).map((p)=>p.id).toSet();
      expect(after.containsAll(before),isTrue);
      final root=_r5Uuid(after.difference(before).single);
      roots.add(root);
      final participant=_r5Uuid((await passRepo.getPassage(root))!.passengerIds.single);
      contestants.add(participant);
      expect(await _sql("SELECT total_expected_cents::text||':'||total_paid_cents::text FROM public.passage_financial_summary WHERE passage_id='$root'"),'12345:12345');
    }
    expect(roots.toSet(),hasLength(2));
    expect(contestants.toSet(),hasLength(2));
    Future<String> allFinance()=>_sql("""
      SELECT jsonb_build_object(
      'totals',(SELECT jsonb_agg(to_jsonb(s) ORDER BY s.passage_id) FROM public.passage_financial_summary s WHERE s.event_id='$eid'),
      'payments',(SELECT jsonb_agg(to_jsonb(p) ORDER BY p.id) FROM public.payments p JOIN public.passages g ON g.id=p.passage_id WHERE g.event_id='$eid'),
      'destinations',(SELECT jsonb_agg(to_jsonb(a) ORDER BY a.id) FROM public.payment_allocations a JOIN public.payments p ON p.id=a.payment_id JOIN public.passages g ON g.id=p.passage_id WHERE g.event_id='$eid'),
      'receipts',(SELECT jsonb_agg(to_jsonb(r) ORDER BY r.id) FROM public.payment_receipts r JOIN public.payments p ON p.id=r.payment_id JOIN public.passages g ON g.id=p.passage_id WHERE g.event_id='$eid'))::text
    """);
    final allPaid=await allFinance();
    expect(await finance(),coveredFinance);
    stage='last_seat_observed_lock';
    final adminWriter=admin.container.read(allocationsRepositoryProvider);
    // Both authenticated HTTP RPCs must be blocked behind a real local
    // row lock before release. The holder only locks; no business mutation.
    final holder=await Process.start('psql',[
      '-XAtq','-w','-h','127.0.0.1','-p','54322','-U','postgres','-d','postgres',
      '-v','ON_ERROR_STOP=1'],environment:{'PGPASSWORD':'postgres'});
    final output=StreamIterator(holder.stdout.transform(utf8.decoder).transform(const LineSplitter()));
    final errors=holder.stderr.drain<void>();
    List<Future<StoreResult>> pending=[];
    var observed=false;
    final jwtA=coordinator.jwt,jwtB=admin.jwt;
    try {
      holder.stdin.writeln("BEGIN; SET LOCAL idle_in_transaction_session_timeout='8s'; SELECT id FROM public.vehicles WHERE id='$raceVehicle' FOR UPDATE; SELECT 'R55_SEAT_LOCK_READY';");
      await holder.stdin.flush();
      var ready=false;
      for(var i=0;i<3;i++) {
        if(!await output.moveNext().timeout(const Duration(seconds:3))) break;
        if(output.current=='R55_SEAT_LOCK_READY') {ready=true;break;}
      }
      expect(ready,isTrue);
      pending=[
        writer.allocate(passengerId:contestants[0],dayId:d1,vehicleId:raceVehicle,stopId:raceStop),
        adminWriter.allocate(passengerId:contestants[1],dayId:d1,vehicleId:raceVehicle,stopId:raceStop),
      ];
      final watch=Stopwatch()..start();
      while(watch.elapsed<const Duration(seconds:4)) {
        if(await _sql("""
          SELECT count(*) FROM pg_stat_activity
          WHERE datname=current_database() AND wait_event_type='Lock'
            AND query ILIKE '%allocate_passenger_for_day%'
            AND pid<>pg_backend_pid() AND cardinality(pg_blocking_pids(pid))>0
        """)=='2') {observed=true;break;}
        await Future<void>.delayed(const Duration(milliseconds:40));
      }
      expect(observed,isTrue,reason:'R55 both independent RPCs observed waiting on database locks');
      holder.stdin.writeln("COMMIT; SELECT 'R55_SEAT_LOCK_RELEASED';");
      await holder.stdin.flush();
      expect(await output.moveNext().timeout(const Duration(seconds:3)),isTrue);
      expect(output.current,'R55_SEAT_LOCK_RELEASED');
    } finally {
      try {await holder.stdin.close();await holder.exitCode.timeout(const Duration(seconds:5));}
      finally {holder.kill();await output.cancel();await errors;}
      // Never abandon pending mutations if the barrier fails.
      if(!observed && pending.isNotEmpty) await Future.wait(pending);
    }
    final outcomes=await Future.wait(pending);
    expect(coordinator.jwt==jwtA && admin.jwt==jwtB,isTrue);
    expect(outcomes.where((r)=>r.ok),hasLength(1));
    expect(outcomes.where((r)=>!r.ok).single.errorCode,'VEHICLE_FULL');
    final winIndex=outcomes.indexWhere((r)=>r.ok), loseIndex=1-winIndex;
    final winningPassenger=contestants[winIndex], losingPassenger=contestants[loseIndex];
    final raceRows=await writer.listForVehicleDay(raceVehicle,d1);
    expect(raceRows,hasLength(1));
    final winningAllocation=raceRows.single;
    expect(winningAllocation.passengerId,winningPassenger);
    expect(winningAllocation.status.name,'active');
    expect(await allFinance(),allPaid);
    expect(await _sql("SELECT active_allocations_count::text||':'||available_seats::text FROM public.vehicle_daily_capacity_summary WHERE vehicle_id='$raceVehicle' AND event_day_id='$d1'"),'1:0');
    stdout.writeln('PASS: R55 J07 independent paid roots observed two lock waiters one last-seat winner one VEHICLE_FULL exact finance');

    stage='independent_substitution';
    final beforeSub=await persisted(), beforeSubAudit=await audit();
    final wrongSub=await writer.markDesisted(allocationId:winningAllocation.id,
      substitute:PassengerDraft(id:losingPassenger,name:'R55 substitute',dayIds:[d1]),
      substituteStopId:busStop);
    expect(wrongSub.ok,isFalse);
    expect(wrongSub.errorCode,'STOP_NOT_FOUND_FOR_VEHICLE');
    expect(await persisted(),beforeSub);
    expect(await audit(),beforeSubAudit);
    expect(await allFinance(),allPaid);
    final substitute=await writer.markDesisted(allocationId:winningAllocation.id,
      substitute:PassengerDraft(id:losingPassenger,name:'R55 substitute',dayIds:[d1]),
      substituteStopId:raceStop);
    expect(substitute.ok,isTrue,reason:'R55 atomic independently funded substitution');
    final replaced=await writer.listForVehicleDay(raceVehicle,d1);
    expect(replaced,hasLength(2));
    final activeReplacement=replaced.singleWhere((r)=>r.status.name=='active');
    expect(activeReplacement.passengerId,losingPassenger);
    expect(replaced.singleWhere((r)=>r.id==winningAllocation.id).status.name,'desisted');
    final replacementId=_r5Uuid(activeReplacement.id), oldId=_r5Uuid(winningAllocation.id);
    expect(await _sql("""
      SELECT count(*) FROM public.passenger_allocations old
      JOIN public.passenger_allocations new ON new.replacement_from_allocation_id=old.id
      WHERE old.id='$oldId' AND new.id='$replacementId'
        AND old.replacement_passenger_id='$losingPassenger'
        AND old.status='DESISTED' AND new.status='ACTIVE'
    """),'1');
    expect(await allFinance(),allPaid);
    stdout.writeln('PASS: R55 J07 independently paid substitution rollback wrong stop exact replacement links and finance');

    stage='collective_desist';
    final groupIds=newIds.toList();
    final beforeCollective=await persisted(), beforeCollectiveAudit=await audit();
    final deniedGroup=await reader.markDesistedGroup(allocationIds:groupIds,confirmed:true);
    expect(deniedGroup.ok,isFalse);
    expect(deniedGroup.errorCode,'PERMISSION_DENIED');
    expect(await persisted(),beforeCollective);
    expect(await audit(),beforeCollectiveAudit);
    final collective=await writer.markDesistedGroup(allocationIds:groupIds,confirmed:true);
    expect(collective.ok,isTrue,reason:'R55 atomic collective desist');
    final finalRows=await writer.listForEvent(eid,activeOnly:false);
    expect(finalRows,hasLength(13));
    expect(finalRows.where((r)=>newIds.contains(r.id)).every((r)=>r.status.name=='desisted'),isTrue);
    expect(finalRows.where((r)=>r.status.name=='active'),hasLength(5));
    expect(await finance(),coveredFinance);
    expect(await allFinance(),allPaid);
    final allVehicles=await vehicleRepo.listVehicles(eid);
    final allPassengers=await coordinator.container.read(passengersRepositoryProvider).listPassengers(eid);
    final allGroups=await passRepo.listPassages(eid);
    final allTotals=await loadSupabaseFinancialTotals(coordinator.scope!,eid);
    final finalDashboard=OverviewSnapshot.fromData(event:event,days:days,passengers:allPassengers,
      vehicles:allVehicles,allocations:finalRows,passages:allGroups,serverTotals:allTotals);
    expect(finalDashboard.finance.expectedCents,98760);
    expect(finalDashboard.finance.paidCents,98760);
    expect(finalDashboard.finance.pendingCents,0);
    expect({for(final s in finalDashboard.stats)
      '${s.vehicleId}|${s.dayId}':[s.occupied,s.peopleTransported,s.coloCount,s.capacity-s.occupied]},await capacityOracle());
    await _betaAssertFailClosedState();
    stdout.writeln('PASS: R55 J07 collective family desist exact 13 historical rows five active finance Dashboard parity');

    // J08 continues J07 without direct business SQL writes or clock override.
    stage='j08_checkin';
    final active=finalRows.where((a)=>a.isActive).toList();
    final onBus=active.singleWhere((a)=>a.vehicleId==busId && a.dayId==d2 && a.passengerId==guardian);
    final onCar=active.singleWhere((a)=>a.vehicleId==carId && a.dayId==d1 && a.passengerId==minor);
    final stale=finalRows.singleWhere((a)=>a.id==studentAllocation);
    final checkWriter=coordinator.container.read(checkInRepositoryProvider);
    final checkProvider=eventCheckInsProvider(eid);
    final combinedProvider=eventOperationalCheckInProvider(eid);
    final checkSub=coordinator.container.listen(checkProvider,(_,__){});
    final combinedSub=coordinator.container.listen(combinedProvider,(_,__){});
    final allocationBaseline=await persisted();
    final jwt=assistant.jwt;
    Future<String> checkRows()=>_sql("""
      SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY id),'[]'::jsonb)::text
      FROM public.operational_checkin_records q WHERE event_id='$eid'
    """);
    List<Object?> checkSignature(CheckInRecord r)=>[
      r.allocationId,r.direction,r.outcome,r.at.toUtc().microsecondsSinceEpoch,
    ];
    String checkKey(String id,String direction)=>'$id|$direction';
    final expectedChecks=<String,CheckInSegmentStatus>{};
    Future<void> verifyLive() async {
      await _until((){
        // Combined feed is Provider<AsyncValue<...>> (not Future/Stream); wait
        // for current non-obsolete data the same way R4.3E does.
        final checks=withoutObsoleteOperationalData(coordinator.container.read(checkProvider));
        final combined=withoutObsoleteOperationalData(coordinator.container.read(combinedProvider));
        if(!checks.hasValue || checks.hasError || !combined.hasValue || combined.hasError) return false;
        final checkRowsLive=checks.requireValue;
        final snap=combined.requireValue;
        if(checkRowsLive.length!=expectedChecks.length ||
          snap.records.length!=expectedChecks.length || snap.allocations.length!=13) {
          return false;
        }
        for(final a in active) {
          for(final direction in ['OUTBOUND','RETURN']) {
            if(snap.segmentStatus(a.id,direction)!=(expectedChecks[checkKey(a.id,direction)]??CheckInSegmentStatus.pending)) return false;
          }
        }
        return checkRowsLive.every((r)=>expectedChecks[checkKey(r.allocationId,r.direction)]==
          (r.isAttended?CheckInSegmentStatus.attended:CheckInSegmentStatus.absent));
      });
      final sqlRecords=(jsonDecode(await checkRows()) as List)
        .map((r)=>checkInFromRow(Map<String,dynamic>.from(r as Map))).toList();
      final combined=withoutObsoleteOperationalData(coordinator.container.read(combinedProvider)).requireValue;
      expect(withoutObsoleteOperationalData(coordinator.container.read(checkProvider)).requireValue.map(checkSignature).toList(),
        sqlRecords.map(checkSignature).toList());
      expect(combined.records.map(checkSignature).toList(),sqlRecords.map(checkSignature).toList());
      expect(signature(combined.allocations),signature(finalRows));
      expect(await persisted(),allocationBaseline);
      expect(await allFinance(),allPaid);
      expect(await finance(),coveredFinance);
      final overview=OverviewSnapshot.fromData(event:event,days:days,passengers:allPassengers,
        vehicles:allVehicles,allocations:combined.allocations,passages:allGroups,serverTotals:allTotals);
      expect(overview.finance.expectedCents,98760);
      expect(overview.finance.paidCents,98760);
      expect(overview.finance.pendingCents,0);
      expect({for(final s in overview.stats)
        '${s.vehicleId}|${s.dayId}':[s.occupied,s.peopleTransported,s.coloCount,s.capacity-s.occupied]},await capacityOracle());
    }
    Future<void> denyCheck(Future<StoreResult> Function() action,String error) async {
      final before=await checkRows(), beforeAudit=await audit();
      final result=await action();
      expect(result.ok,isFalse);
      expect(result.errorCode,error);
      expect(await checkRows(),before);
      expect(await audit(),beforeAudit);
      expect(await persisted(),allocationBaseline);
      expect(await allFinance(),allPaid);
    }
    Future<void> setOutcome(Allocation a,String direction,CheckInOutcome outcome) async {
      final result=await checkWriter.setCheckInOutcome(a.id,direction,outcome,confirmEarly:true);
      expect(result.ok,isTrue);
      expectedChecks[checkKey(a.id,direction)]=outcome==CheckInOutcome.attended
        ?CheckInSegmentStatus.attended:CheckInSegmentStatus.absent;
      await verifyLive();
    }
    Future<void> revertOutcome(String id,String direction) async {
      expect((await checkWriter.revertCheckIn(id,direction)).ok,isTrue);
      expectedChecks.remove(checkKey(id,direction));
      await verifyLive();
    }
    try {
      // StreamProvider exposes .future; combined Provider<AsyncValue> does not.
      await coordinator.container.read(checkProvider.future);
      await _until((){
        final combined=withoutObsoleteOperationalData(coordinator.container.read(combinedProvider));
        return combined.hasValue && !combined.hasError && !combined.isLoading;
      });
      await verifyLive();
      if(await _sql("SELECT (ed.event_date>(now() AT TIME ZONE coalesce(e.timezone,'America/Bahia'))::date)::int FROM public.event_days ed JOIN public.events e ON e.id=ed.event_id WHERE ed.id='$d2'")=='1') {
        await denyCheck(()=>checkWriter.performCheckIn(onBus.id,'OUTBOUND'),'EARLY_CHECKIN_BLOCKED');
        await denyCheck(()=>assistant.container.read(checkInRepositoryProvider)
          .performCheckIn(onBus.id,'OUTBOUND',confirmEarly:true),'EARLY_CHECKIN_REQUIRES_COORDINATOR');
      }
      expect((await checkWriter.performCheckIn(onBus.id,'OUTBOUND',confirmEarly:true)).ok,isTrue);
      expectedChecks[checkKey(onBus.id,'OUTBOUND')]=CheckInSegmentStatus.attended;
      await verifyLive();
      await setOutcome(onBus,'RETURN',CheckInOutcome.absent);
      await setOutcome(onCar,'OUTBOUND',CheckInOutcome.absent);
      await setOutcome(onCar,'RETURN',CheckInOutcome.attended);
      expect(await checkWriter.hasCheckIn(onBus.id,'OUTBOUND'),isTrue);
      expect(await checkWriter.hasCheckIn(onBus.id,'RETURN'),isFalse);
      expect(await checkWriter.hasCheckIn(onCar.id,'OUTBOUND'),isFalse);
      expect(await checkWriter.hasCheckIn(onCar.id,'RETURN'),isTrue);
      stdout.writeln('PASS: R55 J08 two vehicle days independent attendance absence CDC SQL Dashboard and finance');
      stage='j08_permissions';
      await denyCheck(()=>checkWriter.setCheckInOutcome(stale.id,'OUTBOUND',CheckInOutcome.absent),'ALLOCATION_NOT_FOUND_OR_INACTIVE');
      await denyCheck(()=>checkWriter.revertCheckIn(stale.id,'OUTBOUND'),'ALLOCATION_NOT_FOUND_OR_INACTIVE');
      for(final actor in [helper,member,external]) {
        await denyCheck(()=>actor.container.read(checkInRepositoryProvider)
          .setCheckInOutcome(onBus.id,'RETURN',CheckInOutcome.absent),'PERMISSION_DENIED');
      }
      final settings=await coordinator.client.rpc('patch_event_checkin_settings',params:{
        'p_event_id':eid,'p_helper_checkin_enabled':true,
      });
      expect((settings as Map)['success'],isTrue);
      await assistant.reconcile();
      await _until(()=>assistant.access(eid).can(SctPermission.performCheckIn,vehicleId:busId));
      final helperChecks=assistant.container.read(checkInRepositoryProvider);
      await denyCheck(()=>helperChecks.setCheckInOutcome(onCar.id,'RETURN',CheckInOutcome.absent),'PERMISSION_DENIED');
      await denyCheck(()=>helperChecks.revertCheckIn(onBus.id,'OUTBOUND'),'PERMISSION_DENIED');
      expect((await helperChecks.setCheckInOutcome(onBus.id,'OUTBOUND',CheckInOutcome.absent)).ok,isTrue);
      expectedChecks[checkKey(onBus.id,'OUTBOUND')]=CheckInSegmentStatus.absent;
      await verifyLive();
      final assignment=(await coordinator.assignments.listForUser(
        congregationId:coordinator.scope!.environmentId,userId:assistant.id))
        .singleWhere((a)=>a.eventIds.contains(eid) && a.role==EventAccessRole.captainHelper);
      expect((await coordinator.assignments.setCaptainHelperCheckFlags(
        assignmentId:assignment.id,checkInAuthorized:false,checkOutAuthorized:true)).ok,isTrue);
      await assistant.reconcile();
      await _until(()=>assistant.access(eid).can(SctPermission.performCheckOut,vehicleId:busId) &&
        !assistant.access(eid).can(SctPermission.performCheckIn,vehicleId:busId));
      await denyCheck(()=>helperChecks.setCheckInOutcome(onBus.id,'RETURN',CheckInOutcome.absent),'PERMISSION_DENIED');
      expect((await helperChecks.revertCheckIn(onBus.id,'RETURN')).ok,isTrue);
      expectedChecks.remove(checkKey(onBus.id,'RETURN'));
      await verifyLive();
      expect(await checkWriter.hasCheckIn(onBus.id,'OUTBOUND'),isFalse);
      expect(assistant.jwt==jwt,isTrue);
      stdout.writeln('PASS: R55 J08 scoped operation flags deny wrong vehicle stale history and independent reversal');
      stage='j08_revocation';
      expect((await coordinator.assignments.revoke(assignment.id)).ok,isTrue);
      await assistant.reconcile();
      await _until(()=>assistant.access(eid).isReady && !assistant.access(eid).hasEventAccess);
      expect(assistant.jwt==jwt,isTrue);
      await denyCheck(()=>helperChecks.revertCheckIn(onBus.id,'OUTBOUND'),'PERMISSION_DENIED');
      await denyCheck(()=>helperChecks.setCheckInOutcome(onBus.id,'OUTBOUND',CheckInOutcome.absent),'PERMISSION_DENIED');
      await revertOutcome(onBus.id,'OUTBOUND');
      await revertOutcome(onCar.id,'RETURN');
      await revertOutcome(onCar.id,'OUTBOUND');
      expect(await checkRows(),'[]');
      await _betaAssertFailClosedState();
      stdout.writeln('PASS: R55 J08 original JWT revocation no mutation authorized recovery exact final history and finance');
    } finally {
      combinedSub.close();
      checkSub.close();
    }

    await _verifyR56DashboardExport(
      admin: admin,
      coordinator: coordinator,
      helper: helper,
      captain: captain,
      assistant: assistant,
      member: member,
      external: external,
      event: event,
      passage: passage,
      pax: pax,
      days: days,
      vehicles: vehicles,
    );

  } catch(error,stack) {
    final line=RegExp(r'r55_initial_allocation\.dart(?::|\s+)(\d+):\d+').firstMatch(stack.toString())?.group(1)??'unavailable';
    stdout.writeln('R55 failed stage=$stage category=${_safeError(error)} line=$line');
    rethrow;
  }
}
