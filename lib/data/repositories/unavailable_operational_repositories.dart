import '../../domain/models.dart';
import '../../domain/repositories/allocations_repository.dart';
import '../../domain/repositories/check_in_repository.dart';
import '../../domain/repositories/passages_repository.dart';
import '../../domain/repositories/passengers_repository.dart';
import '../../domain/repositories/receipts_repository.dart';
import '../../domain/repositories/vehicles_repository.dart';

const _defaultUnavailableMessage =
    'O modo remoto Supabase está ativo, mas o cliente remoto não está '
    'disponível. Os dados locais não foram usados nem modificados.';

class UnavailableVehiclesRepository implements VehiclesRepository {
  const UnavailableVehiclesRepository([
    this.message = _defaultUnavailableMessage,
  ]);

  final String message;

  @override
  Future<List<Vehicle>> listVehicles(String eventId) =>
      Future.error(StateError(message));

  @override
  Future<Vehicle?> getVehicle(String id) => Future.error(StateError(message));

  @override
  Future<StoreResult> addVehicle({
    required String eventId,
    required String name,
    required VehicleType type,
    required int physicalCapacity,
    required int localCapacity,
    List<VehicleStop> stops = const [],
  }) async => StoreResult.error(message);

  @override
  Future<StoreResult> updateVehicle(
    Vehicle vehicle, {
    Map<String, String>? reassignStops,
  }) async => StoreResult.error(message);

  @override
  Future<StoreResult> assignVehicleStaff({
    required String eventId,
    required String vehicleId,
    String? captainPassengerId,
    String? captainPersonId,
    String? captainUserId,
    String? helperPassengerId,
    String? helperPersonId,
    String? helperUserId,
  }) async => StoreResult.error(message);

  @override
  Stream<List<Vehicle>> watchVehicles(String eventId) =>
      Stream.error(StateError(message));
}

class UnavailablePassengersRepository implements PassengersRepository {
  const UnavailablePassengersRepository([
    this.message = _defaultUnavailableMessage,
  ]);

  final String message;

  @override
  Future<List<Passenger>> listPassengers(String eventId) =>
      Future.error(StateError(message));

  @override
  Future<Passenger?> getPassenger(String id) =>
      Future.error(StateError(message));

  @override
  Future<StoreResult> updatePassengerDays({
    required String passengerId,
    required List<String> dayIds,
  }) async => StoreResult.error(message);

  @override
  Stream<List<Passenger>> watchPassengers(String eventId) =>
      Stream.error(StateError(message));
}

class UnavailablePassagesRepository implements PassagesRepository {
  const UnavailablePassagesRepository([
    this.message = _defaultUnavailableMessage,
  ]);

  final String message;

  @override
  Future<List<PassageGroup>> listPassages(String eventId) =>
      Future.error(StateError(message));

  @override
  Future<PassageGroup?> getPassage(String id) =>
      Future.error(StateError(message));

  @override
  Future<StoreResult> createPassage({
    required String eventId,
    required String buyerName,
    required int paidCents,
    required PaymentMethod method,
    required List<PassengerDraft> passengers,
    List<String> receiptNotes = const [],
    List<String> receiptPaths = const [],
    String? receiptPath,
    String? receiptFileName,
    bool confirmBypass = false,
    CivilDate? registrationDate,
    CivilDate? paymentDate,
    String? payerId,
    String? payerNameSnapshot,
    List<PaymentAllocationSpec>? paymentAllocations,
  }) async => StoreResult.error(message);

  @override
  Future<StoreResult> updatePassage({
    required String passageId,
    required String eventId,
    required String buyerName,
    required PaymentMethod method,
    required List<PassengerDraft> passengers,
    List<String>? receiptPaths,
  }) async => StoreResult.error(message);

  @override
  Future<StoreResult> addPayment({
    required String passageId,
    required int extraCents,
    required PaymentMethod method,
    String? receiptNote,
    String? receiptPath,
    String? receiptFileName,
    CivilDate? paymentDate,
    String? payerId,
    String? payerNameSnapshot,
    List<PaymentAllocationSpec>? paymentAllocations,
  }) async => StoreResult.error(message);

  @override
  Future<StoreResult> addPassenger({
    required String passageId,
    required PassengerDraft newPassenger,
  }) async => StoreResult.error(message);

  @override
  Future<StoreResult> addPassengerAndPayment({
    required String passageId,
    required PassengerDraft newPassenger,
    required int extraCents,
    required PaymentMethod method,
    String? receiptNote,
    String? receiptPath,
    String? receiptFileName,
    CivilDate? paymentDate,
    String? payerId,
    String? payerNameSnapshot,
    List<PaymentAllocationSpec>? paymentAllocations,
  }) async => StoreResult.error(message);

  @override
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  removePassengerFromPassage({
    required String passageId,
    required String passengerId,
  }) async => (
    result: StoreResult.error(message),
    orphanReceiptCandidates: const <String>[],
  );

  @override
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  deletePassage({required String passageId}) async => (
    result: StoreResult.error(message),
    orphanReceiptCandidates: const <String>[],
  );

  @override
  Stream<List<PassageGroup>> watchPassages(String eventId) =>
      Stream.error(StateError(message));
}

class UnavailableAllocationsRepository implements AllocationsRepository {
  const UnavailableAllocationsRepository([
    this.message = _defaultUnavailableMessage,
  ]);

  final String message;

  @override
  Future<List<Allocation>> listForEvent(
    String eventId, {
    bool activeOnly = true,
  }) => Future.error(StateError(message));

  @override
  Future<List<Allocation>> listForVehicleDay(String vehicleId, String dayId) =>
      Future.error(StateError(message));

  @override
  Future<StoreResult> allocate({
    required String passengerId,
    required String vehicleId,
    required String dayId,
    String? stopId,
  }) async => StoreResult.error(message);

  @override
  Future<StoreResult> relocate({
    required String allocationId,
    required String targetVehicleId,
    String? targetStopId,
    bool confirmed = false,
  }) async => StoreResult.error(message);

  @override
  Future<StoreResult> relocateGroup({
    required List<String> allocationIds,
    required String targetVehicleId,
    String? targetStopId,
    bool confirmed = false,
  }) async => StoreResult.error(message);

  @override
  Future<StoreResult> markDesisted({
    required String allocationId,
    PassengerDraft? substitute,
    String? substituteStopId,
    bool confirmRelocate = false,
    bool confirmGroup = false,
  }) async => StoreResult.error(message);

  @override
  Future<StoreResult> markDesistedGroup({
    required List<String> allocationIds,
    bool confirmed = false,
  }) async => StoreResult.error(message);

  @override
  Future<StoreResult> updateAllocationStop({
    required String allocationId,
    required String? stopId,
  }) async => StoreResult.error(message);

  @override
  Stream<List<Allocation>> watchForEvent(String eventId) =>
      Stream.error(StateError(message));
}

class UnavailableCheckInRepository implements CheckInRepository {
  const UnavailableCheckInRepository([
    this.message = _defaultUnavailableMessage,
  ]);

  final String message;

  @override
  Future<bool> hasCheckIn(String allocationId, String direction) =>
      Future.error(StateError(message));

  @override
  Future<StoreResult> performCheckIn(
    String allocationId,
    String direction, {
    bool confirmEarly = false,
  }) async => StoreResult.error(message);

  @override
  Future<StoreResult> setCheckInOutcome(
    String allocationId,
    String direction,
    CheckInOutcome outcome, {
    bool confirmEarly = false,
  }) async => StoreResult.error(message);

  @override
  Future<StoreResult> revertCheckIn(
    String allocationId,
    String direction,
  ) async => StoreResult.error(message);

  @override
  Stream<List<CheckInRecord>> watchCheckIns(String eventId) =>
      Stream.error(StateError(message));
}

class UnavailableReceiptsRepository implements ReceiptsRepository {
  const UnavailableReceiptsRepository([
    this.message = _defaultUnavailableMessage,
  ]);

  final String message;

  @override
  Future<StoreResult> uploadReceipt({
    required String eventId,
    required String paymentId,
    required String fileName,
    required List<int> bytes,
    required String mimeType,
  }) async => StoreResult.error(message);

  @override
  Future<Uri?> signedDownloadUrl(String storagePath) =>
      Future.error(StateError(message));
}
