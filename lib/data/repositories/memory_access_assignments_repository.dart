import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/sct_permission.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/access_assignments_repository.dart';

/// Repositório em memória para testes e AuthMode sem Supabase Auth.
class MemoryAccessAssignmentsRepository implements AccessAssignmentsRepository {
  MemoryAccessAssignmentsRepository({
    String? actorUserId,
    bool actorIsAdmin = false,
    Set<String> actorCoordinatorEventIds = const {},
  }) : _actorUserId = actorUserId,
       _actorIsAdmin = actorIsAdmin,
       _actorCoordinatorEventIds = actorCoordinatorEventIds;

  String? _actorUserId;
  bool _actorIsAdmin;
  Set<String> _actorCoordinatorEventIds;
  final Map<String, AccessAssignment> _byId = {};
  final List<EnvironmentMemberSummary> _members = [];
  final List<EnvironmentEventSummary> _events = [];
  final List<EnvironmentVehicleSummary> _vehicles = [];
  var _seq = 0;
  var _shouldFailReads = false;

  void setActor({
    String? userId,
    bool isAdmin = false,
    Set<String> coordinatorEventIds = const {},
  }) {
    _actorUserId = userId;
    _actorIsAdmin = isAdmin;
    _actorCoordinatorEventIds = coordinatorEventIds;
  }

  void seedMembers(List<EnvironmentMemberSummary> members) {
    _members
      ..clear()
      ..addAll(members);
  }

  void seedEvents(List<EnvironmentEventSummary> events) {
    _events
      ..clear()
      ..addAll(events);
  }

  void seedVehicles(List<EnvironmentVehicleSummary> vehicles) {
    _vehicles
      ..clear()
      ..addAll(vehicles);
  }

  void simulateReadFailure([bool value = true]) => _shouldFailReads = value;

  void _ensureReadable() {
    if (_shouldFailReads) {
      throw StateError('NETWORK_ERROR');
    }
  }

  @override
  Future<List<AccessAssignment>> listForEnvironment(
    String congregationId,
  ) async {
    _ensureReadable();
    if (!_actorIsAdmin && _actorCoordinatorEventIds.isEmpty) {
      return _byId.values
          .where(
            (a) =>
                a.congregationId == congregationId &&
                a.userId == _actorUserId &&
                a.isActive,
          )
          .toList(growable: false);
    }
    if (_actorIsAdmin) {
      return _byId.values
          .where((a) => a.congregationId == congregationId)
          .toList(growable: false);
    }
    return _byId.values
        .where((a) {
          if (a.congregationId != congregationId) return false;
          if (a.scopeKind == AssignmentScopeKind.allEvents) return false;
          return a.eventIds.any(_actorCoordinatorEventIds.contains);
        })
        .toList(growable: false);
  }

  @override
  Future<List<AccessAssignment>> listForUser({
    required String congregationId,
    required String userId,
  }) async {
    _ensureReadable();
    return _byId.values
        .where(
          (a) =>
              a.congregationId == congregationId &&
              a.userId == userId &&
              a.isActive,
        )
        .toList(growable: false);
  }

  @override
  Future<List<EnvironmentMemberSummary>> listMembers(
    String congregationId,
  ) async {
    _ensureReadable();
    if (!_actorIsAdmin && _actorCoordinatorEventIds.isEmpty) {
      return _members
          .where((m) => m.userId == _actorUserId)
          .toList(growable: false);
    }
    return List.unmodifiable(_members);
  }

  @override
  Future<List<EnvironmentEventSummary>> listEventSummaries(
    String congregationId,
  ) async {
    _ensureReadable();
    return _events
        .where((e) => e.congregationId == congregationId)
        .toList(growable: false);
  }

  @override
  Future<List<EnvironmentVehicleSummary>> listVehicleSummaries({
    required String congregationId,
    String? eventId,
  }) async {
    _ensureReadable();
    final eventIds = _events
        .where((e) => e.congregationId == congregationId)
        .map((e) => e.id)
        .toSet();
    return _vehicles
        .where((v) {
          if (!eventIds.contains(v.eventId)) return false;
          if (eventId != null && v.eventId != eventId) return false;
          return true;
        })
        .toList(growable: false);
  }

  @override
  Future<StoreResult> assign({
    required String congregationId,
    required String userId,
    required EventAccessRole role,
    required AssignmentScopeKind scopeKind,
    List<String> eventIds = const [],
    Map<SctPermission, bool> permissions = const {},
    List<String> vehicleIds = const [],
    bool checkInAuthorized = false,
    bool checkOutAuthorized = false,
  }) async {
    final actor = _actorUserId;
    if (actor == null) {
      return const StoreResult.error('PERMISSION_DENIED');
    }
    if (actor == userId) {
      return const StoreResult.error('CANNOT_ASSIGN_SELF');
    }
    if (!_actorIsAdmin) {
      if (role == EventAccessRole.coordinator ||
          scopeKind == AssignmentScopeKind.allEvents) {
        return const StoreResult.error('PERMISSION_DENIED');
      }
      if (eventIds.isEmpty ||
          !eventIds.every(_actorCoordinatorEventIds.contains)) {
        return const StoreResult.error('PERMISSION_DENIED');
      }
    }
    if (scopeKind != AssignmentScopeKind.allEvents && eventIds.isEmpty) {
      return const StoreResult.error('EVENT_SCOPE_REQUIRED');
    }
    if (scopeKind == AssignmentScopeKind.specificEvent &&
        eventIds.length != 1) {
      return const StoreResult.error('SPECIFIC_EVENT_REQUIRES_ONE');
    }

    final id = 'assign-${++_seq}';
    _byId[id] = AccessAssignment(
      id: id,
      congregationId: congregationId,
      userId: userId,
      role: role,
      scopeKind: scopeKind,
      eventIds: List.unmodifiable(eventIds),
      permissions: Map.unmodifiable(permissions),
      authorizedVehicleIds: List.unmodifiable(vehicleIds),
      checkInAuthorized: role == EventAccessRole.captainHelper
          ? checkInAuthorized
          : false,
      checkOutAuthorized: role == EventAccessRole.captainHelper
          ? checkOutAuthorized
          : false,
    );
    return StoreResult.ok(id);
  }

  StoreResult _assertCanManage(AccessAssignment existing) {
    if (_actorUserId == null) {
      return const StoreResult.error('PERMISSION_DENIED');
    }
    if (_actorUserId == existing.userId) {
      return const StoreResult.error('CANNOT_MODIFY_SELF');
    }
    if (!_actorIsAdmin) {
      if (existing.role == EventAccessRole.coordinator ||
          existing.scopeKind == AssignmentScopeKind.allEvents) {
        return const StoreResult.error('PERMISSION_DENIED');
      }
      if (!existing.eventIds.every(_actorCoordinatorEventIds.contains)) {
        return const StoreResult.error('PERMISSION_DENIED');
      }
    }
    return const StoreResult.ok();
  }

  @override
  Future<StoreResult> revoke(String assignmentId) async {
    final existing = _byId[assignmentId];
    if (existing == null) {
      return const StoreResult.error('ASSIGNMENT_NOT_FOUND');
    }
    final gate = _assertCanManage(existing);
    if (!gate.ok) return gate;
    _byId[assignmentId] = existing.copyWith(revokedAt: DateTime.now());
    return const StoreResult.ok();
  }

  @override
  Future<StoreResult> setPermission({
    required String assignmentId,
    required SctPermission permission,
    required bool granted,
  }) async {
    final existing = _byId[assignmentId];
    if (existing == null) {
      return const StoreResult.error('ASSIGNMENT_NOT_FOUND');
    }
    final gate = _assertCanManage(existing);
    if (!gate.ok) return gate;
    if (existing.role != EventAccessRole.coordinatorHelper &&
        existing.role != EventAccessRole.captainHelper) {
      return const StoreResult.error('PERMISSIONS_NOT_APPLICABLE');
    }
    if (permission == SctPermission.viewFinancialData ||
        permission == SctPermission.viewReceipts ||
        permission == SctPermission.viewPassages) {
      return const StoreResult.error('VIEW_FINANCIAL_NOT_CONFIGURABLE');
    }
    final next = Map<SctPermission, bool>.from(existing.permissions);
    next[permission] = granted;
    _byId[assignmentId] = existing.copyWith(
      permissions: Map.unmodifiable(next),
    );
    return const StoreResult.ok();
  }

  @override
  Future<StoreResult> setAuthorizedVehicles({
    required String assignmentId,
    required List<String> vehicleIds,
    Map<String, String> vehicleEventIds = const {},
  }) async {
    final existing = _byId[assignmentId];
    if (existing == null || !existing.isActive) {
      return const StoreResult.error('ASSIGNMENT_NOT_FOUND');
    }
    final gate = _assertCanManage(existing);
    if (!gate.ok) return gate;
    if (existing.role != EventAccessRole.busCaptain &&
        existing.role != EventAccessRole.captainHelper) {
      return const StoreResult.error('VEHICLES_NOT_APPLICABLE');
    }
    for (final vehicleId in vehicleIds) {
      final eventId =
          vehicleEventIds[vehicleId] ??
          _vehicles
              .cast<EnvironmentVehicleSummary?>()
              .firstWhere((v) => v?.id == vehicleId, orElse: () => null)
              ?.eventId;
      if (eventId == null || eventId.isEmpty) {
        return const StoreResult.error('VEHICLE_EVENT_UNKNOWN');
      }
      if (existing.scopeKind != AssignmentScopeKind.allEvents &&
          !existing.eventIds.contains(eventId)) {
        return const StoreResult.error('VEHICLE_NOT_IN_ASSIGNMENT_SCOPE');
      }
    }
    _byId[assignmentId] = existing.copyWith(
      authorizedVehicleIds: List.unmodifiable(vehicleIds),
    );
    return const StoreResult.ok();
  }

  @override
  Future<StoreResult> setCaptainHelperCheckFlags({
    required String assignmentId,
    required bool checkInAuthorized,
    required bool checkOutAuthorized,
  }) async {
    final existing = _byId[assignmentId];
    if (existing == null || !existing.isActive) {
      return const StoreResult.error('ASSIGNMENT_NOT_FOUND');
    }
    final gate = _assertCanManage(existing);
    if (!gate.ok) return gate;
    if (existing.role != EventAccessRole.captainHelper) {
      return const StoreResult.error('FLAGS_ONLY_FOR_CAPTAIN_HELPER');
    }
    _byId[assignmentId] = existing.copyWith(
      checkInAuthorized: checkInAuthorized,
      checkOutAuthorized: checkOutAuthorized,
    );
    return const StoreResult.ok();
  }
}
