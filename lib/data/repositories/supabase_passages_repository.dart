import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/utils/document_type_codec.dart';
import '../../domain/models.dart';
import '../../domain/repositories/passages_repository.dart';
import '../operational_read_context.dart';
import 'supabase_passage_graph_reader.dart';
import 'paged_financial_snapshot_reader.dart';
import 'supabase_error_mapper.dart';
import 'supabase_mappers.dart';
import 'supabase_realtime.dart';
import 'financial_realtime_dependencies.dart';

class SupabasePassagesRepository implements PassagesRepository, RemotePaymentMaintenance {
  SupabasePassagesRepository(this._client, {this.readScope, this.snapshotLoader});

  final SupabaseClient _client;
  final OperationalReadScope? Function()? readScope;
  final FinancialSnapshotLoader? snapshotLoader;

  /// Used by the single shared financial provider; no legacy fallback once
  /// an explicit transactional transport has been selected.
  Future<TransactionalFinancialRead> loadFinancialSnapshot(String eventId,
      {required OperationalReadScope pinnedScope}) async {
    final scope = _requireReadScope();
    if (scope != pinnedScope) {
      throw StateError('Contexto financeiro alterado.');
    }
    final loader = snapshotLoader;
    if (loader == null) throw StateError('Transporte financeiro indisponível.');
    final result = await loader(pinnedScope, eventId);
    pinnedScope.check();
    return result;
  }

  Future<List<PassageGroup>> _loadList(OperationalReadScope scope, String eventId) async {
    final loader = snapshotLoader;
    if (loader == null) return loadSupabasePassageGraph(scope, eventId);
    final result = await loader(scope, eventId);
    scope.check();
    return result.groups;
  }

  @override
  Future<List<PassageGroup>> listPassages(String eventId) async {
    final scope = _requireReadScope();
    return _loadList(scope, eventId);
  }

  OperationalReadScope _requireReadScope() {
    final scope = readScope?.call();
    if (scope == null || !identical(scope.client, _client)) {
      throw StateError('Contexto financeiro indisponível.');
    }
    final session = _client.auth.currentSession;
    if (scope.userId != session?.user.id ||
        scope.stamp != SupabaseRealtimeHub.sessionStamp(session)) {
      throw StateError('Contexto financeiro indisponível.');
    }
    scope.check();
    return scope;
  }

  @override
  Future<PassageGroup?> getPassage(String id) async {
    final scope = _requireReadScope();
    final loader = snapshotLoader;
    if (loader == null) return loadSupabasePassageById(scope, id);
    final eventId = await resolveSupabasePassageEventId(scope, id);
    if (eventId == null) return null;
    final snapshot = await loader(scope, eventId, passageId: id);
    scope.check();
    if (snapshot.groups.length != 1 || snapshot.groups.single.id != id) {
      throw const FormatException('Passagem alterada durante a leitura.');
    }
    return snapshot.groups.single;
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
    if (receiptPaths.isNotEmpty || receiptPath != null || receiptFileName != null) {
      return const StoreResult.error(
        'Anexos de comprovantes ainda não estão disponíveis no cadastro remoto.',
      );
    }
    try {
      final drafts = passengers.map(passengerDraftToRpc).toList();
      if (paymentAllocations != null && paidCents > 0) {
        final destinations = List.generate(drafts.length, (_) => <Map<String, dynamic>>[]);
        final seen = <String>{};
        var total = 0;
        for (final spec in paymentAllocations) {
          final i = spec.passengerDraftIndex;
          if (i == null || i < 0 || i >= drafts.length ||
              spec.passengerId != null || !passengers[i].dayIds.contains(spec.dayId) ||
              spec.amountCents <= 0 || !seen.add('$i|${spec.dayId}')) {
            throw const FormatException('Destinação inicial inválida.');
          }
          total += spec.amountCents;
          destinations[i].add({'event_day_id': spec.dayId, 'amount_cents': spec.amountCents});
        }
        if (total > paidCents) throw const FormatException('Destinações acima do valor recebido.');
        for (var i = 0; i < drafts.length; i++) {
          drafts[i]['allocations'] = destinations[i];
        }
      } else if (paymentAllocations?.isNotEmpty ?? false) {
        throw const FormatException('Destinações sem pagamento.');
      }
      final response = await _client.rpc(
        'create_passage_group_detailed',
        params: {
          'p_event_id': eventId,
          'p_buyer_name': buyerName.trim(),
          'p_paid_cents': paidCents,
          'p_payment_method': pgPaymentMethod(method),
          'p_passengers': drafts,
          'p_notes': receiptNotes.isEmpty ? null : receiptNotes.join('\n'),
          'p_confirm_bypass': confirmBypass,
          'p_registration_date': registrationDate?.value,
          'p_payment_date': paymentDate?.value,
          'p_payer_person_id': payerId,
          'p_payer_name_snapshot': payerNameSnapshot?.trim(),
        },
      );
      return _confirmedMutation(response, 'passage_id');
    } on FormatException catch (e) {
      return StoreResult.error(e.message);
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
    if (receiptPath != null || receiptFileName != null) {
      return const StoreResult.error(
        'O envio remoto de comprovantes ainda não está disponível.',
      );
    }
    try {
      if (extraCents <= 0) throw const FormatException('Informe um valor válido.');
      final payload = paymentAllocations == null
          ? null
          : _destinationPayload(paymentAllocations, maximum: extraCents);
      final response = await _client.rpc(
        'record_payment',
        params: {
          'p_passage_id': passageId,
          'p_amount_cents': extraCents,
          'p_payment_method': pgPaymentMethod(method),
          'p_notes': receiptNote,
          'p_payment_date': paymentDate?.value,
          'p_payer_person_id': payerId,
          'p_payer_name_snapshot': payerNameSnapshot?.trim(),
          'p_allocations_known': paymentAllocations != null,
          'p_allocations': payload,
        },
      );
      return _confirmedPayment(response, known: payload != null, count: payload?.length ?? 0);
    } on FormatException catch (e) {
      return StoreResult.error(e.message);
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  static List<Map<String, dynamic>> _destinationPayload(
    List<PaymentAllocationSpec> specs, {int? maximum}
  ) {
    final seen = <String>{};
    var total = 0;
    final result = <Map<String, dynamic>>[];
    for (final spec in specs) {
      final passenger = spec.passengerId?.trim();
      final day = spec.dayId.trim();
      if (passenger == null || passenger.isEmpty || day.isEmpty ||
          spec.passengerDraftIndex != null || spec.amountCents <= 0 ||
          !seen.add('$passenger|$day')) {
        throw const FormatException('Destinação de pagamento inválida.');
      }
      total += spec.amountCents;
      result.add({'passenger_id': passenger, 'event_day_id': day, 'amount_cents': spec.amountCents});
    }
    if (maximum != null && total > maximum) {
      throw const FormatException('Destinações acima do valor recebido.');
    }
    return result;
  }

  static StoreResult _confirmedMutation(dynamic response, String idKey, {String? expectedId}) {
    if (response is Map && response['success'] == true &&
        response[idKey] is String && (response[idKey] as String).isNotEmpty &&
        (expectedId == null || response[idKey] == expectedId)) {
      return const StoreResult.ok();
    }
    return const StoreResult.error(
      'Resposta não confirmada pelo servidor. Consulte o registro antes de tentar novamente.',
    );
  }

  static StoreResult _confirmedPayment(dynamic response, {
    required bool known, required int count, String? expectedId,
  }) {
    final confirmation = _confirmedMutation(response, 'payment_id', expectedId: expectedId);
    if (!confirmation.ok) return confirmation;
    if (response is! Map || response['allocations_known'] != known ||
        response['allocations_count'] != count) {
      return const StoreResult.error(
        'Resposta financeira não confirmada. Consulte o registro antes de tentar novamente.',
      );
    }
    return confirmation;
  }

  @override
  Future<StoreResult> reconcilePaymentAllocations({
    required String paymentId,
    required List<PaymentAllocationSpec> paymentAllocations,
  }) async {
    try {
      final payload = _destinationPayload(paymentAllocations);
      final response = await _client.rpc('reconcile_payment_allocations', params: {
        'p_payment_id': paymentId,
        'p_allocations': payload,
      });
      return _confirmedPayment(response, known: true, count: payload.length, expectedId: paymentId);
    } on FormatException catch (e) {
      return StoreResult.error(e.message);
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<StoreResult> voidPayment({
    required String paymentId,
    required String reason,
  }) async {
    if (paymentId.trim().isEmpty || reason.trim().isEmpty) {
      return const StoreResult.error('Informe o motivo do estorno.');
    }
    try {
      final response = await _client.rpc('void_payment', params: {
        'p_payment_id': paymentId,
        'p_reason': reason.trim(),
      });
      final confirmation = _confirmedMutation(response, 'payment_id', expectedId: paymentId);
      if (!confirmation.ok) return confirmation;
      if (response is! Map || response['status'] != 'VOIDED') {
        return const StoreResult.error('Estorno não confirmado. Consulte o histórico.');
      }
      return confirmation;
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
  Stream<List<PassageGroup>> watchPassages(String eventId) {
    // Pin the selected authority for the lifetime of this watch. Never
    // recapture a different environment during a refresh of the same stream.
    late final OperationalReadScope scope;
    try {
      scope = _requireReadScope();
    } catch (error, stack) {
      return Stream.error(error, stack);
    }
    return SupabaseRealtimeHub(_client).watchSnapshots(
      FinancialRealtimeDependencies.passages,
      () => _loadList(scope, eventId),
      eventId: eventId,
      discardOnSignal: true,
    );
  }
}
