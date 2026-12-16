import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('R612 pagamento inválido não grava nem sobrescreve sugestões', () async {
    SharedPreferences.setMockInitialValues({});
    final store = LocalAppStore(applyOperationalSeed: false);
    store.signIn(name: 'Operador de teste', role: UserRole.coordinator);
    const fare = 12345;
    final date = CivilDate.parse('2027-07-01');
    final event = store.createEvent(
      theme: 'Venda de teste',
      kind: EventKind.regionalConvention,
      start: DateTime(2027, 7, 10),
      end: DateTime(2027, 7, 10),
      dailyFareCents: fare,
    );
    expect(event.ok, isTrue, reason: event.message);
    final eventId = event.message;
    final day = store.daysForEvent(eventId).single.id;

    PassengerDraft draft(String name, String doc) => PassengerDraft(
      name: name,
      documentType: 'RG',
      documentNumber: doc,
      dayIds: [day],
    );
    StoreResult create(List<PassengerDraft> drafts, int dest) =>
        store.createPassage(
          eventId: eventId,
          buyerName: 'Comprador de teste',
          paidCents: fare,
          method: PaymentMethod.pix,
          registrationDate: date,
          paymentDate: date,
          passengers: drafts,
          paymentAllocations: [
            PaymentAllocationSpec(
              passengerDraftIndex: 0,
              dayId: day,
              amountCents: dest,
            ),
          ],
        );
    final initial = create([draft('Pessoa inicial', '111111111')], fare);
    expect(initial.ok, isTrue, reason: initial.message);
    final passed = store.passagesForEvent(eventId).single.toJson();

    final rejected = create([
      draft('Pessoa inicial', '222222222'),
      draft('Pessoa não cadastrada', '333333333'),
    ], fare + 1);
    expect(rejected.ok, isFalse);
    expect(rejected.message, contains('destinações'));
    expect(store.passengersForEvent(eventId), hasLength(1));

    void verify(LocalAppStore current) {
      expect(current.passagesForEvent(eventId).single.toJson(), passed);
      expect(
        current.suggestPeople('Pessoa inicial').single.documentNumber,
        '111111111',
      );
      expect(current.suggestPeople('Pessoa não cadastrada'), isEmpty);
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
