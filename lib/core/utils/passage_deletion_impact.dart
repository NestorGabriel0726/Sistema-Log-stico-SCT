import 'package:flutter/foundation.dart';

import '../../domain/models.dart';

/// Motivo de bloqueio da exclusão integral de uma passagem (Etapa E3).
enum PassageDeletionBlockReason {
  notFound,
  activeVehicleAllocation,
  captainRole,
  helperRole,
  unresolvedFinancialReference,
  unresolvedExternalReference,
}

@immutable
class PassageDeletionActiveAllocation {
  final String passengerId;
  final String passengerName;
  final String vehicleId;
  final String vehicleName;
  final String dayId;
  final String dayLabel;

  const PassageDeletionActiveAllocation({
    required this.passengerId,
    required this.passengerName,
    required this.vehicleId,
    required this.vehicleName,
    required this.dayId,
    required this.dayLabel,
  });
}

@immutable
class PassageDeletionStaffBlock {
  final String passengerId;
  final String passengerName;
  final String vehicleName;
  final bool isCaptain;

  const PassageDeletionStaffBlock({
    required this.passengerId,
    required this.passengerName,
    required this.vehicleName,
    required this.isCaptain,
  });
}

/// Resultado da análise prévia de exclusão integral de passagem (Etapa E3).
@immutable
class PassageDeletionImpact {
  final String passageId;
  final String eventId;
  final String eventTheme;
  final String buyerName;
  final List<String> passengerIds;
  final List<String> passengerNames;
  final int passengerCount;
  final int expectedCents;
  final int paidCents;
  final int paymentRecordCount;
  final List<String> receiptPaths;
  final int relatedAllocationCount;
  final int relatedCheckInCount;
  final bool canDelete;
  final List<PassageDeletionBlockReason> blocks;
  final List<String> blockMessages;
  final List<PassageDeletionActiveAllocation> activeAllocations;
  final List<PassageDeletionStaffBlock> staffBlocks;

  const PassageDeletionImpact({
    required this.passageId,
    required this.eventId,
    required this.eventTheme,
    required this.buyerName,
    required this.passengerIds,
    required this.passengerNames,
    required this.passengerCount,
    required this.expectedCents,
    required this.paidCents,
    required this.paymentRecordCount,
    required this.receiptPaths,
    required this.relatedAllocationCount,
    required this.relatedCheckInCount,
    required this.canDelete,
    required this.blocks,
    required this.blockMessages,
    required this.activeAllocations,
    required this.staffBlocks,
  });
}

/// Análise pura da exclusão integral de [passage].
PassageDeletionImpact describePassageDeletionImpact({
  required PassageGroup passage,
  required TransportEvent event,
  required int expectedCents,
  required List<Passenger> passengers,
  required List<Allocation> allocations,
  required List<Vehicle> vehicles,
  required Map<String, String> dayLabelsById,
  required List<CheckInRecord> checkIns,
}) {
  final blocks = <PassageDeletionBlockReason>[];
  final messages = <String>[];

  final passengerIds = passage.passengerIds.toSet();
  final passengersById = {for (final p in passengers) p.id: p};
  final names = <String>[];
  for (final id in passage.passengerIds) {
    names.add(passengersById[id]?.name ?? id);
  }

  final activeBlocks = <PassageDeletionActiveAllocation>[];
  final relatedAllocations = <Allocation>[];
  for (final a in allocations) {
    if (!passengerIds.contains(a.passengerId)) continue;
    relatedAllocations.add(a);
    if (!a.isActive) continue;
    final vehicle = vehicles.cast<Vehicle?>().firstWhere(
      (v) => v?.id == a.vehicleId,
      orElse: () => null,
    );
    final passengerName = passengersById[a.passengerId]?.name ?? a.passengerId;
    activeBlocks.add(
      PassageDeletionActiveAllocation(
        passengerId: a.passengerId,
        passengerName: passengerName,
        vehicleId: a.vehicleId,
        vehicleName: vehicle?.name ?? a.vehicleId,
        dayId: a.dayId,
        dayLabel: dayLabelsById[a.dayId] ?? a.dayId,
      ),
    );
  }
  if (activeBlocks.isNotEmpty) {
    blocks.add(PassageDeletionBlockReason.activeVehicleAllocation);
    for (final b in activeBlocks) {
      messages.add(
        'Alocação ativa de ${b.passengerName} em ${b.vehicleName} '
        'no dia ${b.dayLabel}. Desfaça a alocação antes de excluir a passagem.',
      );
    }
  }

  final staffBlocks = <PassageDeletionStaffBlock>[];
  for (final v in vehicles) {
    final captainId = v.captainPassengerId;
    if (captainId != null && passengerIds.contains(captainId)) {
      staffBlocks.add(
        PassageDeletionStaffBlock(
          passengerId: captainId,
          passengerName: passengersById[captainId]?.name ?? captainId,
          vehicleName: v.name,
          isCaptain: true,
        ),
      );
    }
    final helperId = v.helperPassengerId;
    if (helperId != null && passengerIds.contains(helperId)) {
      staffBlocks.add(
        PassageDeletionStaffBlock(
          passengerId: helperId,
          passengerName: passengersById[helperId]?.name ?? helperId,
          vehicleName: v.name,
          isCaptain: false,
        ),
      );
    }
  }
  final captains = staffBlocks.where((s) => s.isCaptain).toList();
  final helpers = staffBlocks.where((s) => !s.isCaptain).toList();
  if (captains.isNotEmpty) {
    blocks.add(PassageDeletionBlockReason.captainRole);
    for (final c in captains) {
      messages.add(
        '${c.passengerName} é capitão de ${c.vehicleName}. '
        'Reassocie a função antes de excluir a passagem.',
      );
    }
  }
  if (helpers.isNotEmpty) {
    blocks.add(PassageDeletionBlockReason.helperRole);
    for (final h in helpers) {
      messages.add(
        '${h.passengerName} é ajudante de ${h.vehicleName}. '
        'Reassocie a função antes de excluir a passagem.',
      );
    }
  }

  // Referências financeiras internas inconsistentes / órfãs.
  for (final r in passage.paymentRecords) {
    final allocs = r.allocations;
    if (allocs == null) continue;
    for (final a in allocs) {
      if (!passengerIds.contains(a.passengerId)) {
        blocks.add(PassageDeletionBlockReason.unresolvedFinancialReference);
        messages.add(
          'Há alocação financeira apontando para passageiro externo '
          '(${a.passengerNameSnapshot}). A exclusão fica bloqueada até '
          'reconciliação.',
        );
      }
    }
  }
  if (passage.paymentRecords.isNotEmpty) {
    final sumRecords = passage.paymentRecords.fold<int>(
      0,
      (s, r) => s + r.amountCents,
    );
    if (sumRecords != passage.paidCents) {
      blocks.add(PassageDeletionBlockReason.unresolvedFinancialReference);
      messages.add(
        'O total recebido (${passage.paidCents} centavos) diverge da soma '
        'das transações ($sumRecords centavos). A exclusão fica bloqueada '
        'até correção do histórico financeiro.',
      );
    }
  }

  // Passageiro listado sem registro, ou registro com passageId divergente.
  for (final id in passage.passengerIds) {
    final p = passengersById[id];
    if (p == null) {
      blocks.add(PassageDeletionBlockReason.unresolvedExternalReference);
      messages.add(
        'Passageiro $id está listado na passagem, mas o registro não foi '
        'encontrado. A exclusão fica bloqueada.',
      );
      continue;
    }
    if (p.passageId != passage.id) {
      blocks.add(PassageDeletionBlockReason.unresolvedExternalReference);
      messages.add(
        'O passageiro ${p.name} aponta para outra passagem. '
        'A exclusão fica bloqueada.',
      );
    }
  }

  final relatedAllocationIds = relatedAllocations.map((a) => a.id).toSet();
  final relatedCheckIns = checkIns
      .where((c) => relatedAllocationIds.contains(c.allocationId))
      .length;

  final receiptPaths = <String>{
    ...passage.receiptPaths.where((p) => p.isNotEmpty),
    for (final r in passage.paymentRecords)
      if (r.receiptPath != null && r.receiptPath!.isNotEmpty) r.receiptPath!,
  }.toList();

  final uniqueBlocks = <PassageDeletionBlockReason>[];
  for (final b in blocks) {
    if (!uniqueBlocks.contains(b)) uniqueBlocks.add(b);
  }

  return PassageDeletionImpact(
    passageId: passage.id,
    eventId: event.id,
    eventTheme: event.theme,
    buyerName: passage.buyerName,
    passengerIds: List<String>.from(passage.passengerIds),
    passengerNames: names,
    passengerCount: passage.passengerIds.length,
    expectedCents: expectedCents,
    paidCents: passage.paidCents,
    paymentRecordCount: passage.paymentRecords.length,
    receiptPaths: receiptPaths,
    relatedAllocationCount: relatedAllocations.length,
    relatedCheckInCount: relatedCheckIns,
    canDelete: uniqueBlocks.isEmpty,
    blocks: uniqueBlocks,
    blockMessages: messages,
    activeAllocations: activeBlocks,
    staffBlocks: staffBlocks,
  );
}
