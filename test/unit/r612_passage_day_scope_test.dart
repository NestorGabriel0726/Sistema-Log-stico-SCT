import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'R612 venda local rejeita dia externo e conta cada diária uma vez',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = LocalAppStore(applyOperationalSeed: false);
      store.signIn(name: 'Operador de teste', role: UserRole.coordinator);
      const fare = 12345;
      final date = CivilDate.parse('2027-07-01');
      String event(String name, int day) {
        final result = store.createEvent(
          theme: name,
          kind: EventKind.regionalConvention,
          start: DateTime(2027, 7, day),
          end: DateTime(2027, 7, day),
          dailyFareCents: fare,
        );
        expect(result.ok, isTrue, reason: result.message);
        return result.message;
      }

      final eventId = event('Evento principal', 10);
      final otherEventId = event('Outro evento', 11);
      final day = store.daysForEvent(eventId).single.id;
      final otherDay = store.daysForEvent(otherEventId).single.id;

      StoreResult create(String name, List<String> dayIds) =>
          store.createPassage(
            eventId: eventId,
            buyerName: 'Comprador',
            paidCents: fare,
            method: PaymentMethod.pix,
            registrationDate: date,
            paymentDate: date,
            passengers: [PassengerDraft(name: name, dayIds: dayIds)],
            paymentAllocations: [
              PaymentAllocationSpec(
                passengerDraftIndex: 0,
                dayId: day,
                amountCents: fare,
              ),
            ],
          );

      final invalid = create('Pessoa rejeitada', [day, otherDay]);
      expect(invalid.ok, isFalse);
      expect(invalid.message, contains('dia do evento inválido'));
      expect(store.passagesForEvent(eventId), isEmpty);
      expect(store.passengersForEvent(eventId), isEmpty);
      expect(store.suggestPeople('Pessoa rejeitada'), isEmpty);
      expect(store.financeSummary(eventId).paidCents, 0);

      final valid = create('Pessoa aceita', [day, day]);
      expect(valid.ok, isTrue, reason: valid.message);

      void verify(LocalAppStore state) {
        expect(state.passengersForEvent(eventId).single.dayIds, [day]);
        expect(state.passengersPerDay(eventId).single.passengers, 1);
        expect(state.passengersPerDay(otherEventId).single.passengers, 0);
        final finance = state.financeSummary(eventId);
        expect(finance.expectedCents, fare);
        expect(finance.paidCents, fare);
        expect(finance.pendingCents, 0);
        final payment = state
            .passagesForEvent(eventId)
            .single
            .paymentRecords
            .single;
        expect(payment.allocations!.single.dayId, day);
        expect(payment.allocations!.single.amountCents, fare);
        expect(state.suggestPeople('Pessoa rejeitada'), isEmpty);
      }

      verify(store);
      await store.flushPersist();
      expect(store.lastPersistError, isNull);
      final restored = LocalAppStore(applyOperationalSeed: false);
      await restored.hydrate();
      expect(restored.loadErrors, isEmpty);
      verify(restored);
    },
  );
}
