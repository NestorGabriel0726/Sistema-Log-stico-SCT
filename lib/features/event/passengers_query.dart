import '../../domain/models.dart';

/// Filtros da tela Passageiros (mesmos critérios da UI atual).
///
/// [alpha] apenas ordena A–Z; a contagem é idêntica a [all].
enum PassengersStatusFilter {
  all,
  alpha,
  unpaid,
  missingDoc,
  minor,
  student,
  colo,
}

/// Contagens por filtro — categorias podem se sobrepor (ex.: menor + pend. doc).
class PassengersFilterCounts {
  final int all;
  final int alpha;
  final int unpaid;
  final int missingDoc;
  final int minor;
  final int student;
  final int colo;

  const PassengersFilterCounts({
    required this.all,
    required this.alpha,
    required this.unpaid,
    required this.missingDoc,
    required this.minor,
    required this.student,
    required this.colo,
  });

  int forFilter(PassengersStatusFilter filter) => switch (filter) {
    PassengersStatusFilter.all => all,
    PassengersStatusFilter.alpha => alpha,
    PassengersStatusFilter.unpaid => unpaid,
    PassengersStatusFilter.missingDoc => missingDoc,
    PassengersStatusFilter.minor => minor,
    PassengersStatusFilter.student => student,
    PassengersStatusFilter.colo => colo,
  };
}

/// Consultas puras da tela Passageiros (Etapa D).
abstract class PassengersQuery {
  /// Deduplica por [Passenger.id] (canônico do SCT).
  /// Não unifica por nome: IDs distintos = pessoas distintas.
  static List<Passenger> uniqueById(Iterable<Passenger> passengers) {
    final seen = <String>{};
    final out = <Passenger>[];
    for (final p in passengers) {
      if (seen.add(p.id)) out.add(p);
    }
    return out;
  }

  /// Preserve the existing vehicle-scoped historical passenger list.
  /// An inactive allocation is still a historical link, not an active seat.
  static List<Passenger> forVehicleScope({
    required Iterable<Passenger> passengers,
    required Iterable<Allocation> allocations,
    required Set<String> authorizedVehicleIds,
  }) {
    final ids = allocations.where((a) => authorizedVehicleIds.contains(a.vehicleId))
        .map((a) => a.passengerId).toSet();
    return passengers.where((p) => ids.contains(p.id)).toList();
  }

  static bool matchesSearch(Passenger passenger, String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return passenger.name.toLowerCase().contains(q);
  }

  static bool matchesUnpaid({
    required Passenger passenger,
    required FinancialStatus? Function(String passageId)
    financialStatusOfPassage,
  }) {
    final st = financialStatusOfPassage(passenger.passageId);
    if (st == null) return false;
    return st == FinancialStatus.unpaid || st == FinancialStatus.partial;
  }

  static bool matchesMissingDoc(Passenger passenger) =>
      passenger.missingDocument;

  static bool matchesMinor(Passenger passenger) =>
      passenger.category == PassengerCategory.minor;

  static bool matchesStudent(Passenger passenger) =>
      passenger.category == PassengerCategory.student;

  static bool matchesColo(Passenger passenger) =>
      passenger.category == PassengerCategory.colo;

  static bool matchesFilter({
    required PassengersStatusFilter filter,
    required Passenger passenger,
    required TransportEvent event,
    required FinancialStatus? Function(String passageId)
    financialStatusOfPassage,
  }) {
    return switch (filter) {
      PassengersStatusFilter.all || PassengersStatusFilter.alpha => true,
      PassengersStatusFilter.unpaid => matchesUnpaid(
        passenger: passenger,
        financialStatusOfPassage: financialStatusOfPassage,
      ),
      PassengersStatusFilter.missingDoc => matchesMissingDoc(passenger),
      PassengersStatusFilter.minor => matchesMinor(passenger),
      PassengersStatusFilter.student => matchesStudent(passenger),
      PassengersStatusFilter.colo => matchesColo(passenger),
    };
  }

  /// Conta sobre a base já restrita ao evento (+ papel) e à pesquisa.
  /// Categorias podem se sobrepor; [alpha] == [all].
  static PassengersFilterCounts countByFilter({
    required Iterable<Passenger> passengers,
    required TransportEvent event,
    required FinancialStatus? Function(String passageId)
    financialStatusOfPassage,
  }) {
    final unique = uniqueById(passengers);
    var unpaid = 0;
    var missingDoc = 0;
    var minor = 0;
    var student = 0;
    var colo = 0;
    for (final p in unique) {
      if (matchesUnpaid(
        passenger: p,
        financialStatusOfPassage: financialStatusOfPassage,
      )) {
        unpaid++;
      }
      if (matchesMissingDoc(p)) missingDoc++;
      if (matchesMinor(p)) minor++;
      if (matchesStudent(p)) student++;
      if (matchesColo(p)) colo++;
    }
    return PassengersFilterCounts(
      all: unique.length,
      alpha: unique.length,
      unpaid: unpaid,
      missingDoc: missingDoc,
      minor: minor,
      student: student,
      colo: colo,
    );
  }

  static List<Passenger> applyFilter({
    required Iterable<Passenger> passengers,
    required PassengersStatusFilter filter,
    required TransportEvent event,
    required FinancialStatus? Function(String passageId)
    financialStatusOfPassage,
  }) {
    final unique = uniqueById(passengers);
    if (filter == PassengersStatusFilter.all) return unique;
    if (filter == PassengersStatusFilter.alpha) {
      return [...unique]..sort((a, b) => a.name.compareTo(b.name));
    }
    return unique
        .where(
          (p) => matchesFilter(
            filter: filter,
            passenger: p,
            event: event,
            financialStatusOfPassage: financialStatusOfPassage,
          ),
        )
        .toList();
  }
}
