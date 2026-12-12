import 'package:flutter/foundation.dart';

import '../../../domain/models.dart';

/// Modalidade de ordenação da lista preparada (M3).
enum PassengerListSortMode { alphabetical, byStop }

/// Tipo de inconsistência detectada na preparação (somente leitura).
enum PassengerListExportIssueKind {
  /// Alocação ativa cujo [Allocation.passengerId] não resolve passageiro.
  missingPassenger,

  /// Mais de uma alocação ativa do mesmo passageiro no mesmo veículo/dia.
  duplicateActiveAllocation,

  /// [Allocation.stopId] aponta para ponto inexistente no veículo.
  unresolvedStop,

  /// COLO com [Passenger.responsiblePassengerId] inválido/fora da passagem.
  inconsistentColoResponsibleLink,
}

@immutable
class PassengerListExportIssue {
  final PassengerListExportIssueKind kind;
  final String allocationId;
  final String? passengerId;
  final String? stopId;
  final String message;

  const PassengerListExportIssue({
    required this.kind,
    required this.allocationId,
    this.passengerId,
    this.stopId,
    required this.message,
  });
}

/// Ponto do veículo para o cabeçalho / agrupamento (ordem = [sequence]).
@immutable
class PassengerListExportStop {
  final String id;
  final String name;
  final int sequence;

  const PassengerListExportStop({
    required this.id,
    required this.name,
    required this.sequence,
  });
}

/// Cabeçalho autorizado: exclusivamente os seis campos da especificação.
@immutable
class PassengerListExportHeader {
  /// Identificação do veículo (nome cadastrado).
  final String vehicleName;

  /// Nome do capitão, ou null se não designado.
  final String? captainName;

  /// Nome do ajudante, ou null se não designado.
  final String? helperName;

  /// Nomes dos pontos na sequência configurada (sem referências/endereços).
  final List<String> stopNames;

  /// Minutos desde meia-noite (M2), ou null se não configurado.
  final int? departureMinutes;

  /// Rótulo `HH:mm` correspondente, ou null se não configurado.
  final String? departureLabel;

  /// Pessoas que ocupam assento, inclusive Colo pagante.
  final int passengerCount;

  /// Quantidade de Colos na lista preparada.
  final int coloCount;

  /// Subconjunto dos Colos que também ocupa vaga.
  final int seatedColoCount;

  const PassengerListExportHeader({
    required this.vehicleName,
    required this.captainName,
    required this.helperName,
    required this.stopNames,
    required this.departureMinutes,
    required this.departureLabel,
    required this.passengerCount,
    this.coloCount = 0,
    this.seatedColoCount = 0,
  });

  /// Texto do indicador: `22 (+3 colos)` ou só `22` sem Colos.
  String get passengerQuantityLabel => seatedColoCount > 0
      ? '$passengerCount vagas · ${passengerCount + coloCount - seatedColoCount} pessoas · $coloCount Colos'
      : PassengerDomain.formatPassengerQuantityLabel(
        seatPassengerCount: passengerCount,
        coloCount: coloCount,
      );
}

/// Linha de passageiro preparada (dados internos; projeções ficam para M4).
@immutable
class PassengerListPassengerData {
  final String allocationId;
  final String passengerId;

  /// Número sequencial (1-based) após a ordenação escolhida.
  final int sequenceNumber;

  /// Nome completo preservado, ou null se o passageiro não foi resolvido.
  final String? fullName;

  final String? documentType;
  final String? documentNumber;

  final String? stopId;
  final String? stopName;
  final int? stopSequence;

  /// true quando não há ponto resolvido (nulo ou referência inválida).
  final bool hasUnresolvedStop;

  final bool isMinor;
  final bool isStudent;
  final bool needsResponsible;
  final String? responsibleName;

  /// true quando a alocação ativa não encontrou [Passenger].
  final bool isUnresolvedPassenger;

  /// Categoria COLO (não confundir com [isMinor]).
  final bool isColo;

  /// Nomes dos COLOs vinculados quando esta linha é o responsável do grupo.
  final List<String> linkedColoNames;

  /// Preenchimento ARGB do grupo COLO/responsável; null se sem vínculo.
  final int? groupFillArgb;

  const PassengerListPassengerData({
    required this.allocationId,
    required this.passengerId,
    required this.sequenceNumber,
    required this.fullName,
    required this.documentType,
    required this.documentNumber,
    required this.stopId,
    required this.stopName,
    required this.stopSequence,
    required this.hasUnresolvedStop,
    required this.isMinor,
    required this.isStudent,
    required this.needsResponsible,
    required this.responsibleName,
    required this.isUnresolvedPassenger,
    this.isColo = false,
    this.linkedColoNames = const [],
    this.groupFillArgb,
  });

  PassengerListPassengerData copyWithSequence(int sequenceNumber) {
    return PassengerListPassengerData(
      allocationId: allocationId,
      passengerId: passengerId,
      sequenceNumber: sequenceNumber,
      fullName: fullName,
      documentType: documentType,
      documentNumber: documentNumber,
      stopId: stopId,
      stopName: stopName,
      stopSequence: stopSequence,
      hasUnresolvedStop: hasUnresolvedStop,
      isMinor: isMinor,
      isStudent: isStudent,
      needsResponsible: needsResponsible,
      responsibleName: responsibleName,
      isUnresolvedPassenger: isUnresolvedPassenger,
      isColo: isColo,
      linkedColoNames: linkedColoNames,
      groupFillArgb: groupFillArgb,
    );
  }
}

/// Dados preparados (lista + cabeçalho) para uma ordenação específica.
@immutable
class PassengerListExportData {
  final String vehicleId;
  final String dayId;
  final PassengerListSortMode sortMode;
  final PassengerListExportHeader header;
  final List<PassengerListExportStop> vehicleStops;
  final List<PassengerListPassengerData> passengers;

  const PassengerListExportData({
    required this.vehicleId,
    required this.dayId,
    required this.sortMode,
    required this.header,
    required this.vehicleStops,
    required this.passengers,
  });
}

/// Resultado completo da preparação, incluindo diagnósticos.
@immutable
class PassengerListExportResult {
  final PassengerListExportData data;

  /// Quantidade de alocações ativas encontradas na fonte (antes de resolver).
  final int activeAllocationCount;

  final List<PassengerListExportIssue> issues;

  const PassengerListExportResult({
    required this.data,
    required this.activeAllocationCount,
    required this.issues,
  });

  bool get hasIssues => issues.isNotEmpty;

  /// true se há alocação ativa sem passageiro resolvido (lista incompleta).
  bool get hasMissingPassengers => issues.any(
    (i) => i.kind == PassengerListExportIssueKind.missingPassenger,
  );
}
