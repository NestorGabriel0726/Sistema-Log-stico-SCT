part of 'realtime_private_r21_live_test.dart';

// R5.5 B/C initial J07: continue the exact authenticated J01-J06 event.
// Business mutations use the app repositories; SQL is an independent oracle.
Future<void> _verifyR55InitialAllocation({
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

  } catch(error,stack) {
    final line=RegExp(r'r55_initial_allocation\.dart(?::|\s+)(\d+):\d+').firstMatch(stack.toString())?.group(1)??'unavailable';
    stdout.writeln('R55 failed stage=$stage category=${_safeError(error)} line=$line');
    rethrow;
  }
}
