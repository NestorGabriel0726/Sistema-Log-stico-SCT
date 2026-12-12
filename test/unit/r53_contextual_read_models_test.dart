import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/core/utils/allocation_seat_occupancy.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/operational_checkin_snapshot.dart';
import 'package:transport_logistics/features/event/check_in_metrics.dart';
import 'package:transport_logistics/features/event/vehicle_operational_query.dart';

void main() {
  final event = TransportEvent(
    id: 'event', theme: 'R53', kind: EventKind.circuitAssembly,
    lifecycle: EventLifecycle.open, startDate: DateTime(2027, 7, 10),
    endDate: DateTime(2027, 7, 10), dailyFareCents: 0, minimumPayingAge: 6,
  );
  Passenger passenger(String id, PassengerCategory category, {DateTime? birth}) =>
      Passenger(id: id, eventId: event.id, passageId: 'family', name: id,
        category: category, birthDate: birth, dayIds: const ['day'],
        responsiblePassengerId: category == PassengerCategory.colo ? 'adult' : null);
  Allocation allocation(String id, {AllocationStatus status = AllocationStatus.active}) =>
      Allocation(id: 'a-$id', passengerId: id, vehicleId: 'bus', dayId: 'day',
        position: 1, status: status);
  final passengers = [
    passenger('adult', PassengerCategory.adult),
    passenger('below', PassengerCategory.colo, birth: DateTime(2021, 7, 11)),
    passenger('equal', PassengerCategory.colo, birth: DateTime(2021, 7, 10)),
    passenger('above', PassengerCategory.colo, birth: DateTime(2020, 7, 9)),
    passenger('history', PassengerCategory.colo, birth: DateTime(2021, 7, 10)),
  ];
  final byId = {for (final p in passengers) p.id: p};
  final rows = [
    for (final p in passengers.take(4)) allocation(p.id),
    allocation('history', status: AllocationStatus.desisted),
  ];
  const vehicle = Vehicle(id: 'bus', eventId: 'event', name: 'Bus',
    physicalCapacity: 3, localCapacity: 3);
  void assertCount(SeatOccupancyCount count) {
    expect(count.peopleTransported, 4);
    expect(count.occupiedSeats, 3);
    expect(count.coloCount, 3);
    expect(count.availableSeats(3), 0);
    expect(count.hasUnresolvedPassenger, isFalse);
  }

  test('R53 contextual counter, query and operational snapshot agree', () {
    assertCount(countContextualSeatOccupancy(
      activeAllocations: rows, resolvePassenger: (id) => byId[id], event: event));
    assertCount(VehicleOperationalQuery(rows).contextualOccupancy(
      'bus', 'day', (id) => byId[id], event: event));
    final snapshot = OperationalCheckInSnapshot(eventId: event.id,
      vehicles: const [vehicle], passengers: passengers, allocations: rows, records: []);
    assertCount(snapshot.contextualOccupancy('bus', 'day', event: event));
    expect(snapshot.allocations, hasLength(5));
  });

  test('R53 contextual check-in separates category, seats and directions', () {
    final metrics = CheckInListMetrics.fromContextualData(displayList: rows,
      passengerById: (id) => byId[id], event: event,
      segmentStatus: (id, direction) => id == 'a-below' && direction == 'OUTBOUND'
        ? CheckInSegmentStatus.attended : CheckInSegmentStatus.pending);
    expect(metrics.peopleTransported, 4);
    expect(metrics.occupiedSeats, 3);
    expect(metrics.coloCount, 3);
    expect(metrics.inactiveDisplayed, 1);
    expect(metrics.outbound.attended, 1);
    expect(metrics.inbound.attended, 0);
    expect(metrics.outbound.total, 4);
    expect(metrics.inbound.total, 4);
  });

  test('R53 missing and foreign context never free a seat', () {
    for (final context in [null, TransportEvent(id: 'other', theme: 'Other', kind: EventKind.circuitAssembly, lifecycle: EventLifecycle.open, startDate: event.startDate, endDate: event.endDate, dailyFareCents: 0, minimumPayingAge: 6)]) {
      final count = countContextualSeatOccupancy(activeAllocations: rows,
        resolvePassenger: (id) => byId[id], event: context);
      expect(count.occupiedSeats, 4);
      expect(count.coloCount, 3);
      expect(count.hasUnresolvedPassenger, isTrue);
    }
    final count = countContextualSeatOccupancy(activeAllocations: [...rows, allocation('unknown')],
      resolvePassenger: (id) => byId[id], event: event);
    expect(count.peopleTransported, 5);
    expect(count.occupiedSeats, 4);
    expect(count.coloCount, 3);
    expect(count.hasUnresolvedPassenger, isTrue);
  });

  test('R53 exclude only selected identity, not its family', () {
    final count = countContextualSeatOccupancy(activeAllocations: rows,
      resolvePassenger: (id) => byId[id], event: event, excludePassengerIds: {'equal'});
    expect(count.peopleTransported, 3);
    expect(count.occupiedSeats, 2);
    expect(count.coloCount, 2);
  });
}
