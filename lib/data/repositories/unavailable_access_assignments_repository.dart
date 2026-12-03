import '../../domain/authorization/authorization_hydration.dart';
import '../../domain/authorization/authorization_models.dart';
import '../../domain/authorization/sct_permission.dart';
import '../../domain/models.dart';
import '../../domain/repositories/access_assignments_repository.dart';

const _defaultUnavailableAuthMessage =
    'O modo remoto Supabase está ativo, mas o cliente remoto não está '
    'disponível para carregar ou alterar autorizações. Nenhum dado local foi '
    'utilizado.';

/// Implementação fail-closed de [AccessAssignmentsRepository] quando o modo
/// remoto Supabase está ativo sem cliente inicializado.
class UnavailableAccessAssignmentsRepository
    implements AccessAssignmentsRepository {
  const UnavailableAccessAssignmentsRepository([
    this.message = _defaultUnavailableAuthMessage,
  ]);

  final String message;

  @override
  Future<List<AccessAssignment>> listForEnvironment(String congregationId) =>
      Future.error(StateError(message));

  @override
  Future<List<AccessAssignment>> listForUser({
    required String congregationId,
    required String userId,
  }) => Future.error(StateError(message));

  @override
  Future<List<EnvironmentMemberSummary>> listMembers(String congregationId) =>
      Future.error(StateError(message));

  @override
  Future<List<EnvironmentEventSummary>> listEventSummaries(
    String congregationId,
  ) => Future.error(StateError(message));

  @override
  Future<List<EnvironmentVehicleSummary>> listVehicleSummaries({
    required String congregationId,
    String? eventId,
  }) => Future.error(StateError(message));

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
  }) async => StoreResult.error(message);

  @override
  Future<StoreResult> revoke(String assignmentId) async =>
      StoreResult.error(message);

  @override
  Future<StoreResult> setPermission({
    required String assignmentId,
    required SctPermission permission,
    required bool granted,
  }) async => StoreResult.error(message);

  @override
  Future<StoreResult> setAuthorizedVehicles({
    required String assignmentId,
    required List<String> vehicleIds,
    Map<String, String> vehicleEventIds = const {},
  }) async => StoreResult.error(message);

  @override
  Future<StoreResult> setCaptainHelperCheckFlags({
    required String assignmentId,
    required bool checkInAuthorized,
    required bool checkOutAuthorized,
  }) async => StoreResult.error(message);
}
