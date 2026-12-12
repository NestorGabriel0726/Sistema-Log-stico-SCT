import '../../domain/models.dart';
import '../../core/utils/allocation_seat_occupancy.dart';

/// Same occupancy contract as the Dashboard; unresolved active passengers
/// count conservatively as a seat, never as a free place.
class VehicleOperationalQuery {
  VehicleOperationalQuery(Iterable<Allocation> allocations) {
    for (final a in allocations) {
      (_rows[(a.vehicleId, a.dayId)] ??= []).add(a);
    }
  }

  final _rows = <(String, String), List<Allocation>>{};

  List<Allocation> rows(String vehicleId, String dayId) =>
      [...(_rows[(vehicleId, dayId)] ?? const <Allocation>[])]
        ..sort((a, b) {
          final position = a.position.compareTo(b.position);
          return position != 0 ? position : a.id.compareTo(b.id);
        });

  SeatOccupancyCount occupancy(String vehicleId, String dayId,
      Passenger? Function(String) passengerById) =>
      countSeatOccupancy(
        activeAllocations: _rows[(vehicleId, dayId)] ?? const <Allocation>[],
        resolvePassenger: passengerById,
      );

  /// Staged R5.3 read model, with no implicit legacy fallback.
  SeatOccupancyCount contextualOccupancy(String vehicleId, String dayId,
      Passenger? Function(String) passengerById, {required TransportEvent? event}) =>
      countContextualSeatOccupancy(
        activeAllocations: _rows[(vehicleId, dayId)] ?? const <Allocation>[],
        resolvePassenger: passengerById,
        event: event,
      );
}
