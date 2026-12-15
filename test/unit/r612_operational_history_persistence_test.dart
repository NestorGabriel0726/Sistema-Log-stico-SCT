import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('R612 relocation and withdrawal preserve financial history on hydrate',
      () async {
    final store = LocalAppStore(applyOperationalSeed: false);
    store.signIn(name: 'Synthetic operator', role: UserRole.coordinator);
    const fare = 12345;
    final created = store.createEvent(
      theme: 'Synthetic operational history',
      kind: EventKind.regionalConvention,
      start: DateTime(2027, 7, 10),
      end: DateTime(2027, 7, 10),
      dailyFareCents: fare,
    );
    expect(created.ok, isTrue, reason: created.message);
    final eventId = created.message;
    final day = store.daysForEvent(eventId).single.id;
    for (final name in ['Origin', 'Destination']) {
      final result = store.addVehicle(
        eventId: eventId,
        name: name,
        type: VehicleType.car,
        physicalCapacity: 1,
        localCapacity: 1,
      );
      expect(result.ok, isTrue, reason: result.message);
    }
    final origin = store.vehiclesForEvent(eventId)
        .singleWhere((v) => v.name == 'Origin').id;
    final destination = store.vehiclesForEvent(eventId)
        .singleWhere((v) => v.name == 'Destination').id;
    final registered = store.createPassage(
      eventId: eventId,
      buyerName: 'Synthetic buyer',
      paidCents: fare,
      method: PaymentMethod.pix,
      registrationDate: CivilDate.parse('2027-07-01'),
      paymentDate: CivilDate.parse('2027-07-01'),
      passengers: [
        PassengerDraft(name: 'Synthetic passenger', dayIds: [day]),
      ],
      paymentAllocations: [
        PaymentAllocationSpec(
          passengerDraftIndex: 0, dayId: day, amountCents: fare,
        ),
      ],
    );
    expect(registered.ok, isTrue, reason: registered.message);
    final passage = store.passagesForEvent(eventId).single;
    final passengerId = passage.passengerIds.single;
    final payment = passage.paymentRecords.single.toJson();
    final allocated = store.allocate(
      passengerId: passengerId, vehicleId: origin, dayId: day,
    );
    expect(allocated.ok, isTrue, reason: allocated.message);
    final sourceId = store.allocationsForVehicleDay(origin, day).single.id;

    void verifyFinance(LocalAppStore current) {
      final actual = current.passageById(passage.id)!;
      expect(actual.passengerIds, [passengerId]);
      expect(current.expectedCentsForPassage(actual), fare);
      expect(actual.paidCents, fare);
      expect(current.financialStatus(actual), FinancialStatus.paid);
      expect(actual.paymentRecords.single.toJson(), payment);
      final summary = current.financeSummary(eventId);
      expect([summary.expectedCents, summary.paidCents, summary.pendingCents],
          [fare, fare, 0]);
    }

    verifyFinance(store);
    final preview = store.relocate(
      allocationId: sourceId, targetVehicleId: destination,
    );
    expect(preview.ok, isFalse);
    expect(preview.needsConfirm, isTrue);
    expect(store.allocationsForVehicleDay(origin, day).single.isActive, isTrue);
    expect(store.allocationsForVehicleDay(destination, day), isEmpty);
    final moved = store.relocate(
      allocationId: sourceId, targetVehicleId: destination, confirmed: true,
    );
    expect(moved.ok, isTrue, reason: moved.message);
    final targetId =
        store.allocationsForVehicleDay(destination, day).single.id;

    void verifyHistory(LocalAppStore current, bool withdrawn) {
      final source = current.allocationsForVehicleDay(origin, day).single;
      final target = current.allocationsForVehicleDay(destination, day).single;
      expect(source.id, sourceId);
      expect(source.status, AllocationStatus.relocated);
      expect(source.relocatedToVehicleId, destination);
      expect(target.id, targetId);
      expect(target.passengerId, passengerId);
      expect(source.passengerId, passengerId);
      expect(target.status,
          withdrawn ? AllocationStatus.desisted : AllocationStatus.active);
      final stats = current.vehicleDayStats(eventId);
      expect(stats, hasLength(2));
      expect(stats.singleWhere((s) => s.vehicleId == origin).occupied, 0);
      expect(stats.singleWhere((s) => s.vehicleId == destination).occupied,
          withdrawn ? 0 : 1);
      verifyFinance(current);
    }

    verifyHistory(store, false);
    final withdrawal = store.markDesisted(allocationId: targetId);
    expect(withdrawal.ok, isTrue, reason: withdrawal.message);
    verifyHistory(store, true);
    await store.flushPersist();
    expect(store.lastPersistError, isNull);

    final restored = LocalAppStore(applyOperationalSeed: false);
    await restored.hydrate();
    expect(restored.loadErrors, isEmpty);
    verifyHistory(restored, true);
  });
}
