import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/passengers_query.dart';
import 'package:transport_logistics/features/event/vehicle_operational_query.dart';

final event = TransportEvent(id: 'event', theme: 'R53', kind: EventKind.circuitAssembly,
  lifecycle: EventLifecycle.open, startDate: DateTime(2027, 7, 10),
  endDate: DateTime(2027, 7, 10), dailyFareCents: 0, minimumPayingAge: 6);

Passenger pax(int n, {PassengerCategory category = PassengerCategory.adult}) =>
    Passenger(id: 'p$n', eventId: 'event', passageId: 'g$n',
      name: 'P$n', category: category, dayIds: const ['day'],
      birthDate: category == PassengerCategory.colo ? DateTime(2021, 7, 11) : null);
Allocation row(int n, {String vehicle = 'bus', AllocationStatus status = AllocationStatus.active}) =>
    Allocation(id: 'a$n', passengerId: 'p$n', vehicleId: vehicle,
      dayId: 'day', position: n+1, status: status);

void main() {
  test('R4.3E position ties use canonical id order including inactive history', () {
    final input = [
      row(2, status: AllocationStatus.desisted).copyWith(position: 1),
      row(0).copyWith(position: 1),
      row(1, status: AllocationStatus.relocated).copyWith(position: 1),
      row(3).copyWith(position: 2),
    ];
    final query = VehicleOperationalQuery(input);
    expect(query.rows('bus','day').map((a)=>a.id).toList(),
        ['a0','a1','a2','a3']);
    expect(query.rows('bus','day').where((a)=>!a.isActive),hasLength(2));
    expect(VehicleOperationalQuery(input.reversed).rows('bus','day')
        .map((a)=>a.id).toList(), ['a0','a1','a2','a3']);
  });

  test('R4.3E vehicle and Dashboard occupancy retain full paginated history', () {
    final passengers = {for (var i=0; i<1205; i++) 'p$i': pax(i)};
    passengers['p1204'] = pax(1204, category: PassengerCategory.colo);
    final query = VehicleOperationalQuery([
      ...List.generate(1205, row),
      row(1205, status: AllocationStatus.desisted),
      row(1206, vehicle: 'other'),
    ]);
    expect(query.rows('bus','day'), hasLength(1206));
    expect(query.rows('bus','day').last.isActive, isFalse);
    final count = query.contextualOccupancy('bus','day',(id)=>passengers[id], event: event);
    expect(count.peopleTransported,1205);
    expect(count.occupiedSeats,1204);
    expect(count.coloCount,1);
    expect(query.contextualOccupancy('other','day',(id)=>passengers[id], event: event).occupiedSeats,1);
    expect(query.contextualOccupancy('other','day',(id)=>passengers[id], event: event).hasUnresolvedPassenger,isTrue);
  });
  test('R4.3E passenger vehicle scope retains history without foreign vehicles', () {
    final passengers = List.generate(1207, pax);
    final allocations = [...List.generate(1205,row),
      row(1205,status:AllocationStatus.desisted),row(1206,vehicle:'other')];
    final scoped = PassengersQuery.forVehicleScope(passengers:passengers,
      allocations:allocations,authorizedVehicleIds:{'bus'});
    expect(scoped,hasLength(1206));
    expect(scoped.last.id,'p1205');
    expect(scoped.any((p)=>p.id=='p1206'),isFalse);
    expect(PassengersQuery.forVehicleScope(passengers:passengers,
      allocations:allocations,authorizedVehicleIds:{}),isEmpty);
  });
}
