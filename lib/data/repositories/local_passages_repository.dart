import '../../domain/models.dart';
import '../../domain/repositories/passages_repository.dart';
import '../local_app_store.dart';
import 'store_change_stream.dart';

class LocalPassagesRepository implements PassagesRepository {
  LocalPassagesRepository(this._store);

  final LocalAppStore _store;

  @override
  Future<List<PassageGroup>> listPassages(String eventId) async {
    return _store.passagesForEvent(eventId);
  }

  @override
  Future<PassageGroup?> getPassage(String id) async {
    return _store.passageById(id);
  }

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
  }) async {
    return _store.createPassage(
      eventId: eventId,
      buyerName: buyerName,
      paidCents: paidCents,
      method: method,
      passengers: passengers,
      receiptNotes: receiptNotes,
      receiptPaths: receiptPaths,
      receiptPath: receiptPath,
      receiptFileName: receiptFileName,
      confirmBypass: confirmBypass,
      registrationDate: registrationDate,
      paymentDate: paymentDate,
      payerId: payerId,
      payerNameSnapshot: payerNameSnapshot,
      paymentAllocations: paymentAllocations,
    );
  }

  @override
  Future<StoreResult> updatePassage({
    required String passageId,
    required String eventId,
    required String buyerName,
    required PaymentMethod method,
    required List<PassengerDraft> passengers,
    List<String>? receiptPaths,
  }) async {
    return _store.updatePassage(
      passageId: passageId,
      eventId: eventId,
      buyerName: buyerName,
      method: method,
      passengers: passengers,
      receiptPaths: receiptPaths,
    );
  }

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
  }) async {
    return _store.addPayment(
      passageId: passageId,
      extraCents: extraCents,
      method: method,
      receiptNote: receiptNote,
      receiptPath: receiptPath,
      receiptFileName: receiptFileName,
      paymentDate: paymentDate,
      payerId: payerId,
      payerNameSnapshot: payerNameSnapshot,
      paymentAllocations: paymentAllocations,
    );
  }

  @override
  Future<StoreResult> addPassenger({
    required String passageId,
    required PassengerDraft newPassenger,
  }) async {
    return _store.addPassenger(
      passageId: passageId,
      newPassenger: newPassenger,
    );
  }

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
  }) async {
    return _store.addPassengerAndPayment(
      passageId: passageId,
      newPassenger: newPassenger,
      extraCents: extraCents,
      method: method,
      receiptNote: receiptNote,
      receiptPath: receiptPath,
      receiptFileName: receiptFileName,
      paymentDate: paymentDate,
      payerId: payerId,
      payerNameSnapshot: payerNameSnapshot,
      paymentAllocations: paymentAllocations,
    );
  }

  @override
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  removePassengerFromPassage({
    required String passageId,
    required String passengerId,
  }) async {
    return _store.removePassengerFromPassage(
      passageId: passageId,
      passengerId: passengerId,
    );
  }

  @override
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  deletePassage({required String passageId}) async {
    return _store.deletePassage(passageId: passageId);
  }

  @override
  Stream<List<PassageGroup>> watchPassages(String eventId) {
    return storeChangeStream(_store, () => _store.passagesForEvent(eventId));
  }
}
