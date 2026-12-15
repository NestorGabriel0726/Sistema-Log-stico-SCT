import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('R612 one-cent daily balance survives hydrate and settlement',
      () async {
    final store = LocalAppStore(applyOperationalSeed: false);
    store.signIn(name: 'Synthetic operator', role: UserRole.coordinator);
    const fare = 12345;
    final event = store.createEvent(
      theme: 'Synthetic daily settlement',
      kind: EventKind.regionalConvention,
      start: DateTime(2027, 7, 10),
      end: DateTime(2027, 7, 11),
      dailyFareCents: fare,
    );
    expect(event.ok, isTrue, reason: event.message);
    final eventId = event.message;
    final days = store.daysForEvent(eventId);
    expect(days, hasLength(2));
    final first = days.first.id;
    final second = days.last.id;
    final vehicle = store.addVehicle(
      eventId: eventId,
      name: 'Synthetic bus',
      type: VehicleType.bus,
      physicalCapacity: 1,
      localCapacity: 1,
    );
    expect(vehicle.ok, isTrue, reason: vehicle.message);
    final vehicleId = store.vehiclesForEvent(eventId).single.id;
    final created = store.createPassage(
      eventId: eventId,
      buyerName: 'Synthetic buyer',
      paidCents: fare * 2 - 1,
      method: PaymentMethod.pix,
      passengers: [
        PassengerDraft(
          name: 'Synthetic passenger',
          category: PassengerCategory.adult,
          dayIds: [first, second],
        ),
      ],
      paymentAllocations: [
        PaymentAllocationSpec(passengerDraftIndex: 0, dayId: first,
          amountCents: fare),
        PaymentAllocationSpec(passengerDraftIndex: 0, dayId: second,
          amountCents: fare - 1),
      ],
    );
    expect(created.ok, isTrue, reason: created.message);
    final passage = store.passagesForEvent(eventId).single;
    final passengerId = passage.passengerIds.single;
    final originalRecord = passage.paymentRecords.single.toJson();

    StoreResult allocate(LocalAppStore current, String day) =>
        current.allocate(passengerId: passengerId, vehicleId: vehicleId,
          dayId: day);

    void verifyPartial(LocalAppStore current) {
      final actual = current.passageById(passage.id)!;
      expect(current.expectedCentsForPassage(actual), 24690);
      expect(actual.paidCents, 24689);
      expect(actual.paymentRecords.single.toJson(), originalRecord);
      final finance = current.financeSummary(eventId);
      expect([finance.expectedCents, finance.paidCents, finance.pendingCents],
          [24690, 24689, 1]);
      expect(current.allocationsForVehicleDay(vehicleId, first), hasLength(1));
      expect(current.allocationsForVehicleDay(vehicleId, second), isEmpty);
      expect(current.vehicleDayStats(eventId)
          .singleWhere((s) => s.dayId == second).occupied, 0);
    }

    expect(allocate(store, first).ok, isTrue);
    expect(allocate(store, second).ok, isFalse);
    verifyPartial(store);
    final firstAllocation =
        store.allocationsForVehicleDay(vehicleId, first).single.id;
    await store.flushPersist();
    expect(store.lastPersistError, isNull);

    final reloaded = LocalAppStore(applyOperationalSeed: false);
    await reloaded.hydrate();
    expect(reloaded.loadErrors, isEmpty);
    reloaded.signIn(name: 'Synthetic operator', role: UserRole.coordinator);
    verifyPartial(reloaded);
    expect(allocate(reloaded, second).ok, isFalse);
    verifyPartial(reloaded);
    final extra = reloaded.addPayment(
      passageId: passage.id,
      extraCents: 1,
      method: PaymentMethod.pix,
      paymentAllocations: [
        PaymentAllocationSpec(passengerId: passengerId, dayId: second,
          amountCents: 1),
      ],
    );
    expect(extra.ok, isTrue, reason: extra.message);
    final allocated = allocate(reloaded, second);
    expect(allocated.ok, isTrue, reason: allocated.message);
    final secondAllocation =
        reloaded.allocationsForVehicleDay(vehicleId, second).single.id;
    expect(allocate(reloaded, second).ok, isFalse);

    void verifySettled(LocalAppStore current) {
      final actual = current.passageById(passage.id)!;
      expect(actual.paidCents, 24690);
      expect(current.financialStatus(actual), FinancialStatus.paid);
      expect(actual.paymentRecords, hasLength(2));
      expect(actual.paymentRecords.first.toJson(), originalRecord);
      final extra = actual.paymentRecords.last;
      expect(extra.amountCents, 1);
      expect(extra.allocatedCents, 1);
      expect(extra.unallocatedCents, 0);
      expect(extra.allocations!.single.passengerId, passengerId);
      expect(extra.allocations!.single.dayId, second);
      final finance = current.financeSummary(eventId);
      expect([finance.expectedCents, finance.paidCents, finance.pendingCents],
          [24690, 24690, 0]);
      expect(current.allocationsForVehicleDay(vehicleId, first).single.id,
          firstAllocation);
      expect(current.allocationsForVehicleDay(vehicleId, second).single.id,
          secondAllocation);
      expect(current.vehicleDayStats(eventId).map((s) => s.occupied),
          everyElement(1));
    }

    verifySettled(reloaded);
    await reloaded.flushPersist();
    expect(reloaded.lastPersistError, isNull);
    final restored = LocalAppStore(applyOperationalSeed: false);
    await restored.hydrate();
    expect(restored.loadErrors, isEmpty);
    verifySettled(restored);
  });
}
