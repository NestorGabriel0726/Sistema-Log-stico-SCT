import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/check_in_list_query.dart';
import 'package:transport_logistics/features/event/check_in_metrics.dart';
import 'package:transport_logistics/features/event/passengers_query.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore signedStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Coord E4', role: UserRole.coordinator);
    return store;
  }

  ({
    String eventId,
    String day1,
    String day2,
    String passageId,
    String adultId,
    String vehicleId,
  })
  seed(LocalAppStore store, {int capacity = 4, int fare = 3150}) {
    final created = store.createEvent(
      theme: 'E4 check-in',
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
    expect(
      store
          .addVehicle(
            eventId: eventId,
            name: 'Van E4',
            type: VehicleType.car,
            physicalCapacity: capacity,
            localCapacity: capacity,
          )
          .ok,
      isTrue,
    );
    final vehicleId = store.vehiclesForEvent(eventId).single.id;
    final passage = store.createPassage(
      eventId: eventId,
      buyerName: 'Família E4',
      paidCents: fare * 2,
      method: PaymentMethod.pix,
      confirmBypass: true,
      registrationDate: CivilDate.parse('2026-11-20'),
      paymentDate: CivilDate.parse('2026-11-20'),
      payerNameSnapshot: 'Família E4',
      paymentAllocations: [
        PaymentAllocationSpec(
          passengerDraftIndex: 0,
          dayId: day1,
          amountCents: fare,
        ),
        PaymentAllocationSpec(
          passengerDraftIndex: 0,
          dayId: day2,
          amountCents: fare,
        ),
      ],
      passengers: [
        PassengerDraft(
          name: 'João Responsável',
          category: PassengerCategory.adult,
          dayIds: [day1, day2],
        ),
      ],
    );
    expect(passage.ok, isTrue, reason: passage.message);
    final adult = store
        .passengersForEvent(eventId)
        .firstWhere((p) => p.name == 'João Responsável');
    return (
      eventId: eventId,
      day1: day1,
      day2: day2,
      passageId: store.passagesForEvent(eventId).single.id,
      adultId: adult.id,
      vehicleId: vehicleId,
    );
  }

  String addColo(
    LocalAppStore store, {
    required String passageId,
    required String responsibleId,
    required List<String> dayIds,
    String name = 'Ana COLO',
  }) {
    final r = store.addPassenger(
      passageId: passageId,
      newPassenger: PassengerDraft(
        name: name,
        category: PassengerCategory.colo,
        birthDate: DateTime(2024, 4, 1),
        documentType: 'Certidão',
        documentNumber: 'E4-$name',
        responsiblePassengerId: responsibleId,
        dayIds: dayIds,
      ),
    );
    expect(r.ok, isTrue, reason: r.message);
    return r.message;
  }

  String addPaying(
    LocalAppStore store, {
    required String eventId,
    required String passageId,
    required String name,
    required List<String> dayIds,
    required int fare,
    PassengerCategory category = PassengerCategory.adult,
    DateTime? birthDate,
  }) {
    final r = store.addPassengerAndPayment(
      passageId: passageId,
      newPassenger: PassengerDraft(
        name: name,
        category: category,
        birthDate: birthDate,
        responsibleName: category == PassengerCategory.adult ? null : 'Tutor',
        dayIds: dayIds,
      ),
      extraCents: fare * dayIds.length,
      method: PaymentMethod.pix,
      paymentDate: CivilDate.parse('2026-11-20'),
      payerNameSnapshot: name,
      paymentAllocations: [
        for (final d in dayIds)
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: d,
            amountCents: fare,
          ),
      ],
    );
    expect(r.ok, isTrue, reason: r.message);
    return store
        .passengersForEvent(eventId)
        .firstWhere((p) => p.name == name)
        .id;
  }

  group('E4 — lista de passageiros e filtros', () {
    test('1–5) COLO na lista, identificação e filtro próprio', () {
      final store = signedStore();
      final s = seed(store);
      final coloId = addColo(
        store,
        passageId: s.passageId,
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      final event = store.eventById(s.eventId)!;
      final all = store.passengersForEvent(s.eventId);
      expect(all.any((p) => p.id == coloId), isTrue);
      expect(PassengersQuery.matchesColo(store.passengerById(coloId)!), isTrue);
      expect(
        PassengersQuery.matchesMinor(store.passengerById(coloId)!),
        isFalse,
      );
      final filtered = PassengersQuery.applyFilter(
        passengers: all,
        filter: PassengersStatusFilter.colo,
        event: event,
        financialStatusOfPassage: (id) {
          final p = store.passageById(id);
          return p == null ? null : store.financialStatus(p);
        },
      );
      expect(filtered.map((p) => p.id), [coloId]);
      expect(store.passengerById(coloId)!.responsiblePassengerId, s.adultId);
    });

    test('6–8) MENOR por categoria; adulto jovem e COLO não entram', () {
      final store = signedStore();
      final s = seed(store);
      final minorNoBirth = addPaying(
        store,
        eventId: s.eventId,
        passageId: s.passageId,
        name: 'Menor Sem Nascimento',
        dayIds: [s.day1],
        fare: 3150,
        category: PassengerCategory.minor,
      );
      final youngAdult = addPaying(
        store,
        eventId: s.eventId,
        passageId: s.passageId,
        name: 'Adulto 16 anos',
        dayIds: [s.day1],
        fare: 3150,
        category: PassengerCategory.adult,
        birthDate: DateTime(2010, 1, 1),
      );
      final coloId = addColo(
        store,
        passageId: s.passageId,
        responsibleId: s.adultId,
        dayIds: [s.day1],
        name: 'Bebê',
      );
      final event = store.eventById(s.eventId)!;
      final minors = PassengersQuery.applyFilter(
        passengers: store.passengersForEvent(s.eventId),
        filter: PassengersStatusFilter.minor,
        event: event,
        financialStatusOfPassage: (_) => FinancialStatus.paid,
      );
      expect(minors.map((p) => p.id), contains(minorNoBirth));
      expect(minors.map((p) => p.id), isNot(contains(youngAdult)));
      expect(minors.map((p) => p.id), isNot(contains(coloId)));
    });
  });

  group('E4 — check-in e métricas', () {
    test('10–17/23–29) COLO no check-in, estados independentes e vagas', () {
      final store = signedStore();
      final s = seed(store);
      final fare = 3150;
      final p2 = addPaying(
        store,
        eventId: s.eventId,
        passageId: s.passageId,
        name: 'Adulto 2',
        dayIds: [s.day1],
        fare: fare,
      );
      final p3 = addPaying(
        store,
        eventId: s.eventId,
        passageId: s.passageId,
        name: 'Adulto 3',
        dayIds: [s.day1],
        fare: fare,
      );
      final p4 = addPaying(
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
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );

      for (final id in [s.adultId, p2, p3, p4, coloId]) {
        expect(
          store
              .allocate(passengerId: id, vehicleId: s.vehicleId, dayId: s.day1)
              .ok,
          isTrue,
        );
      }

      // Sem alocação no day2: COLO não aparece.
      final day2List = CheckInListQuery.baseForFilter(
        vehicleDayAllocs: store.allocationsForVehicleDay(s.vehicleId, s.day2),
        filter: CheckInListFilter.all,
      );
      expect(day2List.any((a) => a.passengerId == coloId), isFalse);

      final base = CheckInListQuery.baseForFilter(
        vehicleDayAllocs: store.allocationsForVehicleDay(s.vehicleId, s.day1),
        filter: CheckInListFilter.all,
      );
      expect(base.length, 5);
      expect(base.any((a) => a.passengerId == coloId), isTrue);

      final onlyColo = CheckInListQuery.applyContentFilters(
        base: base,
        filterMinor: false,
        filterStudent: false,
        filterColo: true,
        filterStopId: null,
        searchQuery: '',
        passengerById: store.passengerById,
      );
      expect(onlyColo, hasLength(1));
      expect(onlyColo.single.passengerId, coloId);

      final youngAdultAlloc = base.firstWhere((a) => a.passengerId == p2);
      final minors = CheckInListQuery.applyContentFilters(
        base: base,
        filterMinor: true,
        filterStudent: false,
        filterColo: false,
        filterStopId: null,
        searchQuery: '',
        passengerById: store.passengerById,
      );
      expect(minors, isEmpty);

      final coloAlloc = base.firstWhere((a) => a.passengerId == coloId);
      final respAlloc = base.firstWhere((a) => a.passengerId == s.adultId);

      expect(
        store.performCheckIn(coloAlloc.id, 'OUTBOUND', confirmEarly: true).ok,
        isTrue,
      );
      expect(
        store.checkInSegmentStatus(respAlloc.id, 'OUTBOUND'),
        CheckInSegmentStatus.pending,
      );
      expect(
        store.performCheckIn(respAlloc.id, 'RETURN', confirmEarly: true).ok,
        isTrue,
      );
      expect(
        store.checkInSegmentStatus(coloAlloc.id, 'RETURN'),
        CheckInSegmentStatus.pending,
      );

      // Mais duas idas → 3 presentes na ida (COLO + 2).
      expect(
        store
            .performCheckIn(youngAdultAlloc.id, 'OUTBOUND', confirmEarly: true)
            .ok,
        isTrue,
      );
      final third = base.firstWhere((a) => a.passengerId == p3);
      expect(
        store.performCheckIn(third.id, 'OUTBOUND', confirmEarly: true).ok,
        isTrue,
      );

      final metrics = CheckInListMetrics.fromDisplayList(
        displayList: base,
        store: store,
      );
      expect(metrics.peopleTransported, 5);
      expect(metrics.coloCount, 1);
      expect(metrics.occupiedSeats, 4);
      expect(metrics.outbound.attended, 3);
      expect(metrics.inbound.attended, 1);

      final stats = store
          .vehicleDayStats(s.eventId)
          .firstWhere((x) => x.vehicleId == s.vehicleId && x.dayId == s.day1);
      expect(stats.peopleTransported, 5);
      expect(stats.occupied, 4);
      expect(stats.coloCount, 1);
      expect(stats.availableSeats, 0);
    });

    test('18) reinicialização preserva check-in do COLO', () async {
      final store = signedStore();
      final s = seed(store);
      final coloId = addColo(
        store,
        passageId: s.passageId,
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      expect(
        store
            .allocate(
              passengerId: s.adultId,
              vehicleId: s.vehicleId,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(
              passengerId: coloId,
              vehicleId: s.vehicleId,
              dayId: s.day1,
            )
            .ok,
        isTrue,
      );
      final coloAlloc = store
          .allocationsForVehicleDay(s.vehicleId, s.day1)
          .firstWhere((a) => a.passengerId == coloId && a.isActive);
      expect(
        store.performCheckIn(coloAlloc.id, 'OUTBOUND', confirmEarly: true).ok,
        isTrue,
      );
      await store.flushPersist();

      final restored = LocalAppStore();
      await restored.hydrate();
      restored.signIn(name: 'Coord E4', role: UserRole.coordinator);
      expect(
        restored.checkInSegmentStatus(coloAlloc.id, 'OUTBOUND'),
        CheckInSegmentStatus.attended,
      );
      expect(
        restored.checkInSegmentStatus(coloAlloc.id, 'RETURN'),
        CheckInSegmentStatus.pending,
      );
    });

    test('30–31) passengersPerDay inclui COLO no dia cadastrado', () {
      final store = signedStore();
      final s = seed(store);
      addColo(
        store,
        passageId: s.passageId,
        responsibleId: s.adultId,
        dayIds: [s.day1],
      );
      final perDay = store.passengersPerDay(s.eventId);
      final day1Count = perDay.firstWhere((d) => d.dayId == s.day1).passengers;
      final day2Count = perDay.firstWhere((d) => d.dayId == s.day2).passengers;
      expect(day1Count, 2); // responsável + COLO
      expect(day2Count, 1); // só responsável
    });
  });
}
