import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/check_in_list_query.dart';
import 'package:transport_logistics/features/event/check_in_metrics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  const fare = 12345;
  ({LocalAppStore store, String event, String vehicle, String passage,
    String passenger, String first, String second, String a, String b})
      fixture() {
    final store = LocalAppStore(applyOperationalSeed: false);
    store.signIn(name: 'Synthetic operator', role: UserRole.coordinator);
    final created = store.createEvent(
      theme: 'Synthetic two-day check-in',
      kind: EventKind.regionalConvention,
      start: DateTime(2027, 7, 10),
      end: DateTime(2027, 7, 11),
      dailyFareCents: fare,
    );
    expect(created.ok, isTrue, reason: created.message);
    final event = created.message;
    final days = store.daysForEvent(event);
    expect(days, hasLength(2));
    final first = days.first.id;
    final second = days.last.id;
    final added = store.addVehicle(
      eventId: event,
      name: 'Synthetic vehicle',
      type: VehicleType.car,
      physicalCapacity: 1,
      localCapacity: 1,
    );
    expect(added.ok, isTrue, reason: added.message);
    final vehicle = store.vehiclesForEvent(event).single.id;
    final registered = store.createPassage(
      eventId: event,
      buyerName: 'Synthetic buyer',
      paidCents: fare * 2,
      method: PaymentMethod.pix,
      registrationDate: CivilDate.parse('2027-07-01'),
      paymentDate: CivilDate.parse('2027-07-01'),
      passengers: [
        PassengerDraft(name: 'Synthetic passenger', dayIds: [first, second]),
      ],
      paymentAllocations: [
        for (final day in [first, second])
          PaymentAllocationSpec(
            passengerDraftIndex: 0, dayId: day, amountCents: fare,
          ),
      ],
    );
    expect(registered.ok, isTrue, reason: registered.message);
    final passage = store.passagesForEvent(event).single;
    final passenger = passage.passengerIds.single;
    for (final day in [first, second]) {
      final result = store.allocate(
        passengerId: passenger, vehicleId: vehicle, dayId: day,
      );
      expect(result.ok, isTrue, reason: result.message);
    }
    return (
      store: store, event: event, vehicle: vehicle, passage: passage.id,
      passenger: passenger, first: first, second: second,
      a: store.allocationsForVehicleDay(vehicle, first).single.id,
      b: store.allocationsForVehicleDay(vehicle, second).single.id,
    );
  }

  Future<LocalAppStore> reopen(LocalAppStore current) async {
    await current.flushPersist();
    expect(current.lastPersistError, isNull);
    final restored = LocalAppStore(applyOperationalSeed: false);
    await restored.hydrate();
    expect(restored.loadErrors, isEmpty);
    restored.signIn(name: 'Synthetic operator', role: UserRole.coordinator);
    return restored;
  }

  List<int> counts(CheckInLegCounts leg) =>
      [leg.attended, leg.absent, leg.pending];

  test('R612 independent daily attendance and reversal survive two hydrations',
      () async {
    final f = fixture();
    final original = f.store.passageById(f.passage)!.paymentRecords.single.toJson();
    expect(f.store.performCheckIn(f.a, 'OUTBOUND', confirmEarly: true).ok, isTrue);
    expect(f.store.setCheckInOutcome(
      allocationId: f.a, direction: 'RETURN', outcome: CheckInOutcome.absent,
    ).ok, isTrue);
    expect(f.store.setCheckInOutcome(
      allocationId: f.b, direction: 'OUTBOUND', outcome: CheckInOutcome.absent,
    ).ok, isTrue);
    expect(f.store.performCheckIn(f.b, 'RETURN', confirmEarly: true).ok, isTrue);
    final untouched = [
      f.store.checkInRecordFor(f.a, 'OUTBOUND')!.toJson(),
      f.store.checkInRecordFor(f.b, 'OUTBOUND')!.toJson(),
      f.store.checkInRecordFor(f.b, 'RETURN')!.toJson(),
    ];

    void verify(LocalAppStore current, {required bool reversed}) {
      for (final day in [f.first, f.second]) {
        final rows = CheckInListQuery.baseForFilter(
          vehicleDayAllocs: current.allocationsForVehicleDay(f.vehicle, day),
          filter: CheckInListFilter.all,
        );
        expect(rows.map((a) => a.id).toList(), [day == f.first ? f.a : f.b]);
        final metric = CheckInListMetrics.fromDisplayList(
          displayList: rows, store: current,
        );
        expect(metric.occupiedSeats, 1);
        expect(metric.totalActive, 1);
        expect(counts(metric.outbound), day == f.first ? [1, 0, 0] : [0, 1, 0]);
        expect(counts(metric.inbound),
            day == f.first ? (reversed ? [0, 0, 1] : [0, 1, 0]) : [1, 0, 0]);
      }
      expect([
        current.checkInRecordFor(f.a, 'OUTBOUND')!.toJson(),
        current.checkInRecordFor(f.b, 'OUTBOUND')!.toJson(),
        current.checkInRecordFor(f.b, 'RETURN')!.toJson(),
      ], untouched);
      final passage = current.passageById(f.passage)!;
      expect(passage.passengerIds, [f.passenger]);
      expect(passage.paymentRecords.single.toJson(), original);
      final finance = current.financeSummary(f.event);
      expect([finance.expectedCents, finance.paidCents, finance.pendingCents],
          [24690, 24690, 0]);
    }

    verify(f.store, reversed: false);
    final restored = await reopen(f.store);
    verify(restored, reversed: false);
    expect(restored.revertCheckIn(f.a, 'RETURN').ok, isTrue);
    expect(restored.checkInRecordFor(f.a, 'RETURN'), isNull);
    verify(restored, reversed: true);
    final finalStore = await reopen(restored);
    expect(finalStore.checkInRecordFor(f.a, 'RETURN'), isNull);
    verify(finalStore, reversed: true);
  });

  test('R612 daily withdrawal history and active query survive hydration',
      () async {
    final f = fixture();
    final original = f.store.passageById(f.passage)!.paymentRecords.single.toJson();
    final withdrawal = f.store.markDesisted(allocationId: f.b);
    expect(withdrawal.ok, isTrue, reason: withdrawal.message);

    void verify(LocalAppStore current) {
      final day1 = current.allocationsForVehicleDay(f.vehicle, f.first);
      final day2 = current.allocationsForVehicleDay(f.vehicle, f.second);
      expect(day1.single.id, f.a);
      expect(day2.single.id, f.b);
      expect(day2.single.passengerId, f.passenger);
      expect(day2.single.status, AllocationStatus.desisted);
      final active1 = CheckInListQuery.baseForFilter(
        vehicleDayAllocs: day1, filter: CheckInListFilter.all,
      );
      final active2 = CheckInListQuery.baseForFilter(
        vehicleDayAllocs: day2, filter: CheckInListFilter.all,
      );
      final history2 = CheckInListQuery.baseForFilter(
        vehicleDayAllocs: day2, filter: CheckInListFilter.desisted,
      );
      expect(active1.map((a) => a.id).toList(), [f.a]);
      expect(active2, isEmpty);
      expect(history2.map((a) => a.id).toList(), [f.b]);
      expect(CheckInListQuery.baseForFilter(
        vehicleDayAllocs: day2, filter: CheckInListFilter.relocations,
      ), isEmpty);
      final metrics = CheckInListMetrics.fromDisplayList(
        displayList: history2, store: current,
      );
      expect([metrics.totalActive, metrics.occupiedSeats, metrics.inactiveDisplayed],
          [0, 0, 1]);
      final stats = current.vehicleDayStats(f.event);
      expect(stats.singleWhere((s) => s.dayId == f.first).occupied, 1);
      expect(stats.singleWhere((s) => s.dayId == f.second).occupied, 0);
      final passage = current.passageById(f.passage)!;
      expect(passage.paymentRecords.single.toJson(), original);
      final finance = current.financeSummary(f.event);
      expect([finance.expectedCents, finance.paidCents, finance.pendingCents],
          [24690, 24690, 0]);
    }

    verify(f.store);
    verify(await reopen(f.store));
  });
}
