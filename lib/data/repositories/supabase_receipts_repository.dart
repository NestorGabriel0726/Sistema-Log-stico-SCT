import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../domain/models.dart';
import '../../domain/repositories/receipts_repository.dart';
import 'supabase_error_mapper.dart';
import '../operational_read_context.dart';
import 'operational_chronological_pages.dart';
import 'supabase_realtime.dart';

class SupabaseReceiptsRepository implements ReceiptsRepository, RemoteReceiptAccess {
  SupabaseReceiptsRepository(this._client, {this.readScope});

  final SupabaseClient _client;
  final OperationalReadScope? Function()? readScope;

  OperationalReadScope? _captureScope() {
    if (readScope == null) return null;
    final scope = readScope!();
    if (scope == null) throw StateError('Contexto operacional indisponível.');
    scope.check();
    return scope;
  }

  static const _obsoleteUpload = StoreResult.error(
    'Contexto alterado. O envio pode precisar de revisão; consulte o histórico antes de repetir.',
  );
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
    final extension=switch(cleanMime) {
      'image/jpeg'=>'jpg', 'image/png'=>'png','image/webp'=>'webp','application/pdf'=>'pdf',
      _=>throw const FormatException('Formato inválido'),
    };
    final path = '${eventId.trim()}/${paymentId.trim()}/${const Uuid().v4()}.$extension';
    var uploadedToStorage = false;
    OperationalReadScope? scope;
    try {
      scope = _captureScope();
      if (scope != null) {
        await scope.requirePayment(paymentId.trim(), eventId: eventId.trim());
        scope.check();
      }
      await _client.storage
          .from(bucket)
          .uploadBinary(
            path,
            Uint8List.fromList(bytes),
            fileOptions: FileOptions(contentType: cleanMime, upsert: false),
          );
      uploadedToStorage = true;
      if (scope != null) {
        await scope.requirePayment(paymentId.trim(), eventId: eventId.trim());
        scope.check();
      }
      final metadata=await _client.from('payment_receipts').insert({
        'payment_id': paymentId.trim(),
        'storage_path': path,
        'file_name': fileName.trim(),
        'mime_type': cleanMime,
        'uploaded_by': _client.auth.currentUser?.id,
      }).select('id,payment_id,storage_path').single();
      scope?.check();
      if (metadata['id'] is! String || metadata['payment_id']!=paymentId.trim() ||
          metadata['storage_path']!=path) {
        return const StoreResult.error('Envio não confirmado. Consulte os comprovantes antes de repetir.',
          errorCode:'INVALID_RPC_RESPONSE');
      }
      return StoreResult.ok(path);
    } catch (e) {
      // Never reconcile or send a second request using a replacement session.
      if (readScope != null && (scope == null || !scope.isCurrent())) {
        return _obsoleteUpload;
      }
      // A failed HTTP response can hide a successful metadata commit.
      // Check the exact path before any cleanup; never delete a referenced file.
      if (uploadedToStorage) {
        try {
          scope?.check();
          final existing=await _client.from('payment_receipts').select('id,payment_id')
            .eq('storage_path',path).maybeSingle();
          scope?.check();
          if (existing!=null && existing['payment_id']==paymentId.trim()) {
            return StoreResult.ok(path);
          }
          // Never delete via the client. A privileged orphan reconciliation
          // process can inspect unreferenced objects after the upload settles.
          return const StoreResult.error(
            'Envio não confirmado. Consulte o histórico antes de repetir; o arquivo pode precisar de revisão.',
          );
        } catch (_) {
          return const StoreResult.error('Envio não confirmado; o comprovante pode precisar de revisão.');
        }
      }
      return mapSupabaseError(e);
    }
  }

  @override
  Future<List<RemoteReceiptAttachment>> listForPayment(String paymentId) async {
    final scope = _captureScope();
    if (scope != null && !identical(scope.client, _client)) {
      throw StateError('Cliente operacional alterado.');
    }
    final stamp = SupabaseRealtimeHub.sessionStamp(_client.auth.currentSession);
    void check() {
      scope?.check();
      if (SupabaseRealtimeHub.sessionStamp(_client.auth.currentSession) != stamp) {
        throw StateError('Sessão remota alterada.');
      }
    }
    Future<String> requireReceipts() async {
      check();
      if (scope != null) await scope.requirePayment(paymentId);
      final payment = await _client.from('payments')
          .select('id,passages!inner(event_id)').eq('id', paymentId).maybeSingle();
      check();
      final passage = payment?['passages'];
      final eventId = passage is Map ? passage['event_id'] : null;
      if (payment == null || payment['id'] != paymentId ||
          eventId is! String || !_uuidRegex.hasMatch(eventId)) {
        throw StateError('Pagamento remoto indisponível.');
      }
      if (scope != null) await scope.requirePayment(paymentId, eventId: eventId);
      final coordinator = await _client.rpc('is_event_coordinator',
          params: {'p_event_id': eventId});
      check();
      if (coordinator == true) return eventId;
      for (final permission in ['view_receipts', 'view_financial_data']) {
        final allowed = await _client.rpc('has_event_permission',
            params: {'p_event_id': eventId, 'p_permission': permission});
        check();
        if (allowed == true) return eventId;
      }
      throw StateError('Leitura de comprovantes não autorizada.');
    }
    final eventId = await requireReceipts();
    const columns = 'id,payment_id,storage_path,file_name,mime_type,created_at';
    final rows = await readOperationalChronologicalPages(
      ascending: true, checkScope: check,
      accepts: (row) => row['payment_id'] == paymentId,
      readPage: (timestamp, id, limit) async {
        final query = _client.from('payment_receipts').select(columns).eq('payment_id', paymentId);
        if (timestamp != null) {
          final tied = await _client.from('payment_receipts').select(columns)
              .eq('payment_id', paymentId).eq('created_at', timestamp).gt('id', id!)
              .order('id', ascending: true).limit(limit);
          check();
          if (tied.isNotEmpty) return tied;
          return await query.gt('created_at', timestamp)
              .order('created_at', ascending: true).order('id', ascending: true).limit(limit);
        }
        return await query.order('created_at', ascending: true)
            .order('id', ascending: true).limit(limit);
      },
    );
    if (await requireReceipts() != eventId) {
      throw StateError('Contexto do pagamento alterado.');
    }
    check();
    return rows.map((row) {
      final path=row['storage_path'];
      if(row['payment_id']!=paymentId || row['id'] is! String || path is! String ||
        path.split('/').length!=3 || path.split('/')[0]!=eventId || path.split('/')[1]!=paymentId ||
        row['file_name'] is! String || !allowedMimeTypes.contains(row['mime_type'])) {
        throw const FormatException('Comprovante remoto inválido.');
      }
      return RemoteReceiptAttachment(id:row['id'] as String,paymentId:paymentId,storagePath:path,
        fileName:row['file_name'] as String,mimeType:row['mime_type'] as String);
    }).toList(growable:false);
  }

  @override
  Future<List<int>> download(RemoteReceiptAttachment attachment) async {
    final scope = _captureScope();
    if (scope != null) {
      final parts = attachment.storagePath.split('/');
      if (parts.length != 3 || parts[1] != attachment.paymentId) {
        throw const FormatException('Comprovante inválido.');
      }
      await scope.requirePayment(attachment.paymentId, eventId: parts[0]);
    }
    final bytes=await _client.storage.from(bucket).download(attachment.storagePath);
    scope?.check();
    if(bytes.isEmpty || bytes.length>maxFileSizeBytes) throw const FormatException('Comprovante inválido.');
    return bytes;
  }

  @override
  Future<Uri?> signedDownloadUrl(String storagePath) async {
    try {
      final scope = _captureScope();
      if (scope != null) {
        final parts = storagePath.split('/');
        if (parts.length != 3) return null;
        await scope.requirePayment(parts[1], eventId: parts[0]);
      }
      final url = await _client.storage
          .from(bucket)
          .createSignedUrl(storagePath, 60 * 10);
      scope?.check();
      return Uri.tryParse(url);
    } catch (_) {
      return null;
    }
  }
}
