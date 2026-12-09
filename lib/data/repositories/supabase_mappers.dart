import '../../core/utils/document_type_codec.dart';
import '../../domain/models.dart';

String pgEventType(EventKind kind) => switch (kind) {
  EventKind.circuitAssembly => 'CIRCUIT_ASSEMBLY',
  EventKind.regionalConvention => 'REGIONAL_CONVENTION',
  EventKind.other => 'OTHER',
};

EventKind eventKindFromPg(Object? value) {
  switch ('$value'.toUpperCase()) {
    case 'CIRCUIT_ASSEMBLY':
      return EventKind.circuitAssembly;
    case 'REGIONAL_CONVENTION':
      return EventKind.regionalConvention;
    default:
      return EventKind.other;
  }
}

String pgEventStatus(TransportEvent event) {
  if (event.isDeleted) return 'ARCHIVED';
  return switch (event.lifecycle) {
    EventLifecycle.draft => 'DRAFT',
    EventLifecycle.open => 'OPEN',
    EventLifecycle.inProgress => 'IN_PROGRESS',
    EventLifecycle.completed => 'COMPLETED',
  };
}

(EventLifecycle, DateTime?) lifecycleFromPg(Object? status, Object? updatedAt) {
  switch ('$status'.toUpperCase()) {
    case 'DRAFT':
      return (EventLifecycle.draft, null);
    case 'IN_PROGRESS':
      return (EventLifecycle.inProgress, null);
    case 'COMPLETED':
    case 'FINALIZED':
      return (EventLifecycle.completed, null);
    case 'ARCHIVED':
      return (
        EventLifecycle.completed,
        DateTime.tryParse('$updatedAt') ?? DateTime.now(),
      );
    default:
      return (EventLifecycle.open, null);
  }
}

String pgVehicleType(VehicleType type) =>
    type == VehicleType.car ? 'CAR' : 'BUS';

VehicleType vehicleTypeFromPg(Object? value) =>
    '$value'.toUpperCase() == 'CAR' ? VehicleType.car : VehicleType.bus;

String pgPassengerCategory(PassengerCategory c) => switch (c) {
  PassengerCategory.adult => 'ADULT',
  PassengerCategory.student => 'STUDENT',
  PassengerCategory.minor => 'MINOR',
  PassengerCategory.colo => 'COLO',
};

/// Indica schema/dados remotos incompatíveis com o domínio local atual.
///
/// Impede conversões silenciosas (ex.: `EXEMPT` → adulto pagante) enquanto o
/// backend Supabase não for atualizado para COLO.
class RemoteSchemaIncompatibleException implements Exception {
  final String message;

  const RemoteSchemaIncompatibleException(this.message);

  static const code = 'REMOTE_SCHEMA_INCOMPATIBLE';

  @override
  String toString() => '$code: $message';
}

/// Verifica se o valor remoto corresponde à categoria legada depreciada `EXEMPT`.
///
/// `EXEMPT` não é equivalente a `COLO` e nunca deve ser convertido automaticamente.
bool isLegacyExemptCategory(Object? value) =>
    '${value ?? ''}'.trim().toUpperCase() == 'EXEMPT';

PassengerCategory passengerCategoryFromPg(Object? value) {
  switch ('${value ?? ''}'.trim().toUpperCase()) {
    case 'ADULT':
      return PassengerCategory.adult;
    case 'STUDENT':
      return PassengerCategory.student;
    case 'MINOR':
      return PassengerCategory.minor;
    case 'COLO':
      return PassengerCategory.colo;
    case 'EXEMPT':
      throw const RemoteSchemaIncompatibleException(
        'Categoria remota legada EXEMPT está depreciada e não é mapeada '
        'automaticamente para COLO nem para adulto pagante. '
        'Revise e classifique o registro legado explicitamente.',
      );
    default:
      throw RemoteSchemaIncompatibleException(
        'Categoria remota desconhecida "$value". '
        'Atualize o schema Supabase ou corrija o registro antes de continuar.',
      );
  }
}

String pgCheckInOutcome(CheckInOutcome outcome) => switch (outcome) {
  CheckInOutcome.attended => 'ATTENDED',
  CheckInOutcome.absent => 'ABSENT',
};

CheckInOutcome checkInOutcomeFromPg(Object? value) {
  final norm = '${value ?? ''}'.trim().toUpperCase();
  if (norm == 'ABSENT') return CheckInOutcome.absent;
  // Legado (null/vazio) ou 'ATTENDED' → comparecimento confirmado.
  return CheckInOutcome.attended;
}

String pgPaymentMethod(PaymentMethod method) =>
    method == PaymentMethod.cash ? 'CASH' : 'PIX';

PaymentMethod paymentMethodFromPg(Object? value) =>
    '$value'.toUpperCase() == 'CASH' ? PaymentMethod.cash : PaymentMethod.pix;

String pgAllocationStatus(AllocationStatus status) => switch (status) {
  AllocationStatus.active => 'ACTIVE',
  AllocationStatus.relocated => 'RELOCATED',
  AllocationStatus.desisted => 'DESISTED',
};

AllocationStatus allocationStatusFromPg(Object? value) {
  switch ('$value'.toUpperCase()) {
    case 'RELOCATED':
      return AllocationStatus.relocated;
    case 'DESISTED':
    case 'CANCELLED':
      return AllocationStatus.desisted;
    default:
      return AllocationStatus.active;
  }
}

UserRole userRoleFromStaff(Object? value) {
  switch ('$value'.toUpperCase()) {
    case 'COORDINATOR':
      return UserRole.coordinator;
    case 'COORDINATOR_HELPER':
      return UserRole.coordinatorHelper;
    case 'BUS_CAPTAIN':
      return UserRole.captain;
    default:
      return UserRole.captainHelper;
  }
}

UserRole strongestRole(Iterable<UserRole> roles) {
  const rank = {
    UserRole.coordinator: 4,
    UserRole.coordinatorHelper: 3,
    UserRole.captain: 2,
    UserRole.captainHelper: 1,
  };
  var best = UserRole.captainHelper;
  var bestRank = 0;
  for (final role in roles) {
    final r = rank[role] ?? 0;
    if (r > bestRank) {
      best = role;
      bestRank = r;
    }
  }
  return best;
}

DateTime? parseDate(Object? value) {
  if (value == null) return null;
  return DateTime.tryParse('$value');
}

TransportEvent eventFromRow(Map<String, dynamic> row) {
  final life = lifecycleFromPg(row['status'], row['updated_at']);
  return TransportEvent(
    id: '${row['id']}',
    theme: '${row['theme'] ?? ''}',
    kind: eventKindFromPg(row['type']),
    lifecycle: life.$1,
    startDate: parseDate(row['start_date']) ?? DateTime.now(),
    endDate: parseDate(row['end_date']) ?? DateTime.now(),
    dailyFareCents: (row['daily_fare_cents'] as num?)?.toInt() ?? 0,
    minimumPayingAge: (row['minimum_paying_age'] as num?)?.toInt() ?? 6,
    passageDeadline: parseDate(row['passage_deadline']),
    preliminaryListDeadline: parseDate(row['preliminary_list_deadline']),
    finalListDeadline: parseDate(row['final_list_deadline']),
    captainCheckinEnabled: row['captain_checkin_enabled'] as bool? ?? true,
    helperCheckinEnabled: row['helper_checkin_enabled'] as bool? ?? false,
    deletedAt: life.$2,
  );
}

EventDay eventDayFromRow(Map<String, dynamic> row) {
  return EventDay(
    id: '${row['id']}',
    eventId: '${row['event_id']}',
    date: parseDate(row['event_date']) ?? DateTime.now(),
    label: '${row['label'] ?? ''}',
  );
}

VehicleStop vehicleStopFromRow(Map<String, dynamic> row) {
  return VehicleStop(
    id: '${row['id']}',
    name: '${row['name'] ?? ''}',
    reference: row['reference'] as String?,
    sequence: (row['sequence'] as num?)?.toInt() ?? 1,
  );
}

Vehicle vehicleFromRow(Map<String, dynamic> row) {
  final rawStops = row['vehicle_stops'];
  final stops = <VehicleStop>[];
  if (rawStops is List) {
    for (final item in rawStops) {
      if (item is Map<String, dynamic>) {
        stops.add(vehicleStopFromRow(item));
      }
    }
    stops.sort((a, b) => a.sequence.compareTo(b.sequence));
  }
  final schedules = <VehicleDaySchedule>[];
  final rawSchedules = row['vehicle_day_schedules'];
  if (rawSchedules != null) {
    if (rawSchedules is! List) throw const FormatException('Horários remotos inválidos.');
    for (final s in rawSchedules) {
      if (s is! Map || s['vehicle_id'] != row['id'] ||
          s['event_day_id'] is! String || s['departure_minutes'] is! int ||
          !VehicleDaySchedule.isValidDepartureMinutes(s['departure_minutes'] as int)) {
        throw const FormatException('Horário remoto inválido.');
      }
      schedules.add(VehicleDaySchedule(vehicleId: row['id'] as String,
        dayId: s['event_day_id'] as String, departureMinutes: s['departure_minutes'] as int));
    }
  }
  return Vehicle(
    id: '${row['id']}',
    eventId: '${row['event_id']}',
    name: '${row['name'] ?? ''}',
    type: vehicleTypeFromPg(row['type']),
    physicalCapacity: (row['physical_capacity'] as num?)?.toInt() ?? 0,
    localCapacity: (row['local_capacity'] as num?)?.toInt() ?? 0,
    stops: stops,
    remoteDepartureSchedules: List.unmodifiable(schedules),
    captainPassengerId: row['captain_passenger_id'] as String?,
    captainPersonId: row['operational_captain_person_id'] as String?,
    captainName:
        (row['operational_captain_name'] as String?) ??
        (row['captain_name'] as String?),
    helperPassengerId: row['helper_passenger_id'] as String?,
    helperPersonId: row['operational_helper_person_id'] as String?,
    helperName:
        (row['operational_helper_name'] as String?) ??
        (row['helper_name'] as String?),
  );
}

Passenger passengerFromRow(Map<String, dynamic> row) {
  final days = <String>[];
  final rawDays = row['passenger_days'];
  if (rawDays is List) {
    for (final item in rawDays) {
      if (item is Map && item['event_day_id'] != null) {
        days.add('${item['event_day_id']}');
      }
    }
  }
  var passageId = '';
  final links = row['passage_passengers'];
  // PostgREST embeds a unique foreign key as a to-one object. Preserve
  // legacy array responses and an absent/RLS-hidden link without guessing.
  if (links is Map) {
    final value = links['passage_id'];
    if (value is String) passageId = value;
  } else if (links is List && links.isNotEmpty && links.first is Map) {
    passageId = '${(links.first as Map)['passage_id'] ?? ''}';
  }
  return Passenger(
    id: '${row['id']}',
    personId: row['person_id'] as String?,
    eventId: '${row['event_id']}',
    passageId: passageId,
    name: '${row['full_name_snapshot'] ?? ''}',
    documentType: DocumentTypeCodec.normalize(
      row['document_type_snapshot'] as String?,
    ),
    documentNumber: row['document_number_snapshot'] as String?,
    birthDate: parseDate(row['birth_date_snapshot']),
    category: passengerCategoryFromPg(row['category']),
    responsibleName: row['responsible_name_snapshot'] as String?,
    responsiblePassengerId: row['responsible_passenger_id'] as String?,
    dayIds: days,
  );
}

/// Parse only explicit server-side destinations. A missing relationship is an
/// incompatible response, never an excuse to invent coverage.
PaymentRecord paymentRecordFromRow(Map<String, dynamic> row) {
  final amount = row['amount_cents'];
  final known = row['allocations_known'];
  final raw = row['payment_allocations'];
  if (amount is! int || amount <= 0 || known is! bool || raw is! List) {
    throw const FormatException('Resposta financeira remota incompleta.');
  }
  if (!known && raw.isNotEmpty) {
    throw const FormatException('Pagamento legado com destinações incompatíveis.');
  }
  final allocations = <PaymentAllocation>[];
  for (final item in raw) {
    if (item is! Map || item['passenger_days'] is! Map) {
      throw const FormatException('Destinação sem vínculo passageiro/dia.');
    }
    final day = item['passenger_days'] as Map;
    final passengerId = day['event_passenger_id'];
    final dayId = day['event_day_id'];
    final name = item['passenger_name_snapshot'];
    final cents = item['amount_cents'];
    final date = CivilDate.tryParse(item['event_date_snapshot'] as String?);
    if (passengerId is! String || passengerId.isEmpty ||
        dayId is! String || dayId.isEmpty || name is! String || name.isEmpty ||
        cents is! int || cents <= 0 || date == null) {
      throw const FormatException('Destinação financeira remota inválida.');
    }
    allocations.add(PaymentAllocation(
      passengerId: passengerId,
      passengerNameSnapshot: name,
      dayId: dayId,
      eventDate: date,
      amountCents: cents,
    ));
  }
  final paymentDate = row['payment_date'];
  final civilDate = CivilDate.tryParse(paymentDate as String?);
  if (paymentDate != null && civilDate == null) {
    throw const FormatException('Data de pagamento remota inválida.');
  }
  final id = row['id'];
  final method = row['payment_method'];
  if (id is! String || id.isEmpty || (method != 'PIX' && method != 'CASH')) {
    throw const FormatException('Identificação de pagamento remota inválida.');
  }
  final voidedAt = DateTime.tryParse(row['voided_at'] as String? ?? '');
  if (row['status'] == 'VOIDED' && voidedAt == null) {
    throw const FormatException('Histórico de estorno remoto inválido.');
  }
  return PaymentRecord(
    id: id,
    amountCents: amount,
    method: paymentMethodFromPg(method),
    notes: row['notes'] as String?,
    paymentDate: civilDate,
    payerId: row['payer_person_id'] as String?,
    payerNameSnapshot: row['payer_name_snapshot'] as String?,
    voidedAt: voidedAt,
    voidReason: row['void_reason'] as String?,
    allocations: known ? List.unmodifiable(allocations) : null,
  );
}

PassageGroup passageFromRow(Map<String, dynamic> row) {
  final passengerIds = <String>[];
  final links = row['passage_passengers'];
  if (links is List) {
    for (final item in links) {
      if (item is Map && item['event_passenger_id'] != null) {
        passengerIds.add('${item['event_passenger_id']}');
      }
    }
  }
  final records = <PaymentRecord>[];
  final voided = <PaymentRecord>[];
  final payments = row['payments'];
  if (payments is! List) {
    throw const FormatException('Relação de pagamentos remotos ausente.');
  }
  for (final item in payments) {
    if (item is! Map<String, dynamic>) {
      throw const FormatException('Pagamento remoto inválido.');
    }
    final record = paymentRecordFromRow(item);
    switch (item['status']) {
      case 'ACTIVE':
        records.add(record);
        break;
      case 'VOIDED':
        voided.add(record);
        break;
      default:
        throw const FormatException('Status financeiro remoto desconhecido.');
    }
  }
  final paid = records.fold<int>(0, (sum, r) => sum + r.amountCents);
  final notes = <String>[
    for (final r in records)
      if (r.notes != null && r.notes!.isNotEmpty) r.notes!,
  ];
  return PassageGroup(
    id: '${row['id']}',
    eventId: '${row['event_id']}',
    buyerName: '${row['buyer_name_snapshot'] ?? ''}',
    passengerIds: passengerIds,
    paidCents: paid,
    paymentMethod: records.isNotEmpty ? records.last.method : PaymentMethod.pix,
    receiptNotes: notes,
    createdAt: parseDate(row['created_at']) ?? DateTime.now(),
    registrationDate: CivilDate.tryParse(row['registration_date'] as String?),
    deadlineBypass: row['deadline_bypass'] as bool? ?? false,
    paymentRecords: List.unmodifiable(records),
    voidedPaymentRecords: List.unmodifiable(voided),
  );
}

Allocation allocationFromRow(Map<String, dynamic> row) {
  final pd = row['passenger_days'];
  final passengerId = row['event_passenger_id'] as String? ??
      (pd is Map ? pd['event_passenger_id'] as String? : null) ?? '';
  final dayId = row['event_day_id'] as String? ??
      (pd is Map ? pd['event_day_id'] as String? : null) ?? '';
  return Allocation(
    id: '${row['id']}',
    passengerId: passengerId,
    vehicleId: '${row['vehicle_id']}',
    dayId: dayId,
    position: (row['position'] as num?)?.toInt() ?? 0,
    status: allocationStatusFromPg(row['status']),
    relocatedToVehicleId: row['relocated_to_allocation_id'] == null
        ? null
        : row['target_vehicle_id'] as String?,
    substitutePassengerId: row['replacement_passenger_id'] == null
        ? null
        : '${row['replacement_passenger_id']}',
    replacedPassengerId: row['replaced_passenger_id'] as String?,
    stopId: row['stop_id'] == null ? null : '${row['stop_id']}',
  );
}

CheckInRecord checkInFromRow(Map<String, dynamic> row) {
  return CheckInRecord(
    allocationId: '${row['passenger_allocation_id']}',
    direction: '${row['trip_direction'] ?? 'OUTBOUND'}',
    at: parseDate(row['checked_in_at']) ?? DateTime.now(),
    outcome: checkInOutcomeFromPg(row['outcome']),
  );
}

Map<String, dynamic> passengerDraftToRpc(PassengerDraft draft) {
  return {
    'id': draft.id,
    'name': draft.name,
    'document_type': DocumentTypeCodec.normalize(draft.documentType),
    'document_number': draft.documentNumber,
    'birth_date': draft.birthDate?.toIso8601String().split('T').first,
    'category': pgPassengerCategory(draft.category),
    'responsible_name': draft.responsibleName,
    if (draft.responsiblePassengerId != null &&
        draft.responsiblePassengerId!.trim().isNotEmpty)
      'responsible_passenger_id': draft.responsiblePassengerId!.trim(),
    'day_ids': draft.dayIds,
  };
}
