import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/data/repositories/supabase_error_mapper.dart';
import 'package:transport_logistics/data/repositories/supabase_passengers_repository.dart';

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
    FutureOr<void> Function()? onTimeout,
  }) {
    return _future.timeout(timeLimit, onTimeout: onTimeout);
  }

  @override
  Stream<dynamic> asStream() => _future.asStream();
}

class _FakeSupabaseClient extends Fake implements SupabaseClient {
  final Future<dynamic> Function(String fn, Map<String, dynamic>? params) onRpc;
  final List<_RpcCall> rpcCalls = <_RpcCall>[];

  _FakeSupabaseClient({required this.onRpc});

  @override
  PostgrestFilterBuilder<T> rpc<T>(
    String fn, {
    Map<String, dynamic>? params,
    dynamic get = false,
  }) {
    rpcCalls.add(_RpcCall(fn, params == null ? null : Map.of(params)));
    return _FakePostgrestFilterBuilder(onRpc(fn, params))
        as PostgrestFilterBuilder<T>;
  }
}

void main() {

  group('R4.1 — paginação de passageiros', () {
    String id(int n) => 'e4440000-0000-4000-8000-${n.toString().padLeft(12, '0')}';
    final event = id(9000);
    Map<String, dynamic> row(int n, {String? eventId}) => {
      'id': id(n), 'event_id': eventId ?? event, 'status': 'ACTIVE',
      'full_name_snapshot': 'Passageiro $n', 'category': 'ADULT',
      'passenger_days': [{'event_day_id': id(9001)}],
      'passage_passengers': [{'passage_id': id(9002)}],
    };

    test('recupera 1205 passageiros em ordem sem truncar páginas curtas', () async {
      final source = List.generate(1205, (i) => {
        ...row(i + 1),
        if (i.isEven) 'passage_passengers': {'passage_id': id(9002)},
      });
      final cursors = <String?>[];
      final result = await readPassengerPages(
        eventId: event, checkScope: () {},
        readPage: (cursor, limit) async {
          cursors.add(cursor);
          expect(limit, 200);
          // Simula um teto de servidor menor que o limite solicitado.
          return source.where((r) => cursor == null ||
              (r['id'] as String).compareTo(cursor) > 0).take(137).toList();
        },
      );
      expect(result.map((p) => p.id), source.map((r) => r['id']));
      expect(result.length, 1205);
      final hidden = await readPassengerPages(
        eventId: event, checkScope: () {},
        readPage: (cursor, _) async => cursor == null
            ? [{...row(1), 'passage_passengers': null}] : [],
      );
      expect(hidden.single.passageId, isEmpty);
      expect(result.every((p) => p.dayIds.single == id(9001) &&
          p.passageId == id(9002)), isTrue);
      expect(cursors.length, 10);
      expect(cursors.first, isNull);
      expect(cursors.last, id(1205));
    });

    test('lista vazia e limite exato exigem confirmação de fim', () async {
      for (final count in [0, 200]) {
        var calls = 0;
        final result = await readPassengerPages(
          eventId: event, checkScope: () {},
          readPage: (cursor, _) async {
            calls++;
            return cursor == null ? List.generate(count, (i) => row(i + 1)) : [];
          },
        );
        expect(result.length, count);
        expect(calls, count == 0 ? 1 : 2);
      }
    });

    test('nega linha estrangeira, cancelada, cursor repetido ou regressivo', () async {
      final invalid = <List<Map<String, dynamic>>>[
        [row(2, eventId: id(9999))],
        [{...row(2), 'status': 'CANCELLED'}],
        [row(1)],
        [row(3), row(2)],
        [{...row(2), 'id': 'invalid'}],
        List.generate(201, (i) => row(i + 2)),
      ];
      for (final page in invalid) {
        await expectLater(readPassengerPages(
          eventId: event, checkScope: () {},
          readPage: (cursor, _) async => cursor == null ? [row(1)] : page,
        ), throwsFormatException);
      }
    });

    test('erro na segunda página não publica resultado parcial', () async {
      var calls = 0;
      await expectLater(readPassengerPages(
        eventId: event, checkScope: () {},
        readPage: (_, __) async {
          if (++calls == 1) return [row(1)];
          throw StateError('falha de rede');
        },
      ), throwsStateError);
      expect(calls, 2);
    });

    test('contexto aposentado durante leitura não permite nova página', () async {
      final pending = Completer<List<Map<String, dynamic>>>();
      var active = true;
      var calls = 0;
      final result = readPassengerPages(
        eventId: event,
        checkScope: () { if (!active) throw StateError('contexto alterado'); },
        readPage: (_, __) { calls++; return pending.future; },
      );
      final rejected = expectLater(result, throwsStateError);
      active = false;
      pending.complete([row(1)]);
      await rejected;
      expect(calls, 1);
    });
  });

  const passengerId = '11111111-1111-4111-8111-111111111111';
  const dayIds = <String>[
    '22222222-2222-4222-8222-222222222221',
    '22222222-2222-4222-8222-222222222222',
  ];

  group('SupabasePassengersRepository.updatePassengerDays (D.4.1)', () {
    test(
      'retorna sucesso somente quando RPC retorna Map com success == true',
      () async {
        final client = _FakeSupabaseClient(
          onRpc: (_, _) async => <String, dynamic>{'success': true},
        );
        final repo = SupabasePassengersRepository(client);

        final res = await repo.updatePassengerDays(
          passengerId: passengerId,
          dayIds: dayIds,
        );

        expect(res.ok, isTrue);
        expect(res.errorCode, isNull);
        expect(client.rpcCalls, hasLength(1));
        expect(client.rpcCalls.single.fn, 'replace_passenger_days');
        expect(client.rpcCalls.single.params, {
          'p_event_passenger_id': passengerId,
          'p_day_ids': dayIds,
        });
      },
    );

    test('retorna INVALID_RPC_RESPONSE quando retorno é null', () async {
      final repo = SupabasePassengersRepository(
        _FakeSupabaseClient(onRpc: (_, _) async => null),
      );

      final res = await repo.updatePassengerDays(
        passengerId: passengerId,
        dayIds: dayIds,
      );

      expect(res.ok, isFalse);
      expect(res.errorCode, 'INVALID_RPC_RESPONSE');
    });

    test(
      'retorna INVALID_RPC_RESPONSE quando retorno não é um Map válido',
      () async {
        final invalidPayloads = <dynamic>[
          'ok',
          true,
          123,
          <dynamic>['a'],
        ];

        for (final payload in invalidPayloads) {
          final repo = SupabasePassengersRepository(
            _FakeSupabaseClient(onRpc: (_, _) async => payload),
          );

          final res = await repo.updatePassengerDays(
            passengerId: passengerId,
            dayIds: dayIds,
          );

          expect(res.ok, isFalse, reason: 'Payload: $payload');
          expect(
            res.errorCode,
            'INVALID_RPC_RESPONSE',
            reason: 'Payload: $payload',
          );
        }
      },
    );

    test(
      'retorna RPC_OPERATION_NOT_CONFIRMED quando Map está vazio ou success != true',
      () async {
        final unconfirmedPayloads = <Map<String, dynamic>>[
          <String, dynamic>{},
          <String, dynamic>{'success': false},
          <String, dynamic>{'success': 'true'},
          <String, dynamic>{'success': null},
          <String, dynamic>{'success': false, 'code': 'UNKNOWN_INTERNAL_CODE'},
        ];

        for (final payload in unconfirmedPayloads) {
          final repo = SupabasePassengersRepository(
            _FakeSupabaseClient(onRpc: (_, _) async => payload),
          );

          final res = await repo.updatePassengerDays(
            passengerId: passengerId,
            dayIds: dayIds,
          );

          expect(res.ok, isFalse, reason: 'Payload: $payload');
          expect(
            res.errorCode,
            'RPC_OPERATION_NOT_CONFIRMED',
            reason: 'Payload: $payload',
          );
        }
      },
    );

    test(
      'preserva código conhecido quando Map retorna success == false com code explícito',
      () async {
        final repo = SupabasePassengersRepository(
          _FakeSupabaseClient(
            onRpc: (_, _) async => <String, dynamic>{
              'success': false,
              'code': 'DAY_IDS_EMPTY',
            },
          ),
        );

        final res = await repo.updatePassengerDays(
          passengerId: passengerId,
          dayIds: const [],
        );

        expect(res.ok, isFalse);
        expect(res.errorCode, 'DAY_IDS_EMPTY');
        expect(res.message.toLowerCase(), contains('ao menos um dia'));
      },
    );

    test(
      'mapeia exceções da RPC preservando errorCode sem converter erro em sucesso',
      () async {
        final cases = <String, String>{
          'DAY_IDS_EMPTY': 'ao menos um dia',
          'INVALID_EVENT_DAYS': 'não pertencem a este evento',
          'COLO_CANNOT_BE_SELF_RESPONSIBLE': 'próprio passageiro',
          'RESPONSIBLE_CANNOT_BE_SELF': 'próprio passageiro',
          'PASSENGER_HAS_OPERATIONAL_HISTORY_ON_REMOVED_DAY':
              'alocação ou check-in',
          'RESPONSIBLE_MISSING_COLO_DAYS': 'dias do responsável',
          'EVENT_NOT_ACCEPTING_OPERATIONS': 'encerrado ou arquivado',
          'PERMISSION_DENIED': 'sem permissão',
        };

        for (final entry in cases.entries) {
          final repo = SupabasePassengersRepository(
            _FakeSupabaseClient(
              onRpc: (_, _) async {
                throw PostgrestException(message: entry.key, code: 'P0001');
              },
            ),
          );

          final res = await repo.updatePassengerDays(
            passengerId: passengerId,
            dayIds: dayIds,
          );

          expect(res.ok, isFalse, reason: 'Código ${entry.key}');
          expect(
            res.errorCode,
            entry.key,
            reason: 'errorCode deve preservar ${entry.key}',
          );
          expect(
            res.message.toLowerCase(),
            contains(entry.value.toLowerCase()),
            reason: 'Mensagem esperada para ${entry.key}',
          );
        }
      },
    );

    test(
      'mapSupabaseError mantém RESPONSIBLE_CANNOT_BE_SELF e mapeia códigos D.4.1',
      () {
        for (final code in const [
          'DAY_IDS_EMPTY',
          'INVALID_EVENT_DAYS',
          'COLO_CANNOT_BE_SELF_RESPONSIBLE',
          'RESPONSIBLE_CANNOT_BE_SELF',
        ]) {
          final res = mapSupabaseError(
            PostgrestException(message: code, code: 'P0001'),
          );
          expect(res.ok, isFalse, reason: code);
          expect(res.errorCode, code, reason: code);
          expect(res.message, isNot('Falha de comunicação com o servidor.'));
        }
      },
    );
  });
}
