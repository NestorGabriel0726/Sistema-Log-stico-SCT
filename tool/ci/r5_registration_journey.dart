part of 'realtime_private_r21_live_test.dart';

// R5.3 candidate: continue the authenticated J01/J02 actors, not a new
// independent identity fixture. Every business mutation is an actual
// production repository or authenticated RPC. SQL is read-only oracle.
Future<void> _verifyR5RegistrationJourney({
  required _R5Actor admin,
  required _R5Actor coordinator,
  required _R5Actor helper,
  required _R5Actor captain,
  required _R5Actor assistant,
  required _R5Actor member,
  required _R5Actor external,
  required String envA,
  required String envB,
}) async {
  var stage = 'j03_create';
  String civil(DateTime d) => d.toIso8601String().split('T').first;
  void ok(StoreResult result, String reason) =>
      expect(result.ok, isTrue, reason: reason);
  String id(StoreResult result, String reason) {
    ok(result, reason);
    return _r5Uuid(result.message);
  }

  Future<String> create(_R5Actor actor, String name, {int days = 2}) async =>
      id(await actor.container.read(eventsRepositoryProvider).createEvent(
        theme: name, kind: EventKind.regionalConvention,
        start: DateTime(2027, 7, 10), end: DateTime(2027, 7, 9 + days),
        dailyFareCents: 12345, minimumPayingAge: 6,
      ), 'R5 real event creation');

  Future<void> delegate(_R5Actor issuer, _R5Actor target,
      String event, EventAccessRole role,
      {Map<SctPermission, bool> permissions = const {},
        List<String> vehicles = const [], bool checkIn = false}) async {
    ok(await issuer.assignments.assign(congregationId: envA, userId: target.id,
      role: role, scopeKind: AssignmentScopeKind.specificEvent,
      eventIds: [event], permissions: permissions, vehicleIds: vehicles,
      checkInAuthorized: checkIn), 'R5 event-scoped delegation');
    target.watch(event);
    await target.reconcile();
  }

  Future<String> row(String table, String key, String value) =>
      _sql("SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text),'[]'::jsonb)::text FROM public.$table t WHERE $key='$value'");

  try {
    await _betaAssertFailClosedState();
    final adminEvents = admin.container.read(eventsRepositoryProvider);
    stage = 'j03_member_denial';
    final initialEvents = await row('events', 'congregation_id', envA);
    final deniedCreate = await member.container.read(eventsRepositoryProvider).createEvent(
      theme: 'R5 denied creation', kind: EventKind.regionalConvention,
      start: DateTime(2027, 7, 10), end: DateTime(2027, 7, 11),
      dailyFareCents: 12345);
    expect(deniedCreate.ok, isFalse);
    expect(deniedCreate.errorCode, 'PERMISSION_DENIED');
    expect((await row('events', 'congregation_id', envA)) == initialEvents, isTrue);

    stage = 'j03_event_create';
    final event = await create(admin, 'R5 canonical registration');
    final foreign = await create(external, 'R5 independent external event', days: 1);
    final adminId = admin.id;
    expect(await _sql("SELECT count(*) FROM public.events WHERE id='$event' AND congregation_id='$envA' AND created_by='$adminId' AND start_date='2027-07-10' AND end_date='2027-07-11' AND daily_fare_cents=12345 AND minimum_paying_age=6 AND status='OPEN'"), '1');
    expect(await _sql("SELECT count(*) FROM public.events WHERE id='$foreign' AND congregation_id='$envB'"), '1');
    stage = 'j03_civil_days';
    final days = await adminEvents.daysForEvent(event);
    expect(days.map((d) => civil(d.date)).toList(), ['2027-07-10','2027-07-11']);
    final d1 = _r5Uuid(days[0].id), d2 = _r5Uuid(days[1].id);
    final foreignDay = _r5Uuid((await external.container.read(eventsRepositoryProvider).daysForEvent(foreign)).single.id);
    expect(await _sql("SELECT count(*) FROM public.event_days WHERE event_id='$event' AND ((id='$d1' AND event_date='2027-07-10' AND sequence_order=1) OR (id='$d2' AND event_date='2027-07-11' AND sequence_order=2))"), '2');
    stage = 'j03_delegation';
    await delegate(admin, coordinator, event, EventAccessRole.coordinator);
    await _until(() => coordinator.access(event).canManageEvent && coordinator.scope != null);
    await delegate(coordinator, helper, event, EventAccessRole.coordinatorHelper,
        permissions: {SctPermission.registerPassages: true});
    await _until(() => helper.access(event).canRegisterPassages && helper.scope != null);
    stage = 'j03_event_projection';
    expect(await external.container.read(eventsRepositoryProvider).getEvent(event), isNull);
    final readEvent = (await helper.container.read(eventsRepositoryProvider).getEvent(event))!;
    expect(readEvent.id, event);
    expect(readEvent.dailyFareCents, 12345);
    expect(readEvent.minimumPayingAge, 6);
    expect(civil(readEvent.startDate), '2027-07-10');
    expect(civil(readEvent.endDate), '2027-07-11');

    stage = 'j03_vehicles';
    final writer = coordinator.container.read(vehiclesRepositoryProvider);
    final reader = helper.container.read(vehiclesRepositoryProvider);
    final bus = id(await writer.addVehicle(eventId: event, name: 'R5 bus',
      type: VehicleType.bus, physicalCapacity: 40, localCapacity: 35, stops: const [
        VehicleStop(id: '', name: 'R5 point A', sequence: 1),
        VehicleStop(id: '', name: 'R5 point B', sequence: 2, reference: 'Synthetic reference'),
      ]), 'R5 real bus creation');
    final car = id(await writer.addVehicle(eventId: event, name: 'R5 car',
      type: VehicleType.car, physicalCapacity: 4, localCapacity: 3, stops: const [
        VehicleStop(id: '', name: 'R5 point C', sequence: 1),
      ]), 'R5 real car creation');
    expect(await _sql("SELECT count(*) FROM public.vehicles WHERE event_id='$event' AND ((id='$bus' AND physical_capacity=40 AND local_capacity=35) OR (id='$car' AND physical_capacity=4 AND local_capacity=3))"), '2');
    stage = 'j03_schedule_denials';
    final beforeSchedule = await row('vehicle_day_schedules','vehicle_id',bus);
    await _r5Denied(() async => await external.client.rpc('set_vehicle_day_departure', params: {
      'p_vehicle_id': bus, 'p_event_day_id': d1, 'p_departure_minutes': 360,
    }), 'PERMISSION_DENIED');
    await _r5Denied(() async => await coordinator.client.rpc('set_vehicle_day_departure', params: {
      'p_vehicle_id': bus, 'p_event_day_id': foreignDay, 'p_departure_minutes': 360,
    }), 'DAY_DOES_NOT_BELONG_TO_EVENT');
    expect((await row('vehicle_day_schedules','vehicle_id',bus)) == beforeSchedule, isTrue);
    stage = 'j03_schedule_writes';
    final scheduleWriter = writer as SupabaseVehiclesRepository;
    for (final item in [(bus,d1,360),(bus,d2,375),(car,d1,420),(car,d2,450)]) {
      ok(await scheduleWriter.setDeparture(vehicleId: item.$1, dayId: item.$2,
        departureMinutes: item.$3), 'R5 real departure');
    }
    stage = 'j03_vehicle_projection';
    final readVehicles = {for (final v in await reader.listVehicles(event)) v.id: v};
    expect(readVehicles.keys.toSet(), {bus,car});
    final b = readVehicles[bus]!, c = readVehicles[car]!;
    expect(b.stops.map((p) => p.name).toList(), ['R5 point A','R5 point B']);
    expect(b.stops.map((p) => p.sequence).toList(), [1,2]);
    expect(c.stops.single.name, 'R5 point C');
    expect(b.localCapacity, 35);
    expect(c.localCapacity, 3);
    expect(b.remoteDepartureFor(d1)?.departureMinutes, 360);
    expect(b.remoteDepartureFor(d2)?.departureMinutes, 375);
    expect(c.remoteDepartureFor(d1)?.departureMinutes, 420);
    expect(c.remoteDepartureFor(d2)?.departureMinutes, 450);
    expect(await _sql("SELECT count(*) FROM public.vehicle_day_schedules WHERE (vehicle_id,event_day_id,departure_minutes) IN (('$bus'::uuid,'$d1'::uuid,360),('$bus'::uuid,'$d2'::uuid,375),('$car'::uuid,'$d1'::uuid,420),('$car'::uuid,'$d2'::uuid,450))"), '4');

    stage = 'j04_registration';
    final passages = helper.container.read(passagesRepositoryProvider);
    final draft = <PassengerDraft>[
      PassengerDraft(id:'r5-guardian',name:'R5 guardian',dayIds:[d1,d2]),
      PassengerDraft(name:'R5 minor',category:PassengerCategory.minor,
        responsibleName:'R5 guardian',dayIds:[d1]),
      PassengerDraft(name:'R5 student',category:PassengerCategory.student,dayIds:[d2]),
      PassengerDraft(name:'R5 under',category:PassengerCategory.colo,
        birthDate:DateTime(2021,7,11),documentType:'CERTIDAO',documentNumber:'R5-UNDER',
        responsiblePassengerId:'r5-guardian',dayIds:[d1,d2]),
      PassengerDraft(name:'R5 equal',category:PassengerCategory.colo,
        birthDate:DateTime(2021,7,10),documentType:'CERTIDAO',documentNumber:'R5-EQUAL',
        responsiblePassengerId:'r5-guardian',dayIds:[d1]),
      PassengerDraft(name:'R5 above',category:PassengerCategory.colo,
        birthDate:DateTime(2020,7,9),documentType:'CERTIDAO',documentNumber:'R5-ABOVE',
        responsiblePassengerId:'r5-guardian',dayIds:[d2]),
    ];
    Future<String> registrationSnapshot() => _sql("""
      SELECT jsonb_build_object(
        'people',(SELECT coalesce(jsonb_agg(to_jsonb(p) ORDER BY p.id),'[]'::jsonb) FROM public.people p WHERE congregation_id='$envA'),
        'passages',(SELECT coalesce(jsonb_agg(to_jsonb(p) ORDER BY p.id),'[]'::jsonb) FROM public.passages p WHERE event_id='$event'),
        'passengers',(SELECT coalesce(jsonb_agg(to_jsonb(p) ORDER BY p.id),'[]'::jsonb) FROM public.event_passengers p WHERE event_id='$event'),
        'days',(SELECT coalesce(jsonb_agg(to_jsonb(d) ORDER BY d.id),'[]'::jsonb) FROM public.passenger_days d JOIN public.event_passengers p ON p.id=d.event_passenger_id WHERE p.event_id='$event'),
        'links',(SELECT coalesce(jsonb_agg(to_jsonb(l) ORDER BY l.passage_id,l.event_passenger_id),'[]'::jsonb) FROM public.passage_passengers l JOIN public.passages p ON p.id=l.passage_id WHERE p.event_id='$event'),
        'payments',(SELECT coalesce(jsonb_agg(to_jsonb(y) ORDER BY y.id),'[]'::jsonb) FROM public.payments y JOIN public.passages p ON p.id=y.passage_id WHERE p.event_id='$event')
      )::text
    """);
    stage = 'j04_registration_denials';
    final beforeRegistration = await registrationSnapshot();
    final deniedPassage = await member.container.read(passagesRepositoryProvider).createPassage(
      eventId:event,buyerName:'R5 denied buyer',paidCents:0,method:PaymentMethod.pix,passengers:draft);
    expect(deniedPassage.ok,isFalse);
    expect(deniedPassage.errorCode,'PERMISSION_DENIED');
    final bad = await passages.createPassage(eventId:event,buyerName:'R5 invalid buyer',
      paidCents:0,method:PaymentMethod.pix,passengers:[
        draft.first,
        PassengerDraft(name:'R5 orphan',category:PassengerCategory.colo,
          birthDate:DateTime(2024,7,10),documentType:'CERTIDAO',documentNumber:'R5-ORPHAN',dayIds:[d1]),
      ]);
    expect(bad.ok,isFalse);
    expect(bad.errorCode,'COLO_REQUIRES_RESPONSIBLE');
    expect((await registrationSnapshot()) == beforeRegistration,isTrue);
    stage = 'j04_compound_create';
    // createPassage confirms success but intentionally returns StoreResult.ok()
    // rather than exposing the RPC's passage_id in message. Discover the
    // committed ID through a second authenticated session, without retrying.
    final coordinatorPassages = coordinator.container.read(passagesRepositoryProvider);
    final beforeIds = (await coordinatorPassages.listPassages(event))
        .map((group) => _r5Uuid(group.id)).toSet();
    expect(beforeIds, isEmpty, reason: 'R5 fresh canonical event');
    ok(await passages.createPassage(eventId:event,buyerName:'R5 buyer',
      paidCents:0,method:PaymentMethod.pix,passengers:draft,
      registrationDate:CivilDate.fromLocalDateTime(DateTime(2027,6,1))),
      'R5 actual compound passage registration');
    stage = 'j04_created_passage_identity';
    final afterGroups = await coordinatorPassages.listPassages(event);
    final afterIds = afterGroups.map((group) => _r5Uuid(group.id)).toSet();
    expect(afterGroups.length, 1);
    expect(afterIds.containsAll(beforeIds), isTrue);
    final createdIds = afterIds.difference(beforeIds);
    expect(createdIds.length, 1);
    final passage = createdIds.single;
    expect(await _sql("SELECT count(*) FROM public.passages WHERE event_id='$event'"), '1');
    expect(await _sql("SELECT count(*) FROM public.passages WHERE id='$passage' AND event_id='$event'"), '1');
    stdout.writeln('PASS: R5 J04 confirmed mutation and unique authenticated persisted passage identity');
    stage = 'j04_passenger_projection';
    final pax = {for (final p in await coordinator.container.read(passengersRepositoryProvider).listPassengers(event)) p.name:p};
    expect(pax.keys.toSet(), draft.map((p)=>p.name).toSet());
    expect(pax.values.map((p)=>p.id).toSet().length,6);
    final guardian = pax['R5 guardian']!, student = pax['R5 student']!;
    final guardianId = _r5Uuid(guardian.id);
    for (final input in draft) {
      final actual = pax[input.name]!;
      expect(actual.passageId,passage);
      expect(actual.category,input.category);
      expect(actual.dayIds.toSet(),input.dayIds.toSet());
      if (input.category == PassengerCategory.colo) {
        expect(actual.responsiblePassengerId,guardianId);
        expect(civil(actual.birthDate!),civil(input.birthDate!));
      }
      expect(actual.isPayingForEvent(readEvent),input.name != 'R5 under');
    }
    stage = 'j04_financial_projection';
    final group = (await coordinator.container.read(passagesRepositoryProvider).getPassage(passage))!;
    expect(group.passengerIds.toSet(),pax.values.map((p)=>p.id).toSet());
    expect(group.paidCents,0);
    expect(group.registrationDate?.value,'2027-06-01');
    expect(await _sql("SELECT count(*) FROM public.passages WHERE id='$passage' AND registration_date='2027-06-01' AND event_id='$event'"),'1');
    expect(await _sql("SELECT count(*) FROM public.passage_passengers WHERE passage_id='$passage'"),'6');
    expect(await _sql("SELECT count(*) FROM public.event_passengers WHERE event_id='$event' AND category='COLO' AND responsible_passenger_id='$guardianId'"),'3');
    // Independent arithmetic: 2 adult + 1 minor + 1 student + 1 equal + 1 above.
    expect(await _sql("SELECT total_expected_cents::text || ':' || total_paid_cents::text FROM public.passage_financial_summary WHERE passage_id='$passage'"),'74070:0');
    stage = 'j04_responsible_removal_denial';
    final beforeRemove = await registrationSnapshot();
    await _r5Denied(() async => await coordinator.client.rpc('remove_passenger_from_passage',params:{
      'p_passage_id':passage,'p_passenger_id':guardianId,
    }),'CANNOT_REMOVE_COLO_RESPONSIBLE');
    expect((await registrationSnapshot()) == beforeRemove,isTrue);
    stdout.writeln('PASS: R5 J04 actual compound registration civil age centavos guardian linkage rollback');

    stage = 'j03_staff';
    final beforeAssignments = await row('access_assignments','congregation_id',envA);
    final beforeStaff = await row('event_staff','event_id',event);
    final guardianPerson = _r5Uuid(guardian.personId!), studentPerson = _r5Uuid(student.personId!);
    ok(await writer.assignVehicleStaff(eventId:event,vehicleId:bus,
      captainPersonId:guardianPerson,helperPersonId:studentPerson),'R5 real operational staff designation');
    final designated = (await reader.getVehicle(bus))!;
    expect(designated.captainPersonId,guardianPerson);
    expect(designated.helperPersonId,studentPerson);
    expect(await _sql("SELECT count(*) FROM public.vehicles WHERE id='$bus' AND operational_captain_person_id='$guardianPerson' AND operational_helper_person_id='$studentPerson'"),'1');
    expect((await row('access_assignments','congregation_id',envA)) == beforeAssignments,isTrue);
    expect((await row('event_staff','event_id',event)) == beforeStaff,isTrue);
    expect(await _r5Allowed(captain,event,'perform_checkin'),isFalse);
    expect(await _r5Allowed(assistant,event,'perform_checkin'),isFalse);
    stage = 'j03_independent_authority';
    await delegate(coordinator,captain,event,EventAccessRole.busCaptain,vehicles:[bus]);
    await delegate(coordinator,assistant,event,EventAccessRole.captainHelper,vehicles:[bus],checkIn:true);
    await _until(()=>captain.access(event).hasEventAccess && assistant.access(event).hasEventAccess);
    expect(captain.access(event).canAccessVehicle(bus),isTrue);
    expect(captain.access(event).canAccessVehicle(car),isFalse);
    expect(assistant.access(event).canAccessVehicle(bus),isTrue);
    expect(assistant.access(event).canAccessVehicle(car),isFalse);
    expect(await external.container.read(eventsRepositoryProvider).getEvent(event),isNull);
    stdout.writeln('PASS: R5 J03 actual event days vehicles stops schedules staff and independent authority');

    stage = 'j04_seat_contract';
    // R5.1/R5.3: exact parity over all six persisted categories and their
    // civil event context, not an observation of the obsolete unary helper.
    final expectedSeats = <String, bool>{
      'R5 guardian': true, 'R5 minor': true, 'R5 student': true,
      'R5 under': false, 'R5 equal': true, 'R5 above': true,
    };
    for (final entry in expectedSeats.entries) {
      final passenger = pax[entry.key]!;
      final passengerId = _r5Uuid(passenger.id);
      final server = await _sql("SELECT public.passenger_occupies_seat(ep.category,ep.birth_date_snapshot,e.start_date,e.minimum_paying_age)::int FROM public.event_passengers ep JOIN public.events e ON e.id=ep.event_id WHERE ep.id='$passengerId' AND e.id='$event'");
      expect(server, entry.value ? '1' : '0');
      expect(passenger.occupiesSeatForEvent(readEvent), entry.value);
    }
    stdout.writeln('R5_J04_SEAT_CONTRACT status=met paid_colo_server=1 paid_colo_client=1');
    stdout.writeln('PASS: R53 J04 six persisted passenger identities exact contextual server client seat parity');
    stage = 'j05_legacy_view_candidate';
    await _withR54LegacyViewCandidate(eventId:event,
      actors:[admin,coordinator,helper,captain,assistant,member,external],
      body:() async {
        stage = 'j05_j06_finance';
        await _verifyR5FinancialJourney(coordinator: coordinator, helper: helper,
          captain: captain, assistant: assistant, member: member, external: external,
          event: readEvent, passage: passage, pax: pax, days: days,
          vehicles: readVehicles.values.toList());
        stage = 'j07_initial_allocation';
        await _verifyR55InitialAllocation(admin:admin,coordinator:coordinator,helper:helper,
          captain:captain,assistant:assistant,member:member,external:external,
          event:readEvent,passage:passage,pax:pax,days:days,
          vehicles:readVehicles.values.toList());
      });

    await _betaAssertFailClosedState();
  } catch (error, stack) {
    // Emit the inner diagnostic before propagating to the outer J01/J02
    // cleanup wrapper. Never print the raw error, SDK payload, or stack.
    final line = RegExp(r'r5_registration_journey\.dart(?::|\s+)(\d+):\d+')
        .firstMatch(stack.toString())?.group(1) ?? 'unavailable';
    stdout.writeln('R5.3 failed stage=$stage category=${_safeError(error)} line=$line');
    rethrow;
  }
}
