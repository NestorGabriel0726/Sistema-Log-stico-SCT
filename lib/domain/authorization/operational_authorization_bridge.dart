import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/operation_guard.dart';
import 'package:transport_logistics/domain/authorization/vehicle_check_authorization.dart';

/// Ponte Etapa F: liga o [LocalAppStore] ao contexto hidratado sem reescrevê-lo.
///
/// - [enabled] false → modo local/demo clássico (`AppUser` / gates existentes).
/// - [enabled] true → fail-closed via [OperationGuard] / [VehicleCheckAuthorization].
class OperationalAuthorizationBridge {
  OperationalAuthorizationBridge({
    required this.enabled,
    required this.readContext,
    required this.guard,
    required this.vehicleCheck,
  });

  /// `true` somente em [AuthMode.supabase] (auth remoto).
  final bool enabled;

  final AuthorizationContext Function() readContext;
  final OperationGuard guard;
  final VehicleCheckAuthorization vehicleCheck;
}
