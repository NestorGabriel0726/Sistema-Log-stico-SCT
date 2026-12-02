import 'package:flutter/foundation.dart';

import '../../domain/models.dart';
import '../formatters.dart';

/// Motivo do bloqueio financeiro de alocação (Etapa G).
enum AllocationFinancialBlockReason {
  /// Há saldo devido calculável (esperado − destinções explícitas).
  pendingDue,

  /// Há pagamentos ambíguos e a quitação individual/dia não é segura.
  ambiguousPayments,
}

/// Resultado da avaliação financeira passageiro/dia para alocação.
@immutable
class AllocationFinancialEvaluation {
  final String passengerId;
  final String passengerName;
  final String dayId;
  final String dayLabel;
  final int expectedCents;
  final int allocatedCents;
  final int pendingCents;
  final bool isPayingPassenger;
  final bool hasAmbiguousPayments;
  final bool canAllocate;
  final AllocationFinancialBlockReason? blockReason;
  final String? blockMessage;

  const AllocationFinancialEvaluation({
    required this.passengerId,
    required this.passengerName,
    required this.dayId,
    required this.dayLabel,
    required this.expectedCents,
    required this.allocatedCents,
    required this.pendingCents,
    required this.isPayingPassenger,
    required this.hasAmbiguousPayments,
    required this.canAllocate,
    this.blockReason,
    this.blockMessage,
  });
}

/// Avaliação financeira pura para liberar/bloquear alocação (Etapa G).
abstract class AllocationFinancialGate {
  /// Esperado para um passageiro em um dia: 0 se não pagante, senão a diária.
  static int expectedCentsForPassengerDay({
    required bool isPayingPassenger,
    required int dailyFareCents,
  }) {
    if (!isPayingPassenger) return 0;
    if (dailyFareCents <= 0) return 0;
    return dailyFareCents;
  }

  /// Soma apenas [PaymentAllocation] explícitas do passageiro/dia.
  static int allocatedCentsForPassengerDay({
    required Iterable<PaymentRecord> paymentRecords,
    required String passengerId,
    required String dayId,
  }) {
    final map = PaymentAllocationTotals.byPassengerDay(paymentRecords);
    return map[PaymentAllocationTotals.key(passengerId, dayId)] ?? 0;
  }

  /// Pagamentos cuja destinação individual/dia não é confiável.
  ///
  /// - passagem sem records e `paidCents > 0`
  /// - record com `allocations == null` e valor > 0
  /// - record com `allocations == []` e valor > 0
  /// - record com `unallocatedCents > 0`
  static bool hasAmbiguousPayments(PassageGroup passage) {
    if (passage.paymentRecords.isEmpty) {
      return passage.paidCents > 0;
    }
    for (final r in passage.paymentRecords) {
      if (r.amountCents <= 0) continue;
      final allocs = r.allocations;
      if (allocs == null || allocs.isEmpty) return true;
      if (r.unallocatedCents > 0) return true;
    }
    return false;
  }

  static String pendingMessage({
    required String passengerName,
    required String dayLabel,
    required int pendingCents,
  }) {
    return 'Não foi possível alocar $passengerName no $dayLabel. '
        'Ainda existem ${AppFormatters.cents(pendingCents)} pendentes '
        'para esse dia.';
  }

  static String ambiguousMessage({
    required String passengerName,
    required String dayLabel,
  }) {
    return 'Não foi possível alocar $passengerName no $dayLabel. '
        'Não foi possível confirmar a quitação deste passageiro para este dia. '
        'Existem pagamentos históricos sem destinação identificada.';
  }

  /// Avalia se [passenger] pode ser alocado no [dayId].
  static AllocationFinancialEvaluation evaluate({
    required Passenger passenger,
    required String dayId,
    required String dayLabel,
    required TransportEvent event,
    required PassageGroup? passage,
  }) {
    final paying = passenger.isPayingForEvent(event);
    final expected = expectedCentsForPassengerDay(
      isPayingPassenger: paying,
      dailyFareCents: event.dailyFareCents,
    );
    final records = passage?.paymentRecords ?? const <PaymentRecord>[];
    final allocated = allocatedCentsForPassengerDay(
      paymentRecords: records,
      passengerId: passenger.id,
      dayId: dayId,
    );
    final pending = (expected - allocated).clamp(0, expected);
    final ambiguous =
        passage != null && hasAmbiguousPayments(passage) && pending > 0;

    if (pending <= 0) {
      return AllocationFinancialEvaluation(
        passengerId: passenger.id,
        passengerName: passenger.name,
        dayId: dayId,
        dayLabel: dayLabel,
        expectedCents: expected,
        allocatedCents: allocated,
        pendingCents: 0,
        isPayingPassenger: paying,
        hasAmbiguousPayments: passage != null && hasAmbiguousPayments(passage),
        canAllocate: true,
      );
    }

    if (ambiguous) {
      return AllocationFinancialEvaluation(
        passengerId: passenger.id,
        passengerName: passenger.name,
        dayId: dayId,
        dayLabel: dayLabel,
        expectedCents: expected,
        allocatedCents: allocated,
        pendingCents: pending,
        isPayingPassenger: paying,
        hasAmbiguousPayments: true,
        canAllocate: false,
        blockReason: AllocationFinancialBlockReason.ambiguousPayments,
        blockMessage: ambiguousMessage(
          passengerName: passenger.name,
          dayLabel: dayLabel,
        ),
      );
    }

    return AllocationFinancialEvaluation(
      passengerId: passenger.id,
      passengerName: passenger.name,
      dayId: dayId,
      dayLabel: dayLabel,
      expectedCents: expected,
      allocatedCents: allocated,
      pendingCents: pending,
      isPayingPassenger: paying,
      hasAmbiguousPayments: false,
      canAllocate: false,
      blockReason: AllocationFinancialBlockReason.pendingDue,
      blockMessage: pendingMessage(
        passengerName: passenger.name,
        dayLabel: dayLabel,
        pendingCents: pending,
      ),
    );
  }

  /// Avaliação antecipada para substituto ainda não persistido.
  static AllocationFinancialEvaluation evaluateDraft({
    required String passengerName,
    required PassengerCategory category,
    required DateTime? birthDate,
    required String dayId,
    required String dayLabel,
    required TransportEvent event,
    required PassageGroup? passage,
    String passengerId = '',
  }) {
    final synthetic = Passenger(
      id: passengerId.isEmpty ? '_draft_' : passengerId,
      eventId: event.id,
      passageId: passage?.id ?? '',
      name: passengerName,
      category: category,
      birthDate: birthDate,
      dayIds: [dayId],
    );
    return evaluate(
      passenger: synthetic,
      dayId: dayId,
      dayLabel: dayLabel,
      event: event,
      passage: passage,
    );
  }
}
