import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/models.dart';
import '../../domain/repositories/receipts_repository.dart';
import 'supabase_error_mapper.dart';

class SupabaseReceiptsRepository implements ReceiptsRepository {
  SupabaseReceiptsRepository(this._client);

  final SupabaseClient _client;
  static const bucket = 'payment-receipts';
  static const int maxFileSizeBytes = 10 * 1024 * 1024; // 10 MB
  static const Set<String> allowedMimeTypes = {
    'image/jpeg',
    'image/png',
    'image/webp',
    'application/pdf',
  };

  static final RegExp _uuidRegex = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  /// Valida parâmetros de upload antes de enviar ao Storage.
  static String? validateUploadInput({
    required String eventId,
    required String paymentId,
    required String fileName,
    required int byteLength,
    required String mimeType,
  }) {
    if (!_uuidRegex.hasMatch(eventId.trim()) ||
        !_uuidRegex.hasMatch(paymentId.trim())) {
      return 'Identificadores de evento ou pagamento inválidos para o comprovante.';
    }
    final cleanName = fileName.trim();
    if (cleanName.isEmpty ||
        cleanName.contains('..') ||
        cleanName.contains('/') ||
        cleanName.contains('\\')) {
      return 'Nome de arquivo inválido para comprovante.';
    }
    if (byteLength <= 0 || byteLength > maxFileSizeBytes) {
      return 'Tamanho do comprovante inválido (máximo de 10 MB).';
    }
    if (!allowedMimeTypes.contains(mimeType.trim().toLowerCase())) {
      return 'Formato de comprovante não permitido. Use JPEG, PNG, WEBP ou PDF.';
    }
    return null;
  }

  @override
  Future<StoreResult> uploadReceipt({
    required String eventId,
    required String paymentId,
    required String fileName,
    required List<int> bytes,
    required String mimeType,
  }) async {
    final validationError = validateUploadInput(
      eventId: eventId,
      paymentId: paymentId,
      fileName: fileName,
      byteLength: bytes.length,
      mimeType: mimeType,
    );
    if (validationError != null) {
      return StoreResult.error(validationError);
    }

    final cleanMime = mimeType.trim().toLowerCase();
    final path = '${eventId.trim()}/${paymentId.trim()}/${fileName.trim()}';
    var uploadedToStorage = false;
    try {
      await _client.storage
          .from(bucket)
          .uploadBinary(
            path,
            Uint8List.fromList(bytes),
            fileOptions: FileOptions(contentType: cleanMime, upsert: false),
          );
      uploadedToStorage = true;
      await _client.from('payment_receipts').insert({
        'payment_id': paymentId.trim(),
        'storage_path': path,
        'file_name': fileName.trim(),
        'mime_type': cleanMime,
        'uploaded_by': _client.auth.currentUser?.id,
      });
      return StoreResult.ok(path);
    } catch (e) {
      // Limpeza controlada de arquivo órfão quando o registro de metadados falhar.
      if (uploadedToStorage) {
        try {
          await _client.storage.from(bucket).remove([path]);
        } catch (_) {
          // Mantém o erro original caso a limpeza também falhe (ex.: sem delete).
        }
      }
      return mapSupabaseError(e);
    }
  }

  @override
  Future<Uri?> signedDownloadUrl(String storagePath) async {
    try {
      final url = await _client.storage
          .from(bucket)
          .createSignedUrl(storagePath, 60 * 10);
      return Uri.tryParse(url);
    } catch (_) {
      return null;
    }
  }
}
