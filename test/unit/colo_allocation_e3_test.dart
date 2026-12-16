import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore signedStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Coord E3', role: UserRole.coordinator);
    return store;
  }

  ({
    String eventId,
    String day1,
    String day2,
    String passageId,
    String adultId,
    String vehicle1,
    String vehicle2,
  })
  seedFixture(
    LocalAppStore store, {
    int localCapacity = 4,
    int physicalCapacity = 4,
    int fare = 3150,
    bool adultIncludesSecondDay = true,
  }) {
    final created = store.createEvent(
      theme: 'E3 capacidade',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 12, 12),
      end: DateTime(2026, 12, 13),
      dailyFareCents: fare,
    );
    expect(created.ok, isTrue);
    final eventId = created.message;
    final days = store.daysForEvent(eventId);
    final day1 = days[0].id;
    final day2 = days[1].id;

    final v1 = store.addVehicle(
      eventId: eventId,
      name: 'Veículo 01',
      type: VehicleType.car,
      physicalCapacity: physicalCapacity,
      localCapacity: localCapacity,
    );
    expect(v1.ok, isTrue);
    final v2 = store.addVehicle(
      eventId: eventId,
      name: 'Veículo 02',
      type: VehicleType.car,
      physicalCapacity: physicalCapacity,
      localCapacity: localCapacity,
    );
    expect(v2.ok, isTrue);

    final passage = store.createPassage(
      eventId: eventId,
      buyerName: 'Família E3',
      paidCents: adultIncludesSecondDay ? fare * 2 : fare,
      method: PaymentMethod.pix,
      confirmBypass: true,
      registrationDate: CivilDate.parse('2026-11-20'),
      paymentDate: CivilDate.parse('2026-11-20'),
      payerNameSnapshot: 'Família E3',
      paymentAllocations: [
        PaymentAllocationSpec(
          passengerDraftIndex: 0,
          dayId: day1,
          amountCents: fare,
        ),
        if (adultIncludesSecondDay)
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: day2,
            amountCents: fare,
          ),
      ],
      passengers: [
        PassengerDraft(
          id: 'draft-resp-e3',
          name: 'João Responsável',
          category: PassengerCategory.adult,
          dayIds: [day1, if (adultIncludesSecondDay) day2],
        ),
      ],
    );
    expect(passage.ok, isTrue, reason: passage.message);
    final adult = store
        .passengersForEvent(eventId)
        .firstWhere((p) => p.name == 'João Responsável');
    final vehicles = store.vehiclesForEvent(eventId);
    return (
      eventId: eventId,
      day1: day1,
      day2: day2,
      passageId: store.passagesForEvent(eventId).single.id,
      adultId: adult.id,
      vehicle1: vehicles.firstWhere((v) => v.name == 'Veículo 01').id,
      vehicle2: vehicles.firstWhere((v) => v.name == 'Veículo 02').id,
    );
  }

  String addPayingAdult(
    LocalAppStore store, {
    required String eventId,
    required String passageId,
    required String name,
    required List<String> dayIds,
    required int fare,
  }) {
    final draft = PassengerDraft(
      name: name,
      category: PassengerCategory.adult,
      dayIds: dayIds,
    );
    final specs = [
      for (final d in dayIds)
        PaymentAllocationSpec(
          passengerDraftIndex: 0,
          dayId: d,
          amountCents: fare,
        ),
    ];
    final result = store.addPassengerAndPayment(
      passageId: passageId,
      newPassenger: draft,
      extraCents: fare * dayIds.length,
      method: PaymentMethod.pix,
      paymentDate: CivilDate.parse('2026-11-20'),
      payerNameSnapshot: name,
      paymentAllocations: specs,
    );
    expect(result.ok, isTrue, reason: result.message);
    return store
        .passengersForEvent(eventId)
        .firstWhere((p) => p.name == name)
        .id;
  }

  String addColo(
    LocalAppStore store, {
    required String passageId,
    required String name,
    required String responsibleId,
    required List<String> dayIds,
  }) {
    final result = store.addPassenger(
      passageId: passageId,
      newPassenger: PassengerDraft(
        name: name,
        category: PassengerCategory.colo,
        birthDate: DateTime(2024, 5, 1),
        documentType: 'Certidão',
        documentNumber: 'COLO-$name',
        responsiblePassengerId: responsibleId,
        dayIds: dayIds,
      ),
    );
    expect(result.ok, isTrue, reason: result.message);
    return result.message;
  }

  Allocation activeOf(LocalAppStore store, String passengerId, String dayId) {
    return store.allocationsSnapshot().firstWhere(
      (a) => a.passengerId == passengerId && a.dayId == dayId && a.isActive,
    );
  }

  group('E3 — capacidade por occupiesSeat', () {
    test(
      '1–4) 4 pagantes + 1 COLO em capacidade 4: permitido; stats corretas',
      () {
        final store = signedStore();
        final s = seedFixture(store);
        final fare = 3150;
        final p2 = addPayingAdult(
          store,
          eventId: s.eventId,
          passageId: s.passageId,
          name: 'Adulto 2',
          dayIds: [s.day1],
          fare: fare,
        );
        final p3 = addPayingAdult(
          store,
          eventId: s.eventId,
          passageId: s.passageId,
          name: 'Adulto 3',
          dayIds: [s.day1],
          fare: fare,
        );
        final p4 = addPayingAdult(
          store,
          eventId: s.eventId,
          passageId: s.passageId,
          name: 'Adulto 4',
          dayIds: [s.day1],
          fare: fare,
        );
        final coloId = addColo(
          store,
          passageId: s.passageId,
          name: 'Ana COLO',
          responsibleId: s.adultId,
          dayIds: [s.day1],
        );

        for (final id in [s.adultId, p2, p3, p4]) {
          expect(
            store
                .allocate(passengerId: id, vehicleId: s.vehicle1, dayId: s.day1)
                .ok,
            isTrue,
          );
        }
        expect(
          store
              .allocate(
                passengerId: coloId,
                vehicleId: s.vehicle1,
                dayId: s.day1,
              )
              .ok,
          isTrue,
        );

        final stats = store
            .vehicleDayStats(s.eventId)
            .firstWhere((x) => x.vehicleId == s.vehicle1 && x.dayId == s.day1);
        expect(stats.peopleTransported, 5);
        expect(stats.occupied, 4);
        expect(stats.coloCount, 1);
        expect(stats.capacity, 4);
        expect(stats.availableSeats, 0);
      },
    );

    test('2) cinco pagantes em capacidade 4: bloqueado', () {
      final store = signedStore();
      final s = seedFixture(store);
      final fare = 3150;
      final ids = <String>[s.adultId];
      for (var i = 2; i <= 5; i++) {
        ids.add(
          addPayingAdult(
            store,
            eventId: s.eventId,
            passageId: s.passageId,
            name: 'Adulto $i',
            dayIds: [s.day1],
            fare: fare,
          ),
        );
      }
      for (var i = 0; i < 4; i++) {
        expect(
          store
              .allocate(
                passengerId: ids[i],
                vehicleId: s.vehicle1,
                dayId: s.day1,
              )
              .ok,
          isTrue,
        );
      }
      final blocked = store.allocate(
        passengerId: ids[4],
        vehicleId: s.vehicle1,
        dayId: s.day1,
      );
      expect(blocked.ok, isFalse);
      expect(blocked.message, contains('lotado'));
    });

    test('5) dois COLOs do mesmo responsável não aumentam vagas', () {
      final store = signedStore();
      final s = seedFixture(store, localCapacity: 1, physicalCapacity: 1);
      final c1 = addColo(
        store,
        passageId: s.passageId,
        name: 'COLO A',
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      final c2 = addColo(
        store,
        passageId: s.passageId,
        name: 'COLO B',
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(passengerId: c1, vehicleId: s.vehicle1, dayId: s.day1)
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(passengerId: c2, vehicleId: s.vehicle1, dayId: s.day1)
            .ok,
        isTrue,
      );
      final stats = store
          .vehicleDayStats(s.eventId)
          .firstWhere((x) => x.vehicleId == s.vehicle1 && x.dayId == s.day1);
      expect(stats.occupied, 1);
      expect(stats.peopleTransported, 3);
      expect(stats.coloCount, 2);
    });

    test('6) desistido não ocupa vaga', () {
      final store = signedStore();
      final s = seedFixture(store, localCapacity: 1, physicalCapacity: 1);
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      final alloc = activeOf(store, s.adultId, s.day1);
      expect(store.markDesisted(allocationId: alloc.id).ok, isTrue);
      final stats = store
          .vehicleDayStats(s.eventId)
          .firstWhere((x) => x.vehicleId == s.vehicle1 && x.dayId == s.day1);
      expect(stats.occupied, 0);
      expect(stats.peopleTransported, 0);
    });

    test('7) histórico relocated não ocupa vaga no veículo anterior', () {
      final store = signedStore();
      final s = seedFixture(store, localCapacity: 1, physicalCapacity: 1);
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      final alloc = activeOf(store, s.adultId, s.day1);
      final relocated = store.relocate(
        allocationId: alloc.id,
        targetVehicleId: s.vehicle2,
        confirmed: true,
      );
      expect(relocated.ok, isTrue, reason: relocated.message);
      final originStats = store
          .vehicleDayStats(s.eventId)
          .firstWhere((x) => x.vehicleId == s.vehicle1 && x.dayId == s.day1);
      final destStats = store
          .vehicleDayStats(s.eventId)
          .firstWhere((x) => x.vehicleId == s.vehicle2 && x.dayId == s.day1);
      expect(originStats.occupied, 0);
      expect(destStats.occupied, 1);
      expect(
        store.allocationsSnapshot().any(
          (a) =>
              a.passengerId == s.adultId &&
              a.vehicleId == s.vehicle1 &&
              a.status == AllocationStatus.relocated,
        ),
        isTrue,
      );
    });

    test('8) capacidade física e local usam vagas (occupiesSeat)', () {
      final store = signedStore();
      final s = seedFixture(store, localCapacity: 2, physicalCapacity: 2);
      final p2 = addPayingAdult(
        store,
        eventId: s.eventId,
        passageId: s.passageId,
        name: 'Adulto 2',
        dayIds: [s.day1],
        fare: 3150,
      );
      final coloId = addColo(
        store,
        passageId: s.passageId,
        name: 'Bebê',
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(passengerId: p2, vehicleId: s.vehicle1, dayId: s.day1)
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(passengerId: coloId, vehicleId: s.vehicle1, dayId: s.day1)
            .ok,
        isTrue,
      );
      final vehicle = store.vehicleById(s.vehicle1)!;
      final shrink = store.updateVehicle(
        vehicle.copyWith(localCapacity: 1, physicalCapacity: 1),
      );
      expect(shrink.ok, isFalse);
      expect(shrink.message, contains('vaga'));
    });

    test('9) alocação ativa sem passageiro resolvido é inconsistência', () {
      final store = signedStore();
      final s = seedFixture(store, localCapacity: 2, physicalCapacity: 2);
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      // Injeta alocação órfã (somente teste).
      final ghost = Allocation(
        id: 'ghost-alloc-e3',
        passengerId: 'missing-passenger-e3',
        vehicleId: s.vehicle1,
        dayId: s.day1,
        position: 99,
      );
      store.restoreAllocationsInMemory([...store.allocationsSnapshot(), ghost]);
      final other = addPayingAdult(
        store,
        eventId: s.eventId,
        passageId: s.passageId,
        name: 'Outro',
        dayIds: [s.day1],
        fare: 3150,
      );
      final blocked = store.allocate(
        passengerId: other,
        vehicleId: s.vehicle1,
        dayId: s.day1,
      );
      expect(blocked.ok, isFalse);
      expect(blocked.message, contains('Inconsistência'));
    });
  });

  group('E3 — alocação inicial COLO', () {
    test('10/13) COLO no mesmo veículo do responsável: permitido', () {
      final store = signedStore();
      final s = seedFixture(store);
      final coloId = addColo(
        store,
        passageId: s.passageId,
        name: 'Ana',
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      final ok = store.allocate(
        passengerId: coloId,
        vehicleId: s.vehicle1,
        dayId: s.day1,
      );
      expect(ok.ok, isTrue, reason: ok.message);
    });

    test('11) COLO sem alocação do responsável: bloqueado', () {
      final store = signedStore();
      final s = seedFixture(store);
      final coloId = addColo(
        store,
        passageId: s.passageId,
        name: 'Ana',
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      final blocked = store.allocate(
        passengerId: coloId,
        vehicleId: s.vehicle1,
        dayId: s.day1,
      );
      expect(blocked.ok, isFalse);
      expect(blocked.message, contains('responsável'));
    });

    test('12/14) COLO em veículo diferente do responsável: bloqueado', () {
      final store = signedStore();
      final s = seedFixture(store);
      final coloId = addColo(
        store,
        passageId: s.passageId,
        name: 'Ana',
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      final blocked = store.allocate(
        passengerId: coloId,
        vehicleId: s.vehicle2,
        dayId: s.day1,
      );
      expect(blocked.ok, isFalse);
      expect(blocked.message, contains('mesmo veículo'));
    });

    test(
      '15) COLO com dia fora dos dias do responsável: bloqueado no cadastro',
      () {
        final store = signedStore();
        final s = seedFixture(store, adultIncludesSecondDay: false);
        final adult = store.passengerById(s.adultId)!;
        final passage = store.passageById(s.passageId)!;
        expect(store.daysForEvent(s.eventId), hasLength(2));
        expect(adult.dayIds, [s.day1]);
        expect(passage.paymentRecords.single.allocations!.single.dayId, s.day1);
        expect(store.financeSummary(s.eventId).expectedCents, 3150);
        expect(store.financeSummary(s.eventId).paidCents, 3150);
        final blocked = store.addPassenger(
          passageId: s.passageId,
          newPassenger: PassengerDraft(
            name: 'COLO Dia2',
            category: PassengerCategory.colo,
            birthDate: DateTime(2024, 1, 1),
            documentType: 'Certidão',
            documentNumber: 'X',
            responsiblePassengerId: s.adultId,
            dayIds: [s.day2],
          ),
        );
        expect(blocked.ok, isFalse);
        expect(blocked.message, contains('nos dias do responsável'));
        expect(store.passengerById(s.adultId)!.dayIds, [s.day1]);
        expect(store.passageById(s.passageId)!.toJson(), passage.toJson());
        expect(store.passengersForEvent(s.eventId), hasLength(1));
        expect(store.financeSummary(s.eventId).expectedCents, 3150);
        expect(store.financeSummary(s.eventId).paidCents, 3150);
      },
    );

    test('16) responsável com vários COLOs no mesmo veículo/dia', () {
      final store = signedStore();
      final s = seedFixture(store);
      final c1 = addColo(
        store,
        passageId: s.passageId,
        name: 'Ana',
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      final c2 = addColo(
        store,
        passageId: s.passageId,
        name: 'Pedro',
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(passengerId: c1, vehicleId: s.vehicle1, dayId: s.day1)
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(passengerId: c2, vehicleId: s.vehicle1, dayId: s.day1)
            .ok,
        isTrue,
      );
    });
  });

  group('E3 — realocação em grupo', () {
    test(
      '17–18/20) realocar responsável ou COLO move o grupo atomicamente',
      () {
        final store = signedStore();
        final s = seedFixture(store);
        final c1 = addColo(
          store,
          passageId: s.passageId,
          name: 'Ana',
          responsibleId: s.adultId,
          dayIds: [s.day1],
        );
        final c2 = addColo(
          store,
          passageId: s.passageId,
          name: 'Pedro',
          responsibleId: s.adultId,
          dayIds: [s.day1],
        );
        for (final id in [s.adultId, c1, c2]) {
          expect(
            store
                .allocate(passengerId: id, vehicleId: s.vehicle1, dayId: s.day1)
                .ok,
            isTrue,
          );
        }
        final group = store.travelGroupForAllocation(
          activeOf(store, c1, s.day1).id,
        );
        expect(group, isNotNull);
        expect(
          group!.passengerNames,
          containsAll(['João Responsável', 'Ana', 'Pedro']),
        );
        expect(group.seatsOccupied, 1);

        final confirm = store.relocate(
          allocationId: activeOf(store, s.adultId, s.day1).id,
          targetVehicleId: s.vehicle2,
        );
        expect(confirm.needsConfirm, isTrue);
        expect(confirm.message, contains('Ana'));
        expect(confirm.message, contains('Pedro'));

        final moved = store.relocate(
          allocationId: activeOf(store, s.adultId, s.day1).id,
          targetVehicleId: s.vehicle2,
          confirmed: true,
        );
        expect(moved.ok, isTrue, reason: moved.message);
        for (final id in [s.adultId, c1, c2]) {
          expect(activeOf(store, id, s.day1).vehicleId, s.vehicle2);
        }
      },
    );

    test('19) realocar COLO isoladamente (sem expandir): bloqueado', () {
      final store = signedStore();
      final s = seedFixture(store);
      final coloId = addColo(
        store,
        passageId: s.passageId,
        name: 'Ana',
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(passengerId: coloId, vehicleId: s.vehicle1, dayId: s.day1)
            .ok,
        isTrue,
      );
      final blocked = store.relocateGroup(
        allocationIds: [activeOf(store, coloId, s.day1).id],
        targetVehicleId: s.vehicle2,
        confirmed: true,
        expandToTravelGroup: false,
      );
      expect(blocked.ok, isFalse);
      expect(blocked.message, contains('isoladamente'));
    });

    test('21) destino sem vagas para pagantes do grupo: bloqueado', () {
      final store = signedStore();
      final s = seedFixture(store, localCapacity: 1, physicalCapacity: 1);
      final coloId = addColo(
        store,
        passageId: s.passageId,
        name: 'Ana',
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      final filler = addPayingAdult(
        store,
        eventId: s.eventId,
        passageId: s.passageId,
        name: 'Ocupante',
        dayIds: [s.day1],
        fare: 3150,
      );
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(passengerId: coloId, vehicleId: s.vehicle1, dayId: s.day1)
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(passengerId: filler, vehicleId: s.vehicle2, dayId: s.day1)
            .ok,
        isTrue,
      );
      final blocked = store.relocate(
        allocationId: activeOf(store, s.adultId, s.day1).id,
        targetVehicleId: s.vehicle2,
        confirmed: true,
      );
      expect(blocked.ok, isFalse);
      expect(blocked.message.toLowerCase(), contains('lotado'));
      expect(activeOf(store, s.adultId, s.day1).vehicleId, s.vehicle1);
      expect(activeOf(store, coloId, s.day1).vehicleId, s.vehicle1);
    });

    test('22) falha de persistência: rollback em memória do grupo', () async {
      final store = signedStore();
      final s = seedFixture(store);
      final coloId = addColo(
        store,
        passageId: s.passageId,
        name: 'Ana',
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(passengerId: coloId, vehicleId: s.vehicle1, dayId: s.day1)
            .ok,
        isTrue,
      );
      await store.flushPersist();
      final before = store.allocationsSnapshot();
      store.failNextPersist = true;
      final moved = store.relocate(
        allocationId: activeOf(store, s.adultId, s.day1).id,
        targetVehicleId: s.vehicle2,
        confirmed: true,
      );
      expect(moved.ok, isTrue);
      await store.flushPersist();
      expect(store.lastPersistError, isNotNull);
      // Rollback explícito do snapshot pré-operação (mesmo padrão da UI).
      store.restoreAllocationsInMemory(before);
      expect(activeOf(store, s.adultId, s.day1).vehicleId, s.vehicle1);
      expect(activeOf(store, coloId, s.day1).vehicleId, s.vehicle1);
    });

    test('23) histórico de realocações preservado', () {
      final store = signedStore();
      final s = seedFixture(store);
      final coloId = addColo(
        store,
        passageId: s.passageId,
        name: 'Ana',
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(passengerId: coloId, vehicleId: s.vehicle1, dayId: s.day1)
            .ok,
        isTrue,
      );
      final originResp = activeOf(store, s.adultId, s.day1).id;
      final originColo = activeOf(store, coloId, s.day1).id;
      expect(
        store
            .relocate(
              allocationId: originResp,
              targetVehicleId: s.vehicle2,
              confirmed: true,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .allocationsSnapshot()
            .where((a) => a.id == originResp)
            .single
            .status,
        AllocationStatus.relocated,
      );
      expect(
        store
            .allocationsSnapshot()
            .where((a) => a.id == originColo)
            .single
            .status,
        AllocationStatus.relocated,
      );
    });

    test(
      '24) dias diferentes com veículos diferentes: integridade por dia',
      () {
        final store = signedStore();
        final s = seedFixture(store);
        final coloId = addColo(
          store,
          passageId: s.passageId,
          name: 'Ana',
          responsibleId: s.adultId,
          dayIds: [s.day1, s.day2],
        );
        expect(
          store
              .allocate(
                passengerId: s.adultId,
                vehicleId: s.vehicle1,
                dayId: s.day1,
              )
              .ok,
          isTrue,
        );
        expect(
          store
              .allocate(
                passengerId: coloId,
                vehicleId: s.vehicle1,
                dayId: s.day1,
              )
              .ok,
          isTrue,
        );
        expect(
          store
              .allocate(
                passengerId: s.adultId,
                vehicleId: s.vehicle2,
                dayId: s.day2,
              )
              .ok,
          isTrue,
        );
        expect(
          store
              .allocate(
                passengerId: coloId,
                vehicleId: s.vehicle2,
                dayId: s.day2,
              )
              .ok,
          isTrue,
        );
        expect(activeOf(store, coloId, s.day1).vehicleId, s.vehicle1);
        expect(activeOf(store, coloId, s.day2).vehicleId, s.vehicle2);
      },
    );
  });

  group('E3 — remoção e desistência', () {
    test(
      '25–26) desistência individual do responsável com COLO: bloqueada',
      () {
        final store = signedStore();
        final s = seedFixture(store);
        final coloId = addColo(
          store,
          passageId: s.passageId,
          name: 'Ana',
          responsibleId: s.adultId,
          dayIds: [s.day1],
        );
        expect(
          store
              .allocate(
                passengerId: s.adultId,
                vehicleId: s.vehicle1,
                dayId: s.day1,
              )
              .ok,
          isTrue,
        );
        expect(
          store
              .allocate(
                passengerId: coloId,
                vehicleId: s.vehicle1,
                dayId: s.day1,
              )
              .ok,
          isTrue,
        );
        final blocked = store.markDesisted(
          allocationId: activeOf(store, s.adultId, s.day1).id,
        );
        expect(blocked.ok, isFalse);
        expect(blocked.message, contains('Colo'));
        expect(activeOf(store, s.adultId, s.day1).isActive, isTrue);
        expect(activeOf(store, coloId, s.day1).isActive, isTrue);
      },
    );

    test('R612 grupo de desistência incompleto não altera alocações', () {
      final store = signedStore();
      final s = seedFixture(store);
      final firstColo = addColo(
        store,
        passageId: s.passageId,
        name: 'Ana',
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      final secondColo = addColo(
        store,
        passageId: s.passageId,
        name: 'Pedro',
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      for (final id in [s.adultId, firstColo, secondColo]) {
        final result = store.allocate(
          passengerId: id,
          vehicleId: s.vehicle1,
          dayId: s.day1,
        );
        expect(result.ok, isTrue, reason: result.message);
      }
      final adult = activeOf(store, s.adultId, s.day1).id;
      final first = activeOf(store, firstColo, s.day1).id;
      final second = activeOf(store, secondColo, s.day1).id;
      final before = store.allocationsSnapshot().map((a) => a.toJson()).toList();

      for (final confirmed in [false, true]) {
        final rejected = store.markDesistedGroup(
          allocationIds: [adult, first],
          confirmed: confirmed,
        );
        expect(rejected.ok, isFalse);
        expect(rejected.message, contains('todos os Colos'));
        expect(store.allocationsSnapshot().map((a) => a.toJson()), before);
      }

      final accepted = store.markDesistedGroup(
        allocationIds: [adult, first, second],
        confirmed: true,
      );
      expect(accepted.ok, isTrue, reason: accepted.message);
      final selected = {adult, first, second};
      final history = store
          .allocationsSnapshot()
          .where((a) => selected.contains(a.id));
      expect(history, hasLength(3));
      expect(
        history.map((a) => a.status),
        everyElement(AllocationStatus.desisted),
      );
    });

    test('27) desistência coletiva explícita: grupo atômico', () {
      final store = signedStore();
      final s = seedFixture(store);
      final coloId = addColo(
        store,
        passageId: s.passageId,
        name: 'Ana',
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(passengerId: coloId, vehicleId: s.vehicle1, dayId: s.day1)
            .ok,
        isTrue,
      );
      final group = store.travelGroupForAllocation(
        activeOf(store, s.adultId, s.day1).id,
      )!;
      final result = store.markDesistedGroup(
        allocationIds: group.allocationIds,
        confirmed: true,
      );
      expect(result.ok, isTrue, reason: result.message);
      expect(
        store.allocationsSnapshot().where(
          (a) =>
              a.passengerId == s.adultId &&
              a.dayId == s.day1 &&
              a.status == AllocationStatus.desisted,
        ),
        isNotEmpty,
      );
      expect(
        store.allocationsSnapshot().where(
          (a) =>
              a.passengerId == coloId &&
              a.dayId == s.day1 &&
              a.status == AllocationStatus.desisted,
        ),
        isNotEmpty,
      );
    });

    test(
      '28–30) desistência só do COLO: responsável e demais COLOs intactos',
      () {
        final store = signedStore();
        final s = seedFixture(store);
        final c1 = addColo(
          store,
          passageId: s.passageId,
          name: 'Ana',
          responsibleId: s.adultId,
          dayIds: [s.day1],
        );
        final c2 = addColo(
          store,
          passageId: s.passageId,
          name: 'Pedro',
          responsibleId: s.adultId,
          dayIds: [s.day1],
        );
        for (final id in [s.adultId, c1, c2]) {
          expect(
            store
                .allocate(passengerId: id, vehicleId: s.vehicle1, dayId: s.day1)
                .ok,
            isTrue,
          );
        }
        final coloAlloc = activeOf(store, c1, s.day1);
        expect(store.markDesisted(allocationId: coloAlloc.id).ok, isTrue);
        expect(activeOf(store, s.adultId, s.day1).isActive, isTrue);
        expect(activeOf(store, c2, s.day1).isActive, isTrue);
        expect(
          store
              .allocationsSnapshot()
              .where((a) => a.id == coloAlloc.id)
              .single
              .status,
          AllocationStatus.desisted,
        );
      },
    );
  });

  group('E3 — substituição', () {
    test('31) substituir responsável com COLO ativo: bloqueado', () {
      final store = signedStore();
      final s = seedFixture(store);
      final coloId = addColo(
        store,
        passageId: s.passageId,
        name: 'Ana',
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(passengerId: coloId, vehicleId: s.vehicle1, dayId: s.day1)
            .ok,
        isTrue,
      );
      final blocked = store.markDesisted(
        allocationId: activeOf(store, s.adultId, s.day1).id,
        substitute: PassengerDraft(name: 'Substituto', dayIds: [s.day1]),
      );
      expect(blocked.ok, isFalse);
      expect(blocked.message, contains('Colo'));
      expect(store.passengerById(coloId)!.responsiblePassengerId, s.adultId);
    });

    test(
      '32–34) substituir COLO por adulto: responsável intacto; capacidade por categoria',
      () {
        final store = signedStore();
        final s = seedFixture(store, localCapacity: 2, physicalCapacity: 2);
        final coloId = addColo(
          store,
          passageId: s.passageId,
          name: 'Ana',
          responsibleId: s.adultId,
          dayIds: [s.day1],
        );
        final other = addPayingAdult(
          store,
          eventId: s.eventId,
          passageId: s.passageId,
          name: 'Outro Pagante',
          dayIds: [s.day1],
          fare: 3150,
        );
        final spare = addPayingAdult(
          store,
          eventId: s.eventId,
          passageId: s.passageId,
          name: 'Novo Adulto',
          dayIds: [s.day1],
          fare: 3150,
        );
        expect(
          store
              .allocate(
                passengerId: s.adultId,
                vehicleId: s.vehicle1,
                dayId: s.day1,
              )
              .ok,
          isTrue,
        );
        expect(
          store
              .allocate(
                passengerId: coloId,
                vehicleId: s.vehicle1,
                dayId: s.day1,
              )
              .ok,
          isTrue,
        );
        expect(
          store
              .allocate(
                passengerId: other,
                vehicleId: s.vehicle1,
                dayId: s.day1,
              )
              .ok,
          isTrue,
        );
        // Capacidade 2 já com 2 pagantes; substituir COLO por adulto deve lotar.
        final blocked = store.markDesisted(
          allocationId: activeOf(store, coloId, s.day1).id,
          substitute: PassengerDraft(
            name: 'Novo Adulto',
            category: PassengerCategory.adult,
            dayIds: [s.day1],
          ),
        );
        expect(blocked.ok, isFalse);
        expect(blocked.message.toLowerCase(), contains('lotado'));

        // Libera uma vaga desistindo o outro pagante.
        expect(
          store
              .markDesisted(allocationId: activeOf(store, other, s.day1).id)
              .ok,
          isTrue,
        );
        final ok = store.markDesisted(
          allocationId: activeOf(store, coloId, s.day1).id,
          substitute: PassengerDraft(
            name: 'Novo Adulto',
            category: PassengerCategory.adult,
            dayIds: [s.day1],
          ),
        );
        expect(ok.ok, isTrue, reason: ok.message);
        expect(store.passengerById(coloId)!.responsiblePassengerId, s.adultId);
        final novo = store.passengerById(spare)!;
        expect(novo.responsiblePassengerId, isNull);
        expect(novo.occupiesSeatForEvent(store.eventById(s.eventId)), isTrue);
        expect(activeOf(store, spare, s.day1).isActive, isTrue);
        final stats = store
            .vehicleDayStats(s.eventId)
            .firstWhere((x) => x.vehicleId == s.vehicle1 && x.dayId == s.day1);
        expect(stats.occupied, 2);
      },
    );

    test(
      'E3.1) COLO→COLO com responsável diferente válido e co-alocado: permitido',
      () {
        final store = signedStore();
        final s = seedFixture(store);
        final otherAdult = addPayingAdult(
          store,
          eventId: s.eventId,
          passageId: s.passageId,
          name: 'Maria Responsável',
          dayIds: [s.day1],
          fare: 3150,
        );
        final coloAna = addColo(
          store,
          passageId: s.passageId,
          name: 'Ana',
          responsibleId: s.adultId,
          dayIds: [s.day1],
        );
        expect(
          store
              .allocate(
                passengerId: s.adultId,
                vehicleId: s.vehicle1,
                dayId: s.day1,
              )
              .ok,
          isTrue,
        );
        expect(
          store
              .allocate(
                passengerId: otherAdult,
                vehicleId: s.vehicle1,
                dayId: s.day1,
              )
              .ok,
          isTrue,
        );
        expect(
          store
              .allocate(
                passengerId: coloAna,
                vehicleId: s.vehicle1,
                dayId: s.day1,
              )
              .ok,
          isTrue,
        );

        final ok = store.markDesisted(
          allocationId: activeOf(store, coloAna, s.day1).id,
          substitute: PassengerDraft(
            name: 'Bebê Novo',
            category: PassengerCategory.colo,
            birthDate: DateTime(2025, 1, 10),
            documentType: 'Certidão',
            documentNumber: 'NOVO-1',
            responsiblePassengerId: otherAdult,
            dayIds: [s.day1],
          ),
        );
        expect(ok.ok, isTrue, reason: ok.message);
        expect(
          store.passengerById(coloAna)!.responsiblePassengerId,
          s.adultId,
          reason: 'responsável do COLO original não deve mudar',
        );
        final novo = store
            .passengersForEvent(s.eventId)
            .firstWhere((p) => p.name == 'Bebê Novo');
        expect(novo.responsiblePassengerId, otherAdult);
        expect(novo.occupiesSeatForEvent(store.eventById(s.eventId)), isFalse);
        expect(activeOf(store, novo.id, s.day1).vehicleId, s.vehicle1);
      },
    );

    test(
      'E3.1) COLO→COLO com responsável diferente sem alocação: bloqueado',
      () {
        final store = signedStore();
        final s = seedFixture(store);
        final otherAdult = addPayingAdult(
          store,
          eventId: s.eventId,
          passageId: s.passageId,
          name: 'Maria Responsável',
          dayIds: [s.day1],
          fare: 3150,
        );
        final coloAna = addColo(
          store,
          passageId: s.passageId,
          name: 'Ana',
          responsibleId: s.adultId,
          dayIds: [s.day1],
        );
        expect(
          store
              .allocate(
                passengerId: s.adultId,
                vehicleId: s.vehicle1,
                dayId: s.day1,
              )
              .ok,
          isTrue,
        );
        expect(
          store
              .allocate(
                passengerId: coloAna,
                vehicleId: s.vehicle1,
                dayId: s.day1,
              )
              .ok,
          isTrue,
        );
        // otherAdult NÃO alocado.
        final blocked = store.markDesisted(
          allocationId: activeOf(store, coloAna, s.day1).id,
          substitute: PassengerDraft(
            name: 'Bebê Novo',
            category: PassengerCategory.colo,
            birthDate: DateTime(2025, 1, 10),
            documentType: 'Certidão',
            documentNumber: 'NOVO-2',
            responsiblePassengerId: otherAdult,
            dayIds: [s.day1],
          ),
        );
        expect(blocked.ok, isFalse);
        expect(blocked.message.toLowerCase(), contains('responsável'));
        expect(activeOf(store, coloAna, s.day1).isActive, isTrue);
        expect(store.passengerById(coloAna)!.responsiblePassengerId, s.adultId);
      },
    );

    test(
      'E3.1) indicadores VehicleDayStats: pessoas/vagas/COLO/disponíveis',
      () {
        final store = signedStore();
        final s = seedFixture(store);
        final fare = 3150;
        final ids = <String>[s.adultId];
        for (var i = 2; i <= 4; i++) {
          ids.add(
            addPayingAdult(
              store,
              eventId: s.eventId,
              passageId: s.passageId,
              name: 'Adulto $i',
              dayIds: [s.day1],
              fare: fare,
            ),
          );
        }
        final coloId = addColo(
          store,
          passageId: s.passageId,
          name: 'Ana COLO',
          responsibleId: s.adultId,
          dayIds: [s.day1],
        );
        for (final id in ids) {
          expect(
            store
                .allocate(passengerId: id, vehicleId: s.vehicle1, dayId: s.day1)
                .ok,
            isTrue,
          );
        }
        expect(
          store
              .allocate(
                passengerId: coloId,
                vehicleId: s.vehicle1,
                dayId: s.day1,
              )
              .ok,
          isTrue,
        );
        final stats = store
            .vehicleDayStats(s.eventId)
            .firstWhere((x) => x.vehicleId == s.vehicle1 && x.dayId == s.day1);
        expect(stats.peopleTransported, 5);
        expect(stats.occupied, 4);
        expect(stats.coloCount, 1);
        expect(stats.capacity, 4);
        expect(stats.availableSeats, 0);
      },
    );
  });

  group('E3 — regressão', () {
    test('35–38) adulto/estudante/MENOR ocupam vaga; dias independentes', () {
      final store = signedStore();
      final s = seedFixture(store, localCapacity: 3, physicalCapacity: 3);
      final student = store.addPassengerAndPayment(
        passageId: s.passageId,
        newPassenger: PassengerDraft(
          name: 'Estudante',
          category: PassengerCategory.student,
          responsibleName: 'Tutor',
          dayIds: [s.day1],
        ),
        extraCents: 3150,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-20'),
        payerNameSnapshot: 'Tutor',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: s.day1,
            amountCents: 3150,
          ),
        ],
      );
      expect(student.ok, isTrue);
      final minor = store.addPassengerAndPayment(
        passageId: s.passageId,
        newPassenger: PassengerDraft(
          name: 'Menor',
          category: PassengerCategory.minor,
          responsibleName: 'Tutor',
          dayIds: [s.day2],
        ),
        extraCents: 3150,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-20'),
        payerNameSnapshot: 'Tutor',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: s.day2,
            amountCents: 3150,
          ),
        ],
      );
      expect(minor.ok, isTrue);
      final studentId = store
          .passengersForEvent(s.eventId)
          .firstWhere((p) => p.name == 'Estudante')
          .id;
      final minorId = store
          .passengersForEvent(s.eventId)
          .firstWhere((p) => p.name == 'Menor')
          .id;
      expect(store.passengerById(studentId)!.occupiesSeatForEvent(store.eventById(s.eventId)), isTrue);
      expect(store.passengerById(minorId)!.occupiesSeatForEvent(store.eventById(s.eventId)), isTrue);
      expect(store.passengerById(minorId)!.isPayingPassenger, isTrue);
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(
              passengerId: studentId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicle2,
              dayId: s.day2,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(
              passengerId: minorId,
              vehicleId: s.vehicle2,
              dayId: s.day2,
            )
            .ok,
        isTrue,
      );
      expect(activeOf(store, s.adultId, s.day1).vehicleId, s.vehicle1);
      expect(activeOf(store, s.adultId, s.day2).vehicleId, s.vehicle2);
    });

    test('39–41) check-in, pagamento e parada preservados', () {
      final store = signedStore();
      final s = seedFixture(store);
      final stop = VehicleStop(id: 'stop-e3', name: 'Praça', sequence: 1);
      final vehicle = store.vehicleById(s.vehicle1)!;
      expect(store.updateVehicle(vehicle.copyWith(stops: [stop])).ok, isTrue);
      final coloId = addColo(
        store,
        passageId: s.passageId,
        name: 'Ana',
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      final passageBefore = store.passageById(s.passageId)!;
      final paidBefore = passageBefore.paidCents;
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
              stopId: stop.id,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(
              passengerId: coloId,
              vehicleId: s.vehicle1,
              dayId: s.day1,
              stopId: stop.id,
            )
            .ok,
        isTrue,
      );
      final respAlloc = activeOf(store, s.adultId, s.day1);
      expect(
        store.performCheckIn(respAlloc.id, 'OUTBOUND', confirmEarly: true).ok,
        isTrue,
      );
      expect(
        store
            .relocate(
              allocationId: respAlloc.id,
              targetVehicleId: s.vehicle2,
              confirmed: true,
            )
            .ok,
        isTrue,
      );
      // Check-in da alocação histórica permanece.
      expect(store.checkInRecordFor(respAlloc.id, 'OUTBOUND'), isNotNull);
      expect(store.passageById(s.passageId)!.paidCents, paidBefore);
      expect(activeOf(store, s.adultId, s.day1).stopId, isNull);
      // Parada antiga na alocação histórica.
      expect(
        store
            .allocationsSnapshot()
            .where((a) => a.id == respAlloc.id)
            .single
            .stopId,
        stop.id,
      );
    });
  });
}
