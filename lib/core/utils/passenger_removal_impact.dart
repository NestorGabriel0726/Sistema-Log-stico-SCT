import 'package:flutter/foundation.dart';

import '../../domain/models.dart';

/// Motivo de bloqueio da remoção de um passageiro.
enum PassengerRemovalBlockReason {
  notFound,
  wrongPassage,
  lastPassenger,
  activeVehicleAllocation,
  captainRole,
  helperRole,
  sharedPayment,
  legacyAmbiguousPayment,
  unallocatedAmbiguousPayment,
}

/// Classificação de um [PaymentRecord] em relação ao passageiro removido.
enum PaymentRecordRelation {
  /// Nenhuma alocação do passageiro — preservar.
  unrelated,

  /// Todas as alocações são do passageiro e sem saldo não alocado.
  exclusive,

  /// Alocações do passageiro e de outros.
  shared,

  /// Legado (`null`) ou vazio com valor positivo e ambiguidade.
  ambiguousLegacy,

  /// Tem alocação do passageiro e também `unallocatedCents > 0`.
  ambiguousUnallocated,
}

@immutable
class PassengerRemovalPaymentDetail {
  final PaymentRecord record;
  final PaymentRecordRelation relation;

  const PassengerRemovalPaymentDetail({
    required this.record,
    required this.relation,
  });
}

@immutable
class ActiveAllocationBlock {
  final String vehicleId;
  final String vehicleName;
  final String dayId;
  final String dayLabel;

  const ActiveAllocationBlock({
    required this.vehicleId,
    required this.vehicleName,
    required this.dayId,
    required this.dayLabel,
  });
}

/// Resultado da análise prévia de remoção de passageiro (Etapa E2).
@immutable
class PassengerRemovalImpact {
  final String passengerId;
  final String passengerName;
  final String passageId;
  final String buyerName;
  final List<String> dayIds;
  final int expectedCents;
  final bool canRemove;
  final List<PassengerRemovalBlockReason> blocks;
  final List<String> blockMessages;
  final List<PassengerRemovalPaymentDetail> paymentDetails;
  final List<PaymentRecord> exclusiveRecords;
  final int paidCentsToSubtract;
  final List<String> receiptPathsToMaybeDelete;
  final List<ActiveAllocationBlock> activeAllocations;
  final List<String> captainVehicleNames;
  final List<String> helperVehicleNames;
  final int remainingPassengerCount;
  final int relatedCheckInCount;

  const PassengerRemovalImpact({
    required this.passengerId,
    required this.passengerName,
    required this.passageId,
    required this.buyerName,
    required this.dayIds,
    required this.expectedCents,
    required this.canRemove,
    required this.blocks,
    required this.blockMessages,
    required this.paymentDetails,
    required this.exclusiveRecords,
    required this.paidCentsToSubtract,
    required this.receiptPathsToMaybeDelete,
    required this.activeAllocations,
    required this.captainVehicleNames,
    required this.helperVehicleNames,
    required this.remainingPassengerCount,
    this.relatedCheckInCount = 0,
  });

  int get exclusivePaymentCount => exclusiveRecords.length;

  String get confirmationSummary {
    final buf = StringBuffer()
      ..writeln('Passageiro: $passengerName')
      ..writeln('Passagem: $buyerName')
      ..writeln('Dias: ${dayIds.isEmpty ? 'nenhum' : dayIds.join(', ')}')
      ..writeln(
        'Valor esperado deste passageiro: '
        '${(expectedCents / 100).toStringAsFixed(2)} (centavos: $expectedCents)',
      )
      ..writeln('Pagamentos exclusivos a remover: $exclusivePaymentCount')
      ..writeln(
        'Valor que deixará os recebimentos ativos: '
        '$paidCentsToSubtract centavos',
      );
    if (receiptPathsToMaybeDelete.isNotEmpty) {
      buf.writeln(
        'Comprovantes potencialmente órfãos após a remoção: '
        '${receiptPathsToMaybeDelete.length}',
      );
    }
    buf.writeln(
      'Esta ação é irreversível após a confirmação e a gravação local.',
    );
    return buf.toString();
  }
}

/// Classifica a relação de um pagamento com o passageiro [passengerId].
PaymentRecordRelation classifyPaymentRecordForPassenger({
  required PaymentRecord record,
  required String passengerId,
  required int remainingOtherPassengers,
}) {
  final allocs = record.allocations;
  if (allocs == null) {
    if (record.amountCents > 0 && remainingOtherPassengers > 0) {
      return PaymentRecordRelation.ambiguousLegacy;
    }
    // Sem outros passageiros: tratado pelo bloqueio lastPassenger.
    return PaymentRecordRelation.unrelated;
  }
  if (allocs.isEmpty) {
    if (record.amountCents > 0 && remainingOtherPassengers > 0) {
      return PaymentRecordRelation.ambiguousLegacy;
    }
    return PaymentRecordRelation.unrelated;
  }

  final forPassenger = allocs.where((a) => a.passengerId == passengerId);
  final forOthers = allocs.where((a) => a.passengerId != passengerId);
  if (forPassenger.isEmpty) return PaymentRecordRelation.unrelated;
  if (forOthers.isNotEmpty) return PaymentRecordRelation.shared;
  if (record.unallocatedCents > 0) {
    return PaymentRecordRelation.ambiguousUnallocated;
  }
  return PaymentRecordRelation.exclusive;
}

/// Análise pura da remoção de [passenger] da [passage].
PassengerRemovalImpact describePassengerRemovalImpact({
  required Passenger passenger,
  required PassageGroup passage,
  required int expectedCents,
  required List<Allocation> allocations,
  required List<Vehicle> vehicles,
  required Map<String, String> dayLabelsById,
  required List<CheckInRecord> checkIns,
}) {
  final blocks = <PassengerRemovalBlockReason>[];
  final messages = <String>[];

  if (passenger.passageId != passage.id) {
    return PassengerRemovalImpact(
      passengerId: passenger.id,
      passengerName: passenger.name,
      passageId: passage.id,
      buyerName: passage.buyerName,
      dayIds: List<String>.from(passenger.dayIds),
      expectedCents: expectedCents,
      canRemove: false,
      blocks: const [PassengerRemovalBlockReason.wrongPassage],
      blockMessages: const ['O passageiro não pertence a esta passagem.'],
      paymentDetails: const [],
      exclusiveRecords: const [],
      paidCentsToSubtract: 0,
      receiptPathsToMaybeDelete: const [],
      activeAllocations: const [],
      captainVehicleNames: const [],
      helperVehicleNames: const [],
      remainingPassengerCount: passage.passengerIds.length,
      relatedCheckInCount: 0,
    );
  }

  final remainingOthers = passage.passengerIds
      .where((id) => id != passenger.id)
      .length;
  if (remainingOthers == 0) {
    blocks.add(PassengerRemovalBlockReason.lastPassenger);
    messages.add(
      'Não é possível remover o último passageiro desta passagem. '
      'A exclusão integral da passagem será tratada em etapa futura (E3).',
    );
  }

  final activeBlocks = <ActiveAllocationBlock>[];
  for (final a in allocations) {
    if (a.passengerId != passenger.id || !a.isActive) continue;
    final vehicle = vehicles.cast<Vehicle?>().firstWhere(
      (v) => v?.id == a.vehicleId,
      orElse: () => null,
    );
    activeBlocks.add(
      ActiveAllocationBlock(
        vehicleId: a.vehicleId,
        vehicleName: vehicle?.name ?? a.vehicleId,
        dayId: a.dayId,
        dayLabel: dayLabelsById[a.dayId] ?? a.dayId,
      ),
    );
  }
  if (activeBlocks.isNotEmpty) {
    blocks.add(PassengerRemovalBlockReason.activeVehicleAllocation);
    for (final b in activeBlocks) {
      messages.add(
        'Alocação ativa em ${b.vehicleName} no dia ${b.dayLabel}. '
        'Desfaça a alocação antes de remover o passageiro.',
      );
    }
  }

  final captainNames = <String>[];
  final helperNames = <String>[];
  for (final v in vehicles) {
    if (v.captainPassengerId == passenger.id) {
      captainNames.add(v.name);
    }
    if (v.helperPassengerId == passenger.id) {
      helperNames.add(v.name);
    }
  }
  if (captainNames.isNotEmpty) {
    blocks.add(PassengerRemovalBlockReason.captainRole);
    messages.add(
      'O passageiro é capitão do(s) veículo(s): ${captainNames.join(', ')}. '
      'Reassocie a função antes de remover.',
    );
  }
  if (helperNames.isNotEmpty) {
    blocks.add(PassengerRemovalBlockReason.helperRole);
    messages.add(
      'O passageiro é ajudante do(s) veículo(s): ${helperNames.join(', ')}. '
      'Reassocie a função antes de remover.',
    );
  }

  final details = <PassengerRemovalPaymentDetail>[];
  final exclusive = <PaymentRecord>[];
  for (final r in passage.paymentRecords) {
    final relation = classifyPaymentRecordForPassenger(
      record: r,
      passengerId: passenger.id,
      remainingOtherPassengers: remainingOthers,
    );
    details.add(PassengerRemovalPaymentDetail(record: r, relation: relation));
    switch (relation) {
      case PaymentRecordRelation.exclusive:
        exclusive.add(r);
      case PaymentRecordRelation.shared:
        blocks.add(PassengerRemovalBlockReason.sharedPayment);
        messages.add(
          'Há pagamento compartilhado de ${r.amountCents} centavos '
          '(${r.method.label}'
          '${r.paymentDate != null ? ', ${r.paymentDate!.value}' : ''}'
          '${r.payerNameSnapshot != null ? ', pagador ${r.payerNameSnapshot}' : ''}). '
          'Reconcilie as destinações antes de remover este passageiro. '
          'Não é permitido apagar a transação nem apenas a alocação parcial.',
        );
      case PaymentRecordRelation.ambiguousLegacy:
        blocks.add(PassengerRemovalBlockReason.legacyAmbiguousPayment);
        messages.add(
          'Há recebimento de ${r.amountCents} centavos sem destinação '
          'individual conhecida. Com outros passageiros na passagem, '
          'a remoção fica bloqueada até reconciliação explícita.',
        );
      case PaymentRecordRelation.ambiguousUnallocated:
        blocks.add(PassengerRemovalBlockReason.unallocatedAmbiguousPayment);
        messages.add(
          'Há transação com alocação deste passageiro e saldo não alocado '
          '(${r.unallocatedCents} centavos). Não remova a transação inteira '
          'até reconciliar o valor sem destinação.',
        );
      case PaymentRecordRelation.unrelated:
        break;
    }
  }

  // Deduplicar motivos preservando ordem de mensagens.
  final uniqueBlocks = <PassengerRemovalBlockReason>[];
  for (final b in blocks) {
    if (!uniqueBlocks.contains(b)) uniqueBlocks.add(b);
  }

  final paidSubtract = exclusive.fold<int>(0, (s, r) => s + r.amountCents);
  final receiptPaths = exclusive
      .map((r) => r.receiptPath)
      .whereType<String>()
      .where((p) => p.isNotEmpty)
      .toSet()
      .toList();

  final relatedAllocationIds = allocations
      .where((a) => a.passengerId == passenger.id)
      .map((a) => a.id)
      .toSet();
  final relatedCheckIns = checkIns
      .where((c) => relatedAllocationIds.contains(c.allocationId))
      .length;

  return PassengerRemovalImpact(
    passengerId: passenger.id,
    passengerName: passenger.name,
    passageId: passage.id,
    buyerName: passage.buyerName,
    dayIds: List<String>.from(passenger.dayIds),
    expectedCents: expectedCents,
    canRemove: uniqueBlocks.isEmpty,
    blocks: uniqueBlocks,
    blockMessages: messages,
    paymentDetails: details,
    exclusiveRecords: exclusive,
    paidCentsToSubtract: paidSubtract,
    receiptPathsToMaybeDelete: receiptPaths,
    activeAllocations: activeBlocks,
    captainVehicleNames: captainNames,
    helperVehicleNames: helperNames,
    remainingPassengerCount: remainingOthers,
    relatedCheckInCount: relatedCheckIns,
  );
}
