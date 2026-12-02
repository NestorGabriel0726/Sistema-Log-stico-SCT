import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/sct_permission.dart';
import 'package:transport_logistics/domain/models.dart';

/// Contrato para atribuições de perfil por ambiente/evento.
///
/// **Fonte de verdade remota (escrita):** `access_assignments` + relações.
/// `event_staff` permanece legado. No SQL (Etapa F), se a conta **já ingressou**
/// no modelo `access_assignments` daquele ambiente (qualquer linha, inclusive
/// `revoked_at` preenchido), `event_staff` **não** concede privilégios —
/// inclusive após revogação (`has_entered_access_assignment_model`).
abstract class AccessAssignmentsRepository {
  Future<List<AccessAssignment>> listForEnvironment(String congregationId);

  Future<List<AccessAssignment>> listForUser({
    required String congregationId,
    required String userId,
  });

  Future<List<EnvironmentMemberSummary>> listMembers(String congregationId);

  Future<List<EnvironmentEventSummary>> listEventSummaries(
    String congregationId,
  );

  Future<List<EnvironmentVehicleSummary>> listVehicleSummaries({
    required String congregationId,
    String? eventId,
  });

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
  });

  Future<StoreResult> revoke(String assignmentId);

  Future<StoreResult> setPermission({
    required String assignmentId,
    required SctPermission permission,
    required bool granted,
  });

  /// Substitui a lista de veículos autorizados (vínculos explícitos).
  Future<StoreResult> setAuthorizedVehicles({
    required String assignmentId,
    required List<String> vehicleIds,
    Map<String, String> vehicleEventIds = const {},
  });

  Future<StoreResult> setCaptainHelperCheckFlags({
    required String assignmentId,
    required bool checkInAuthorized,
    required bool checkOutAuthorized,
  });
}
