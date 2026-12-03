import '../../domain/models.dart';
import '../formatters.dart';
import 'domain_calculations.dart';

/// Cálculos financeiros puros de passageiros e passagens, independentes do
/// `LocalAppStore` para reutilização nos modos local e remoto.
abstract class PassageFinancialCalculator {
  static int expectedCentsForPassenger(
    Passenger passenger,
    TransportEvent event,
  ) {
    return DomainCalculations.calculatePassengerDueCents(
      selectedDaysCount: passenger.dayIds.length,
      dailyFareCents: event.dailyFareCents,
      isPayingPassenger: passenger.isPayingForEvent(event),
    );
  }

  /// Valor esperado contratado da passagem.
  ///
  /// Base: passageiros cadastrados na passagem × dias × tarifa, com isenção
  /// de Colo por idade na data inicial do evento. Desistência/realocação
  /// operacional não reduzem este valor.
  static int expectedCentsForPassage({
    required PassageGroup passage,
    required TransportEvent event,
    required Passenger? Function(String id) passengerById,
  }) {
    var total = 0;
    for (final id in passage.passengerIds) {
      final passenger = passengerById(id);
      if (passenger == null) continue;
      total += expectedCentsForPassenger(passenger, event);
    }
    return total;
  }

  static FinancialStatus financialStatus({
    required PassageGroup passage,
    required TransportEvent event,
    required Passenger? Function(String id) passengerById,
  }) {
    final expected = expectedCentsForPassage(
      passage: passage,
      event: event,
      passengerById: passengerById,
    );
    final code = DomainCalculations.calculateFinancialStatus(
      expectedCents: expected,
      paidCents: passage.paidCents,
    );
    return AppFormatters.fromCode(code);
  }
}
