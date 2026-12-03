import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/data/repositories/supabase_error_mapper.dart';
import 'package:transport_logistics/data/repositories/supabase_passages_repository.dart';
import 'package:transport_logistics/data/repositories/unavailable_operational_repositories.dart';

class _RpcCall {
  final String fn;
  final Map<String, dynamic>? params;

  const _RpcCall(this.fn, this.params);
}

class _FakePostgrestFilterBuilder extends Fake
    implements PostgrestFilterBuilder<dynamic> {
  final Future<dynamic> _future;

  _FakePostgrestFilterBuilder(this._future);

  @override
  Future<U> then<U>(
    FutureOr<U> Function(dynamic value) onValue, {
    Function? onError,
  }) {
    return _future.then(onValue, onError: onError);
  }

  @override
  Future<dynamic> catchError(
    Function onError, {
    bool Function(Object error)? test,
  }) {
    return _future.catchError(onError, test: test);
  }

  @override
  Future<dynamic> whenComplete(FutureOr<void> Function() action) {
    return _future.whenComplete(action);
  }

  @override
  Future<dynamic> timeout(
    Duration timeLimit, {
    FutureOr<dynamic> Function()? onTimeout,
  }) {
    return _future.timeout(timeLimit, onTimeout: onTimeout);
  }

  @override
  Stream<dynamic> asStream() => _future.asStream();
}

class _FakeSupabaseClient extends Fake implements SupabaseClient {
  final Future<dynamic> Function(String fn, Map<String, dynamic>? params) onRpc;

  final List<_RpcCall> rpcCalls = <_RpcCall>[];
  final List<String> fromCalls = <String>[];
  int storageAccessCount = 0;

  _FakeSupabaseClient({required this.onRpc});

  @override
  PostgrestFilterBuilder<T> rpc<T>(
    String fn, {
    Map<String, dynamic>? params,
    dynamic get = false,
  }) {
    rpcCalls.add(_RpcCall(fn, params));
    return _FakePostgrestFilterBuilder(onRpc(fn, params))
        as PostgrestFilterBuilder<T>;
  }

  @override
  SupabaseQueryBuilder from(String table) {
    fromCalls.add(table);
    throw StateError('DELETE/query direto em tabela proibido: $table');
  }

  @override
  SupabaseStorageClient get storage {
    storageAccessCount++;
    throw StateError('Acesso ao Storage proibido na exclusão de passagem');
  }
}

void main() {
  const passageUuid = '33333333-3333-4333-8333-333333333333';
  const eventUuid = '11111111-1111-4111-8111-111111111111';
  const pax1Uuid = '44444444-4444-4444-8444-444444444444';
  const pax2Uuid = '55555555-5555-4555-8555-555555555555';

  group('SupabasePassagesRepository.deletePassage — B.2.8.3B', () {
    test(
      'chama exclusivamente a RPC delete_passage com p_passage_id exato e confirma sucesso para resposta válida',
      () async {
        final client = _FakeSupabaseClient(
          onRpc: (fn, params) async => <String, dynamic>{
            'success': true,
            'passage_id': passageUuid,
            'event_id': eventUuid,
            'removed_passenger_ids': <String>[pax1Uuid, pax2Uuid],
            'removed_passengers_count': 2,
            'removed_colo_count': 1,
          },
        );
        final repo = SupabasePassagesRepository(client);

        final outcome = await repo.deletePassage(passageId: '  $passageUuid  ');

        expect(outcome.result.ok, isTrue);
        expect(outcome.result.message, contains('Passagem excluída'));
        expect(outcome.orphanReceiptCandidates, isEmpty);
        expect(client.rpcCalls, hasLength(1));
        expect(client.rpcCalls.single.fn, 'delete_passage');
        expect(
          client.rpcCalls.single.params,
          equals({'p_passage_id': passageUuid}),
        );
        expect(client.fromCalls, isEmpty);
        expect(client.storageAccessCount, 0);
      },
    );

    test(
      'aceita contagem zero quando passagem não possui passageiros',
      () async {
        final client = _FakeSupabaseClient(
          onRpc: (_, _) async => <String, dynamic>{
            'success': true,
            'passage_id': passageUuid,
            'event_id': eventUuid,
            'removed_passenger_ids': <String>[],
            'removed_passengers_count': 0,
            'removed_colo_count': 0,
          },
        );
        final repo = SupabasePassagesRepository(client);

        final outcome = await repo.deletePassage(passageId: passageUuid);

        expect(outcome.result.ok, isTrue);
        expect(outcome.orphanReceiptCandidates, isEmpty);
        expect(client.fromCalls, isEmpty);
        expect(client.storageAccessCount, 0);
      },
    );

    test('rejeita passageId vazio antes de chamar a RPC', () async {
      final client = _FakeSupabaseClient(
        onRpc: (_, _) async => throw StateError('Não deve chamar RPC'),
      );
      final repo = SupabasePassagesRepository(client);

      final outcome = await repo.deletePassage(passageId: '   ');

      expect(outcome.result.ok, isFalse);
      expect(outcome.orphanReceiptCandidates, isEmpty);
      expect(client.rpcCalls, isEmpty);
      expect(client.fromCalls, isEmpty);
      expect(client.storageAccessCount, 0);
    });

    test(
      'rejeita respostas nulas, malformadas, com passage_id incompatível ou contagens/lista inválidas',
      () async {
        final invalidResponses = <dynamic>[
          null,
          'ok',
          const <String, dynamic>{},
          const <String, dynamic>{'success': false},
          // passage_id incompatível com o solicitado
          const <String, dynamic>{
            'success': true,
            'passage_id': '99999999-9999-4999-8999-999999999999',
            'event_id': eventUuid,
            'removed_passenger_ids': [pax1Uuid],
            'removed_passengers_count': 1,
            'removed_colo_count': 0,
          },
          // event_id ausente ou vazio
          const <String, dynamic>{
            'success': true,
            'passage_id': passageUuid,
            'event_id': '  ',
            'removed_passenger_ids': [pax1Uuid],
            'removed_passengers_count': 1,
            'removed_colo_count': 0,
          },
          // removed_passengers_count negativo
          const <String, dynamic>{
            'success': true,
            'passage_id': passageUuid,
            'event_id': eventUuid,
            'removed_passenger_ids': [],
            'removed_passengers_count': -1,
            'removed_colo_count': 0,
          },
          // removed_colo_count negativo
          const <String, dynamic>{
            'success': true,
            'passage_id': passageUuid,
            'event_id': eventUuid,
            'removed_passenger_ids': [pax1Uuid],
            'removed_passengers_count': 1,
            'removed_colo_count': -1,
          },
          // removed_colo_count maior que removed_passengers_count
          const <String, dynamic>{
            'success': true,
            'passage_id': passageUuid,
            'event_id': eventUuid,
            'removed_passenger_ids': [pax1Uuid],
            'removed_passengers_count': 1,
            'removed_colo_count': 2,
          },
          // removed_passenger_ids não é lista
          const <String, dynamic>{
            'success': true,
            'passage_id': passageUuid,
            'event_id': eventUuid,
            'removed_passenger_ids': pax1Uuid,
            'removed_passengers_count': 1,
            'removed_colo_count': 0,
          },
          // tamanho de removed_passenger_ids divergente de removed_passengers_count
          const <String, dynamic>{
            'success': true,
            'passage_id': passageUuid,
            'event_id': eventUuid,
            'removed_passenger_ids': [pax1Uuid],
            'removed_passengers_count': 2,
            'removed_colo_count': 0,
          },
          // item vazio/não-string em removed_passenger_ids
          const <String, dynamic>{
            'success': true,
            'passage_id': passageUuid,
            'event_id': eventUuid,
            'removed_passenger_ids': [pax1Uuid, '   '],
            'removed_passengers_count': 2,
            'removed_colo_count': 0,
          },
          const <String, dynamic>{
            'success': true,
            'passage_id': passageUuid,
            'event_id': eventUuid,
            'removed_passenger_ids': [123],
            'removed_passengers_count': 1,
            'removed_colo_count': 0,
          },
        ];

        for (final invalid in invalidResponses) {
          final client = _FakeSupabaseClient(onRpc: (_, _) async => invalid);
          final repo = SupabasePassagesRepository(client);

          final outcome = await repo.deletePassage(passageId: passageUuid);

          expect(
            outcome.result.ok,
            isFalse,
            reason: 'Resposta inválida não pode confirmar sucesso: $invalid',
          );
          expect(outcome.result.message, contains('Resposta inesperada'));
          expect(outcome.orphanReceiptCandidates, isEmpty);
          expect(client.fromCalls, isEmpty);
          expect(client.storageAccessCount, 0);
        }
      },
    );

    test(
      'propaga e mapeia todos os códigos de erro da RPC delete_passage sem expor SQL ou valores financeiros',
      () async {
        const expectedMappings = <String, String>{
          'PERMISSION_DENIED': 'Sem permissão',
          'PASSAGE_NOT_FOUND': 'Passagem não encontrada',
          'PASSAGE_NOT_ACTIVE': 'não está ativa',
          'EVENT_NOT_FOUND': 'Evento não encontrado',
          'EVENT_NOT_ACCEPTING_OPERATIONS': 'encerrado ou arquivado',
          'PASSENGER_DOES_NOT_BELONG_TO_PASSAGE':
              'não pertence a esta passagem',
          'PASSAGE_PASSENGER_SHARED_WITH_OTHER_PASSAGE':
              'vinculados a outra passagem',
          'PASSAGE_HAS_PAYMENTS': 'registros financeiros',
          'CANNOT_REMOVE_COLO_RESPONSIBLE': 'responsável por um Colo',
          'CANNOT_REMOVE_VEHICLE_STAFF_PASSENGER': 'capitão ou ajudante',
          'PASSAGE_HAS_OPERATIONAL_RECORDS': 'registros operacionais',
        };

        for (final entry in expectedMappings.entries) {
          final client = _FakeSupabaseClient(
            onRpc: (_, _) async => throw PostgrestException(
              message: entry.key,
              code: 'P0001',
              details: 'SQL internal detail R\$ 250,00',
            ),
          );
          final repo = SupabasePassagesRepository(client);

          final outcome = await repo.deletePassage(passageId: passageUuid);

          expect(outcome.result.ok, isFalse, reason: 'Erro ${entry.key}');
          expect(outcome.orphanReceiptCandidates, isEmpty);
          expect(client.fromCalls, isEmpty);
          expect(client.storageAccessCount, 0);

          final msg = outcome.result.message;
          expect(
            msg,
            contains(entry.value),
            reason: 'Código ${entry.key} mapeado para "$msg"',
          );
          expect(msg, isNot(contains('PostgrestException')));
          expect(msg, isNot(contains('SQL')));
          expect(msg, isNot(contains('R\$')));
          expect(msg, isNot(contains('250')));
        }

        final unknown = mapSupabaseError(
          const PostgrestException(message: 'UNEXPECTED_DB_INTERNAL_ERR'),
        );
        expect(unknown.ok, isFalse);
        expect(unknown.message, 'Falha de comunicação com o servidor.');
      },
    );

    test(
      'UnavailablePassagesRepository falha de forma fechada sem fallback local',
      () async {
        const repo = UnavailablePassagesRepository();
        final outcome = await repo.deletePassage(passageId: passageUuid);

        expect(outcome.result.ok, isFalse);
        expect(outcome.orphanReceiptCandidates, isEmpty);
      },
    );
  });
}
