import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/utils/document_type_codec.dart';
import '../../domain/models.dart';
import '../../domain/repositories/passages_repository.dart';
import 'supabase_error_mapper.dart';
import 'supabase_mappers.dart';
import 'supabase_realtime.dart';

class SupabasePassagesRepository implements PassagesRepository {
  SupabasePassagesRepository(this._client);

  final SupabaseClient _client;

  @override
  Future<List<PassageGroup>> listPassages(String eventId) async {
    final rows = await _client
        .from('passages')
        .select(
          '*, passage_passengers(event_passenger_id), payments(amount_cents, payment_method, notes)',
        )
        .eq('event_id', eventId)
        .neq('status', 'CANCELLED');
    return (rows as List)
        .whereType<Map<String, dynamic>>()
        .map(passageFromRow)
        .toList();
  }

  @override
  Future<PassageGroup?> getPassage(String id) async {
    final row = await _client
        .from('passages')
        .select(
          '*, passage_passengers(event_passenger_id), payments(amount_cents, payment_method, notes)',
        )
        .eq('id', id)
        .maybeSingle();
    if (row == null) return null;
    return passageFromRow(row);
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
    // Detalhamento financeiro (data civil, pagador, alocações) ainda não existe
    // no RPC remoto — recusar para não apresentar sucesso parcial falso.
    if (registrationDate != null ||
        paymentDate != null ||
        payerId != null ||
        (payerNameSnapshot != null && payerNameSnapshot.trim().isNotEmpty) ||
        (paymentAllocations != null && paymentAllocations.isNotEmpty)) {
      return const StoreResult.error(
        'O cadastro financeiro detalhado (data, pagador e alocações por '
        'passageiro/dia) ainda não está disponível no modo remoto.',
      );
    }
    try {
      await _client.rpc(
        'create_passage_group',
        params: {
          'p_event_id': eventId,
          'p_buyer_name': buyerName.trim(),
          'p_paid_cents': paidCents,
          'p_payment_method': pgPaymentMethod(method),
          'p_passengers': passengers.map(passengerDraftToRpc).toList(),
          'p_notes': receiptNotes.isEmpty ? null : receiptNotes.join('\n'),
          'p_confirm_bypass': confirmBypass,
        },
      );
      return const StoreResult.ok();
    } catch (e) {
      final mapped = mapSupabaseError(e);
      if (e.toString().contains('DEADLINE_PASSED') && !confirmBypass) {
        return const StoreResult.confirm(
          'O prazo de passagens já passou. Registrar mesmo assim? A exceção será gravada no histórico.',
        );
      }
      return mapped;
    }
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
    // Modo Supabase: comprovantes de arquivo seguem o bucket/RPC próprios;
    // receiptPaths locais são ignorados aqui (modo padrão do SCT = local).
    try {
      await _client.rpc(
        'update_passage_group',
        params: {
          'p_passage_id': passageId,
          'p_event_id': eventId,
          'p_buyer_name': buyerName.trim(),
          'p_payment_method': pgPaymentMethod(method),
          'p_passengers': passengers.map(passengerDraftToRpc).toList(),
        },
      );
      return const StoreResult.ok();
    } catch (e) {
      return mapSupabaseError(e);
    }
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
    if (paymentDate != null ||
        payerId != null ||
        (payerNameSnapshot != null && payerNameSnapshot.trim().isNotEmpty) ||
        (paymentAllocations != null && paymentAllocations.isNotEmpty)) {
      return const StoreResult.error(
        'O registro financeiro detalhado (data, pagador e alocações por '
        'passageiro/dia) ainda não está disponível no modo remoto.',
      );
    }
    try {
      await _client.rpc(
        'record_payment',
        params: {
          'p_passage_id': passageId,
          'p_amount_cents': extraCents,
          'p_payment_method': pgPaymentMethod(method),
          'p_notes': receiptNote,
        },
      );
      return const StoreResult.ok();
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<StoreResult> addPassenger({
    required String passageId,
    required PassengerDraft newPassenger,
  }) async {
    if (newPassenger.category != PassengerCategory.colo) {
      return const StoreResult.error(
        'A inclusão sem pagamento é permitida apenas para passageiros Colo.',
      );
    }

    final normalizedDocType = DocumentTypeCodec.normalize(
      newPassenger.documentType,
    );
    final dayIds = newPassenger.dayIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    final responsibleId = newPassenger.responsiblePassengerId?.trim();

    try {
      final response = await _client.rpc(
        'add_colo_passenger',
        params: {
          'p_passage_id': passageId.trim(),
          'p_name': newPassenger.name.trim(),
          'p_document_type': normalizedDocType ?? '',
          'p_document_number': newPassenger.documentNumber?.trim() ?? '',
          'p_birth_date': newPassenger.birthDate
              ?.toIso8601String()
              .split('T')
              .first,
          'p_responsible_passenger_id':
              (responsibleId == null || responsibleId.isEmpty)
              ? null
              : responsibleId,
          'p_day_ids': dayIds,
        },
      );

      if (response is Map &&
          response['success'] == true &&
          (response['event_passenger_id']?.toString().trim().isNotEmpty ??
              false)) {
        return const StoreResult.ok();
      }
      return const StoreResult.error(
        'Resposta inesperada do servidor ao incluir o Colo.',
      );
    } catch (e) {
      return mapSupabaseError(e);
    }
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
    // Sem RPC atômico remoto: bloquear antes de qualquer mutação parcial.
    return const StoreResult.error(
      'Adicionar passageiro junto com o pagamento ainda não está disponível '
      'no modo remoto.',
    );
  }

  @override
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  removePassengerFromPassage({
    required String passageId,
    required String passengerId,
  }) async {
    final trimmedPassageId = passageId.trim();
    final trimmedPassengerId = passengerId.trim();
    if (trimmedPassageId.isEmpty || trimmedPassengerId.isEmpty) {
      return (
        result: const StoreResult.error(
          'Passageiro ou passagem inválidos para remoção.',
        ),
        orphanReceiptCandidates: const <String>[],
      );
    }

    try {
      final response = await _client.rpc(
        'remove_passenger_from_passage',
        params: {
          'p_passage_id': trimmedPassageId,
          'p_passenger_id': trimmedPassengerId,
        },
      );

      if (response is Map &&
          response['success'] == true &&
          response['passage_id']?.toString().trim() == trimmedPassageId &&
          response['removed_passenger_id']?.toString().trim() ==
              trimmedPassengerId &&
          (response['event_id']?.toString().trim().isNotEmpty ?? false) &&
          response['remaining_passengers_count'] is int &&
          (response['remaining_passengers_count'] as int) >= 1) {
        return (
          result: const StoreResult.ok('Passageiro removido com sucesso.'),
          orphanReceiptCandidates: const <String>[],
        );
      }

      return (
        result: const StoreResult.error(
          'Resposta inesperada do servidor ao remover o passageiro.',
        ),
        orphanReceiptCandidates: const <String>[],
      );
    } catch (e) {
      return (
        result: mapSupabaseError(e),
        orphanReceiptCandidates: const <String>[],
      );
    }
  }

  @override
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  deletePassage({required String passageId}) async {
    final trimmedPassageId = passageId.trim();
    if (trimmedPassageId.isEmpty) {
      return (
        result: const StoreResult.error('Passagem inválida para exclusão.'),
        orphanReceiptCandidates: const <String>[],
      );
    }

    try {
      final response = await _client.rpc(
        'delete_passage',
        params: {'p_passage_id': trimmedPassageId},
      );

      if (_isValidDeletePassageResponse(response, trimmedPassageId)) {
        return (
          result: const StoreResult.ok('Passagem excluída com sucesso.'),
          orphanReceiptCandidates: const <String>[],
        );
      }

      return (
        result: const StoreResult.error(
          'Resposta inesperada do servidor ao excluir a passagem.',
        ),
        orphanReceiptCandidates: const <String>[],
      );
    } catch (e) {
      return (
        result: mapSupabaseError(e),
        orphanReceiptCandidates: const <String>[],
      );
    }
  }

  static bool _isValidDeletePassageResponse(
    dynamic response,
    String expectedPassageId,
  ) {
    if (response is! Map) return false;
    if (response['success'] != true) return false;
    if (response['passage_id']?.toString().trim() != expectedPassageId) {
      return false;
    }
    final eventId = response['event_id']?.toString().trim();
    if (eventId == null || eventId.isEmpty) return false;

    final removedCount = response['removed_passengers_count'];
    final removedColoCount = response['removed_colo_count'];
    final removedIds = response['removed_passenger_ids'];

    if (removedCount is! int || removedCount < 0) return false;
    if (removedColoCount is! int ||
        removedColoCount < 0 ||
        removedColoCount > removedCount) {
      return false;
    }
    if (removedIds is! List || removedIds.length != removedCount) {
      return false;
    }
    for (final id in removedIds) {
      if (id is! String || id.trim().isEmpty) return false;
    }
    return true;
  }

  @override
  Stream<List<PassageGroup>> watchPassages(String eventId) async* {
    yield await listPassages(eventId);
    final hub = SupabaseRealtimeHub(_client);
    await for (final _ in hub.watchTables([
      'passages',
      'payments',
      'passage_passengers',
    ])) {
      yield await listPassages(eventId);
    }
  }
}
