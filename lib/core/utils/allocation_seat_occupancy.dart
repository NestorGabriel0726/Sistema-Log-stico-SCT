import '../../domain/models.dart';

/// Contagem de pessoas vs vagas para alocações ativas de um veículo/dia.
class SeatOccupancyCount {
  final int peopleTransported;
  final int occupiedSeats;
  final int coloCount;
  final bool hasUnresolvedPassenger;

  const SeatOccupancyCount({
    required this.peopleTransported,
    required this.occupiedSeats,
    required this.coloCount,
    this.hasUnresolvedPassenger = false,
  });

  int availableSeats(int capacity) {
    final free = capacity - occupiedSeats;
    return free < 0 ? 0 : free;
  }
}

/// Conta pessoas transportadas e vagas ocupadas a partir de alocações ativas.
///
/// Passageiros não resolvidos não são classificados como COLO: incrementam
/// [SeatOccupancyCount.hasUnresolvedPassenger] e contam como vaga ocupada
/// (conservador) para não subestimar a lotação.
SeatOccupancyCount countSeatOccupancy({
  required Iterable<Allocation> activeAllocations,
  required Passenger? Function(String passengerId) resolvePassenger,
  Set<String> excludePassengerIds = const {},
}) {
  return _countSeatOccupancy(
    activeAllocations: activeAllocations,
    resolvePassenger: resolvePassenger,
    excludePassengerIds: excludePassengerIds,
    occupiesSeat: (p) => PassengerDomain.occupiesSeat(p.category),
  );
}

/// R5.3 candidate: event identity and civil age determine the seat.
/// A missing/foreign context never frees a seat, independently of fare.
/// This API is staged until the SQL migration and all writers are promoted.
SeatOccupancyCount countContextualSeatOccupancy({
  required Iterable<Allocation> activeAllocations,
  required Passenger? Function(String passengerId) resolvePassenger,
  required TransportEvent? event,
  Set<String> excludePassengerIds = const {},
}) => _countSeatOccupancy(
  activeAllocations: activeAllocations,
  resolvePassenger: resolvePassenger,
  excludePassengerIds: excludePassengerIds,
  occupiesSeat: (p) => p.occupiesSeatForEvent(event),
  eventContextInvalid: (p) => event == null || event.id != p.eventId,
);

SeatOccupancyCount _countSeatOccupancy({
  required Iterable<Allocation> activeAllocations,
  required Passenger? Function(String passengerId) resolvePassenger,
  required Set<String> excludePassengerIds,
  required bool Function(Passenger) occupiesSeat,
  bool Function(Passenger)? eventContextInvalid,
}) {
  var people = 0;
  var seats = 0;
  var colos = 0;
  var unresolved = false;
  for (final a in activeAllocations) {
    if (!a.isActive) continue;
    if (excludePassengerIds.contains(a.passengerId)) continue;
    final p = resolvePassenger(a.passengerId);
    if (p == null) {
      unresolved = true;
      people += 1;
      seats += 1;
      continue;
    }
    people += 1;
    if (eventContextInvalid?.call(p) ?? false) unresolved = true;
    if (occupiesSeat(p)) seats += 1;
    // Colo is a category count, not the complement of occupied seats.
    if (p.category == PassengerCategory.colo) colos += 1;
  }
  return SeatOccupancyCount(
    peopleTransported: people,
    occupiedSeats: seats,
    coloCount: colos,
    hasUnresolvedPassenger: unresolved,
  );
}
