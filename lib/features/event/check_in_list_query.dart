import '../../domain/models.dart';

/// Filtro principal da lista de check-in (Etapa C2).
enum CheckInListFilter {
  /// Alocações ativas do veículo/dia (padrão operacional).
  all,

  /// Somente [AllocationStatus.desisted].
  desisted,

  /// Somente origem encerrada por realocação ([AllocationStatus.relocated]).
  relocations,
}

/// Consulta pura da lista de Check-in: base + filtros de conteúdo + ordenação.
abstract class CheckInListQuery {
  /// Base do filtro principal sobre alocações do veículo/dia.
  static List<Allocation> baseForFilter({
    required List<Allocation> vehicleDayAllocs,
    required CheckInListFilter filter,
  }) {
    switch (filter) {
      case CheckInListFilter.all:
        return vehicleDayAllocs.where((a) => a.isActive).toList();
      case CheckInListFilter.desisted:
        return vehicleDayAllocs
            .where((a) => a.status == AllocationStatus.desisted)
            .toList();
      case CheckInListFilter.relocations:
        // Origem histórica apenas — não inclui substitutos (replacedPassengerId).
        return vehicleDayAllocs
            .where((a) => a.status == AllocationStatus.relocated)
            .toList();
    }
  }

  /// Destino ativo de uma realocação: existe origem `relocated` do mesmo
  /// passageiro/dia apontando para este veículo.
  static bool isRelocationDestination({
    required Allocation allocation,
    required Iterable<Allocation> sameDayAllocs,
  }) {
    if (!allocation.isActive) return false;
    if (allocation.replacedPassengerId != null) return false;
    for (final o in sameDayAllocs) {
      if (o.status != AllocationStatus.relocated) continue;
      if (o.passengerId != allocation.passengerId) continue;
      if (o.dayId != allocation.dayId) continue;
      if (o.relocatedToVehicleId == allocation.vehicleId) return true;
    }
    return false;
  }

  /// Substituição ativa (assumiu vaga de desistente), distinta de realocação.
  ///
  /// Evidências no modelo:
  /// - [Allocation.replacedPassengerId] (substituto criado no fluxo de desistência);
  /// - ou origem `desisted` com [Allocation.substitutePassengerId] apontando
  ///   para este passageiro (reserva já existente que assume a vaga).
  static bool isActiveSubstitute(
    Allocation allocation, {
    Iterable<Allocation> sameDayAllocs = const [],
  }) {
    if (!allocation.isActive) return false;
    if (allocation.replacedPassengerId != null) return true;
    for (final o in sameDayAllocs) {
      if (o.status != AllocationStatus.desisted) continue;
      if (o.substitutePassengerId == allocation.passengerId) return true;
    }
    return false;
  }

  /// Passageiro substituído, quando o vínculo existir no modelo.
  static String? replacedPassengerIdOf({
    required Allocation allocation,
    Iterable<Allocation> sameDayAllocs = const [],
  }) {
    if (allocation.replacedPassengerId != null) {
      return allocation.replacedPassengerId;
    }
    if (!allocation.isActive) return null;
    for (final o in sameDayAllocs) {
      if (o.status != AllocationStatus.desisted) continue;
      if (o.substitutePassengerId == allocation.passengerId) {
        return o.passengerId;
      }
    }
    return null;
  }

  static List<Allocation> applyContentFilters({
    required List<Allocation> base,
    required bool filterMinor,
    required bool filterStudent,
    required bool filterColo,
    required String? filterStopId,
    required String searchQuery,
    required Passenger? Function(String id) passengerById,
  }) {
    var list = List<Allocation>.from(base);

    if (filterStopId != null) {
      list = list.where((a) => a.stopId == filterStopId).toList();
    }

    // MENOR = somente categoria cadastrada (nunca idade calculada).
    if (filterMinor) {
      list = list.where((a) {
        final p = passengerById(a.passengerId);
        return p?.category == PassengerCategory.minor;
      }).toList();
    }

    if (filterStudent) {
      list = list.where((a) {
        final p = passengerById(a.passengerId);
        return p?.category == PassengerCategory.student;
      }).toList();
    }

    if (filterColo) {
      list = list.where((a) {
        final p = passengerById(a.passengerId);
        return p?.category == PassengerCategory.colo;
      }).toList();
    }

    final query = searchQuery.trim().toLowerCase();
    if (query.isNotEmpty) {
      list = list.where((a) {
        final p = passengerById(a.passengerId);
        return p != null && p.name.toLowerCase().contains(query);
      }).toList();
    }

    return list;
  }

  /// Ordenação A–Z por nome. Sem A–Z, preserva a ordem de [list] (posição).
  static List<Allocation> applySort({
    required List<Allocation> list,
    required bool sortAlpha,
    required Passenger? Function(String id) passengerById,
  }) {
    if (!sortAlpha) return list;
    final sorted = List<Allocation>.from(list);
    sorted.sort((a, b) {
      final nameA = passengerById(a.passengerId)?.name.toLowerCase() ?? '';
      final nameB = passengerById(b.passengerId)?.name.toLowerCase() ?? '';
      final byName = nameA.compareTo(nameB);
      if (byName != 0) return byName;
      return a.id.compareTo(b.id);
    });
    return sorted;
  }
}
