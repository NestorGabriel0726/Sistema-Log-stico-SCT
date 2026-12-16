import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'R612 editing passenger days preserves event and transport history',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = LocalAppStore(applyOperationalSeed: false);
      store.signIn(name: 'Operador de teste', role: UserRole.coordinator);
      const fare = 12345;
      final date = CivilDate.parse('2027-07-01');
      final event = store.createEvent(
        theme: 'Evento de teste',
        kind: EventKind.regionalConvention,
        start: DateTime(2027, 7, 10),
        end: DateTime(2027, 7, 11),
        dailyFareCents: fare,
      );
      expect(event.ok, isTrue, reason: event.message);
      final other = store.createEvent(
        theme: 'Outro evento de teste',
        kind: EventKind.regionalConvention,
        start: DateTime(2027, 7, 17),
        end: DateTime(2027, 7, 17),
        dailyFareCents: fare,
      );
      expect(other.ok, isTrue, reason: other.message);
      final days = store.daysForEvent(event.message);
      final first = days.first.id;
      final second = days.last.id;
      final foreignDay = store.daysForEvent(other.message).single.id;
      final passage = store.createPassage(
        eventId: event.message,
        buyerName: 'Passageiro de teste',
        registrationDate: date,
        paymentDate: date,
        paidCents: fare,
        method: PaymentMethod.pix,
        passengers: [
          PassengerDraft(name: 'Passageiro de teste', dayIds: [first]),
        ],
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: first,
            amountCents: fare,
          ),
        ],
      );
      expect(passage.ok, isTrue, reason: passage.message);
      final id = store.passengersForEvent(event.message).single.id;
      final before = store
          .passagesForEvent(event.message)
          .single
          .paymentRecords
          .single
          .toJson();
      final added = store.addVehicle(
        eventId: event.message,
        name: 'Veículo de teste',
        type: VehicleType.car,
        physicalCapacity: 2,
        localCapacity: 2,
        stops: const [],
      );
      expect(added.ok, isTrue, reason: added.message);
      final vehicle = store.vehiclesForEvent(event.message).single.id;
      final allocated = store.allocate(
        passengerId: id,
        vehicleId: vehicle,
        dayId: first,
      );
      expect(allocated.ok, isTrue, reason: allocated.message);

      for (final invalid in [
        [first, foreignDay],
        [first, 'dia-inexistente'],
        [second],
      ]) {
        expect(
          store.updatePassengerDays(passengerId: id, dayIds: invalid).ok,
          isFalse,
        );
        expect(store.passengerById(id)!.dayIds, [first]);
      }
      final saved = store.updatePassengerDays(
        passengerId: id,
        dayIds: [first, second, second],
      );
      expect(saved.ok, isTrue, reason: saved.message);
      await store.flushPersist();
      expect(store.lastPersistError, isNull);

      final restored = LocalAppStore(applyOperationalSeed: false);
      await restored.hydrate();
      expect(restored.loadErrors, isEmpty);
      expect(restored.passengerById(id)!.dayIds, [first, second]);
      expect(
        restored.allocationsForVehicleDay(vehicle, first).single.passengerId,
        id,
      );
      expect(
        restored
            .passagesForEvent(event.message)
            .single
            .paymentRecords
            .single
            .toJson(),
        before,
      );
    },
  );
}
