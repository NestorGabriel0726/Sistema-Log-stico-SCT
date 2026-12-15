import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_builder.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'R612 rejected multi-stop edit does not move any boarding passenger',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = LocalAppStore(applyOperationalSeed: false);
      store.signIn(name: 'Synthetic operator', role: UserRole.coordinator);
      const fare = 12345;
      final date = CivilDate.parse('2027-07-01');
      final event = store.createEvent(
        theme: 'Synthetic stop remap',
        kind: EventKind.regionalConvention,
        start: DateTime(2027, 7, 10),
        end: DateTime(2027, 7, 10),
        dailyFareCents: fare,
      );
      expect(event.ok, isTrue, reason: event.message);
      final eventId = event.message;
      final dayId = store.daysForEvent(eventId).single.id;
      const stopA = VehicleStop(id: 'stop-a', name: 'Ponto A', sequence: 1);
      const stopB = VehicleStop(id: 'stop-b', name: 'Ponto B', sequence: 2);
      const stopC = VehicleStop(id: 'stop-c', name: 'Ponto C', sequence: 3);
      final added = store.addVehicle(
        eventId: eventId,
        name: 'Synthetic vehicle',
        type: VehicleType.car,
        physicalCapacity: 2,
        localCapacity: 2,
        stops: [stopA, stopB, stopC],
      );
      expect(added.ok, isTrue, reason: added.message);
      final original = store.vehiclesForEvent(eventId).single;
      final vehicleId = original.id;

      for (final stop in [stopA, stopB]) {
        final registered = store.createPassage(
          eventId: eventId,
          buyerName: stop.name,
          paidCents: fare,
          method: PaymentMethod.pix,
          registrationDate: date,
          paymentDate: date,
          passengers: [
            PassengerDraft(name: 'Passageiro ${stop.name}', dayIds: [dayId]),
          ],
          paymentAllocations: [
            PaymentAllocationSpec(
              passengerDraftIndex: 0,
              dayId: dayId,
              amountCents: fare,
            ),
          ],
        );
        expect(registered.ok, isTrue, reason: registered.message);
        final passage = store
            .passagesForEvent(eventId)
            .singleWhere((p) => p.buyerName == stop.name);
        final allocated = store.allocate(
          passengerId: passage.passengerIds.single,
          vehicleId: vehicleId,
          dayId: dayId,
          stopId: stop.id,
        );
        expect(allocated.ok, isTrue, reason: allocated.message);
      }
      Map<String, String?> boarding(LocalAppStore current) => {
        for (final a in current.allocationsForVehicleDay(vehicleId, dayId))
          a.id: a.stopId,
      };
      final before = boarding(store);
      expect(before.values, unorderedEquals([stopA.id, stopB.id]));
      final edit = original.copyWith(stops: const [stopC]);
      final rejected = store.updateVehicle(
        edit,
        reassignStops: {stopA.id: stopC.id},
      );
      expect(rejected.ok, isFalse);
      expect(rejected.message, contains(stopB.name));
      expect(boarding(store), before);
      expect(store.vehicleById(vehicleId)!.stops.map((s) => s.id), [
        stopA.id,
        stopB.id,
        stopC.id,
      ]);

      final saved = store.updateVehicle(
        edit,
        reassignStops: {stopA.id: stopC.id, stopB.id: stopC.id},
      );
      expect(saved.ok, isTrue, reason: saved.message);
      await store.flushPersist();
      expect(store.lastPersistError, isNull);
      final restored = LocalAppStore(applyOperationalSeed: false);
      await restored.hydrate();
      expect(restored.loadErrors, isEmpty);
      restored.signIn(name: 'Synthetic operator', role: UserRole.coordinator);
      expect(boarding(restored), {for (final id in before.keys) id: stopC.id});
      expect(restored.vehicleById(vehicleId)!.stops.map((s) => s.id), [
        stopC.id,
      ]);
      final prepared = PassengerListExportBuilder.prepare(
        store: restored,
        vehicleId: vehicleId,
        dayId: dayId,
        sortMode: PassengerListSortMode.byStop,
      );
      expect(prepared.issues, isEmpty);
      expect(prepared.activeAllocationCount, 2);
      expect(prepared.data.passengers.map((p) => p.stopName), [
        stopC.name,
        stopC.name,
      ]);
      final finance = restored.financeSummary(eventId);
      expect(
        [finance.expectedCents, finance.paidCents, finance.pendingCents],
        [24690, 24690, 0],
      );
    },
  );
}
