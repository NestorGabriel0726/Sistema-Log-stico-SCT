import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/permission_resolver.dart';
import 'package:transport_logistics/domain/authorization/sct_permission.dart';
import 'package:transport_logistics/domain/identity_models.dart';

/// Estado de carregamento da autorização remota (fail-closed quando não ready).
enum AuthorizationLoadState {
  /// Ainda não tentou carregar / sessão ausente.
  idle,

  /// Carregando do backend.
  loading,

  /// Dados confirmados (podem ser listas vazias = sem atribuição).
  ready,

  /// Falha de rede/consulta — operações protegidas devem negar.
  error,
}

/// Membro do ambiente para o painel global.
class EnvironmentMemberSummary {
  const EnvironmentMemberSummary({
    required this.userId,
    required this.fullName,
    required this.email,
    required this.role,
    required this.status,
  });

  final String userId;
  final String fullName;
  final String email;
  final EnvironmentRole role;
  final String status;

  bool get isActive => status.toUpperCase() == 'ACTIVE';
}

/// Metadado de evento para escopos (não sincroniza dados operacionais).
class EnvironmentEventSummary {
  const EnvironmentEventSummary({
    required this.id,
    required this.title,
    required this.congregationId,
  });

  final String id;
  final String title;
  final String congregationId;
}

/// Metadado de veículo para vínculos de autorização.
class EnvironmentVehicleSummary {
  const EnvironmentVehicleSummary({
    required this.id,
    required this.name,
    required this.eventId,
  });

  final String id;
  final String name;
  final String eventId;
}

/// Snapshot hidratado de autorização + dados de gerenciamento.
class AuthorizationSnapshot {
  const AuthorizationSnapshot({
    required this.loadState,
    this.context = const AuthorizationContext(),
    this.members = const [],
    this.assignments = const [],
    this.events = const [],
    this.vehicles = const [],
    this.errorMessage,
    this.loadedAt,
  });

  final AuthorizationLoadState loadState;
  final AuthorizationContext context;
  final List<EnvironmentMemberSummary> members;
  final List<AccessAssignment> assignments;
  final List<EnvironmentEventSummary> events;
  final List<EnvironmentVehicleSummary> vehicles;
  final String? errorMessage;
  final DateTime? loadedAt;

  bool get isReady => loadState == AuthorizationLoadState.ready;

  bool get isLoading => loadState == AuthorizationLoadState.loading;

  bool get hasError => loadState == AuthorizationLoadState.error;

  /// Fail-closed: só autoriza se ready.
  AuthorizationContext get effectiveContext {
    if (loadState != AuthorizationLoadState.ready) {
      return const AuthorizationContext();
    }
    return context;
  }

  AuthorizationSnapshot copyWith({
    AuthorizationLoadState? loadState,
    AuthorizationContext? context,
    List<EnvironmentMemberSummary>? members,
    List<AccessAssignment>? assignments,
    List<EnvironmentEventSummary>? events,
    List<EnvironmentVehicleSummary>? vehicles,
    String? errorMessage,
    bool clearError = false,
    DateTime? loadedAt,
  }) {
    return AuthorizationSnapshot(
      loadState: loadState ?? this.loadState,
      context: context ?? this.context,
      members: members ?? this.members,
      assignments: assignments ?? this.assignments,
      events: events ?? this.events,
      vehicles: vehicles ?? this.vehicles,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      loadedAt: loadedAt ?? this.loadedAt,
    );
  }
}

/// Visão efetiva de acesso em um evento (calculada pelo [PermissionResolver]).
class EffectiveAccessView {
  const EffectiveAccessView({
    required this.eventId,
    required this.roles,
    required this.operationalFlags,
    required this.alwaysViewPassages,
    required this.alwaysViewFinancial,
    required this.authorizedVehicleIds,
    required this.helperCheckIn,
    required this.helperCheckOut,
    this.canMarkDesistedAllVehicles = false,
    this.desistAuthorizedVehicleIds = const [],
  });

  final String eventId;
  final List<EventAccessRole> roles;
  final Map<SctPermission, bool> operationalFlags;
  final bool alwaysViewPassages;
  final bool alwaysViewFinancial;
  final List<String> authorizedVehicleIds;
  final bool helperCheckIn;
  final bool helperCheckOut;
  final bool canMarkDesistedAllVehicles;
  final List<String> desistAuthorizedVehicleIds;

  bool canMarkDesistedForVehicle(String vehicleId) {
    final id = vehicleId.trim();
    if (id.isEmpty) return false;
    if (canMarkDesistedAllVehicles) return true;
    return desistAuthorizedVehicleIds.contains(id);
  }

  static EffectiveAccessView fromContext({
    required AuthorizationContext context,
    required String eventId,
    required String userId,
    PermissionResolver resolver = const PermissionResolver(),
  }) {
    final scoped = AuthorizationContext(
      userId: userId,
      congregationId: context.congregationId,
      isEnvironmentAdmin:
          context.isEnvironmentAdmin && context.userId == userId,
      isCongregationMember: context.isCongregationMember,
      membershipActive: context.membershipActive,
      assignments: context.assignments
          .where((a) => a.userId == userId)
          .toList(),
      eventCongregationIds: context.eventCongregationIds,
      vehicleEventIds: context.vehicleEventIds,
    );

    final covering = scoped.assignmentsForEvent(eventId);
    final roles = covering.map((a) => a.role).toSet().toList();
    final flags = <SctPermission, bool>{};
    for (final p in coordinatorHelperOperationalPermissions) {
      flags[p] = resolver.can(scoped, p, eventId: eventId);
    }

    final vehicles = covering
        .expand((a) => a.authorizedVehicleIds)
        .toSet()
        .toList();
    final canDesistAll =
        scoped.hasValidSession &&
        scoped.isCongregationMember &&
        scoped.membershipActive &&
        scoped.congregationId != null &&
        scoped.congregationOfEvent(eventId) == scoped.congregationId &&
        (scoped.isEnvironmentAdmin ||
            covering.any((a) => a.role == EventAccessRole.coordinator) ||
            covering.any(
              (a) =>
                  a.role == EventAccessRole.coordinatorHelper &&
                  a.permissions[SctPermission.allocatePassengers] == true,
            ));
    final desistVehicles = vehicles
        .where(
          (id) => resolver.canMarkPassengerDesisted(
            scoped,
            eventId: eventId,
            vehicleId: id,
          ),
        )
        .toList(growable: false);
    final helper = covering.where(
      (a) => a.role == EventAccessRole.captainHelper,
    );
    return EffectiveAccessView(
      eventId: eventId,
      roles: roles,
      operationalFlags: flags,
      alwaysViewPassages:
          covering.any((a) => a.role == EventAccessRole.coordinatorHelper) ||
          resolver.can(scoped, SctPermission.viewPassages, eventId: eventId),
      alwaysViewFinancial:
          covering.any((a) => a.role == EventAccessRole.coordinatorHelper) ||
          resolver.can(
            scoped,
            SctPermission.viewFinancialData,
            eventId: eventId,
          ),
      authorizedVehicleIds: vehicles,
      helperCheckIn: helper.any((a) => a.checkInAuthorized),
      helperCheckOut: helper.any((a) => a.checkOutAuthorized),
      canMarkDesistedAllVehicles: canDesistAll,
      desistAuthorizedVehicleIds: List.unmodifiable(desistVehicles),
    );
  }
}

/// Política de múltiplas atribuições no mesmo evento (Etapa F).
///
/// Resolução de `can()`: **união de concessões** por atribuição ativa.
/// Cada atribuição contribui apenas com o que concede explicitamente
/// (flags, veículos). Combinação de perfis restritos **não** globaliza frota.
///
/// [documentedOrder] permanece para apresentação/UI, não como “maior vence”.
class AssignmentConflictPolicy {
  static const documentedOrder = [
    EventAccessRole.coordinator,
    EventAccessRole.coordinatorHelper,
    EventAccessRole.busCaptain,
    EventAccessRole.captainHelper,
  ];

  static const resolutionRule =
      'union_of_grants_per_assignment_with_vehicle_scope';
}
