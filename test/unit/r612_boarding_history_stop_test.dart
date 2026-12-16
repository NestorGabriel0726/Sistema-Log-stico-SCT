import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('R612 ponto de embarque do histórico não pode ser reescrito', () async {
    SharedPreferences.setMockInitialValues({});
    final store = LocalAppStore(applyOperationalSeed: false);
    store.signIn(name: 'Operador de teste', role: UserRole.coordinator);
    const fare = 12345;
    final date = CivilDate.parse('2027-07-01');
    final event = store.createEvent(
      theme: 'Histórico de embarque',
      kind: EventKind.regionalConvention,
      start: DateTime(2027, 7, 10),
      end: DateTime(2027, 7, 10),
      dailyFareCents: fare,
    );
    expect(event.ok, isTrue, reason: event.message);
    final eventId = event.message;
    final dayId = store.daysForEvent(eventId).single.id;
    final ticket = store.createPassage(
      eventId: eventId,
      buyerName: 'Passageiro de teste',
      registrationDate: date,
      paymentDate: date,
      paidCents: fare,
      method: PaymentMethod.pix,
      passengers: [
        PassengerDraft(name: 'Passageiro de teste', dayIds: [dayId]),
      ],
      paymentAllocations: [
        PaymentAllocationSpec(
          passengerDraftIndex: 0,
          dayId: dayId,
          amountCents: fare,
        ),
      ],
    );
    expect(ticket.ok, isTrue, reason: ticket.message);
    final passengerId = store.passengersForEvent(eventId).single.id;
    final added = store.addVehicle(
      eventId: eventId,
      name: 'Veículo de teste',
      type: VehicleType.car,
      physicalCapacity: 2,
      localCapacity: 2,
      stops: const [
        VehicleStop(id: 'a', name: 'Ponto A', sequence: 1),
        VehicleStop(id: 'b', name: 'Ponto B', sequence: 2),
      ],
    );
    expect(added.ok, isTrue, reason: added.message);
    final vehicleId = store.vehiclesForEvent(eventId).single.id;
    final allocated = store.allocate(
      passengerId: passengerId,
      vehicleId: vehicleId,
      dayId: dayId,
      stopId: 'a',
    );
    expect(allocated.ok, isTrue, reason: allocated.message);
    final id = store.allocationsForVehicleDay(vehicleId, dayId).single.id;
    Allocation history(LocalAppStore current) =>
        current.allocationsSnapshot().singleWhere((a) => a.id == id);
    final moved = store.updateAllocationStop(allocationId: id, stopId: 'b');
    expect(moved.ok, isTrue, reason: moved.message);
    final desisted = store.markDesisted(allocationId: id);
    expect(desisted.ok, isTrue, reason: desisted.message);
    expect(history(store).status, AllocationStatus.desisted);
    expect(history(store).stopId, 'b');
    final before = history(store).toJson();
    for (final next in ['a', null]) {
      final blocked = store.updateAllocationStop(
        allocationId: id,
        stopId: next,
      );
      expect(blocked.ok, isFalse);
      expect(blocked.errorCode, 'ALLOCATION_NOT_FOUND_OR_INACTIVE');
      expect(history(store).toJson(), before);
    }

    await store.flushPersist();
    expect(store.lastPersistError, isNull);
    final restored = LocalAppStore(applyOperationalSeed: false);
    await restored.hydrate();
    expect(restored.loadErrors, isEmpty);
    expect(history(restored).toJson(), before);
  });
}
