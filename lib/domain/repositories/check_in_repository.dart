import '../models.dart';

abstract class CheckInRepository {
  Future<bool> hasCheckIn(String allocationId, String direction);

  Future<StoreResult> performCheckIn(
    String allocationId,
    String direction, {
    bool confirmEarly = false,
  });

  /// Define comparecimento ou ausência no trecho (substitui registro prévio).
  Future<StoreResult> setCheckInOutcome(
    String allocationId,
    String direction,
    CheckInOutcome outcome, {
    bool confirmEarly = false,
  });

  Future<StoreResult> revertCheckIn(String allocationId, String direction);

  Stream<List<CheckInRecord>> watchCheckIns(String eventId);
}
