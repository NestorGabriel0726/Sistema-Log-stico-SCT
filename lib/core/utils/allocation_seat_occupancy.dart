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
    if (PassengerDomain.occupiesSeat(p.category)) {
      seats += 1;
    } else if (p.category == PassengerCategory.colo) {
      colos += 1;
    }
  }
  return SeatOccupancyCount(
    peopleTransported: people,
    occupiedSeats: seats,
    coloCount: colos,
    hasUnresolvedPassenger: unresolved,
  );
}
