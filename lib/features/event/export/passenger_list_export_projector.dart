import 'passenger_list_export_models.dart';
import 'passenger_list_projection_models.dart';

/// Projeta o resultado da M3 em listas completa ou simplificada (M4).
///
/// Não altera DTOs da M3, não escreve no store e não consulta check-in digital.
abstract class PassengerListExportProjector {
  /// Inconsistências que impedem qualquer projeção exportável.
  static const Set<PassengerListExportIssueKind> blockingKinds = {
    PassengerListExportIssueKind.missingPassenger,
    PassengerListExportIssueKind.duplicateActiveAllocation,
    PassengerListExportIssueKind.inconsistentColoResponsibleLink,
  };

  static FullPassengerListProjectionResult projectFull(
    PassengerListExportResult prepared,
  ) {
    final blocking = _blockingIssues(prepared.issues);
    if (blocking.isNotEmpty) {
      return FullPassengerListProjectionBlocked(blocking);
    }
    return FullPassengerListProjectionSuccess(_toFull(prepared.data));
  }

  static SimplePassengerListProjectionResult projectSimple(
    PassengerListExportResult prepared,
  ) {
    final blocking = _blockingIssues(prepared.issues);
    if (blocking.isNotEmpty) {
      return SimplePassengerListProjectionBlocked(blocking);
    }
    return SimplePassengerListProjectionSuccess(_toSimple(prepared.data));
  }

  static List<PassengerListProjectionIssue> _blockingIssues(
    List<PassengerListExportIssue> issues,
  ) {
    return [
      for (final issue in issues)
        if (blockingKinds.contains(issue.kind))
          PassengerListProjectionIssue.fromExportIssue(issue),
    ];
  }

  static FullPassengerListExportData _toFull(PassengerListExportData source) {
    return FullPassengerListExportData(
      header: _copyHeader(source.header),
      sortMode: source.sortMode,
      rows: [
        for (final p in source.passengers)
          FullPassengerListExportRow(
            sequenceNumber: p.sequenceNumber,
            fullName: p.fullName,
            documentType: p.documentType,
            documentNumber: p.documentNumber,
            stopName: p.stopName,
            hasUnresolvedStop: p.hasUnresolvedStop,
            isMinor: p.isMinor,
            isStudent: p.isStudent,
            needsResponsible: p.needsResponsible,
            responsibleName: p.responsibleName,
            isColo: p.isColo,
            linkedColoNames: p.linkedColoNames,
            groupFillArgb: p.groupFillArgb,
          ),
      ],
    );
  }

  static SimplePassengerListExportData _toSimple(
    PassengerListExportData source,
  ) {
    return SimplePassengerListExportData(
      header: _copyHeader(source.header),
      sortMode: source.sortMode,
      rows: [
        for (final p in source.passengers)
          SimplePassengerListExportRow(
            sequenceNumber: p.sequenceNumber,
            fullName: p.fullName,
            stopName: p.stopName,
            hasUnresolvedStop: p.hasUnresolvedStop,
            isMinor: p.isMinor,
            isStudent: p.isStudent,
            needsResponsible: p.needsResponsible,
            responsibleName: p.responsibleName,
            isColo: p.isColo,
            linkedColoNames: p.linkedColoNames,
            groupFillArgb: p.groupFillArgb,
          ),
      ],
    );
  }

  /// Cópia dos seis campos autorizados (sem vínculo mutável à origem).
  static PassengerListExportHeader _copyHeader(PassengerListExportHeader h) {
    return PassengerListExportHeader(
      vehicleName: h.vehicleName,
      captainName: h.captainName,
      helperName: h.helperName,
      stopNames: List<String>.unmodifiable(List<String>.from(h.stopNames)),
      departureMinutes: h.departureMinutes,
      departureLabel: h.departureLabel,
      passengerCount: h.passengerCount,
      coloCount: h.coloCount,
      seatedColoCount: h.seatedColoCount,
    );
  }
}
