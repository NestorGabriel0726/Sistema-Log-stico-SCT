import '../../data/local_app_store.dart';
import '../../domain/models.dart';

/// Contagens mutuamente exclusivas de um trecho (ida ou volta).
class CheckInLegCounts {
  final int attended;
  final int absent;
  final int pending;

  const CheckInLegCounts({
    required this.attended,
    required this.absent,
    required this.pending,
  });

  int get total => attended + absent + pending;

  static const empty = CheckInLegCounts(attended: 0, absent: 0, pending: 0);
}

/// Métricas operacionais alinhadas à lista exibida no Check-in (Etapa C1 / E4).
///
/// Conta somente alocações **ativas** presentes em [displayList].
/// Registros históricos (desistência/realocação inativa) ficam em
/// [inactiveDisplayed] e não entram nos totais de embarque.
///
/// [totalActive] = pessoas transportadas na lista (inclui COLO).
/// [occupiedSeats] = somente quem [Passenger.occupiesSeatForEvent].
class CheckInListMetrics {
  final int totalActive;
  final int inactiveDisplayed;
  final int coloCount;
  final int occupiedSeats;
  final CheckInLegCounts outbound;
  final CheckInLegCounts inbound;

  const CheckInListMetrics({
    required this.totalActive,
    required this.inactiveDisplayed,
    required this.coloCount,
    required this.occupiedSeats,
    required this.outbound,
    required this.inbound,
  });

  bool get hasInactiveHistory => inactiveDisplayed > 0;

  int get peopleTransported => totalActive;

  /// Calcula a partir da lista já filtrada (busca/filtros), antes ou depois
  /// da ordenação — a ordem não altera quantidades.
  static CheckInListMetrics fromDisplayList({
    required List<Allocation> displayList,
    required LocalAppStore store,
  }) => _fromData(displayList:displayList, passengerById:store.passengerById,
      segmentStatus:store.checkInSegmentStatus,
      occupiesSeat: (p) => p == null || p.occupiesSeatForEvent(store.eventById(p.eventId)));

  /// Compatibilidade de chamada: contexto ausente é conservador, nunca isenta.
  static CheckInListMetrics fromData({
    required List<Allocation> displayList,
    required Passenger? Function(String) passengerById,
    required CheckInSegmentStatus Function(String,String) segmentStatus,
    TransportEvent? event,
  }) => fromContextualData(displayList: displayList, passengerById: passengerById,
      segmentStatus: segmentStatus, event: event);

  /// Nenhum contexto ou passageiro ausente libera vaga.
  static CheckInListMetrics fromContextualData({
    required List<Allocation> displayList,
    required Passenger? Function(String) passengerById,
    required CheckInSegmentStatus Function(String,String) segmentStatus,
    required TransportEvent? event,
  }) => _fromData(displayList: displayList, passengerById: passengerById,
      segmentStatus: segmentStatus,
      occupiesSeat: (p) => p?.occupiesSeatForEvent(event) ?? true);

  static CheckInListMetrics _fromData({
    required List<Allocation> displayList,
    required Passenger? Function(String) passengerById,
    required CheckInSegmentStatus Function(String,String) segmentStatus,
    required bool Function(Passenger?) occupiesSeat,
  }) {
    final active = <Allocation>[];
    var inactive = 0;
    for (final a in displayList) {
      if (a.isActive) {
        active.add(a);
      } else {
        inactive++;
      }
    }

    var outAttended = 0;
    var outAbsent = 0;
    var outPending = 0;
    var inAttended = 0;
    var inAbsent = 0;
    var inPending = 0;
    var colo = 0;
    var seats = 0;

    for (final a in active) {
      final p = passengerById(a.passengerId);
      if (p?.category == PassengerCategory.colo) colo++;
      if (occupiesSeat(p)) seats++;
      switch (segmentStatus(a.id, 'OUTBOUND')) {
        case CheckInSegmentStatus.attended:
          outAttended++;
        case CheckInSegmentStatus.absent:
          outAbsent++;
        case CheckInSegmentStatus.pending:
          outPending++;
      }
      switch (segmentStatus(a.id, 'RETURN')) {
        case CheckInSegmentStatus.attended:
          inAttended++;
        case CheckInSegmentStatus.absent:
          inAbsent++;
        case CheckInSegmentStatus.pending:
          inPending++;
      }
    }

    return CheckInListMetrics(
      totalActive: active.length,
      inactiveDisplayed: inactive,
      coloCount: colo,
      occupiedSeats: seats,
      outbound: CheckInLegCounts(
        attended: outAttended,
        absent: outAbsent,
        pending: outPending,
      ),
      inbound: CheckInLegCounts(
        attended: inAttended,
        absent: inAbsent,
        pending: inPending,
      ),
    );
  }
}
