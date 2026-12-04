import '../models.dart';

abstract class AllocationsRepository {
  Future<List<Allocation>> listForEvent(
    String eventId, {
    bool activeOnly = true,
  });

  Future<List<Allocation>> listForVehicleDay(String vehicleId, String dayId);

  Future<StoreResult> allocate({
    required String passengerId,
    required String vehicleId,
    required String dayId,
    String? stopId,
  });

  Future<StoreResult> relocate({
    required String allocationId,
    required String targetVehicleId,
    String? targetStopId,
    bool confirmed = false,
  });

  Future<StoreResult> relocateGroup({
    required List<String> allocationIds,
    required String targetVehicleId,
    String? targetStopId,
    bool confirmed = false,
  });

  Future<StoreResult> markDesisted({
    required String allocationId,
    PassengerDraft? substitute,
    String? substituteStopId,
    bool confirmRelocate = false,
    bool confirmGroup = false,
  });

  Future<StoreResult> markDesistedGroup({
    required List<String> allocationIds,
    bool confirmed = false,
  });

  Future<StoreResult> updateAllocationStop({
    required String allocationId,
    required String? stopId,
  });

  Stream<List<Allocation>> watchForEvent(String eventId);
}

/// Explicit transfer of a registered substitute. Separate from the local
/// repository contract so the remote caller must confirm the exact group.
abstract interface class RemoteAllocationSubstitution {
  Future<StoreResult> substituteWithRelocation({
    required String allocationId,
    required String substitutePassengerId,
    required List<String> substituteAllocationIds,
    String? stopId,
    bool confirmed = false,
  });
}
