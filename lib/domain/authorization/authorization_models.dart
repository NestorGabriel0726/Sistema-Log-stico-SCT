import 'package:transport_logistics/domain/authorization/sct_permission.dart';

/// Escopo de atribuição de perfil por ambiente/evento.
enum AssignmentScopeKind {
  /// Vale para todos os eventos do ambiente, inclusive futuros.
  allEvents,

  /// Vale somente para os eventos listados em [eventIds].
  selectedEvents,

  /// Vale somente para um evento (também em [eventIds], tipicamente 1).
  specificEvent,
}

extension AssignmentScopeKindCodec on AssignmentScopeKind {
  String get sqlCode => switch (this) {
    AssignmentScopeKind.allEvents => 'ALL_EVENTS',
    AssignmentScopeKind.selectedEvents => 'SELECTED_EVENTS',
    AssignmentScopeKind.specificEvent => 'SPECIFIC_EVENT',
  };

  static AssignmentScopeKind? tryParse(String? raw) {
    final v = (raw ?? '').trim().toUpperCase();
    return switch (v) {
      'ALL_EVENTS' => AssignmentScopeKind.allEvents,
      'SELECTED_EVENTS' => AssignmentScopeKind.selectedEvents,
      'SPECIFIC_EVENT' => AssignmentScopeKind.specificEvent,
      _ => null,
    };
  }
}

/// Papel operacional por evento (não confundir com ADMIN de ambiente).
enum EventAccessRole {
  coordinator,
  coordinatorHelper,
  busCaptain,
  captainHelper,
}

extension EventAccessRoleCodec on EventAccessRole {
  String get sqlCode => switch (this) {
    EventAccessRole.coordinator => 'COORDINATOR',
    EventAccessRole.coordinatorHelper => 'COORDINATOR_HELPER',
    EventAccessRole.busCaptain => 'BUS_CAPTAIN',
    EventAccessRole.captainHelper => 'CAPTAIN_HELPER',
  };

  String get label => switch (this) {
    EventAccessRole.coordinator => 'Coordenador',
    EventAccessRole.coordinatorHelper => 'Ajudante do Coordenador',
    EventAccessRole.busCaptain => 'Capitão de ônibus',
    EventAccessRole.captainHelper => 'Ajudante do Capitão',
  };

  static EventAccessRole? tryParse(String? raw) {
    final v = (raw ?? '').trim().toUpperCase();
    return switch (v) {
      'COORDINATOR' => EventAccessRole.coordinator,
      'COORDINATOR_HELPER' => EventAccessRole.coordinatorHelper,
      'BUS_CAPTAIN' => EventAccessRole.busCaptain,
      'CAPTAIN_HELPER' => EventAccessRole.captainHelper,
      _ => null,
    };
  }
}

/// Atribuição de perfil com escopo persistente.
class AccessAssignment {
  const AccessAssignment({
    required this.id,
    required this.congregationId,
    required this.userId,
    required this.role,
    required this.scopeKind,
    this.eventIds = const [],
    this.permissions = const {},
    this.authorizedVehicleIds = const [],
    this.checkInAuthorized = false,
    this.checkOutAuthorized = false,
    this.revokedAt,
  });

  final String id;
  final String congregationId;
  final String userId;
  final EventAccessRole role;
  final AssignmentScopeKind scopeKind;

  /// Eventos cobertos quando o escopo não é [AssignmentScopeKind.allEvents].
  final List<String> eventIds;

  /// Permissões explícitas (Ajudante do Coordenador / flags do Ajudante do Capitão).
  final Map<SctPermission, bool> permissions;

  /// Veículos autorizados para check-in/out (cada ID é vínculo explícito).
  final List<String> authorizedVehicleIds;

  /// Flags de autorização de check-in/out para Ajudante do Capitão (default false).
  final bool checkInAuthorized;
  final bool checkOutAuthorized;

  /// Soft-revoke: atribuição inativa não autoriza operações.
  final DateTime? revokedAt;

  bool get isActive => revokedAt == null;

  bool coversEvent(String eventId) {
    if (!isActive) return false;
    switch (scopeKind) {
      case AssignmentScopeKind.allEvents:
        return true;
      case AssignmentScopeKind.selectedEvents:
      case AssignmentScopeKind.specificEvent:
        return eventIds.contains(eventId);
    }
  }

  AccessAssignment copyWith({
    List<String>? eventIds,
    Map<SctPermission, bool>? permissions,
    List<String>? authorizedVehicleIds,
    bool? checkInAuthorized,
    bool? checkOutAuthorized,
    DateTime? revokedAt,
    bool clearRevokedAt = false,
  }) {
    return AccessAssignment(
      id: id,
      congregationId: congregationId,
      userId: userId,
      role: role,
      scopeKind: scopeKind,
      eventIds: eventIds ?? this.eventIds,
      permissions: permissions ?? this.permissions,
      authorizedVehicleIds: authorizedVehicleIds ?? this.authorizedVehicleIds,
      checkInAuthorized: checkInAuthorized ?? this.checkInAuthorized,
      checkOutAuthorized: checkOutAuthorized ?? this.checkOutAuthorized,
      revokedAt: clearRevokedAt ? null : (revokedAt ?? this.revokedAt),
    );
  }
}

/// Contexto fail-closed para resolução de permissões.
class AuthorizationContext {
  const AuthorizationContext({
    this.userId,
    this.congregationId,
    this.isEnvironmentAdmin = false,
    this.isCongregationMember = false,
    this.membershipActive = false,
    this.assignments = const [],
    this.eventCongregationIds = const {},
    this.vehicleEventIds = const {},
    this.isLocalDemo = false,
    this.localDemoRole,
    this.localDemoAssignedVehicleId,
  });

  /// Identidade autenticada (Supabase Auth / profile id). Null = negar.
  final String? userId;

  /// Ambiente SCT ativo.
  final String? congregationId;

  /// Papel ADMIN em [congregation_members] do ambiente ativo.
  final bool isEnvironmentAdmin;

  /// Associação MEMBER/ADMIN confirmada ao ambiente.
  final bool isCongregationMember;

  final bool membershipActive;

  /// Atribuições por evento/escopo (não inclui designação operacional de veículo).
  final List<AccessAssignment> assignments;

  /// Mapa eventId → congregationId para validar isolamento de ambiente.
  final Map<String, String> eventCongregationIds;

  /// Mapa vehicleId → eventId (integridade do vínculo; fail-closed se ausente).
  final Map<String, String> vehicleEventIds;

  /// Sessão local/demo (UserRole), sem misturar com papéis remotos.
  final bool isLocalDemo;

  /// Papel demo local (`UserRole` name) — só usado se [isLocalDemo].
  final String? localDemoRole;

  /// Veículo do demo local ([AppUser.assignedVehicleId]), sem confundir com remoto.
  final String? localDemoAssignedVehicleId;

  bool get hasValidSession =>
      isLocalDemo ||
      (userId != null &&
          userId!.isNotEmpty &&
          isCongregationMember &&
          membershipActive);

  String? congregationOfEvent(String eventId) => eventCongregationIds[eventId];

  String? eventOfVehicle(String vehicleId) => vehicleEventIds[vehicleId];

  /// True somente se o veículo existe no contexto e pertence ao [eventId].
  bool vehicleBelongsToEvent(String vehicleId, String eventId) {
    final id = vehicleId.trim();
    if (id.isEmpty || eventId.trim().isEmpty) return false;
    return eventOfVehicle(id) == eventId;
  }

  List<AccessAssignment> assignmentsForEvent(String eventId) {
    final cong = congregationOfEvent(eventId) ?? congregationId;
    if (cong == null) return const [];
    return assignments
        .where(
          (a) =>
              a.isActive &&
              a.userId == userId &&
              a.congregationId == cong &&
              a.coversEvent(eventId),
        )
        .toList(growable: false);
  }
}

/// Tipo de operação de check (independente da direção ida/volta).
///
/// Etapa F: direção (`OUTBOUND`/`RETURN`) e operação (`checkIn`/`checkOut`)
/// são eixos ortogonais. Não mapear ida→check-in nem volta→check-out.
enum TripCheckOperation {
  /// Registrar/atualizar comparecimento no trecho (ida ou volta).
  checkIn,

  /// Reverter/desfazer o registro do trecho (ida ou volta).
  checkOut,
}

/// Permissão atômica correspondente à operação (não à direção).
SctPermission permissionForTripOperation(TripCheckOperation operation) {
  return switch (operation) {
    TripCheckOperation.checkIn => SctPermission.performCheckIn,
    TripCheckOperation.checkOut => SctPermission.performCheckOut,
  };
}

/// @Deprecated Etapa F — direção ≠ operação. Preferir [permissionForTripOperation].
@Deprecated(
  'Use permissionForTripOperation — OUTBOUND/RETURN não definem check-in/out',
)
SctPermission permissionForTripDirection(String direction) {
  final d = direction.trim().toUpperCase();
  // Mantido apenas para não quebrar imports; semântica corrigida nos callers F.
  if (d == 'CHECK_OUT' || d == 'CHECKOUT') {
    return SctPermission.performCheckOut;
  }
  return SctPermission.performCheckIn;
}
