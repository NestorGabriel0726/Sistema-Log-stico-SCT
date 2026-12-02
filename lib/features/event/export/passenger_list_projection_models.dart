import 'package:flutter/foundation.dart';

import 'passenger_list_export_models.dart';

/// Colunas de marcação manual vazias na lista completa (IDA / VOLTA).
///
/// Não representam estado de [CheckInRecord]; existem só para impressão futura.
enum PrintedBoardingMarkColumn {
  /// Coluna IDA — quadrículo vazio.
  outbound,

  /// Coluna VOLTA — quadrículo vazio.
  returnTrip,
}

/// Diagnóstico de projeção (sem dados documentais).
@immutable
class PassengerListProjectionIssue {
  final PassengerListExportIssueKind kind;
  final String allocationId;
  final String? passengerId;
  final String? stopId;
  final String message;

  const PassengerListProjectionIssue({
    required this.kind,
    required this.allocationId,
    this.passengerId,
    this.stopId,
    required this.message,
  });

  factory PassengerListProjectionIssue.fromExportIssue(
    PassengerListExportIssue source,
  ) {
    return PassengerListProjectionIssue(
      kind: source.kind,
      allocationId: source.allocationId,
      passengerId: source.passengerId,
      stopId: source.stopId,
      // Mensagem reconstruída sem copiar texto da origem (evita vazamento).
      message: safeMessageFor(source.kind, source),
    );
  }

  /// Mensagem de diagnóstico sem campos documentais.
  static String safeMessageFor(
    PassengerListExportIssueKind kind,
    PassengerListExportIssue source,
  ) {
    switch (kind) {
      case PassengerListExportIssueKind.missingPassenger:
        final who = source.passengerId == null || source.passengerId!.isEmpty
            ? ''
            : ' (id ${source.passengerId})';
        return 'Alocação ativa ${source.allocationId} com passageiro '
            'não resolvido$who.';
      case PassengerListExportIssueKind.duplicateActiveAllocation:
        final who = source.passengerId == null || source.passengerId!.isEmpty
            ? ''
            : ' (passageiro ${source.passengerId})';
        return 'Alocação ativa duplicada ${source.allocationId}$who.';
      case PassengerListExportIssueKind.unresolvedStop:
        return 'Ponto de embarque não resolvido na alocação '
            '${source.allocationId}.';
      case PassengerListExportIssueKind.inconsistentColoResponsibleLink:
        final who = source.passengerId == null || source.passengerId!.isEmpty
            ? ''
            : ' (Colo ${source.passengerId})';
        return 'Vínculo de responsável inconsistente na alocação '
            '${source.allocationId}$who.';
    }
  }
}

// ── Lista completa (capitão) ────────────────────────────────────────────────

@immutable
class FullPassengerListExportRow {
  final int sequenceNumber;
  final String? fullName;
  final String? documentType;
  final String? documentNumber;
  final String? stopName;
  final bool hasUnresolvedStop;
  final bool isMinor;
  final bool isStudent;
  final bool needsResponsible;
  final String? responsibleName;
  final bool isColo;
  final List<String> linkedColoNames;
  final int? groupFillArgb;

  const FullPassengerListExportRow({
    required this.sequenceNumber,
    required this.fullName,
    required this.documentType,
    required this.documentNumber,
    required this.stopName,
    required this.hasUnresolvedStop,
    required this.isMinor,
    required this.isStudent,
    required this.needsResponsible,
    required this.responsibleName,
    this.isColo = false,
    this.linkedColoNames = const [],
    this.groupFillArgb,
  });
}

@immutable
class FullPassengerListExportData {
  final PassengerListExportHeader header;
  final PassengerListSortMode sortMode;
  final List<FullPassengerListExportRow> rows;

  /// Colunas IDA/VOLTA sempre vazias (marcação manual impressa).
  final List<PrintedBoardingMarkColumn> blankManualMarkColumns;

  const FullPassengerListExportData({
    required this.header,
    required this.sortMode,
    required this.rows,
    this.blankManualMarkColumns = const [
      PrintedBoardingMarkColumn.outbound,
      PrintedBoardingMarkColumn.returnTrip,
    ],
  });
}

sealed class FullPassengerListProjectionResult {
  const FullPassengerListProjectionResult();
}

@immutable
class FullPassengerListProjectionSuccess
    extends FullPassengerListProjectionResult {
  final FullPassengerListExportData data;

  const FullPassengerListProjectionSuccess(this.data);
}

@immutable
class FullPassengerListProjectionBlocked
    extends FullPassengerListProjectionResult {
  final List<PassengerListProjectionIssue> issues;

  const FullPassengerListProjectionBlocked(this.issues);
}

// ── Lista simplificada (passageiros) ────────────────────────────────────────

/// Linha sem documentos e sem IDA/VOLTA — autossuficiente (sem refs à M3).
@immutable
class SimplePassengerListExportRow {
  final int sequenceNumber;
  final String? fullName;
  final String? stopName;
  final bool hasUnresolvedStop;
  final bool isMinor;
  final bool isStudent;
  final bool needsResponsible;
  final String? responsibleName;
  final bool isColo;
  final List<String> linkedColoNames;
  final int? groupFillArgb;

  const SimplePassengerListExportRow({
    required this.sequenceNumber,
    required this.fullName,
    required this.stopName,
    required this.hasUnresolvedStop,
    required this.isMinor,
    required this.isStudent,
    required this.needsResponsible,
    required this.responsibleName,
    this.isColo = false,
    this.linkedColoNames = const [],
    this.groupFillArgb,
  });

  /// Valores escalares desta linha (auditoria de privacidade em testes).
  List<Object?> privacyAuditValues() => [
    sequenceNumber,
    fullName,
    stopName,
    hasUnresolvedStop,
    isMinor,
    isStudent,
    needsResponsible,
    responsibleName,
    isColo,
    ...linkedColoNames,
    groupFillArgb,
  ];
}

@immutable
class SimplePassengerListExportData {
  final PassengerListExportHeader header;
  final PassengerListSortMode sortMode;
  final List<SimplePassengerListExportRow> rows;

  const SimplePassengerListExportData({
    required this.header,
    required this.sortMode,
    required this.rows,
  });

  /// Todos os valores escalares da projeção (sem documentos por construção).
  List<Object?> privacyAuditValues() => [
    header.vehicleName,
    header.captainName,
    header.helperName,
    ...header.stopNames,
    header.departureMinutes,
    header.departureLabel,
    header.passengerCount,
    header.coloCount,
    header.passengerQuantityLabel,
    sortMode.name,
    for (final row in rows) ...row.privacyAuditValues(),
  ];
}

sealed class SimplePassengerListProjectionResult {
  const SimplePassengerListProjectionResult();
}

@immutable
class SimplePassengerListProjectionSuccess
    extends SimplePassengerListProjectionResult {
  final SimplePassengerListExportData data;

  const SimplePassengerListProjectionSuccess(this.data);
}

@immutable
class SimplePassengerListProjectionBlocked
    extends SimplePassengerListProjectionResult {
  final List<PassengerListProjectionIssue> issues;

  const SimplePassengerListProjectionBlocked(this.issues);
}
