import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/repositories/supabase_error_mapper.dart';
import 'package:transport_logistics/data/repositories/supabase_passages_repository.dart';
import 'package:transport_logistics/domain/models.dart';

class _RpcInvocation {
  final String fn;
  final Map<String, dynamic>? params;

  const _RpcInvocation(this.fn, this.params);
}

class _FakePostgrestFilterBuilder<T> implements PostgrestFilterBuilder<T> {
  final Future<T> _future;

  _FakePostgrestFilterBuilder(this._future);

  @override
  Future<R> then<R>(
    FutureOr<R> Function(T value) onValue, {
    Function? onError,
  }) => _future.then(onValue, onError: onError);

  @override
  Future<T> catchError(Function onError, {bool Function(Object error)? test}) =>
      _future.catchError(onError, test: test);

  @override
  Future<T> whenComplete(FutureOr<void> Function() action) =>
      _future.whenComplete(action);

  @override
  Stream<T> asStream() => _future.asStream();

  @override
  Future<T> timeout(Duration timeLimit, {FutureOr<T> Function()? onTimeout}) =>
      _future.timeout(timeLimit, onTimeout: onTimeout);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSupabaseClient implements SupabaseClient {
  final Future<dynamic> Function(String fn, Map<String, dynamic>? params) onRpc;
  final List<_RpcInvocation> calls = [];

  _FakeSupabaseClient({required this.onRpc});

  @override
  PostgrestFilterBuilder<T> rpc<T>(
    String fn, {
    Map<String, dynamic>? params,
    dynamic get = false,
  }) {
    calls.add(_RpcInvocation(fn, params));
    return _FakePostgrestFilterBuilder<T>(
      onRpc(fn, params).then((value) => value as T),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const passageUuid = '11111111-1111-4111-8111-111111111111';
  const eventUuid = '22222222-2222-4222-8222-222222222222';
  const responsibleUuid = '33333333-3333-4333-8333-333333333333';
  const day1Uuid = '44444444-4444-4444-8444-444444444444';
  const day2Uuid = '55555555-5555-4555-8555-555555555555';
  const newColoUuid = '66666666-6666-4666-8666-666666666666';

  PassengerDraft validColoDraft({
    String name = '  Lucas Bebê  ',
    String? documentType = 'Certidão',
    String? documentNumber = ' 123456-78 ',
    DateTime? birthDate,
    PassengerCategory category = PassengerCategory.colo,
    String? responsiblePassengerId = responsibleUuid,
    List<String> dayIds = const [day1Uuid, day2Uuid, day1Uuid, '  '],
  }) {
    return PassengerDraft(
      name: name,
      documentType: documentType,
      documentNumber: documentNumber,
      birthDate: birthDate ?? DateTime(2024, 5, 9),
      category: category,
      responsiblePassengerId: responsiblePassengerId,
      dayIds: dayIds,
    );
  }

  group('SupabasePassagesRepository.addPassenger — B.2.7.2B', () {
    test(
      'chama exclusivamente RPC add_colo_passenger com parâmetros exatos, documento normalizado e UUIDs deduplicados',
      () async {
        final localStore = LocalAppStore(applyOperationalSeed: false);
        final client = _FakeSupabaseClient(
          onRpc: (fn, params) async => {
            'success': true,
            'passage_id': passageUuid,
            'event_id': eventUuid,
            'event_passenger_id': newColoUuid,
            'responsible_passenger_id': responsibleUuid,
            'is_paying_passenger': false,
            'day_ids': [day1Uuid, day2Uuid],
          },
        );
        final repo = SupabasePassagesRepository(client);

        final res = await repo.addPassenger(
          passageId: ' $passageUuid ',
          newPassenger: validColoDraft(),
        );

        expect(res.ok, isTrue);
        expect(client.calls, hasLength(1));
        final call = client.calls.single;
        expect(call.fn, 'add_colo_passenger');
        expect(call.fn, isNot('update_passage'));
        expect(call.params, {
          'p_passage_id': passageUuid,
          'p_name': 'Lucas Bebê',
          'p_document_type': 'CERTIDAO',
          'p_document_number': '123456-78',
          'p_birth_date': '2024-05-09',
          'p_responsible_passenger_id': responsibleUuid,
          'p_day_ids': [day1Uuid, day2Uuid],
        });
        expect(localStore.passengersForEvent(eventUuid), isEmpty);
        expect(localStore.passagesForEvent(eventUuid), isEmpty);
      },
    );

    test(
      'normaliza variações de tipo de documento via DocumentTypeCodec.normalize',
      () async {
        final sentDocTypes = <String?>[];
        final client = _FakeSupabaseClient(
          onRpc: (fn, params) async {
            sentDocTypes.add(params?['p_document_type'] as String?);
            return {
              'success': true,
              'passage_id': passageUuid,
              'event_id': eventUuid,
              'event_passenger_id': newColoUuid,
            };
          },
        );
        final repo = SupabasePassagesRepository(client);

        for (final raw in ['cpf', 'Rg', 'Certidão', 'Outro', 'Passaporte']) {
          final res = await repo.addPassenger(
            passageId: passageUuid,
            newPassenger: validColoDraft(documentType: raw),
          );
          expect(res.ok, isTrue);
        }

        expect(sentDocTypes, ['CPF', 'RG', 'CERTIDAO', 'OTHER', 'OTHER']);
      },
    );

    test(
      'recusa imediatamente qualquer categoria diferente de COLO sem chamar RPC',
      () async {
        final client = _FakeSupabaseClient(
          onRpc: (fn, params) async => throw StateError('Não deveria chamar'),
        );
        final repo = SupabasePassagesRepository(client);

        for (final cat in [
          PassengerCategory.adult,
          PassengerCategory.student,
          PassengerCategory.minor,
        ]) {
          final res = await repo.addPassenger(
            passageId: passageUuid,
            newPassenger: validColoDraft(category: cat),
          );
          expect(res.ok, isFalse);
          expect(res.message, contains('Colo'));
        }

        expect(client.calls, isEmpty);
      },
    );

    test(
      'envia lista limpa de UUIDs e propaga erros da RPC para dias/responsável/nascimento ausentes',
      () async {
        final client = _FakeSupabaseClient(
          onRpc: (fn, params) async {
            final days = params?['p_day_ids'] as List<dynamic>? ?? const [];
            if (days.isEmpty) {
              throw const PostgrestException(
                message: 'PASSENGER_DAYS_REQUIRED',
                code: 'P0001',
              );
            }
            if (params?['p_responsible_passenger_id'] == null) {
              throw const PostgrestException(
                message: 'COLO_REQUIRES_RESPONSIBLE',
                code: 'P0001',
              );
            }
            if (params?['p_birth_date'] == null) {
              throw const PostgrestException(
                message: 'COLO_REQUIRES_BIRTH_DATE',
                code: 'P0001',
              );
            }
            return {'success': true, 'event_passenger_id': newColoUuid};
          },
        );
        final repo = SupabasePassagesRepository(client);

        final noDays = await repo.addPassenger(
          passageId: passageUuid,
          newPassenger: validColoDraft(dayIds: const ['  ', '']),
        );
        expect(noDays.ok, isFalse);
        expect(noDays.message, contains('ao menos um dia'));
        expect(client.calls.last.params?['p_day_ids'], isEmpty);

        final noResp = await repo.addPassenger(
          passageId: passageUuid,
          newPassenger: validColoDraft(responsiblePassengerId: '  '),
        );
        expect(noResp.ok, isFalse);
        expect(noResp.message, contains('responsável'));
        expect(client.calls.last.params?['p_responsible_passenger_id'], isNull);

        final noBirth = await repo.addPassenger(
          passageId: passageUuid,
          newPassenger: PassengerDraft(
            name: 'Lucas',
            documentType: 'CERTIDAO',
            documentNumber: '123',
            birthDate: null,
            category: PassengerCategory.colo,
            responsiblePassengerId: responsibleUuid,
            dayIds: const [day1Uuid],
          ),
        );
        expect(noBirth.ok, isFalse);
        expect(noBirth.message, contains('nascimento'));
        expect(client.calls.last.params?['p_birth_date'], isNull);
      },
    );

    test(
      'falha da RPC retorna erro mapeado sem fallback local nem chamada a update_passage',
      () async {
        final localStore = LocalAppStore(applyOperationalSeed: false);
        final client = _FakeSupabaseClient(
          onRpc: (fn, params) async {
            throw const PostgrestException(
              message: 'PASSENGER_ALREADY_IN_EVENT',
              code: 'P0001',
              details: 'R\$ 150,00 internal detail',
            );
          },
        );
        final repo = SupabasePassagesRepository(client);

        final res = await repo.addPassenger(
          passageId: passageUuid,
          newPassenger: validColoDraft(),
        );

        expect(res.ok, isFalse);
        expect(res.message, contains('já está cadastrado neste evento'));
        expect(res.message, isNot(contains('PASSENGER_ALREADY_IN_EVENT')));
        expect(res.message, isNot(contains('R\$')));
        expect(client.calls.map((c) => c.fn).toList(), ['add_colo_passenger']);
        expect(localStore.passengersForEvent(eventUuid), isEmpty);
        expect(localStore.passagesForEvent(eventUuid), isEmpty);
      },
    );

    test('rejeita retorno JSONB inesperado sem confirmar sucesso', () async {
      final client = _FakeSupabaseClient(
        onRpc: (fn, params) async => {'success': false},
      );
      final repo = SupabasePassagesRepository(client);

      final res = await repo.addPassenger(
        passageId: passageUuid,
        newPassenger: validColoDraft(),
      );

      expect(res.ok, isFalse);
      expect(client.calls, hasLength(1));
    });
  });

  group(
    'mapSupabaseError — códigos novos de add_colo_passenger (B.2.7.2B)',
    () {
      final newCodes = <String, String>{
        'PASSAGE_NOT_ACTIVE': 'não está ativa',
        'PASSENGER_NAME_REQUIRED': 'nome do passageiro',
        'INVALID_DOCUMENT_TYPE': 'Tipo de documento inválido',
        'PASSENGER_DAYS_REQUIRED': 'ao menos um dia',
        'PASSENGER_ALREADY_IN_PASSAGE': 'já está cadastrado nesta passagem',
        'PASSENGER_ALREADY_IN_EVENT': 'já está cadastrado neste evento',
      };

      for (final entry in newCodes.entries) {
        test(
          'mapeia ${entry.key} sem expor código SQL bruto ou dados sensíveis',
          () {
            final err = PostgrestException(
              message: entry.key,
              code: 'P0001',
              details: 'SELECT * FROM payments -- R\$ 500,00',
            );
            final res = mapSupabaseError(err);
            expect(res.ok, isFalse);
            expect(res.message, contains(entry.value));
            expect(res.message, isNot(contains(entry.key)));
            expect(res.message, isNot(contains('SELECT')));
            expect(res.message, isNot(contains('R\$')));
          },
        );
      }

      test(
        'preserva códigos já mapeados de autorização, responsável e dias',
        () {
          const preserved = [
            'UNAUTHORIZED',
            'PASSAGE_NOT_FOUND',
            'EVENT_NOT_FOUND',
            'COLO_REQUIRES_RESPONSIBLE',
            'COLO_REQUIRES_BIRTH_DATE',
            'COLO_REQUIRES_DOCUMENT',
            'RESPONSIBLE_PASSENGER_NOT_FOUND',
            'RESPONSIBLE_NOT_IN_SAME_PASSAGE',
            'RESPONSIBLE_MUST_BE_PAYING_NON_COLO',
            'RESPONSIBLE_MISSING_COLO_DAYS',
            'INVALID_DAY_FOR_EVENT',
          ];
          for (final code in preserved) {
            final res = mapSupabaseError(
              PostgrestException(message: code, code: 'P0001'),
            );
            expect(res.ok, isFalse);
            expect(res.message, isNotEmpty);
            expect(res.message, isNot(contains(code)));
          }
        },
      );
    },
  );
}
