import 'package:flutter/foundation.dart';

import '../../domain/models.dart';
import '../formatters.dart';
import 'allocation_financial_gate.dart';

/// Modo de destinação do valor recebido agora.
enum PaymentDestinationMode {
  /// Sem valor recebido nesta operação.
  none,

  /// Valor quita exatamente todos os saldos individuais calculáveis.
  autoComplete,

  /// Valor cobre todos os saldos e deixa excedente sem indicação.
  autoCoverPending,

  /// Já não há saldo individual; todo o valor fica sem indicação.
  excessOnly,

  /// Precisa de indicação explícita (parcial ou histórico ambíguo).
  requireExplicit,
}

/// Célula passageiro/dia com saldo pendente calculável.
@immutable
class PaymentPendingCell {
  /// `passengerId` estável ou `draft:<index>` na criação.
  final String passengerRef;
  final String dayId;
  final int pendingCents;

  const PaymentPendingCell({
    required this.passengerRef,
    required this.dayId,
    required this.pendingCents,
  });
}

/// Plano de destinação para a operação atual (somente leitura / UI).
@immutable
class PaymentDestinationPlan {
  final PaymentDestinationMode mode;
  final int receivedNowCents;
  final int totalPendingCents;
  final int destinedCents;
  final int unindicatedCents;
  final bool hasAmbiguousHistory;
  final List<PaymentPendingCell> autoCells;

  const PaymentDestinationPlan({
    required this.mode,
    required this.receivedNowCents,
    required this.totalPendingCents,
    required this.destinedCents,
    required this.unindicatedCents,
    required this.hasAmbiguousHistory,
    required this.autoCells,
  });

  bool get usesAutomaticDestination =>
      mode == PaymentDestinationMode.autoComplete ||
      mode == PaymentDestinationMode.autoCoverPending;

  bool get requiresExplicitSelection =>
      mode == PaymentDestinationMode.requireExplicit;

  bool get showsBeneficiaryEditor => requiresExplicitSelection;

  String? get primaryMessage {
    switch (mode) {
      case PaymentDestinationMode.none:
        return null;
      case PaymentDestinationMode.autoComplete:
      case PaymentDestinationMode.autoCoverPending:
        return 'Todos os passageiros estão incluídos neste pagamento.';
      case PaymentDestinationMode.excessOnly:
        return 'Parte do valor recebido ainda está sem indicação de passageiro.';
      case PaymentDestinationMode.requireExplicit:
        return hasAmbiguousHistory
            ? 'Existem pagamentos anteriores sem passageiros identificados.'
            : 'Escolha para quais passageiros este valor será utilizado.';
    }
  }

  String? get excessDetailMessage {
    if (unindicatedCents <= 0) return null;
    if (mode == PaymentDestinationMode.autoCoverPending ||
        mode == PaymentDestinationMode.excessOnly) {
      return 'Parte do valor recebido ainda está sem indicação de passageiro '
          '(${AppFormatters.cents(unindicatedCents)}).';
    }
    return null;
  }

  /// Specs prontas para [LocalAppStore] / repositório.
  List<PaymentAllocationSpec> toAllocationSpecs() {
    return autoCells.map((c) {
      final draft = c.passengerRef.startsWith('draft:')
          ? int.tryParse(c.passengerRef.substring('draft:'.length))
          : null;
      return PaymentAllocationSpec(
        passengerDraftIndex: draft,
        passengerId: draft == null ? c.passengerRef : null,
        dayId: c.dayId,
        amountCents: c.pendingCents,
      );
    }).toList();
  }
}

/// Planeja a destinação do valor recebido agora sem inventar beneficiários.
///
/// [pendingByKey] usa chaves `passengerRef|dayId` com o saldo ainda devido
/// por combinação, calculado apenas a partir de destinações explícitas.
abstract class PaymentDestinationPlanner {
  /// Monta o mapa de pendências a partir de candidatos e valores sugeridos.
  static Map<String, int> pendingByPassengerDay({
    required Iterable<
      ({String ref, List<String> dayIds, bool isPayingPassenger})
    >
    candidates,
    required int dailyFareCents,
    required Map<String, int> alreadyAllocatedByKey,
  }) {
    final map = <String, int>{};
    for (final c in candidates) {
      for (final dayId in c.dayIds) {
        final key = PaymentAllocationTotals.key(c.ref, dayId);
        final allocated = alreadyAllocatedByKey[key] ?? 0;
        final due = c.isPayingPassenger ? dailyFareCents : 0;
        final pending = (due - allocated).clamp(0, due);
        map[key] = pending;
      }
    }
    return map;
  }

  static bool isAmbiguousPassage(PassageGroup? passage) {
    if (passage == null) return false;
    return AllocationFinancialGate.hasAmbiguousPayments(passage);
  }

  static PaymentDestinationPlan plan({
    required int receivedNowCents,
    required Map<String, int> pendingByKey,
    required bool hasAmbiguousHistory,
  }) {
    final received = receivedNowCents < 0 ? 0 : receivedNowCents;
    final pendingCells = <PaymentPendingCell>[];
    var totalPending = 0;
    for (final entry in pendingByKey.entries) {
      final pending = entry.value;
      if (pending <= 0) continue;
      final parts = entry.key.split('|');
      if (parts.length < 2) continue;
      final dayId = parts.last;
      final passengerRef = parts.sublist(0, parts.length - 1).join('|');
      pendingCells.add(
        PaymentPendingCell(
          passengerRef: passengerRef,
          dayId: dayId,
          pendingCents: pending,
        ),
      );
      totalPending += pending;
    }

    if (received <= 0) {
      return PaymentDestinationPlan(
        mode: PaymentDestinationMode.none,
        receivedNowCents: 0,
        totalPendingCents: totalPending,
        destinedCents: 0,
        unindicatedCents: 0,
        hasAmbiguousHistory: hasAmbiguousHistory,
        autoCells: const [],
      );
    }

    // Histórico ambíguo: nunca automatizar.
    if (hasAmbiguousHistory) {
      return PaymentDestinationPlan(
        mode: PaymentDestinationMode.requireExplicit,
        receivedNowCents: received,
        totalPendingCents: totalPending,
        destinedCents: 0,
        unindicatedCents: received,
        hasAmbiguousHistory: true,
        autoCells: const [],
      );
    }

    if (totalPending <= 0) {
      return PaymentDestinationPlan(
        mode: PaymentDestinationMode.excessOnly,
        receivedNowCents: received,
        totalPendingCents: 0,
        destinedCents: 0,
        unindicatedCents: received,
        hasAmbiguousHistory: false,
        autoCells: const [],
      );
    }

    if (received == totalPending) {
      return PaymentDestinationPlan(
        mode: PaymentDestinationMode.autoComplete,
        receivedNowCents: received,
        totalPendingCents: totalPending,
        destinedCents: totalPending,
        unindicatedCents: 0,
        hasAmbiguousHistory: false,
        autoCells: pendingCells,
      );
    }

    if (received > totalPending) {
      return PaymentDestinationPlan(
        mode: PaymentDestinationMode.autoCoverPending,
        receivedNowCents: received,
        totalPendingCents: totalPending,
        destinedCents: totalPending,
        unindicatedCents: received - totalPending,
        hasAmbiguousHistory: false,
        autoCells: pendingCells,
      );
    }

    // Parcial: indicação obrigatória; não distribuir automaticamente.
    return PaymentDestinationPlan(
      mode: PaymentDestinationMode.requireExplicit,
      receivedNowCents: received,
      totalPendingCents: totalPending,
      destinedCents: 0,
      unindicatedCents: received,
      hasAmbiguousHistory: false,
      autoCells: const [],
    );
  }
}
