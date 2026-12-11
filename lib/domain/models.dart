import 'package:flutter/foundation.dart';

import '../core/utils/civil_date.dart';

export '../core/utils/civil_date.dart';

enum UserRole { coordinator, coordinatorHelper, captain, captainHelper }

extension UserRoleLabel on UserRole {
  String get label => switch (this) {
    UserRole.coordinator => 'Coordenador',
    UserRole.coordinatorHelper => 'Ajudante do coordenador',
    UserRole.captain => 'Capitão de ônibus',
    UserRole.captainHelper => 'Ajudante do capitão',
  };
}

enum EventKind { circuitAssembly, regionalConvention, other }

extension EventKindLabel on EventKind {
  String get label => switch (this) {
    EventKind.circuitAssembly => 'Assembleia de circuito',
    EventKind.regionalConvention => 'Congresso regional',
    EventKind.other => 'Outro',
  };
}

enum EventLifecycle { draft, open, inProgress, completed }

extension EventLifecycleLabel on EventLifecycle {
  String get label => switch (this) {
    EventLifecycle.draft => 'Rascunho',
    EventLifecycle.open => 'Aberto',
    EventLifecycle.inProgress => 'Em andamento',
    EventLifecycle.completed => 'Concluído',
  };
}

enum VehicleType { bus, car }

extension VehicleTypeLabel on VehicleType {
  String get label => this == VehicleType.bus ? 'Ônibus' : 'Carro';
}

enum PassengerCategory { adult, student, minor, colo }

extension PassengerCategoryLabel on PassengerCategory {
  String get label => switch (this) {
    PassengerCategory.adult => 'Adulto',
    PassengerCategory.student => 'Estudante',
    PassengerCategory.minor => 'Menor',
    PassengerCategory.colo => 'Colo',
  };
}

/// Regras de domínio do passageiro (cobrança, assento e responsável).
///
/// Propriedades independentes: não usar um único flag genérico de “isento”.
abstract class PassengerDomain {
  /// Idade de referência do evento (data civil de início).
  static DateTime eventReferenceDate(TransportEvent event) {
    final d = event.startDate;
    return DateTime(d.year, d.month, d.day);
  }

  /// Colo recebe isenção somente se a idade na data do evento for
  /// **estritamente menor** que [minimumPayingAge].
  ///
  /// Sem nascimento, data do evento ou idade mínima válidos, **não** há isenção.
  static bool qualifiesForColoFareExemption({
    required DateTime? birthDate,
    required DateTime? eventDate,
    required int? minimumPayingAge,
  }) {
    if (birthDate == null || eventDate == null || minimumPayingAge == null) {
      return false;
    }
    if (minimumPayingAge < 0) return false;
    final birth = DateTime(birthDate.year, birthDate.month, birthDate.day);
    final target = DateTime(eventDate.year, eventDate.month, eventDate.day);
    final age = _ageOnDate(birthDate: birth, targetDate: target);
    return age < minimumPayingAge;
  }

  static int _ageOnDate({
    required DateTime birthDate,
    required DateTime targetDate,
  }) {
    var age = targetDate.year - birthDate.year;
    if (targetDate.month < birthDate.month ||
        (targetDate.month == birthDate.month &&
            targetDate.day < birthDate.day)) {
      age--;
    }
    return age;
  }

  /// Idade civil na data do evento, ou `null` se não for possível calcular.
  static int? ageOnEventDate({
    required DateTime? birthDate,
    required DateTime? eventDate,
  }) {
    if (birthDate == null || eventDate == null) return null;
    final birth = DateTime(birthDate.year, birthDate.month, birthDate.day);
    final target = DateTime(eventDate.year, eventDate.month, eventDate.day);
    return _ageOnDate(birthDate: birth, targetDate: target);
  }

  /// Advertência quando Colo não tem direito à isenção por idade.
  ///
  /// Retorna `null` quando a categoria não é Colo, quando há isenção, ou
  /// quando ainda falta dado para montar a mensagem (ex.: sem nascimento).
  static String? coloFareChargeWarning({
    required PassengerCategory category,
    required DateTime? birthDate,
    required DateTime? eventDate,
    required int? minimumPayingAge,
  }) {
    if (category != PassengerCategory.colo) return null;
    if (birthDate == null || eventDate == null || minimumPayingAge == null) {
      return null;
    }
    if (qualifiesForColoFareExemption(
      birthDate: birthDate,
      eventDate: eventDate,
      minimumPayingAge: minimumPayingAge,
    )) {
      return null;
    }
    final age = ageOnEventDate(birthDate: birthDate, eventDate: eventDate);
    if (age == null) return null;
    return 'Atenção: este passageiro terá $age '
        '${age == 1 ? 'ano' : 'anos'} na data do evento. '
        'A idade mínima para isenção é $minimumPayingAge '
        '${minimumPayingAge == 1 ? 'ano' : 'anos'}. '
        'Portanto, esta passagem deverá ser cobrada.';
  }

  /// Define se a passagem gera cobrança.
  ///
  /// Adulto/estudante/menor sempre pagam. Colo só deixa de pagar quando
  /// [qualifiesForColoFareExemption] for verdadeiro.
  static bool isPayingPassenger(
    PassengerCategory category, {
    DateTime? birthDate,
    DateTime? eventDate,
    int? minimumPayingAge,
  }) {
    if (category != PassengerCategory.colo) return true;
    return !qualifiesForColoFareExemption(
      birthDate: birthDate,
      eventDate: eventDate,
      minimumPayingAge: minimumPayingAge,
    );
  }

  /// Legacy M78 category-only rule. Retained temporarily for the baseline
  /// consumers until contextual SQL and Flutter are promoted together.
  static bool occupiesSeat(PassengerCategory category) =>
      category != PassengerCategory.colo;

  /// Contextual seat rule for R5.3: independent of price and payment status.
  /// Only a Colo with valid civil age strictly below the configured minimum
  /// leaves a seat free. Missing/invalid context is conservative.
  static bool occupiesSeatInContext(
    PassengerCategory category, {
    required DateTime? birthDate,
    required DateTime? eventDate,
    required int? minimumPayingAge,
  }) {
    if (category != PassengerCategory.colo) return true;
    if (birthDate == null || eventDate == null ||
        minimumPayingAge == null || minimumPayingAge < 0) {
      return true;
    }
    final birth = DateTime(birthDate.year, birthDate.month, birthDate.day);
    final start = DateTime(eventDate.year, eventDate.month, eventDate.day);
    if (birth.isAfter(start)) return true;
    return !qualifiesForColoFareExemption(
      birthDate: birth,
      eventDate: start,
      minimumPayingAge: minimumPayingAge,
    );
  }

  static bool needsResponsible(PassengerCategory category) =>
      category == PassengerCategory.minor ||
      category == PassengerCategory.student ||
      category == PassengerCategory.colo;

  /// Campos obrigatórios de cadastro Colo (nascimento e documento).
  static String? validateColoRequiredFields({
    required DateTime? birthDate,
    required String? documentType,
    required String? documentNumber,
  }) {
    if (birthDate == null) {
      return 'Colo exige data de nascimento.';
    }
    if (documentType == null || documentType.trim().isEmpty) {
      return 'Colo exige o tipo de documento.';
    }
    if (documentNumber == null || documentNumber.trim().isEmpty) {
      return 'Colo exige o número do documento.';
    }
    return null;
  }

  /// Valida vínculo Colo ↔ responsável e `Colo.dayIds ⊆ responsável.dayIds`.
  ///
  /// Retorna mensagem de erro ou `null` se válido.
  static String? validateColoResponsibleLink({
    required String coloPassengerId,
    required String? responsiblePassengerId,
    required List<String> coloDayIds,
    required Passenger? responsible,
    String? expectedPassageId,
  }) {
    final rid = responsiblePassengerId?.trim();
    if (rid == null || rid.isEmpty) {
      return 'Colo exige um responsável cadastrado na mesma passagem.';
    }
    if (rid == coloPassengerId) {
      return 'O responsável do Colo não pode ser o próprio passageiro.';
    }
    if (responsible == null) {
      return 'Responsável do Colo não encontrado.';
    }
    if (responsible.id != rid) {
      return 'Responsável do Colo inválido.';
    }
    if (expectedPassageId != null &&
        expectedPassageId.isNotEmpty &&
        responsible.passageId != expectedPassageId) {
      return 'O responsável do Colo deve pertencer à mesma passagem.';
    }
    if (responsible.category == PassengerCategory.colo) {
      return 'O responsável do Colo não pode ser outro Colo.';
    }
    for (final dayId in coloDayIds) {
      if (!responsible.dayIds.contains(dayId)) {
        return 'Todos os dias de transporte do Colo devem estar '
            'nos dias do responsável.';
      }
    }
    return null;
  }

  /// Formata quantidade de passageiros (assentos) com Colos à parte.
  static String formatPassengerQuantityLabel({
    required int seatPassengerCount,
    required int coloCount,
  }) {
    final seats = seatPassengerCount < 0 ? 0 : seatPassengerCount;
    final colos = coloCount < 0 ? 0 : coloCount;
    if (colos <= 0) return '$seats';
    final word = colos == 1 ? 'colo' : 'colos';
    return '$seats (+$colos $word)';
  }
}

enum AllocationStatus { active, desisted, relocated }

enum PaymentMethod { pix, cash }

extension PaymentMethodLabel on PaymentMethod {
  String get label => this == PaymentMethod.pix ? 'PIX' : 'Espécie';
}

/// Destinação individual de parte de um [PaymentRecord] a um passageiro/dia.
///
/// Não constitui uma nova transação: o valor total permanece em
/// [PaymentRecord.amountCents].
@immutable
class PaymentAllocation {
  final String passengerId;
  final String passengerNameSnapshot;
  final String dayId;

  /// Data civil do dia do evento (`YYYY-MM-DD`), snapshot histórico.
  final CivilDate eventDate;
  final int amountCents;

  const PaymentAllocation({
    required this.passengerId,
    required this.passengerNameSnapshot,
    required this.dayId,
    required this.eventDate,
    required this.amountCents,
  });

  PaymentAllocation copyWith({
    String? passengerId,
    String? passengerNameSnapshot,
    String? dayId,
    CivilDate? eventDate,
    int? amountCents,
  }) {
    return PaymentAllocation(
      passengerId: passengerId ?? this.passengerId,
      passengerNameSnapshot:
          passengerNameSnapshot ?? this.passengerNameSnapshot,
      dayId: dayId ?? this.dayId,
      eventDate: eventDate ?? this.eventDate,
      amountCents: amountCents ?? this.amountCents,
    );
  }

  Map<String, dynamic> toJson() => {
    'passengerId': passengerId,
    'passengerNameSnapshot': passengerNameSnapshot,
    'dayId': dayId,
    'eventDate': eventDate.value,
    'amountCents': amountCents,
  };

  factory PaymentAllocation.fromJson(Map<String, dynamic> json) {
    final eventDate = CivilDate.tryParse(json['eventDate'] as String?);
    if (eventDate == null) {
      throw FormatException(
        'PaymentAllocation.eventDate inválida ou ausente '
        '(esperado YYYY-MM-DD).',
      );
    }
    return PaymentAllocation(
      passengerId: json['passengerId'] as String? ?? '',
      passengerNameSnapshot: json['passengerNameSnapshot'] as String? ?? '',
      dayId: json['dayId'] as String? ?? '',
      eventDate: eventDate,
      amountCents: (json['amountCents'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Especificação de alocação enviada pela UI / repositório antes da resolução
/// de snapshots e IDs finais no [LocalAppStore].
@immutable
class PaymentAllocationSpec {
  /// Índice do draft de passageiro na criação da passagem.
  final int? passengerDraftIndex;

  /// ID estável do passageiro (obrigatório em pagamentos adicionais).
  final String? passengerId;

  final String dayId;
  final int amountCents;

  const PaymentAllocationSpec({
    this.passengerDraftIndex,
    this.passengerId,
    required this.dayId,
    required this.amountCents,
  });
}

/// Agregações auxiliares sobre [PaymentRecord.allocations] (Etapa B+).
abstract class PaymentAllocationTotals {
  static String key(String passengerId, String dayId) => '$passengerId|$dayId';

  /// Soma apenas alocações explícitas; ignora legado (`allocations == null`).
  static Map<String, int> byPassengerDay(Iterable<PaymentRecord> records) {
    final map = <String, int>{};
    for (final r in records) {
      final list = r.allocations;
      if (list == null || list.isEmpty) continue;
      for (final a in list) {
        final k = key(a.passengerId, a.dayId);
        map[k] = (map[k] ?? 0) + a.amountCents;
      }
    }
    return map;
  }
}

/// Registro individual de um recebimento (uma transação financeira).
///
/// [allocations]:
/// - `null` → legado / destinação histórica desconhecida (não inventar rateio).
/// - `[]` → transação nova ainda sem destinação individual explícita.
/// - não vazia → destinações passageiro/dia da mesma transação.
@immutable
class PaymentRecord {
  /// Identificador estável da transação; nulo em registros legados.
  final String? id;
  final int amountCents;
  final PaymentMethod method;
  final String? receiptPath;
  final String? receiptFileName;
  final String? notes;
  final DateTime? voidedAt;
  final String? voidReason;

  /// Data civil do recebimento; nula quando legada / ainda não informada.
  final CivilDate? paymentDate;

  /// Referência opcional a membro cadastrado (quando houver vínculo estável).
  final String? payerId;

  /// Nome do pagador no momento da transação (snapshot histórico).
  final String? payerNameSnapshot;

  /// Ver documentação da classe sobre `null` vs lista vazia.
  final List<PaymentAllocation>? allocations;

  PaymentRecord({
    this.id,
    required this.amountCents,
    required this.method,
    this.receiptPath,
    this.receiptFileName,
    this.notes,
    this.voidedAt,
    this.voidReason,
    this.paymentDate,
    this.payerId,
    this.payerNameSnapshot,
    this.allocations,
  }) {
    validateAllocations(amountCents, allocations);
  }

  /// Soma das alocações; `0` quando [allocations] é null ou vazia.
  int get allocatedCents {
    final list = allocations;
    if (list == null || list.isEmpty) return 0;
    return list.fold<int>(0, (sum, a) => sum + a.amountCents);
  }

  /// Valor da transação ainda sem destinação individual.
  ///
  /// Para legado (`allocations == null`), retorna o total da transação como
  /// não discriminado (sem inventar rateio).
  int get unallocatedCents {
    if (allocations == null) return amountCents;
    return amountCents - allocatedCents;
  }

  /// Destinação histórica desconhecida (JSON antigo sem o campo).
  bool get hasUnknownAllocations => allocations == null;

  /// Transação nova explicitamente sem destinação individual.
  bool get hasExplicitEmptyAllocations =>
      allocations != null && allocations!.isEmpty;

  /// Possui ao menos uma destinação passageiro/dia.
  bool get hasAllocations => allocations != null && allocations!.isNotEmpty;

  /// Valida soma ≤ total e ausência de pares passageiro/dia duplicados.
  static void validateAllocations(
    int amountCents,
    List<PaymentAllocation>? allocations,
  ) {
    if (allocations == null) return;
    if (amountCents < 0) {
      throw ArgumentError.value(amountCents, 'amountCents', 'deve ser ≥ 0');
    }
    final seen = <String>{};
    var sum = 0;
    for (final a in allocations) {
      if (a.amountCents < 0) {
        throw ArgumentError(
          'Alocação com valor negativo não é permitida (${a.amountCents}).',
        );
      }
      final key = '${a.passengerId}|${a.dayId}';
      if (!seen.add(key)) {
        throw ArgumentError(
          'Combinação passageiro/dia duplicada na mesma transação: $key',
        );
      }
      sum += a.amountCents;
    }
    if (sum > amountCents) {
      throw ArgumentError(
        'Soma das alocações ($sum) ultrapassa o valor da transação ($amountCents).',
      );
    }
  }

  PaymentRecord copyWith({
    String? id,
    int? amountCents,
    PaymentMethod? method,
    String? receiptPath,
    String? receiptFileName,
    String? notes,
    CivilDate? paymentDate,
    String? payerId,
    String? payerNameSnapshot,
    List<PaymentAllocation>? allocations,
    bool clearReceipt = false,
    bool clearPaymentDate = false,
    bool clearPayerId = false,
    bool clearPayerNameSnapshot = false,
    bool clearAllocationsToUnknown = false,
  }) {
    return PaymentRecord(
      id: id ?? this.id,
      amountCents: amountCents ?? this.amountCents,
      method: method ?? this.method,
      receiptPath: clearReceipt ? null : (receiptPath ?? this.receiptPath),
      receiptFileName: clearReceipt
          ? null
          : (receiptFileName ?? this.receiptFileName),
      notes: notes ?? this.notes,
      voidedAt: voidedAt,
      voidReason: voidReason,
      paymentDate: clearPaymentDate ? null : (paymentDate ?? this.paymentDate),
      payerId: clearPayerId ? null : (payerId ?? this.payerId),
      payerNameSnapshot: clearPayerNameSnapshot
          ? null
          : (payerNameSnapshot ?? this.payerNameSnapshot),
      allocations: clearAllocationsToUnknown
          ? null
          : (allocations ?? this.allocations),
    );
  }

  Map<String, dynamic> toJson() => {
    if (id != null) 'id': id,
    'amountCents': amountCents,
    'method': method.name,
    if (receiptPath != null) 'receiptPath': receiptPath,
    if (receiptFileName != null) 'receiptFileName': receiptFileName,
    if (notes != null) 'notes': notes,
    if (voidedAt != null) 'voidedAt': voidedAt!.toIso8601String(),
    if (voidReason != null) 'voidReason': voidReason,
    if (paymentDate != null) 'paymentDate': paymentDate!.value,
    if (payerId != null) 'payerId': payerId,
    if (payerNameSnapshot != null) 'payerNameSnapshot': payerNameSnapshot,
    // Distingue legado (campo ausente) de nova sem alocação (lista vazia).
    if (allocations != null)
      'allocations': allocations!.map((a) => a.toJson()).toList(),
  };

  factory PaymentRecord.fromJson(Map<String, dynamic> json) {
    List<PaymentAllocation>? allocations;
    if (json.containsKey('allocations')) {
      final raw = json['allocations'];
      if (raw == null) {
        allocations = null;
      } else if (raw is List) {
        allocations = raw
            .whereType<Map>()
            .map(
              (e) => PaymentAllocation.fromJson(Map<String, dynamic>.from(e)),
            )
            .toList();
      } else {
        allocations = null;
      }
    } else {
      // JSON legado: ausência do campo = destinação desconhecida.
      allocations = null;
    }

    return PaymentRecord(
      id: json['id'] as String?,
      amountCents: (json['amountCents'] as num?)?.toInt() ?? 0,
      method: PaymentMethod.values.firstWhere(
        (m) => m.name == json['method'],
        orElse: () => PaymentMethod.pix,
      ),
      receiptPath: json['receiptPath'] as String?,
      receiptFileName: json['receiptFileName'] as String?,
      notes: json['notes'] as String?,
      voidedAt: DateTime.tryParse(json['voidedAt'] as String? ?? ''),
      voidReason: json['voidReason'] as String?,
      paymentDate: CivilDate.tryParse(json['paymentDate'] as String?),
      payerId: json['payerId'] as String?,
      payerNameSnapshot: json['payerNameSnapshot'] as String?,
      allocations: allocations,
    );
  }
}

enum FinancialStatus { unpaid, partial, paid, overpaid, notApplicable }

extension FinancialStatusLabel on FinancialStatus {
  String get label => switch (this) {
    FinancialStatus.unpaid => 'Pendente de pagamento',
    FinancialStatus.partial => 'Pagamento parcial',
    FinancialStatus.paid => 'Pago',
    FinancialStatus.overpaid => 'Pago a mais',
    FinancialStatus.notApplicable => 'Isento / N/A',
  };
}

@immutable
class AppUser {
  final String id;
  final String name;
  final String email;
  final UserRole role;
  final String? assignedVehicleId;

  const AppUser({
    required this.id,
    required this.name,
    required this.email,
    required this.role,
    this.assignedVehicleId,
  });

  bool get canViewFinance =>
      role == UserRole.coordinator || role == UserRole.coordinatorHelper;

  bool get canManageEvent => role == UserRole.coordinator;

  bool get canEditOperations =>
      role == UserRole.coordinator || role == UserRole.coordinatorHelper;

  bool canCheckIn(TransportEvent event) {
    if (role == UserRole.coordinator || role == UserRole.coordinatorHelper) {
      return true;
    }
    if (role == UserRole.captain) return event.captainCheckinEnabled;
    return event.helperCheckinEnabled;
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'email': email,
    'role': role.name,
    'assignedVehicleId': assignedVehicleId,
  };

  factory AppUser.fromJson(Map<String, dynamic> json) => AppUser(
    id: json['id'] as String? ?? 'local-user',
    name: json['name'] as String? ?? '',
    email: json['email'] as String? ?? '',
    role: UserRole.values.firstWhere(
      (r) => r.name == json['role'],
      orElse: () => UserRole.coordinator,
    ),
    assignedVehicleId: json['assignedVehicleId'] as String?,
  );
}

@immutable
class TransportEvent {
  final String id;
  final String theme;
  final EventKind kind;
  final EventLifecycle lifecycle;
  final DateTime startDate;
  final DateTime endDate;
  final int dailyFareCents;

  /// Idade mínima (anos completos na data do evento) para cobrança de Colo.
  ///
  /// Abaixo desta idade, Colo pode receber isenção. Igual ou acima, cobra.
  final int minimumPayingAge;
  final DateTime? passageDeadline;
  final DateTime? preliminaryListDeadline;
  final DateTime? finalListDeadline;
  final bool captainCheckinEnabled;
  final bool helperCheckinEnabled;
  final DateTime? deletedAt;

  const TransportEvent({
    required this.id,
    required this.theme,
    required this.kind,
    required this.lifecycle,
    required this.startDate,
    required this.endDate,
    required this.dailyFareCents,
    this.minimumPayingAge = 6,
    this.passageDeadline,
    this.preliminaryListDeadline,
    this.finalListDeadline,
    this.captainCheckinEnabled = true,
    this.helperCheckinEnabled = false,
    this.deletedAt,
  });

  int get dayCount => endDate.difference(startDate).inDays + 1;

  bool get isDeleted => deletedAt != null;

  /// Prazo de passagens como data civil (sem horário/fuso).
  CivilDate? get passageDeadlineCivil => passageDeadline == null
      ? null
      : CivilDate.fromLocalDateTime(passageDeadline!);

  /// Classifica se [asOf] está **após** o prazo de receber passagens.
  ///
  /// - Sem prazo configurado → `false`.
  /// - Sem data confiável ([asOf] nulo) → `false` (não inventa conclusão).
  /// - Data igual ao prazo → dentro do prazo (`false`).
  bool isAfterPassageDeadline(CivilDate? asOf) {
    final limit = passageDeadlineCivil;
    if (limit == null || asOf == null) return false;
    return asOf.isAfter(limit);
  }

  /// Indica se o calendário de **hoje** já passou do prazo operacional do evento.
  /// Não use para classificar uma passagem/pagamento individual — use
  /// [isAfterPassageDeadline] com `registrationDate`/`paymentDate`.
  bool get passageDeadlinePassed =>
      isAfterPassageDeadline(CivilDate.fromLocalDateTime(DateTime.now()));

  TransportEvent copyWith({
    String? theme,
    EventKind? kind,
    EventLifecycle? lifecycle,
    DateTime? startDate,
    DateTime? endDate,
    int? dailyFareCents,
    int? minimumPayingAge,
    DateTime? passageDeadline,
    DateTime? preliminaryListDeadline,
    DateTime? finalListDeadline,
    bool? captainCheckinEnabled,
    bool? helperCheckinEnabled,
    DateTime? deletedAt,
    bool clearPassageDeadline = false,
    bool clearPreliminary = false,
    bool clearFinal = false,
    bool clearDeletedAt = false,
  }) {
    return TransportEvent(
      id: id,
      theme: theme ?? this.theme,
      kind: kind ?? this.kind,
      lifecycle: lifecycle ?? this.lifecycle,
      startDate: startDate ?? this.startDate,
      endDate: endDate ?? this.endDate,
      dailyFareCents: dailyFareCents ?? this.dailyFareCents,
      minimumPayingAge: minimumPayingAge ?? this.minimumPayingAge,
      passageDeadline: clearPassageDeadline
          ? null
          : (passageDeadline ?? this.passageDeadline),
      preliminaryListDeadline: clearPreliminary
          ? null
          : (preliminaryListDeadline ?? this.preliminaryListDeadline),
      finalListDeadline: clearFinal
          ? null
          : (finalListDeadline ?? this.finalListDeadline),
      captainCheckinEnabled:
          captainCheckinEnabled ?? this.captainCheckinEnabled,
      helperCheckinEnabled: helperCheckinEnabled ?? this.helperCheckinEnabled,
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'theme': theme,
    'kind': kind.name,
    'lifecycle': lifecycle.name,
    'startDate': startDate.toIso8601String(),
    'endDate': endDate.toIso8601String(),
    'dailyFareCents': dailyFareCents,
    'minimumPayingAge': minimumPayingAge,
    'passageDeadline': passageDeadline?.toIso8601String(),
    'preliminaryListDeadline': preliminaryListDeadline?.toIso8601String(),
    'finalListDeadline': finalListDeadline?.toIso8601String(),
    'captainCheckinEnabled': captainCheckinEnabled,
    'helperCheckinEnabled': helperCheckinEnabled,
    'deletedAt': deletedAt?.toIso8601String(),
  };

  factory TransportEvent.fromJson(Map<String, dynamic> json) => TransportEvent(
    id: json['id'] as String? ?? '',
    theme: json['theme'] as String? ?? 'Evento sem tema',
    kind: EventKind.values.firstWhere(
      (k) => k.name == json['kind'],
      orElse: () => EventKind.other,
    ),
    lifecycle: EventLifecycle.values.firstWhere(
      (l) => l.name == json['lifecycle'],
      orElse: () => EventLifecycle.open,
    ),
    startDate:
        DateTime.tryParse(json['startDate'] as String? ?? '') ?? DateTime.now(),
    endDate:
        DateTime.tryParse(json['endDate'] as String? ?? '') ?? DateTime.now(),
    dailyFareCents: (json['dailyFareCents'] as num?)?.toInt() ?? 0,
    minimumPayingAge: (json['minimumPayingAge'] as num?)?.toInt() ?? 6,
    passageDeadline: json['passageDeadline'] != null
        ? DateTime.tryParse(json['passageDeadline'] as String)
        : null,
    preliminaryListDeadline: json['preliminaryListDeadline'] != null
        ? DateTime.tryParse(json['preliminaryListDeadline'] as String)
        : null,
    finalListDeadline: json['finalListDeadline'] != null
        ? DateTime.tryParse(json['finalListDeadline'] as String)
        : null,
    captainCheckinEnabled: json['captainCheckinEnabled'] as bool? ?? true,
    helperCheckinEnabled: json['helperCheckinEnabled'] as bool? ?? false,
    deletedAt: json['deletedAt'] != null
        ? DateTime.tryParse(json['deletedAt'] as String)
        : null,
  );
}

@immutable
class EventDay {
  final String id;
  final String eventId;
  final DateTime date;
  final String label;

  const EventDay({
    required this.id,
    required this.eventId,
    required this.date,
    required this.label,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'eventId': eventId,
    'date': date.toIso8601String(),
    'label': label,
  };

  factory EventDay.fromJson(Map<String, dynamic> json) => EventDay(
    id: json['id'] as String? ?? '',
    eventId: json['eventId'] as String? ?? '',
    date: DateTime.tryParse(json['date'] as String? ?? '') ?? DateTime.now(),
    label: json['label'] as String? ?? '',
  );
}

@immutable
class VehicleStop {
  final String id;
  final String name;
  final String? reference;
  final int sequence;

  const VehicleStop({
    required this.id,
    required this.name,
    this.reference,
    required this.sequence,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'reference': reference,
    'sequence': sequence,
  };

  factory VehicleStop.fromJson(Map<String, dynamic> json) => VehicleStop(
    id: json['id'] as String? ?? '',
    name: json['name'] as String? ?? '',
    reference: json['reference'] as String?,
    sequence: (json['sequence'] as num?)?.toInt() ?? 1,
  );

  VehicleStop copyWith({String? name, String? reference, int? sequence}) {
    return VehicleStop(
      id: id,
      name: name ?? this.name,
      reference: reference ?? this.reference,
      sequence: sequence ?? this.sequence,
    );
  }
}

@immutable
class Vehicle {
  final String id;
  final String eventId;
  final String name;
  final VehicleType type;
  final int physicalCapacity;
  final int localCapacity;
  final List<VehicleStop> stops;
  // Remote projection only. Local schedules remain owned by LocalAppStore.
  final List<VehicleDaySchedule> remoteDepartureSchedules;
  final String? captainPassengerId;
  final String? captainPersonId;
  final String? captainName;
  final String? helperPassengerId;
  final String? helperPersonId;
  final String? helperName;

  const Vehicle({
    required this.id,
    required this.eventId,
    required this.name,
    this.type = VehicleType.bus,
    required this.physicalCapacity,
    required this.localCapacity,
    this.stops = const [],
    this.remoteDepartureSchedules = const [],
    this.captainPassengerId,
    this.captainPersonId,
    this.captainName,
    this.helperPassengerId,
    this.helperPersonId,
    this.helperName,
  });

  int get capacity => localCapacity;

  VehicleDaySchedule? remoteDepartureFor(String dayId) => remoteDepartureSchedules.where((s) => s.dayId == dayId).firstOrNull;

  bool isCaptainPassenger(Passenger p) =>
      (captainPersonId != null &&
          p.personId != null &&
          captainPersonId == p.personId) ||
      (captainPassengerId != null && captainPassengerId == p.id);

  bool isHelperPassenger(Passenger p) =>
      (helperPersonId != null &&
          p.personId != null &&
          helperPersonId == p.personId) ||
      (helperPassengerId != null && helperPassengerId == p.id);

  Vehicle copyWith({
    String? name,
    VehicleType? type,
    int? physicalCapacity,
    int? localCapacity,
    List<VehicleStop>? stops,
    String? captainPassengerId,
    String? captainPersonId,
    String? captainName,
    String? helperPassengerId,
    String? helperPersonId,
    String? helperName,
    bool clearCaptain = false,
    bool clearHelper = false,
  }) {
    return Vehicle(
      id: id,
      eventId: eventId,
      name: name ?? this.name,
      type: type ?? this.type,
      physicalCapacity: physicalCapacity ?? this.physicalCapacity,
      localCapacity: localCapacity ?? this.localCapacity,
      stops: stops ?? this.stops,
      remoteDepartureSchedules: remoteDepartureSchedules,
      captainPassengerId: clearCaptain
          ? null
          : (captainPassengerId ?? this.captainPassengerId),
      captainPersonId: clearCaptain
          ? null
          : (captainPersonId ?? this.captainPersonId),
      captainName: clearCaptain ? null : (captainName ?? this.captainName),
      helperPassengerId: clearHelper
          ? null
          : (helperPassengerId ?? this.helperPassengerId),
      helperPersonId: clearHelper
          ? null
          : (helperPersonId ?? this.helperPersonId),
      helperName: clearHelper ? null : (helperName ?? this.helperName),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'eventId': eventId,
    'name': name,
    'type': type.name,
    'physicalCapacity': physicalCapacity,
    'localCapacity': localCapacity,
    'stops': stops.map((s) => s.toJson()).toList(),
    'captainPassengerId': captainPassengerId,
    'captainPersonId': captainPersonId,
    'captainName': captainName,
    'helperPassengerId': helperPassengerId,
    'helperPersonId': helperPersonId,
    'helperName': helperName,
  };

  factory Vehicle.fromJson(Map<String, dynamic> json) {
    final rawStops = json['stops'] as List?;
    final parsedStops =
        rawStops
            ?.whereType<Map<String, dynamic>>()
            .map(VehicleStop.fromJson)
            .toList() ??
        <VehicleStop>[];
    parsedStops.sort((a, b) => a.sequence.compareTo(b.sequence));

    return Vehicle(
      id: json['id'] as String? ?? '',
      eventId: json['eventId'] as String? ?? '',
      name: json['name'] as String? ?? '',
      type: VehicleType.values.firstWhere(
        (t) => t.name == json['type'],
        orElse: () => VehicleType.bus,
      ),
      physicalCapacity:
          (json['physicalCapacity'] as num?)?.toInt() ??
          (json['capacity'] as num?)?.toInt() ??
          0,
      localCapacity:
          (json['localCapacity'] as num?)?.toInt() ??
          (json['capacity'] as num?)?.toInt() ??
          0,
      stops: parsedStops,
      captainPassengerId:
          json['captainPassengerId'] as String? ??
          json['captain_passenger_id'] as String?,
      captainPersonId:
          json['captainPersonId'] as String? ??
          json['operational_captain_person_id'] as String?,
      captainName:
          json['captainName'] as String? ?? json['captain_name'] as String?,
      helperPassengerId:
          json['helperPassengerId'] as String? ??
          json['helper_passenger_id'] as String?,
      helperPersonId:
          json['helperPersonId'] as String? ??
          json['operational_helper_person_id'] as String?,
      helperName:
          json['helperName'] as String? ?? json['helper_name'] as String?,
    );
  }
}

@immutable
class EventStaffMember {
  final String? userId;
  final String fullName;
  final String email;
  final UserRole role;
  final String? assignedVehicleId;
  final String? assignedVehicleName;
  final String? personId;
  final bool canManageAllocations;
  final bool canViewFinancial;

  const EventStaffMember({
    this.userId,
    required this.fullName,
    this.email = '',
    required this.role,
    this.assignedVehicleId,
    this.assignedVehicleName,
    this.personId,
    this.canManageAllocations = true,
    this.canViewFinancial = false,
  });

  EventStaffMember copyWith({
    String? userId,
    String? fullName,
    String? email,
    UserRole? role,
    String? assignedVehicleId,
    String? assignedVehicleName,
    String? personId,
    bool? canManageAllocations,
    bool? canViewFinancial,
  }) {
    return EventStaffMember(
      userId: userId ?? this.userId,
      fullName: fullName ?? this.fullName,
      email: email ?? this.email,
      role: role ?? this.role,
      assignedVehicleId: assignedVehicleId ?? this.assignedVehicleId,
      assignedVehicleName: assignedVehicleName ?? this.assignedVehicleName,
      personId: personId ?? this.personId,
      canManageAllocations: canManageAllocations ?? this.canManageAllocations,
      canViewFinancial: canViewFinancial ?? this.canViewFinancial,
    );
  }

  Map<String, dynamic> toJson() => {
    'userId': userId,
    'fullName': fullName,
    'email': email,
    'role': role.name,
    'assignedVehicleId': assignedVehicleId,
    'assignedVehicleName': assignedVehicleName,
    'personId': personId,
    'canManageAllocations': canManageAllocations,
    'canViewFinancial': canViewFinancial,
  };

  factory EventStaffMember.fromJson(Map<String, dynamic> json) {
    return EventStaffMember(
      userId: json['userId'] as String? ?? json['user_id'] as String?,
      fullName:
          json['fullName'] as String? ??
          json['full_name'] as String? ??
          'Membro',
      email: json['email'] as String? ?? '',
      role: parseRole(json['role']),
      assignedVehicleId:
          json['assignedVehicleId'] as String? ??
          json['assigned_vehicle_id'] as String?,
      assignedVehicleName:
          json['assignedVehicleName'] as String? ??
          json['assigned_vehicle_name'] as String?,
      personId: json['personId'] as String? ?? json['person_id'] as String?,
      canManageAllocations:
          json['canManageAllocations'] as bool? ??
          json['can_manage_allocations'] as bool? ??
          true,
      canViewFinancial:
          json['canViewFinancial'] as bool? ??
          json['can_view_financial'] as bool? ??
          false,
    );
  }

  static UserRole parseRole(dynamic role) {
    final str = role.toString().toUpperCase().replaceAll('USERROLE.', '');
    if (str.contains('COORDINATOR_HELPER') || str == 'COORDINATORHELPER') {
      return UserRole.coordinatorHelper;
    }
    if (str.contains('BUS_CAPTAIN') || str == 'CAPTAIN') {
      return UserRole.captain;
    }
    if (str.contains('CAPTAIN_HELPER') ||
        str == 'CAPTAINHELPER' ||
        str == 'HELPER') {
      return UserRole.captainHelper;
    }
    return UserRole.coordinator;
  }
}

@immutable
class PersonMemory {
  final String fullName;
  final String? documentType;
  final String? documentNumber;
  final DateTime? birthDate;
  final String? responsibleName;

  const PersonMemory({
    required this.fullName,
    this.documentType,
    this.documentNumber,
    this.birthDate,
    this.responsibleName,
  });

  Map<String, dynamic> toJson() => {
    'fullName': fullName,
    'documentType': documentType,
    'documentNumber': documentNumber,
    'birthDate': birthDate?.toIso8601String(),
    'responsibleName': responsibleName,
  };

  factory PersonMemory.fromJson(Map<String, dynamic> json) => PersonMemory(
    fullName: json['fullName'] as String? ?? '',
    documentType: json['documentType'] as String?,
    documentNumber: json['documentNumber'] as String?,
    birthDate: json['birthDate'] != null
        ? DateTime.tryParse(json['birthDate'] as String)
        : null,
    responsibleName: json['responsibleName'] as String?,
  );
}

@immutable
class Passenger {
  final String id;
  final String? personId;
  final String eventId;
  final String passageId;
  final String name;
  final String? documentType;
  final String? documentNumber;
  final DateTime? birthDate;
  final PassengerCategory category;
  final String? responsibleName;

  /// Fonte de verdade do vínculo COLO → responsável (mesma passagem).
  final String? responsiblePassengerId;
  final List<String> dayIds;

  const Passenger({
    required this.id,
    this.personId,
    required this.eventId,
    required this.passageId,
    required this.name,
    this.documentType,
    this.documentNumber,
    this.birthDate,
    this.category = PassengerCategory.adult,
    this.responsibleName,
    this.responsiblePassengerId,
    required this.dayIds,
  });

  /// Cobrança com contexto do evento (idade do Colo na data do evento).
  bool isPayingForEvent(TransportEvent event) =>
      PassengerDomain.isPayingPassenger(
        category,
        birthDate: birthDate,
        eventDate: PassengerDomain.eventReferenceDate(event),
        minimumPayingAge: event.minimumPayingAge,
      );

  /// Sem contexto do evento: Colo **não** recebe isenção automática.
  bool get isPayingPassenger =>
      PassengerDomain.isPayingPassenger(category, birthDate: birthDate);
  /// Context belongs to the passenger's own event; never borrow an exemption
  /// from another event or from an unavailable event feed.
  bool occupiesSeatForEvent(TransportEvent? event) =>
      event == null || event.id != eventId
          ? true
          : PassengerDomain.occupiesSeatInContext(
              category,
              birthDate: birthDate,
              eventDate: PassengerDomain.eventReferenceDate(event),
              minimumPayingAge: event.minimumPayingAge,
            );

  bool get occupiesSeat => PassengerDomain.occupiesSeat(category);
  bool get needsResponsible => PassengerDomain.needsResponsible(category);
  bool get missingDocument =>
      documentNumber == null || documentNumber!.trim().isEmpty;
  bool get missingResponsible {
    if (category == PassengerCategory.colo) {
      return responsiblePassengerId == null ||
          responsiblePassengerId!.trim().isEmpty;
    }
    return needsResponsible &&
        (responsibleName == null || responsibleName!.trim().isEmpty);
  }

  bool get hasDataPending => missingDocument || missingResponsible;

  Passenger copyWith({
    String? personId,
    String? name,
    String? documentType,
    String? documentNumber,
    DateTime? birthDate,
    bool clearBirthDate = false,
    PassengerCategory? category,
    String? responsibleName,
    bool clearResponsibleName = false,
    String? responsiblePassengerId,
    bool clearResponsiblePassengerId = false,
    List<String>? dayIds,
    String? passageId,
  }) {
    return Passenger(
      id: id,
      personId: personId ?? this.personId,
      eventId: eventId,
      passageId: passageId ?? this.passageId,
      name: name ?? this.name,
      documentType: documentType ?? this.documentType,
      documentNumber: documentNumber ?? this.documentNumber,
      birthDate: clearBirthDate ? null : (birthDate ?? this.birthDate),
      category: category ?? this.category,
      responsibleName: clearResponsibleName
          ? null
          : (responsibleName ?? this.responsibleName),
      responsiblePassengerId: clearResponsiblePassengerId
          ? null
          : (responsiblePassengerId ?? this.responsiblePassengerId),
      dayIds: dayIds ?? this.dayIds,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'personId': personId,
    'eventId': eventId,
    'passageId': passageId,
    'name': name,
    'documentType': documentType,
    'documentNumber': documentNumber,
    'birthDate': birthDate?.toIso8601String(),
    'category': category.name,
    'responsibleName': responsibleName,
    'responsiblePassengerId': responsiblePassengerId,
    'dayIds': dayIds,
  };

  factory Passenger.fromJson(Map<String, dynamic> json) {
    final rawCategory = json['category'] as String?;
    // Dados fictícios legados: "exempt" deixa de existir — trata como adulto
    // pagante até reseed (schema v3). Não é caminho de produção remota.
    final category = switch (rawCategory) {
      'colo' => PassengerCategory.colo,
      'minor' => PassengerCategory.minor,
      'student' => PassengerCategory.student,
      'exempt' => PassengerCategory.adult,
      _ => PassengerCategory.adult,
    };
    return Passenger(
      id: json['id'] as String? ?? '',
      personId: json['personId'] as String? ?? json['person_id'] as String?,
      eventId: json['eventId'] as String? ?? '',
      passageId: json['passageId'] as String? ?? '',
      name: json['name'] as String? ?? '',
      documentType: json['documentType'] as String?,
      documentNumber: json['documentNumber'] as String?,
      birthDate: json['birthDate'] != null
          ? DateTime.tryParse(json['birthDate'] as String)
          : null,
      category: category,
      responsibleName: json['responsibleName'] as String?,
      responsiblePassengerId: json['responsiblePassengerId'] as String?,
      dayIds:
          (json['dayIds'] as List?)?.whereType<String>().toList() ?? const [],
    );
  }
}

@immutable
class Allocation {
  final String id;
  final String passengerId;
  final String vehicleId;
  final String dayId;
  final int position;
  final AllocationStatus status;
  final String? relocatedToVehicleId;
  final String? substitutePassengerId;
  final String? replacedPassengerId;
  final String? stopId;

  const Allocation({
    required this.id,
    required this.passengerId,
    required this.vehicleId,
    required this.dayId,
    required this.position,
    this.status = AllocationStatus.active,
    this.relocatedToVehicleId,
    this.substitutePassengerId,
    this.replacedPassengerId,
    this.stopId,
  });

  bool get isActive => status == AllocationStatus.active;

  Allocation copyWith({
    AllocationStatus? status,
    int? position,
    String? relocatedToVehicleId,
    String? substitutePassengerId,
    String? replacedPassengerId,
    String? vehicleId,
    String? stopId,
    bool clearStopId = false,
  }) {
    return Allocation(
      id: id,
      passengerId: passengerId,
      vehicleId: vehicleId ?? this.vehicleId,
      dayId: dayId,
      position: position ?? this.position,
      status: status ?? this.status,
      relocatedToVehicleId: relocatedToVehicleId ?? this.relocatedToVehicleId,
      substitutePassengerId:
          substitutePassengerId ?? this.substitutePassengerId,
      replacedPassengerId: replacedPassengerId ?? this.replacedPassengerId,
      stopId: clearStopId ? null : (stopId ?? this.stopId),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'passengerId': passengerId,
    'vehicleId': vehicleId,
    'dayId': dayId,
    'position': position,
    'status': status.name,
    'relocatedToVehicleId': relocatedToVehicleId,
    'substitutePassengerId': substitutePassengerId,
    'replacedPassengerId': replacedPassengerId,
    'stopId': stopId,
  };

  factory Allocation.fromJson(Map<String, dynamic> json) => Allocation(
    id: json['id'] as String? ?? '',
    passengerId: json['passengerId'] as String? ?? '',
    vehicleId: json['vehicleId'] as String? ?? '',
    dayId: json['dayId'] as String? ?? '',
    position: (json['position'] as num?)?.toInt() ?? 0,
    status: AllocationStatus.values.firstWhere(
      (s) => s.name == json['status'],
      orElse: () => AllocationStatus.active,
    ),
    relocatedToVehicleId: json['relocatedToVehicleId'] as String?,
    substitutePassengerId: json['substitutePassengerId'] as String?,
    replacedPassengerId: json['replacedPassengerId'] as String?,
    stopId: json['stopId'] as String?,
  );
}

/// Resultado explícito de um trecho de check-in (ida ou volta).
///
/// Ausência de [CheckInRecord] = pendente. Registros legados sem [outcome]
/// no JSON são tratados como [attended] (nunca como ausência).
enum CheckInOutcome {
  /// Compareceu / retornou.
  attended,

  /// Não embarcou / não retornou.
  absent,
}

/// Estado derivado do trecho para UI e regras.
enum CheckInSegmentStatus { pending, attended, absent }

@immutable
class CheckInRecord {
  final String allocationId;
  final String direction;
  final DateTime at;

  /// Comparecimento ou ausência. Padrão [attended] para compatibilidade.
  final CheckInOutcome outcome;

  const CheckInRecord({
    required this.allocationId,
    required this.direction,
    required this.at,
    this.outcome = CheckInOutcome.attended,
  });

  bool get isAttended => outcome == CheckInOutcome.attended;
  bool get isAbsent => outcome == CheckInOutcome.absent;

  CheckInSegmentStatus get segmentStatus =>
      isAbsent ? CheckInSegmentStatus.absent : CheckInSegmentStatus.attended;

  Map<String, dynamic> toJson() => {
    'allocationId': allocationId,
    'direction': direction,
    'at': at.toIso8601String(),
    'outcome': outcome.name,
  };

  factory CheckInRecord.fromJson(Map<String, dynamic> json) {
    final rawOutcome = json['outcome'] as String?;
    // Legado sem campo: sempre comparecimento confirmado (nunca ausência).
    final outcome = rawOutcome == CheckInOutcome.absent.name
        ? CheckInOutcome.absent
        : CheckInOutcome.attended;
    return CheckInRecord(
      allocationId: json['allocationId'] as String? ?? '',
      direction: json['direction'] as String? ?? 'OUTBOUND',
      at: DateTime.tryParse(json['at'] as String? ?? '') ?? DateTime.now(),
      outcome: outcome,
    );
  }
}

@immutable
class PassageGroup {
  final String id;
  final String eventId;
  final String buyerName;
  final List<String> passengerIds;
  final int paidCents;
  final PaymentMethod paymentMethod;
  final List<String> receiptNotes;
  final DateTime createdAt;

  /// Data civil de cadastro informada pelo usuário (negócio).
  /// Independente de [createdAt]. Nula em registros legados sem informação.
  final CivilDate? registrationDate;
  final bool deadlineBypass;

  /// Registros individuais de recebimento (valor + método).
  /// Quando vazio, o recebimento foi registrado antes da funcionalidade de rastreamento
  /// por método e `paidCents` é a fonte de verdade sem método conhecido.
  final List<PaymentRecord> paymentRecords;

  /// Histórico estornado, separado da receita e de todos os cálculos ativos.
  final List<PaymentRecord> voidedPaymentRecords;
  final List<String> receiptPaths;

  const PassageGroup({
    required this.id,
    required this.eventId,
    required this.buyerName,
    required this.passengerIds,
    required this.paidCents,
    this.paymentMethod = PaymentMethod.pix,
    this.receiptNotes = const [],
    required this.createdAt,
    this.registrationDate,
    this.deadlineBypass = false,
    this.paymentRecords = const [],
    this.voidedPaymentRecords = const [],
    this.receiptPaths = const [],
  });

  PassageGroup copyWith({
    String? buyerName,
    List<String>? passengerIds,
    int? paidCents,
    PaymentMethod? paymentMethod,
    List<String>? receiptNotes,
    CivilDate? registrationDate,
    bool? deadlineBypass,
    List<PaymentRecord>? paymentRecords,
    List<PaymentRecord>? voidedPaymentRecords,
    List<String>? receiptPaths,
    bool clearRegistrationDate = false,
  }) {
    return PassageGroup(
      id: id,
      eventId: eventId,
      buyerName: buyerName ?? this.buyerName,
      passengerIds: passengerIds ?? this.passengerIds,
      paidCents: paidCents ?? this.paidCents,
      paymentMethod: paymentMethod ?? this.paymentMethod,
      receiptNotes: receiptNotes ?? this.receiptNotes,
      createdAt: createdAt,
      registrationDate: clearRegistrationDate
          ? null
          : (registrationDate ?? this.registrationDate),
      deadlineBypass: deadlineBypass ?? this.deadlineBypass,
      paymentRecords: paymentRecords ?? this.paymentRecords,
      voidedPaymentRecords: voidedPaymentRecords ?? this.voidedPaymentRecords,
      receiptPaths: receiptPaths ?? this.receiptPaths,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'eventId': eventId,
    'buyerName': buyerName,
    'passengerIds': passengerIds,
    'paidCents': paidCents,
    'paymentMethod': paymentMethod.name,
    'receiptNotes': receiptNotes,
    'createdAt': createdAt.toIso8601String(),
    if (registrationDate != null) 'registrationDate': registrationDate!.value,
    'deadlineBypass': deadlineBypass,
    'paymentRecords': paymentRecords.map((r) => r.toJson()).toList(),
    if (voidedPaymentRecords.isNotEmpty)
      'voidedPaymentRecords': voidedPaymentRecords.map((r) => r.toJson()).toList(),
    if (receiptPaths.isNotEmpty) 'receiptPaths': receiptPaths,
  };

  factory PassageGroup.fromJson(Map<String, dynamic> json) => PassageGroup(
    id: json['id'] as String? ?? '',
    eventId: json['eventId'] as String? ?? '',
    buyerName: json['buyerName'] as String? ?? '',
    passengerIds:
        (json['passengerIds'] as List?)?.whereType<String>().toList() ??
        const [],
    paidCents: (json['paidCents'] as num?)?.toInt() ?? 0,
    paymentMethod: PaymentMethod.values.firstWhere(
      (m) => m.name == json['paymentMethod'],
      orElse: () => PaymentMethod.pix,
    ),
    receiptNotes:
        (json['receiptNotes'] as List?)?.whereType<String>().toList() ??
        const [],
    createdAt:
        DateTime.tryParse(json['createdAt'] as String? ?? '') ?? DateTime.now(),
    registrationDate: CivilDate.tryParse(json['registrationDate'] as String?),
    deadlineBypass: json['deadlineBypass'] as bool? ?? false,
    paymentRecords:
        (json['paymentRecords'] as List?)
            ?.whereType<Map>()
            .map((e) => PaymentRecord.fromJson(Map<String, dynamic>.from(e)))
            .toList() ??
        const [],
    voidedPaymentRecords:
        (json['voidedPaymentRecords'] as List?)
            ?.whereType<Map>()
            .map((e) => PaymentRecord.fromJson(Map<String, dynamic>.from(e)))
            .toList() ??
        const [],
    receiptPaths:
        (json['receiptPaths'] as List?)?.whereType<String>().toList() ??
        const [],
  );
}

@immutable
class VehicleDayStats {
  final String vehicleId;
  final String vehicleName;
  final String dayId;
  final String dayLabel;

  /// Vagas efetivamente ocupadas (`occupiesSeat`), não o total de pessoas.
  final int occupied;
  final int capacity;

  /// Todos os passageiros com alocação ativa (inclui COLO).
  final int peopleTransported;

  /// Passageiros COLO com alocação ativa neste veículo/dia.
  final int coloCount;

  const VehicleDayStats({
    required this.vehicleId,
    required this.vehicleName,
    required this.dayId,
    required this.dayLabel,
    required this.occupied,
    required this.capacity,
    this.peopleTransported = 0,
    this.coloCount = 0,
  });

  int get availableSeats {
    final free = capacity - occupied;
    return free < 0 ? 0 : free;
  }

  double get ratio => capacity == 0 ? 0 : occupied / capacity;
}

/// Grupo operacional responsável + COLOs ativos no mesmo dia (realocação/desistência).
@immutable
class AllocationTravelGroup {
  final String dayId;
  final String vehicleId;
  final String responsiblePassengerId;
  final String responsibleName;
  final List<String> allocationIds;
  final List<String> passengerIds;
  final List<String> passengerNames;
  final int seatsOccupied;
  final int peopleCount;

  const AllocationTravelGroup({
    required this.dayId,
    required this.vehicleId,
    required this.responsiblePassengerId,
    required this.responsibleName,
    required this.allocationIds,
    required this.passengerIds,
    required this.passengerNames,
    required this.seatsOccupied,
    required this.peopleCount,
  });
}

/// Programação de saída de um veículo em um dia específico do evento.
///
/// Unicidade lógica: no máximo um registro por (`vehicleId`, `dayId`).
/// [departureMinutes] é o horário local de saída em minutos desde meia-noite
/// (0–1439). Ausência de registro = horário não configurado (sem default).
@immutable
class VehicleDaySchedule {
  static const int minDepartureMinutes = 0;
  static const int maxDepartureMinutes = 1439;

  final String vehicleId;
  final String dayId;

  /// Minutos desde meia-noite (ex.: 06:00 → 360).
  final int departureMinutes;

  const VehicleDaySchedule({
    required this.vehicleId,
    required this.dayId,
    required this.departureMinutes,
  }) : assert(
         departureMinutes >= minDepartureMinutes &&
             departureMinutes <= maxDepartureMinutes,
       );

  /// Rótulo `HH:mm` do horário configurado.
  String get departureLabel => formatDepartureMinutes(departureMinutes);

  static bool isValidDepartureMinutes(int minutes) =>
      minutes >= minDepartureMinutes && minutes <= maxDepartureMinutes;

  static String formatDepartureMinutes(int minutes) {
    if (!isValidDepartureMinutes(minutes)) {
      throw ArgumentError.value(
        minutes,
        'minutes',
        'deve estar entre $minDepartureMinutes e $maxDepartureMinutes',
      );
    }
    final h = minutes ~/ 60;
    final m = minutes % 60;
    return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
  }

  /// Converte `HH:mm` em minutos desde meia-noite, ou null se inválido.
  static int? tryParseDepartureLabel(String raw) {
    final trimmed = raw.trim();
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(trimmed);
    if (match == null) return null;
    final h = int.tryParse(match.group(1)!);
    final m = int.tryParse(match.group(2)!);
    if (h == null || m == null) return null;
    if (h < 0 || h > 23 || m < 0 || m > 59) return null;
    final minutes = h * 60 + m;
    return isValidDepartureMinutes(minutes) ? minutes : null;
  }

  static int timeOfDayToMinutes(int hour, int minute) => hour * 60 + minute;

  VehicleDaySchedule copyWith({int? departureMinutes}) {
    return VehicleDaySchedule(
      vehicleId: vehicleId,
      dayId: dayId,
      departureMinutes: departureMinutes ?? this.departureMinutes,
    );
  }

  Map<String, dynamic> toJson() => {
    'vehicleId': vehicleId,
    'dayId': dayId,
    'departureMinutes': departureMinutes,
  };

  factory VehicleDaySchedule.fromJson(Map<String, dynamic> json) {
    final minutes = (json['departureMinutes'] as num?)?.toInt();
    if (minutes == null || !isValidDepartureMinutes(minutes)) {
      throw FormatException(
        'departureMinutes inválido: ${json['departureMinutes']}',
      );
    }
    return VehicleDaySchedule(
      vehicleId: json['vehicleId'] as String? ?? '',
      dayId: json['dayId'] as String? ?? '',
      departureMinutes: minutes,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VehicleDaySchedule &&
          vehicleId == other.vehicleId &&
          dayId == other.dayId &&
          departureMinutes == other.departureMinutes;

  @override
  int get hashCode => Object.hash(vehicleId, dayId, departureMinutes);
}

@immutable
class DayCount {
  final String dayId;
  final String label;
  final int passengers;

  const DayCount({
    required this.dayId,
    required this.label,
    required this.passengers,
  });
}

@immutable
class FinanceSummary {
  final int expectedCents;
  final int paidCents;

  const FinanceSummary({required this.expectedCents, required this.paidCents});

  int get pendingCents => (expectedCents - paidCents).clamp(0, expectedCents);
}

/// Resumo financeiro detalhado por método de pagamento.
@immutable
class FinanceSummaryByMethod {
  final int pixCents;
  final int cashCents;

  /// Recebimentos sem método rastreado (passagens antigas ou criadas sem registro individual).
  final int unknownCents;

  const FinanceSummaryByMethod({
    required this.pixCents,
    required this.cashCents,
    required this.unknownCents,
  });

  int get totalCents => pixCents + cashCents + unknownCents;
  bool get hasUnknown => unknownCents > 0;
  bool get hasMultipleMethods =>
      (pixCents > 0 ? 1 : 0) +
          (cashCents > 0 ? 1 : 0) +
          (unknownCents > 0 ? 1 : 0) >
      1;
}

@immutable
class ActivityEntry {
  final String id;
  final String eventId;
  final String message;
  final DateTime at;
  final String actorName;

  const ActivityEntry({
    required this.id,
    required this.eventId,
    required this.message,
    required this.at,
    required this.actorName,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'eventId': eventId,
    'message': message,
    'at': at.toIso8601String(),
    'actorName': actorName,
  };

  factory ActivityEntry.fromJson(Map<String, dynamic> json) => ActivityEntry(
    id: json['id'] as String? ?? '',
    eventId: json['eventId'] as String? ?? '',
    message: json['message'] as String? ?? '',
    at: DateTime.tryParse(json['at'] as String? ?? '') ?? DateTime.now(),
    actorName: json['actorName'] as String? ?? 'Sistema',
  );
}

class StoreResult {
  final bool ok;
  final String message;
  final bool needsConfirm;
  final String? errorCode;

  const StoreResult.ok([this.message = 'OK'])
    : ok = true,
      needsConfirm = false,
      errorCode = null;

  const StoreResult.error(this.message, {this.errorCode})
    : ok = false,
      needsConfirm = false;

  const StoreResult.confirm(this.message)
    : ok = false,
      needsConfirm = true,
      errorCode = null;
}

@immutable
class EventDeletionImpact {
  final String eventTheme;
  final int passengerCount;
  final int passageCount;
  final int vehicleCount;
  final int allocationCount;
  final int checkInCount;
  final int paidCents;
  final bool hasFinancialRecords;
  final int paymentCount;
  final int receiptCount;
  final int staffCount;

  const EventDeletionImpact({
    required this.eventTheme,
    required this.passengerCount,
    required this.passageCount,
    required this.vehicleCount,
    required this.allocationCount,
    required this.checkInCount,
    required this.paidCents,
    required this.hasFinancialRecords,
    this.paymentCount = 0,
    this.receiptCount = 0,
    this.staffCount = 0,
  });
}

@immutable
class PassengerDraft {
  /// ID do passageiro existente (modo edição). Null = novo passageiro.
  final String? id;
  final String name;
  final String? documentType;
  final String? documentNumber;
  final DateTime? birthDate;
  final PassengerCategory category;
  final String? responsibleName;
  final String? responsiblePassengerId;
  final List<String> dayIds;

  const PassengerDraft({
    this.id,
    required this.name,
    this.documentType,
    this.documentNumber,
    this.birthDate,
    this.category = PassengerCategory.adult,
    this.responsibleName,
    this.responsiblePassengerId,
    required this.dayIds,
  });

  /// Cobrança com contexto do evento (idade do Colo na data do evento).
  bool isPayingForEvent(TransportEvent event) =>
      PassengerDomain.isPayingPassenger(
        category,
        birthDate: birthDate,
        eventDate: PassengerDomain.eventReferenceDate(event),
        minimumPayingAge: event.minimumPayingAge,
      );

  /// Sem contexto do evento: Colo **não** recebe isenção automática.
  bool get isPayingPassenger =>
      PassengerDomain.isPayingPassenger(category, birthDate: birthDate);
  /// A draft has no persisted event ID; the caller must supply its event.
  bool occupiesSeatForEvent(TransportEvent? event) =>
      PassengerDomain.occupiesSeatInContext(
        category,
        birthDate: birthDate,
        eventDate: event == null
            ? null
            : PassengerDomain.eventReferenceDate(event),
        minimumPayingAge: event?.minimumPayingAge,
      );

  bool get occupiesSeat => PassengerDomain.occupiesSeat(category);
  bool get needsResponsible => PassengerDomain.needsResponsible(category);
}
