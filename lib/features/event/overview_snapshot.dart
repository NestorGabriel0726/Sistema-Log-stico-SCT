import '../../domain/models.dart';
import '../../data/repositories/financial_realtime_dependencies.dart';
import '../../core/utils/passage_financial_calculator.dart';
import 'vehicle_operational_query.dart';

/// Read-only projection of the local Dashboard rules over authenticated data.
/// Null passages means no financial permission, not zero receipts.
class OverviewSnapshot {
  const OverviewSnapshot({required this.finance, required this.byMethod,
    required this.perDay, required this.stats});
  final FinanceSummary finance;
  final FinanceSummaryByMethod byMethod;
  final List<DayCount> perDay;
  final List<VehicleDayStats> stats;

  factory OverviewSnapshot.fromData({
    required TransportEvent event,
    required List<EventDay> days,
    required List<Passenger> passengers,
    required List<Vehicle> vehicles,
    required List<Allocation> allocations,
    required List<PassageGroup>? passages,
    List<RemotePassageTotals>? serverTotals,
    // Candidate only: remove the legacy switch at atomic M79 promotion.
    bool contextualSeatOccupancy = false,
  }) {
    final pax = {for (final p in passengers) p.id: p};
    final dayIds = days.map((d) => d.id).toSet();
    final vehicleIds = vehicles.map((v) => v.id).toSet();
    if (pax.length != passengers.length || dayIds.length != days.length ||
        vehicleIds.length != vehicles.length ||
        days.any((d) => d.eventId != event.id) ||
        vehicles.any((v) => v.eventId != event.id) ||
        passengers.any((p) => p.eventId != event.id || p.dayIds.any((id) => !dayIds.contains(id))) ||
        allocations.any((a) => a.isActive && (!pax.containsKey(a.passengerId) ||
          !dayIds.contains(a.dayId) || !vehicleIds.contains(a.vehicleId)))) {
      throw const FormatException('Dados operacionais incompletos.');
    }
    var expected = 0, paid = 0, pix = 0, cash = 0, unknown = 0;
    if (passages != null) {
      final linked = <String>{};
      final paymentIds = <String>{};
      final totalsByPassage = {for (final t in serverTotals ?? <RemotePassageTotals>[]) t.passageId: t};
      if (serverTotals != null && (totalsByPassage.length != serverTotals.length ||
          totalsByPassage.length != passages.length)) {
        throw const FormatException('Resumo financeiro incompleto.');
      }
      for (final g in passages) {
        if (g.eventId != event.id || g.passengerIds.any((id) => !pax.containsKey(id) || !linked.add(id))) {
          throw const FormatException('Vínculos financeiros incompletos.');
        }
        if (serverTotals != null) {
          final total = totalsByPassage[g.id];
          final expectedForPassage = g.passengerIds.fold<int>(0, (sum, id) =>
              sum + PassageFinancialCalculator.expectedCentsForPassenger(pax[id]!, event));
          if (total == null || total.expectedCents != expectedForPassage ||
              total.paidCents != g.paidCents ||
              g.paymentRecords.any((r) => r.id == null || !paymentIds.add(r.id!))) {
            throw const FormatException('Dados financeiros aguardando sincronização.');
          }
        }
        paid += g.paidCents;
        if (g.paymentRecords.isEmpty) {
          unknown += g.paidCents;
        } else {
          if (g.paymentRecords.fold<int>(0, (s,r)=>s+r.amountCents) != g.paidCents) {
            throw const FormatException('Total financeiro divergente.');
          }
          for (final r in g.paymentRecords) {
            if (r.method == PaymentMethod.pix) {pix += r.amountCents;} else {cash += r.amountCents;}
          }
        }
      }
      if (linked.length != pax.length) throw const FormatException('Passagens incompletas.');
      expected = passengers.fold<int>(0, (sum,p) => sum + PassageFinancialCalculator.expectedCentsForPassenger(p,event));
    }
    final operationalQuery = VehicleOperationalQuery(allocations);
    final stats = <VehicleDayStats>[];
    for (final v in vehicles) {
      for (final d in days) {
        final count = contextualSeatOccupancy
            ? operationalQuery.contextualOccupancy(v.id, d.id, (id) => pax[id], event: event)
            : operationalQuery.occupancy(v.id, d.id, (id) => pax[id]);
        stats.add(VehicleDayStats(vehicleId:v.id,vehicleName:v.name,dayId:d.id,dayLabel:d.label,
          occupied:count.occupiedSeats,capacity:v.localCapacity,peopleTransported:count.peopleTransported,
          coloCount:count.coloCount));
      }
    }
    return OverviewSnapshot(
      finance:FinanceSummary(expectedCents:expected,paidCents:paid),
      byMethod:FinanceSummaryByMethod(pixCents:pix,cashCents:cash,unknownCents:unknown),
      perDay:days.map((d)=>DayCount(dayId:d.id,label:d.label,
        passengers:passengers.where((p)=>p.dayIds.contains(d.id)).length)).toList(),
      stats:stats,
    );
  }
}
