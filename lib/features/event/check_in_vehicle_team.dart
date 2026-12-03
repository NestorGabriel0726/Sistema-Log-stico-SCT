import '../../domain/models.dart';

/// Resolução pura dos nomes da equipe do veículo (Etapa C3 / D.4.2).
///
/// Suporta tanto a designação local (`captainPassengerId` / `helperPassengerId`)
/// quanto a designação remota por pessoa (`captainPersonId` / `helperPersonId`),
/// sem confundir `event_passengers.id` com `people.id`.
/// Não altera regras de autorização: capitão e ajudante continuam operacionais.
abstract class CheckInVehicleTeam {
  static const unsetCaptain = 'Capitão não designado';
  static const unsetHelper = 'Ajudante não designado';

  /// Nome a exibir para o capitão, ou null se não houver designação confirmável.
  static String? captainDisplayName({
    required Vehicle vehicle,
    required Passenger? Function(String id) passengerById,
    Passenger? Function(String personId)? passengerByPersonId,
  }) {
    return _resolveName(
      passengerId: vehicle.captainPassengerId,
      personId: vehicle.captainPersonId,
      snapshotName: vehicle.captainName,
      passengerById: passengerById,
      passengerByPersonId: passengerByPersonId,
    );
  }

  /// Nome a exibir para o ajudante, ou null se não houver designação confirmável.
  static String? helperDisplayName({
    required Vehicle vehicle,
    required Passenger? Function(String id) passengerById,
    Passenger? Function(String personId)? passengerByPersonId,
  }) {
    return _resolveName(
      passengerId: vehicle.helperPassengerId,
      personId: vehicle.helperPersonId,
      snapshotName: vehicle.helperName,
      passengerById: passengerById,
      passengerByPersonId: passengerByPersonId,
    );
  }

  static String captainLabel({
    required Vehicle vehicle,
    required Passenger? Function(String id) passengerById,
    Passenger? Function(String personId)? passengerByPersonId,
  }) {
    return captainDisplayName(
          vehicle: vehicle,
          passengerById: passengerById,
          passengerByPersonId: passengerByPersonId,
        ) ??
        unsetCaptain;
  }

  static String helperLabel({
    required Vehicle vehicle,
    required Passenger? Function(String id) passengerById,
    Passenger? Function(String personId)? passengerByPersonId,
  }) {
    return helperDisplayName(
          vehicle: vehicle,
          passengerById: passengerById,
          passengerByPersonId: passengerByPersonId,
        ) ??
        unsetHelper;
  }

  static String? _resolveName({
    required String? passengerId,
    required String? personId,
    required String? snapshotName,
    required Passenger? Function(String id) passengerById,
    Passenger? Function(String personId)? passengerByPersonId,
  }) {
    final trimmedPassengerId = passengerId?.trim();
    if (trimmedPassengerId != null && trimmedPassengerId.isNotEmpty) {
      final live = passengerById(trimmedPassengerId)?.name.trim();
      if (live != null && live.isNotEmpty) return live;
      final snap = snapshotName?.trim();
      if (snap != null && snap.isNotEmpty) return snap;
      return null;
    }

    final trimmedPersonId = personId?.trim();
    if (trimmedPersonId != null && trimmedPersonId.isNotEmpty) {
      final liveByPerson = passengerByPersonId
          ?.call(trimmedPersonId)
          ?.name
          .trim();
      if (liveByPerson != null && liveByPerson.isNotEmpty) return liveByPerson;
      final snap = snapshotName?.trim();
      if (snap != null && snap.isNotEmpty) return snap;
      return null;
    }

    return null;
  }
}
