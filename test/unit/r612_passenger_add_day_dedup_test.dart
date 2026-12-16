import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('R612 inclusão avulsa normaliza diária sem duplicar recebimentos', () async {
    SharedPreferences.setMockInitialValues({});
    final store = LocalAppStore(applyOperationalSeed: false);
    store.signIn(name: 'Operador', role: UserRole.coordinator);
    const fare = 12345;
    final date = CivilDate.parse('2027-07-01');
    final event = store.createEvent(
      theme: 'Evento de teste',
      kind: EventKind.regionalConvention,
      start: DateTime(2027, 7, 10),
      end: DateTime(2027, 7, 10),
      minimumPayingAge: 6,
      dailyFareCents: fare,
    );
    expect(event.ok, isTrue, reason: event.message);
    final eventId = event.message;
    final dayId = store.daysForEvent(eventId).single.id;
    final sale = store.createPassage(
      eventId: eventId,
      buyerName: 'Comprador',
      paidCents: fare,
      method: PaymentMethod.pix,
      registrationDate: date,
      paymentDate: date,
      passengers: [PassengerDraft(name: 'Responsável', dayIds: [dayId])],
      paymentAllocations: [
        PaymentAllocationSpec(passengerDraftIndex: 0, dayId: dayId, amountCents: fare),
      ],
    );
    expect(sale.ok, isTrue, reason: sale.message);
    final original = store.passagesForEvent(eventId).single;
    final responsibleId = original.passengerIds.single;
    final added = store.addPassengerAndPayment(
      passageId: original.id,
      newPassenger: PassengerDraft(name: 'Viajante', dayIds: [dayId, dayId]),
      extraCents: fare,
      method: PaymentMethod.pix,
      paymentDate: date,
      paymentAllocations: [
        PaymentAllocationSpec(passengerDraftIndex: 0, dayId: dayId, amountCents: fare),
      ],
    );
    expect(added.ok, isTrue, reason: added.message);
    final paid = store.passageById(original.id)!;
    expect(paid.paymentRecords, hasLength(2));
    expect(paid.paymentRecords.first.toJson(), original.paymentRecords.single.toJson());
    final payerId = paid.passengerIds.last;
    expect(paid.paymentRecords.last.allocations!.single.passengerId, payerId);
    expect(paid.paymentRecords.last.allocations!.single.dayId, dayId);
    expect(paid.paymentRecords.last.allocations!.single.amountCents, fare);
    final colo = store.addPassenger(
      passageId: original.id,
      newPassenger: PassengerDraft(
        name: 'Criança',
        category: PassengerCategory.colo,
        birthDate: DateTime(2025, 7, 1),
        documentType: 'Certidão',
        documentNumber: 'TESTE-COLO',
        responsiblePassengerId: responsibleId,
        dayIds: [dayId, dayId],
      ),
    );
    expect(colo.ok, isTrue, reason: colo.message);
    void verify(LocalAppStore current) {
      expect(current.passengersForEvent(eventId), hasLength(3));
      expect(current.passengerById(payerId)!.dayIds, [dayId]);
      final child = current.passengerById(colo.message)!;
      expect(child.dayIds, [dayId]);
      expect(child.responsiblePassengerId, responsibleId);
      expect(child.occupiesSeatForEvent(current.eventById(eventId)), isFalse);
      final saved = current.passageById(original.id)!;
      expect(saved.paymentRecords.map((r) => r.toJson()).toList(),
          paid.paymentRecords.map((r) => r.toJson()).toList());
      expect(current.financeSummary(eventId).expectedCents, 2 * fare);
      expect(current.financeSummary(eventId).paidCents, 2 * fare);
      expect(current.passengersPerDay(eventId).single.passengers, 3);
    }
    verify(store);
    await store.flushPersist();
    expect(store.lastPersistError, isNull);
    final restored = LocalAppStore(applyOperationalSeed: false);
    await restored.hydrate();
    expect(restored.loadErrors, isEmpty);
    verify(restored);
  });
}
