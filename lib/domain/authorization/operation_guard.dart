import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/permission_resolver.dart';
import 'package:transport_logistics/domain/authorization/sct_permission.dart';
import 'package:transport_logistics/domain/models.dart';

/// Resultado fail-closed de uma verificação de operação.
class OperationAuthResult {
  const OperationAuthResult._({required this.allowed, this.message});

  const OperationAuthResult.allow() : this._(allowed: true);

  const OperationAuthResult.deny([
    String message = 'Sem permissão para esta operação.',
  ]) : this._(allowed: false, message: message);

  final bool allowed;
  final String? message;

  StoreResult toStoreResult() =>
      allowed ? const StoreResult.ok() : StoreResult.error(message!);
}

/// Protege mutações de negócio além da UI.
///
/// - Com [AuthorizationContext] autenticado: usa [PermissionResolver].
/// - Sem contexto (modo local/demo clássico): preserva gates de [AppUser].
class OperationGuard {
  OperationGuard({PermissionResolver resolver = const PermissionResolver()})
    : _resolver = resolver;

  final PermissionResolver _resolver;

  OperationAuthResult require(
    SctPermission permission, {
    required String eventId,
    String? vehicleId,
    AuthorizationContext? context,
    AppUser? localUser,
  }) {
    if (context != null) {
      final ok = _resolver.can(
        context,
        permission,
        eventId: eventId,
        vehicleId: vehicleId,
      );
      return ok
          ? const OperationAuthResult.allow()
          : const OperationAuthResult.deny(
              'Sem permissão para esta operação no veículo/evento.',
            );
    }

    // Modo local/demo: não inventar papéis remotos.
    if (localUser == null) {
      return const OperationAuthResult.deny('Sessão inválida.');
    }
    return _localDemoAllows(localUser, permission, vehicleId: vehicleId)
        ? const OperationAuthResult.allow()
        : const OperationAuthResult.deny();
  }

  /// Valida check-in/out antes da mutação (fail-closed).
  ///
  /// [direction] (OUTBOUND/RETURN) e [operation] (checkIn/checkOut) são
  /// independentes — ambos os eixos devem ser válidos no resolver.
  OperationAuthResult requireTripCheck({
    required String eventId,
    required String vehicleId,
    required String direction,
    required TripCheckOperation operation,
    AuthorizationContext? context,
    AppUser? localUser,
  }) {
    if (vehicleId.trim().isEmpty) {
      return const OperationAuthResult.deny(
        'Veículo autorizado obrigatório para check-in/check-out.',
      );
    }
    if (context != null && !context.isLocalDemo) {
      final ok = _resolver.canOperateTripCheck(
        context,
        eventId: eventId,
        vehicleId: vehicleId,
        direction: direction,
        operation: operation,
      );
      return ok
          ? const OperationAuthResult.allow()
          : const OperationAuthResult.deny(
              'Sem autorização de check-in/check-out neste veículo.',
            );
    }
    return require(
      permissionForTripOperation(operation),
      eventId: eventId,
      vehicleId: vehicleId,
      context: context,
      localUser: localUser,
    );
  }

  bool _localDemoAllows(
    AppUser user,
    SctPermission permission, {
    String? vehicleId,
  }) {
    switch (permission) {
      case SctPermission.viewFinancialData:
      case SctPermission.viewReceipts:
      case SctPermission.viewPassages:
        return user.canViewFinance ||
            user.role == UserRole.captain ||
            user.role == UserRole.captainHelper;
      case SctPermission.viewPassengerLists:
      case SctPermission.exportLists:
        return user.canManageEvent ||
            user.role == UserRole.coordinatorHelper ||
            user.role == UserRole.captain ||
            user.role == UserRole.captainHelper;
      case SctPermission.manageEvent:
      case SctPermission.manageEventStaff:
      case SctPermission.designateCaptain:
      case SctPermission.designateHelper:
      case SctPermission.createVehicles:
        return user.canManageEvent;
      case SctPermission.registerPassages:
      case SctPermission.editPassages:
      case SctPermission.deletePassages:
      case SctPermission.allocatePassengers:
        return user.canEditOperations;
      case SctPermission.performCheckIn:
      case SctPermission.performCheckOut:
        if (user.canEditOperations &&
            user.role != UserRole.captain &&
            user.role != UserRole.captainHelper) {
          return true;
        }
        if (user.role == UserRole.captain ||
            user.role == UserRole.captainHelper) {
          final assigned = user.assignedVehicleId?.trim() ?? '';
          if (assigned.isEmpty) return false;
          return vehicleId != null && vehicleId.trim() == assigned;
        }
        return false;
    }
  }
}
