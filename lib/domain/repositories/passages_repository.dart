import '../models.dart';

abstract class PassagesRepository {
  Future<List<PassageGroup>> listPassages(String eventId);

  Future<PassageGroup?> getPassage(String id);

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
  });

  Future<StoreResult> updatePassage({
    required String passageId,
    required String eventId,
    required String buyerName,
    required PaymentMethod method,
    required List<PassengerDraft> passengers,

    /// Quando informado, substitui a lista de arquivos da passagem
    /// (acúmulo/remoção decididos pela UI). Não altera valores financeiros.
    List<String>? receiptPaths,
  });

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
  });

  /// Inclusão operacional de COLO sem pagamento (E2).
  Future<StoreResult> addPassenger({
    required String passageId,
    required PassengerDraft newPassenger,
  });

  /// Cria um novo passageiro e registra um pagamento na mesma operação
  /// atômica (Etapa 2.8). COLO deve usar [addPassenger].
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
  });

  /// Remoção segura de um passageiro (Etapa E2).
  /// Retorna também paths candidatos a limpeza física de comprovantes.
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  removePassengerFromPassage({
    required String passageId,
    required String passengerId,
  });

  /// Exclusão integral segura de uma passagem (Etapa E3).
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  deletePassage({required String passageId});

  Stream<List<PassageGroup>> watchPassages(String eventId);
}

/// Remote financial maintenance. Kept separate from the local repository
/// contract until local history and the remote maintenance UI are integrated.
abstract interface class RemotePaymentMaintenance {
  Future<StoreResult> reconcilePaymentAllocations({
    required String paymentId,
    required List<PaymentAllocationSpec> paymentAllocations,
  });

  Future<StoreResult> voidPayment({
    required String paymentId,
    required String reason,
  });
}
