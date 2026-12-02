import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/authorization/authorization_hydration.dart';
import '../../domain/authorization/authorization_models.dart';
import '../../domain/authorization/sct_permission.dart';
import '../../domain/identity_models.dart';
import '../../domain/models.dart';
import '../../domain/repositories/access_assignments_repository.dart';
import 'supabase_error_mapper.dart';

/// Persistência remota via RPCs Etapa C/D/E (`access_assignments`).
class SupabaseAccessAssignmentsRepository
    implements AccessAssignmentsRepository {
  SupabaseAccessAssignmentsRepository(this._client);

  final SupabaseClient _client;

  AccessAssignment _parseAssignment(Map<String, dynamic> row) {
    final role =
        EventAccessRoleCodec.tryParse(row['role'] as String?) ??
        EventAccessRole.captainHelper;
    final scope =
        AssignmentScopeKindCodec.tryParse(row['scope_kind'] as String?) ??
        AssignmentScopeKind.specificEvent;
    final eventIds =
        (row['event_ids'] as List?)
            ?.map((e) => '$e')
            .where((e) => e.isNotEmpty)
            .toList() ??
        const <String>[];
    final vehicleIds =
        (row['vehicle_ids'] as List?)
            ?.map((e) => '$e')
            .where((e) => e.isNotEmpty)
            .toList() ??
        const <String>[];
    final permsRaw = row['permissions'];
    final permissions = <SctPermission, bool>{};
    if (permsRaw is Map) {
      for (final entry in permsRaw.entries) {
        final p = SctPermissionSql.tryParse('${entry.key}');
        if (p != null) {
          permissions[p] = entry.value == true || '${entry.value}' == 'true';
        }
      }
    }
    final revoked = row['revoked_at'];
    return AccessAssignment(
      id: '${row['id'] ?? row['assignment_id'] ?? ''}',
      congregationId: '${row['congregation_id'] ?? ''}',
      userId: '${row['user_id'] ?? ''}',
      role: role,
      scopeKind: scope,
      eventIds: eventIds,
      permissions: permissions,
      authorizedVehicleIds: vehicleIds,
      checkInAuthorized: row['check_in_authorized'] == true,
      checkOutAuthorized: row['check_out_authorized'] == true,
      revokedAt: revoked == null ? null : DateTime.tryParse('$revoked'),
    );
  }

  @override
  Future<List<AccessAssignment>> listForEnvironment(
    String congregationId,
  ) async {
    final rows = await _client.rpc(
      'list_environment_access_assignments',
      params: {'p_congregation_id': congregationId},
    );
    return (rows as List)
        .whereType<Map>()
        .map((e) => _parseAssignment(Map<String, dynamic>.from(e)))
        .toList(growable: false);
  }

  @override
  Future<List<AccessAssignment>> listForUser({
    required String congregationId,
    required String userId,
  }) async {
    final all = await listForEnvironment(congregationId);
    return all
        .where((a) => a.userId == userId && a.isActive)
        .toList(growable: false);
  }

  @override
  Future<List<EnvironmentMemberSummary>> listMembers(
    String congregationId,
  ) async {
    final rows = await _client.rpc(
      'list_environment_members',
      params: {'p_congregation_id': congregationId},
    );
    return (rows as List)
        .whereType<Map>()
        .map((raw) {
          final e = Map<String, dynamic>.from(raw);
          return EnvironmentMemberSummary(
            userId: '${e['user_id'] ?? ''}',
            fullName: '${e['full_name'] ?? ''}',
            email: '${e['email'] ?? ''}',
            role: EnvironmentRoleLabel.fromSql(e['role']),
            status: '${e['status'] ?? 'ACTIVE'}',
          );
        })
        .toList(growable: false);
  }

  @override
  Future<List<EnvironmentEventSummary>> listEventSummaries(
    String congregationId,
  ) async {
    final rows = await _client.rpc(
      'list_environment_event_summaries',
      params: {'p_congregation_id': congregationId},
    );
    return (rows as List)
        .whereType<Map>()
        .map((raw) {
          final e = Map<String, dynamic>.from(raw);
          return EnvironmentEventSummary(
            id: '${e['event_id'] ?? e['id'] ?? ''}',
            title: '${e['title'] ?? e['theme'] ?? e['name'] ?? ''}',
            congregationId: congregationId,
          );
        })
        .toList(growable: false);
  }

  @override
  Future<List<EnvironmentVehicleSummary>> listVehicleSummaries({
    required String congregationId,
    String? eventId,
  }) async {
    final rows = await _client.rpc(
      'list_environment_vehicle_summaries',
      params: {'p_congregation_id': congregationId, 'p_event_id': eventId},
    );
    return (rows as List)
        .whereType<Map>()
        .map((raw) {
          final e = Map<String, dynamic>.from(raw);
          return EnvironmentVehicleSummary(
            id: '${e['vehicle_id'] ?? e['id'] ?? ''}',
            name: '${e['name'] ?? ''}',
            eventId: '${e['event_id'] ?? ''}',
          );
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
    try {
      final perms = <String, bool>{
        for (final e in permissions.entries) e.key.sqlCode: e.value,
      };
      final row = await _client.rpc(
        'assign_event_access',
        params: {
          'p_congregation_id': congregationId,
          'p_user_id': userId,
          'p_role': role.sqlCode,
          'p_scope_kind': scopeKind.sqlCode,
          'p_event_ids': eventIds,
          'p_permissions': perms,
          'p_vehicle_ids': vehicleIds,
          'p_check_in_authorized': checkInAuthorized,
          'p_check_out_authorized': checkOutAuthorized,
        },
      );
      final map = row is Map
          ? Map<String, dynamic>.from(row)
          : <String, dynamic>{};
      return StoreResult.ok('${map['assignment_id'] ?? 'OK'}');
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<StoreResult> revoke(String assignmentId) async {
    try {
      await _client.rpc(
        'revoke_event_access',
        params: {'p_assignment_id': assignmentId},
      );
      return const StoreResult.ok();
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<StoreResult> setPermission({
    required String assignmentId,
    required SctPermission permission,
    required bool granted,
  }) async {
    if (permission == SctPermission.viewFinancialData ||
        permission == SctPermission.viewReceipts ||
        permission == SctPermission.viewPassages) {
      return const StoreResult.error('VIEW_FINANCIAL_NOT_CONFIGURABLE');
    }
    try {
      await _client.rpc(
        'set_access_assignment_permission',
        params: {
          'p_assignment_id': assignmentId,
          'p_permission': permission.sqlCode,
          'p_is_granted': granted,
        },
      );
      return const StoreResult.ok();
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<StoreResult> setAuthorizedVehicles({
    required String assignmentId,
    required List<String> vehicleIds,
    Map<String, String> vehicleEventIds = const {},
  }) async {
    try {
      await _client.rpc(
        'set_access_assignment_vehicles',
        params: {'p_assignment_id': assignmentId, 'p_vehicle_ids': vehicleIds},
      );
      return const StoreResult.ok();
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<StoreResult> setCaptainHelperCheckFlags({
    required String assignmentId,
    required bool checkInAuthorized,
    required bool checkOutAuthorized,
  }) async {
    try {
      await _client.rpc(
        'set_captain_helper_check_flags',
        params: {
          'p_assignment_id': assignmentId,
          'p_check_in_authorized': checkInAuthorized,
          'p_check_out_authorized': checkOutAuthorized,
        },
      );
      return const StoreResult.ok();
    } catch (e) {
      return mapSupabaseError(e);
    }
  }
}
