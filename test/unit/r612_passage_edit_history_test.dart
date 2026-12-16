import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('R612 edição local preserva a diária com pagamento destinado', () async {
    SharedPreferences.setMockInitialValues({});
    final store = LocalAppStore(applyOperationalSeed: false);
    store.signIn(name: 'Operador', role: UserRole.coordinator);
    const fare = 12345;
    final date = CivilDate.parse('2027-07-01');
    String createEvent(String theme, int start, int end) {
      final result = store.createEvent(
        theme: theme,
        kind: EventKind.regionalConvention,
        start: DateTime(2027, 7, start),
        end: DateTime(2027, 7, end),
        dailyFareCents: fare,
      );
      expect(result.ok, isTrue, reason: result.message);
      return result.message;
    }

    final eventId = createEvent('Evento de teste', 10, 11);
    final other = createEvent('Outro evento', 17, 17);
    final days = store.daysForEvent(eventId);
    final paidDay = days.first.id;
    final unpaidDay = days.last.id;
    final foreignDay = store.daysForEvent(other).single.id;

    final sale = store.createPassage(
      eventId: eventId,
      buyerName: 'Comprador original',
      paidCents: fare,
      method: PaymentMethod.pix,
      registrationDate: date,
      paymentDate: date,
      passengers: [
        PassengerDraft(name: 'Viajante', dayIds: [paidDay, unpaidDay]),
      ],
      paymentAllocations: [
        PaymentAllocationSpec(
          passengerDraftIndex: 0,
          dayId: paidDay,
          amountCents: fare,
        ),
      ],
    );
    expect(sale.ok, isTrue, reason: sale.message);
    final original = store.passagesForEvent(eventId).single;
    final personId = original.passengerIds.single;
    final payment = original.paymentRecords.single.toJson();

    StoreResult edit(List<String> selected) => store.updatePassage(
      passageId: original.id,
      eventId: eventId,
      buyerName: 'Comprador corrigido',
      method: PaymentMethod.pix,
      passengers: [
        PassengerDraft(id: personId, name: 'Viajante', dayIds: selected),
      ],
    );

    for (final result in [
      edit([unpaidDay]),
      store.updatePassengerDays(passengerId: personId, dayIds: [unpaidDay]),
    ]) {
      expect(result.ok, isFalse);
      expect(result.message, contains('histórico financeiro'));
    }
    expect(edit([paidDay, foreignDay]).ok, isFalse);
    expect(store.passengerById(personId)!.dayIds, [paidDay, unpaidDay]);
    expect(store.passageById(original.id)!.toJson(), original.toJson());
    expect(store.financeSummary(eventId).expectedCents, 2 * fare);

    final accepted = edit([paidDay, paidDay]);
    expect(accepted.ok, isTrue, reason: accepted.message);

    void verify(LocalAppStore current) {
      expect(current.passengerById(personId)!.dayIds, [paidDay]);
      final saved = current.passageById(original.id)!;
      expect(saved.buyerName, 'Comprador corrigido');
      expect(saved.paymentRecords.single.toJson(), payment);
      expect(current.financeSummary(eventId).expectedCents, fare);
      expect(current.financeSummary(eventId).paidCents, fare);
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
