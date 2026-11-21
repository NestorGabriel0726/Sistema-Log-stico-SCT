import '../../domain/models.dart';

/// Resolução pura dos nomes da equipe do veículo (Etapa C3).
///
/// Fonte: designação em [Vehicle] (`captainPassengerId` / `helperPassengerId`),
/// com nome ao vivo do passageiro quando disponível, senão snapshot
/// (`captainName` / `helperName`) gravado em [LocalAppStore.assignVehicleStaff].
abstract class CheckInVehicleTeam {
  static const unsetCaptain = 'Capitão não designado';
  static const unsetHelper = 'Ajudante não designado';

  /// Nome a exibir para o capitão, ou null se não houver designação confirmável.
  static String? captainDisplayName({
    required Vehicle vehicle,
    required Passenger? Function(String id) passengerById,
  }) {
    return _resolveName(
      passengerId: vehicle.captainPassengerId,
      snapshotName: vehicle.captainName,
      passengerById: passengerById,
    );
  }

  /// Nome a exibir para o ajudante, ou null se não houver designação confirmável.
  static String? helperDisplayName({
    required Vehicle vehicle,
    required Passenger? Function(String id) passengerById,
  }) {
    return _resolveName(
      passengerId: vehicle.helperPassengerId,
      snapshotName: vehicle.helperName,
      passengerById: passengerById,
    );
  }

  static String captainLabel({
    required Vehicle vehicle,
    required Passenger? Function(String id) passengerById,
  }) {
    return captainDisplayName(vehicle: vehicle, passengerById: passengerById) ??
        unsetCaptain;
  }

  static String helperLabel({
    required Vehicle vehicle,
    required Passenger? Function(String id) passengerById,
  }) {
    return helperDisplayName(vehicle: vehicle, passengerById: passengerById) ??
        unsetHelper;
  }

  static String? _resolveName({
    required String? passengerId,
    required String? snapshotName,
    required Passenger? Function(String id) passengerById,
  }) {
    final id = passengerId?.trim();
    if (id == null || id.isEmpty) return null;
    final live = passengerById(id)?.name.trim();
    if (live != null && live.isNotEmpty) return live;
    final snap = snapshotName?.trim();
    if (snap != null && snap.isNotEmpty) return snap;
    return null;
  }
}
