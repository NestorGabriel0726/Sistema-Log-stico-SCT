import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/operational_checkin_snapshot.dart';

final event = TransportEvent(id: 'event', theme: 'R53', kind: EventKind.circuitAssembly,
  lifecycle: EventLifecycle.open, startDate: DateTime(2027, 7, 10), endDate: DateTime(2027, 7, 10),
  dailyFareCents: 0, minimumPayingAge: 6);
const bus = Vehicle(id: 'bus', eventId: 'event', name: 'Bus',
  physicalCapacity: 1300, localCapacity: 1300);
Passenger passenger(int n, {PassengerCategory category = PassengerCategory.adult}) =>
    Passenger(id: 'p$n', eventId: 'event', passageId: 'g$n', name: 'P$n',
      dayIds: const ['day'], category: category,
      birthDate: category == PassengerCategory.colo ? DateTime(2021, 7, 11) : null);
Allocation allocation(int n, {AllocationStatus status = AllocationStatus.active}) =>
    Allocation(id: 'a$n', passengerId: 'p$n', vehicleId: 'bus',
      dayId: 'day', position: n + 1, status: status);
CheckInRecord record(int n, String direction, CheckInOutcome outcome) =>
    CheckInRecord(allocationId: 'a$n', direction: direction,
      at: DateTime.utc(2026), outcome: outcome);

void main() {
  test('R4.3E indexes >1000 passengers and preserves history and directions', () {
    final snapshot = OperationalCheckInSnapshot(eventId: 'event', vehicles: [bus],
      passengers: List.generate(1206, passenger),
      allocations: [...List.generate(1205, allocation),
        allocation(1205, status: AllocationStatus.desisted)],
      records: [
        for (var i = 0; i < 1205; i++) ...[
          record(i, 'OUTBOUND', CheckInOutcome.attended),
          record(i, 'RETURN', CheckInOutcome.absent),
        ],
      ]);
    expect(snapshot.passengers, hasLength(1206));
    expect(snapshot.allocationsForVehicleDay('bus', 'day'), hasLength(1206));
    expect(snapshot.allocations.last.isActive, isFalse);
    expect(snapshot.occupancy('bus', 'day').occupiedSeats, 1205);
    expect(snapshot.segmentStatus('a1204', 'OUTBOUND'), CheckInSegmentStatus.attended);
    expect(snapshot.segmentStatus('a1204', 'RETURN'), CheckInSegmentStatus.absent);
    expect(snapshot.segmentStatus('a1205', 'RETURN'), CheckInSegmentStatus.pending);
  });

  test('R4.3E occupation preserves Colo and excludes inactive histories', () {
    final snapshot = OperationalCheckInSnapshot(eventId: 'event', event: event, vehicles: [bus],
      passengers: [passenger(0), passenger(1, category: PassengerCategory.colo), passenger(2)],
      allocations: [allocation(0), allocation(1), allocation(2, status: AllocationStatus.relocated)],
      records: []);
    final occupancy = snapshot.occupancy('bus', 'day');
    expect(occupancy.peopleTransported, 2);
    expect(occupancy.occupiedSeats, 1);
    expect(occupancy.coloCount, 1);
    expect(snapshot.allocations, hasLength(3));
  });

  test('R4.3E rejects duplicate records and foreign passenger projections', () {
    final check = record(0, 'OUTBOUND', CheckInOutcome.attended);
    expect(() => OperationalCheckInSnapshot(eventId: 'event', vehicles: [bus],
      passengers: [passenger(0)], allocations: [allocation(0)],
      records: [check, check]), throwsFormatException);
    expect(() => OperationalCheckInSnapshot(eventId: 'foreign', vehicles: [],
      passengers: [passenger(0)], allocations: [], records: []), throwsFormatException);
    expect(() => OperationalCheckInSnapshot(eventId: 'event', vehicles: [bus],
      passengers: [passenger(0)], allocations: [allocation(0), allocation(0)],
      records: []), throwsFormatException);
  });

  test('R4.3E suppresses combined values on loading and revoked source', () {
    AsyncValue<OperationalCheckInSnapshot> combine(AsyncValue<List<CheckInRecord>> records) =>
        combineOperationalCheckIn(eventId: 'event',
          vehicles: const AsyncData([bus]), passengers: AsyncData([passenger(0)]),
          allocations: AsyncData([allocation(0)]), records: records);
    final ready = AsyncData([record(0, 'OUTBOUND', CheckInOutcome.attended)]);
    expect(combine(ready).hasValue, isTrue);
    final loading = const AsyncLoading<List<CheckInRecord>>().copyWithPrevious(ready);
    expect(combine(loading).valueOrNull, isNull);
    final denied = AsyncError<List<CheckInRecord>>(StateError('revoked'), StackTrace.current)
        .copyWithPrevious(ready);
    expect(combine(denied).hasError, isTrue);
    expect(combine(denied).valueOrNull, isNull);
  });
}
