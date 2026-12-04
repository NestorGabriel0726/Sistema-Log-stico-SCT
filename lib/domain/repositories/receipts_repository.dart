import '../models.dart';

abstract class ReceiptsRepository {
  Future<StoreResult> uploadReceipt({
    required String eventId,
    required String paymentId,
    required String fileName,
    required List<int> bytes,
    required String mimeType,
  });

  Future<Uri?> signedDownloadUrl(String storagePath);
}

class RemoteReceiptAttachment {
  const RemoteReceiptAttachment({required this.id,required this.paymentId,required this.storagePath,
    required this.fileName,required this.mimeType});
  final String id;
  final String paymentId;
  final String storagePath;
  final String fileName;
  final String mimeType;
}

/// Private receipt reads use the current user's token, never service_role.
abstract interface class RemoteReceiptAccess {
  Future<List<RemoteReceiptAttachment>> listForPayment(String paymentId);
  Future<List<int>> download(RemoteReceiptAttachment attachment);
}
