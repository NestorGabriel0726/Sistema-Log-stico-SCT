import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/operation_guard.dart';
import 'package:transport_logistics/domain/authorization/permission_resolver.dart';
import 'package:transport_logistics/domain/models.dart';

/// Camada explícita Etapa D: valida conta + evento + veículo + direção
/// antes de qualquer mutação de check-in/check-out.
///
/// Não usa `Vehicle.captainPassengerId` / `helperPassengerId`.
class VehicleCheckAuthorization {
  VehicleCheckAuthorization({
    PermissionResolver resolver = const PermissionResolver(),
    OperationGuard? guard,
  }) : _resolver = resolver,
       _guard = guard ?? OperationGuard(resolver: resolver);

  final PermissionResolver _resolver;
  final OperationGuard _guard;

  OperationAuthResult authorize({
    required AuthorizationContext? context,
    AppUser? localUser,
    required String eventId,
    required String vehicleId,
    required String direction,
    required TripCheckOperation operation,
  }) {
    if (eventId.trim().isEmpty || vehicleId.trim().isEmpty) {
      return const OperationAuthResult.deny(
        'Evento e veículo são obrigatórios.',
      );
    }

    if (context != null && !context.isLocalDemo) {
      if (!context.hasValidSession) {
        return const OperationAuthResult.deny('Sessão inválida.');
      }
      if (!context.vehicleBelongsToEvent(vehicleId, eventId)) {
        return const OperationAuthResult.deny(
          'Veículo não pertence ao evento autorizado.',
        );
      }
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

    return _guard.requireTripCheck(
      eventId: eventId,
      vehicleId: vehicleId,
      direction: direction,
      operation: operation,
      context: context,
      localUser: localUser,
    );
  }
}
