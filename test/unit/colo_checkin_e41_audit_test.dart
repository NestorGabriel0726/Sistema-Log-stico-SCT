import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/check_in_list_query.dart';
import 'package:transport_logistics/features/event/check_in_metrics.dart';
import 'package:transport_logistics/features/event/colo_responsible_display.dart';
import 'package:transport_logistics/features/event/passengers_query.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore signedStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Coord E4.1', role: UserRole.coordinator);
    return store;
  }

  ({
    LocalAppStore store,
    String eventId,
    String dayId,
    String passageId,
    String adultId,
    String coloId,
    String vehicleId,
    List<Allocation> active,
  })
  seedFourPayingPlusColo() {
    final store = signedStore();
    const fare = 3150;
    final created = store.createEvent(
      theme: 'E4.1 audit',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 12, 12),
      end: DateTime(2026, 12, 12),
      dailyFareCents: fare,
    );
    expect(created.ok, isTrue);
    final eventId = created.message;
    final dayId = store.daysForEvent(eventId).single.id;
    expect(
      store
          .addVehicle(
            eventId: eventId,
            name: 'Van Audit',
            type: VehicleType.car,
            physicalCapacity: 4,
            localCapacity: 4,
          )
          .ok,
      isTrue,
    );
    final vehicleId = store.vehiclesForEvent(eventId).single.id;
    final passage = store.createPassage(
      eventId: eventId,
      buyerName: 'Família Audit',
      paidCents: fare * 4,
      method: PaymentMethod.pix,
      confirmBypass: true,
      registrationDate: CivilDate.parse('2026-11-20'),
      paymentDate: CivilDate.parse('2026-11-20'),
      payerNameSnapshot: 'Família Audit',
      paymentAllocations: [
        for (var i = 0; i < 4; i++)
          PaymentAllocationSpec(
            passengerDraftIndex: i,
            dayId: dayId,
            amountCents: fare,
          ),
      ],
      passengers: [
        for (var i = 1; i <= 4; i++)
          PassengerDraft(
            name: 'Pagante $i',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
      ],
    );
    expect(passage.ok, isTrue, reason: passage.message);
    final passageId = store.passagesForEvent(eventId).single.id;
    final adultId = store
        .passengersForEvent(eventId)
        .firstWhere((p) => p.name == 'Pagante 1')
        .id;
    final colo = store.addPassenger(
      passageId: passageId,
      newPassenger: PassengerDraft(
        name: 'COLO Audit',
        category: PassengerCategory.colo,
        birthDate: DateTime(2024, 8, 1),
        documentType: 'Certidão',
        documentNumber: 'E41-1',
        responsiblePassengerId: adultId,
        dayIds: [dayId],
      ),
    );
    expect(colo.ok, isTrue, reason: colo.message);
    for (final p in store.passengersForEvent(eventId)) {
      expect(
        store
            .allocate(passengerId: p.id, vehicleId: vehicleId, dayId: dayId)
            .ok,
        isTrue,
        reason: p.name,
      );
    }
    final active = CheckInListQuery.baseForFilter(
      vehicleDayAllocs: store.allocationsForVehicleDay(vehicleId, dayId),
      filter: CheckInListFilter.all,
    );
    expect(active, hasLength(5));
    return (
      store: store,
      eventId: eventId,
      dayId: dayId,
      passageId: passageId,
      adultId: adultId,
      coloId: colo.message,
      vehicleId: vehicleId,
      active: active,
    );
  }

  Allocation allocOf(List<Allocation> list, String passengerId) =>
      list.firstWhere((a) => a.passengerId == passengerId && a.isActive);

  group('E4.1 — métricas 4 pagantes + 1 COLO', () {
    test('baseline: 5 pessoas, 1 COLO, 4 vagas; ida/volta independentes', () {
      final s = seedFourPayingPlusColo();
      var m = CheckInListMetrics.fromDisplayList(
        displayList: s.active,
        store: s.store,
      );
      expect(m.peopleTransported, 5);
      expect(m.coloCount, 1);
      expect(m.occupiedSeats, 4);
      expect(m.outbound.attended, 0);
      expect(m.inbound.attended, 0);

      final coloA = allocOf(s.active, s.coloId);
      final p1 = allocOf(s.active, s.adultId);
      expect(
        s.store.performCheckIn(coloA.id, 'OUTBOUND', confirmEarly: true).ok,
        isTrue,
      );
      expect(
        s.store.performCheckIn(p1.id, 'RETURN', confirmEarly: true).ok,
        isTrue,
      );

      m = CheckInListMetrics.fromDisplayList(
        displayList: s.active,
        store: s.store,
      );
      // Esperado: ida 1 (só COLO); volta 1 (só responsável); vagas intactas.
      expect(m.outbound.attended, 1);
      expect(m.inbound.attended, 1);
      expect(m.peopleTransported, 5);
      expect(m.occupiedSeats, 4);
      expect(m.coloCount, 1);
      expect(
        s.store.checkInSegmentStatus(coloA.id, 'RETURN'),
        CheckInSegmentStatus.pending,
      );
      expect(
        s.store.checkInSegmentStatus(p1.id, 'OUTBOUND'),
        CheckInSegmentStatus.pending,
      );
    });

    test('três idas confirmadas (2 pagantes + COLO) = 3 pessoas, 4 vagas', () {
      final s = seedFourPayingPlusColo();
      final ids = s.active.map((a) => a.passengerId).toList();
      final paying = ids.where((id) => id != s.coloId).take(2).toList();
      for (final id in [...paying, s.coloId]) {
        expect(
          s.store
              .performCheckIn(
                allocOf(s.active, id).id,
                'OUTBOUND',
                confirmEarly: true,
              )
              .ok,
          isTrue,
        );
      }
      final m = CheckInListMetrics.fromDisplayList(
        displayList: s.active,
        store: s.store,
      );
      expect(m.outbound.attended, 3);
      expect(m.inbound.attended, 0);
      expect(m.peopleTransported, 5);
      expect(m.occupiedSeats, 4);
      expect(m.coloCount, 1);
    });
  });

  group('E4.1 — responsável por ID', () {
    test('resolve antes/depois de persistir e com filtros', () async {
      final s = seedFourPayingPlusColo();
      final colo = s.store.passengerById(s.coloId)!;
      final before = ColoResponsibleDisplay.resolve(
        colo: colo,
        passengerById: s.store.passengerById,
      );
      expect(before.inconsistent, isFalse);
      expect(before.label, 'Responsável: Pagante 1');

      await s.store.flushPersist();
      final restored = LocalAppStore();
      await restored.hydrate();
      restored.signIn(name: 'Coord E4.1', role: UserRole.coordinator);
      final coloRestored = restored.passengerById(s.coloId)!;
      final after = ColoResponsibleDisplay.resolve(
        colo: coloRestored,
        passengerById: restored.passengerById,
      );
      expect(after.inconsistent, isFalse);
      expect(after.label, 'Responsável: Pagante 1');

      final event = restored.eventById(s.eventId)!;
      final coloFilter = PassengersQuery.applyFilter(
        passengers: restored.passengersForEvent(s.eventId),
        filter: PassengersStatusFilter.colo,
        event: event,
        financialStatusOfPassage: (_) => FinancialStatus.paid,
      );
      expect(coloFilter, hasLength(1));
      expect(
        ColoResponsibleDisplay.resolve(
          colo: coloFilter.single,
          passengerById: restored.passengerById,
        ).label,
        'Responsável: Pagante 1',
      );

      final alpha = PassengersQuery.applyFilter(
        passengers: restored.passengersForEvent(s.eventId),
        filter: PassengersStatusFilter.alpha,
        event: event,
        financialStatusOfPassage: (_) => FinancialStatus.paid,
      );
      final coloInAlpha = alpha.firstWhere((p) => p.id == s.coloId);
      expect(
        ColoResponsibleDisplay.resolve(
          colo: coloInAlpha,
          passengerById: restored.passengerById,
        ).label,
        'Responsável: Pagante 1',
      );
    });

    test('após updatePassage o responsável continua resolvido pelo ID', () {
      final s = seedFourPayingPlusColo();
      final passage = s.store.passageById(s.passageId)!;
      final drafts = s.store
          .passengersForEvent(s.eventId)
          .where((p) => p.passageId == s.passageId)
          .map(
            (p) => PassengerDraft(
              id: p.id,
              name: p.name == 'Pagante 1' ? 'João Atualizado' : p.name,
              category: p.category,
              birthDate: p.birthDate,
              documentType: p.documentType,
              documentNumber: p.documentNumber,
              responsiblePassengerId: p.responsiblePassengerId,
              dayIds: p.dayIds,
            ),
          )
          .toList();
      final updated = s.store.updatePassage(
        passageId: s.passageId,
        eventId: s.eventId,
        buyerName: passage.buyerName,
        method: PaymentMethod.pix,
        passengers: drafts,
      );
      expect(updated.ok, isTrue, reason: updated.message);
      final colo = s.store.passengerById(s.coloId)!;
      final display = ColoResponsibleDisplay.resolve(
        colo: colo,
        passengerById: s.store.passengerById,
      );
      expect(display.inconsistent, isFalse);
      expect(display.label, 'Responsável: João Atualizado');
    });

    test('ID órfão ou passagem divergente: vínculo inconsistente', () {
      final s = seedFourPayingPlusColo();
      final colo = s.store.passengerById(s.coloId)!;
      final orphan = colo.copyWith(responsiblePassengerId: 'missing-id');
      final orphanDisplay = ColoResponsibleDisplay.resolve(
        colo: orphan,
        passengerById: s.store.passengerById,
      );
      expect(orphanDisplay.inconsistent, isTrue);
      expect(orphanDisplay.label, contains('vínculo inconsistente'));

      final empty = colo.copyWith(clearResponsiblePassengerId: true);
      final emptyDisplay = ColoResponsibleDisplay.resolve(
        colo: empty,
        passengerById: s.store.passengerById,
      );
      expect(emptyDisplay.inconsistent, isTrue);
    });
  });
}
