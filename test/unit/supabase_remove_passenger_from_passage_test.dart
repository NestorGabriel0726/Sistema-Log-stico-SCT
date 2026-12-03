import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/repositories/supabase_error_mapper.dart';
import 'package:transport_logistics/data/repositories/supabase_passages_repository.dart';
import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/permission_resolver.dart';
import 'package:transport_logistics/domain/authorization/sct_permission.dart';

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
  final List<_RpcInvocation> rpcCalls = [];
  final List<String> fromCalls = [];

  _FakeSupabaseClient({required this.onRpc});

  @override
  SupabaseQueryBuilder from(String table) {
    fromCalls.add(table);
    throw StateError('Acesso direto à tabela $table não é permitido.');
  }

  @override
  PostgrestFilterBuilder<T> rpc<T>(
    String fn, {
    Map<String, dynamic>? params,
    dynamic get = false,
  }) {
    rpcCalls.add(_RpcInvocation(fn, params));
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
  const passengerUuid = '33333333-3333-4333-8333-333333333333';
  const congUuid = '44444444-4444-4444-8444-444444444444';
  const userUuid = '55555555-5555-4555-8555-555555555555';
  const vehicleUuid = '66666666-6666-4666-8666-666666666666';

  group('SupabasePassagesRepository.removePassengerFromPassage — B.2.8.2B', () {
    test(
      'chama exclusivamente RPC remove_passenger_from_passage com parâmetros exatos, valida retorno e não usa DELETE direto nem LocalAppStore',
      () async {
        final localStore = LocalAppStore(applyOperationalSeed: false);
        final client = _FakeSupabaseClient(
          onRpc: (fn, params) async => {
            'success': true,
            'passage_id': passageUuid,
            'event_id': eventUuid,
            'removed_passenger_id': passengerUuid,
            'remaining_passengers_count': 1,
          },
        );
        final repo = SupabasePassagesRepository(client);

        final outcome = await repo.removePassengerFromPassage(
          passageId: '  $passageUuid  ',
          passengerId: '  $passengerUuid  ',
        );

        expect(outcome.result.ok, isTrue);
        expect(outcome.result.message, contains('removido'));
        expect(outcome.orphanReceiptCandidates, isEmpty);
        expect(client.fromCalls, isEmpty);
        expect(client.rpcCalls, hasLength(1));
        expect(client.rpcCalls.single.fn, 'remove_passenger_from_passage');
        expect(client.rpcCalls.single.params, {
          'p_passage_id': passageUuid,
          'p_passenger_id': passengerUuid,
        });
        expect(localStore.passagesForEvent(eventUuid), isEmpty);
      },
    );

    test(
      'rejeita respostas inválidas ou malformadas do servidor sem confirmar sucesso',
      () async {
        final malformedResponses = <dynamic>[
          null,
          true,
          'ok',
          <String>[],
          {'success': false},
          {
            'success': true,
            'passage_id': 'outro-id',
            'event_id': eventUuid,
            'removed_passenger_id': passengerUuid,
            'remaining_passengers_count': 1,
          },
          {
            'success': true,
            'passage_id': passageUuid,
            'event_id': eventUuid,
            'removed_passenger_id': 'outro-passageiro',
            'remaining_passengers_count': 1,
          },
          {
            'success': true,
            'passage_id': passageUuid,
            'event_id': '',
            'removed_passenger_id': passengerUuid,
            'remaining_passengers_count': 1,
          },
          {
            'success': true,
            'passage_id': passageUuid,
            'event_id': eventUuid,
            'removed_passenger_id': passengerUuid,
            'remaining_passengers_count': 0,
          },
          {
            'success': true,
            'passage_id': passageUuid,
            'event_id': eventUuid,
            'removed_passenger_id': passengerUuid,
          },
        ];

        for (final payload in malformedResponses) {
          final client = _FakeSupabaseClient(onRpc: (_, _) async => payload);
          final repo = SupabasePassagesRepository(client);

          final outcome = await repo.removePassengerFromPassage(
            passageId: passageUuid,
            passengerId: passengerUuid,
          );

          expect(
            outcome.result.ok,
            isFalse,
            reason: 'Payload malformado não deve confirmar sucesso: $payload',
          );
          expect(outcome.orphanReceiptCandidates, isEmpty);
          expect(outcome.result.message, contains('Resposta inesperada'));
        }
      },
    );

    test('bloqueia IDs vazios antes de chamar RPC', () async {
      final client = _FakeSupabaseClient(onRpc: (_, _) async => null);
      final repo = SupabasePassagesRepository(client);

      final outcomeEmptyPassage = await repo.removePassengerFromPassage(
        passageId: '   ',
        passengerId: passengerUuid,
      );
      final outcomeEmptyPassenger = await repo.removePassengerFromPassage(
        passageId: passageUuid,
        passengerId: '',
      );

      expect(outcomeEmptyPassage.result.ok, isFalse);
      expect(outcomeEmptyPassenger.result.ok, isFalse);
      expect(client.rpcCalls, isEmpty);
      expect(client.fromCalls, isEmpty);
    });

    test(
      'mapeia corretamente todos os erros reais da RPC remove_passenger_from_passage sem expor detalhes internos nem valores financeiros',
      () async {
        const expectedFragments = <String, String>{
          'PERMISSION_DENIED': 'Sem permissão',
          'PASSAGE_NOT_FOUND': 'Passagem não encontrada',
          'PASSAGE_NOT_ACTIVE': 'não está ativa',
          'EVENT_NOT_FOUND': 'Evento não encontrado',
          'EVENT_NOT_ACCEPTING_OPERATIONS': 'encerrado ou arquivado',
          'PASSENGER_DOES_NOT_BELONG_TO_PASSAGE':
              'não pertence a esta passagem',
          'CANNOT_REMOVE_LAST_PASSENGER': 'último passageiro',
          'CANNOT_REMOVE_COLO_RESPONSIBLE': 'responsável por um Colo',
          'CANNOT_REMOVE_VEHICLE_STAFF_PASSENGER':
              'capitão ou ajudante de veículo',
          'REMOVED_PASSENGER_HAS_OPERATIONAL_RECORDS': 'alocações ou check-ins',
          'CANNOT_REMOVE_PASSENGER_WITH_SHARED_OR_UNALLOCATED_PAYMENTS':
              'pagamentos vinculados à passagem',
          'EXPECTED_AMOUNT_BELOW_RECEIVED': 'valor esperado abaixo',
        };

        for (final entry in expectedFragments.entries) {
          final client = _FakeSupabaseClient(
            onRpc: (_, _) async {
              throw PostgrestException(
                message: entry.key,
                code: 'P0001',
                details: 'internal SQL detail',
              );
            },
          );
          final repo = SupabasePassagesRepository(client);

          final outcome = await repo.removePassengerFromPassage(
            passageId: passageUuid,
            passengerId: passengerUuid,
          );

          expect(outcome.result.ok, isFalse, reason: 'Erro ${entry.key}');
          expect(outcome.orphanReceiptCandidates, isEmpty);
          final msg = outcome.result.message;
          expect(
            msg,
            contains(entry.value),
            reason: 'Código ${entry.key} mapeado para "$msg"',
          );
          expect(msg, isNot(contains('PostgrestException')));
          expect(msg, isNot(contains('SQL')));
          expect(msg, isNot(contains('R\$')));
        }

        // Fallback genérico para erro desconhecido também não vaza detalhes técnicos.
        final unknown = mapSupabaseError(
          const PostgrestException(
            message: 'ERROR: relation "public.passages" internal detail',
            code: '42P01',
          ),
        );
        expect(unknown.ok, isFalse);
        expect(unknown.message, 'Falha de comunicação com o servidor.');
      },
    );

    test(
      'deletePassage delega exclusivamente à RPC delete_passage e não confirma sucesso em retorno nulo',
      () async {
        final client = _FakeSupabaseClient(onRpc: (_, _) async => null);
        final repo = SupabasePassagesRepository(client);

        final outcome = await repo.deletePassage(passageId: passageUuid);

        expect(outcome.result.ok, isFalse);
        expect(outcome.result.message, contains('Resposta inesperada'));
        expect(outcome.orphanReceiptCandidates, isEmpty);
        expect(client.rpcCalls, hasLength(1));
        expect(client.rpcCalls.single.fn, 'delete_passage');
        expect(client.fromCalls, isEmpty);
      },
    );
  });

  group('EventEffectiveAccess.canDeletePassages — B.2.8.2B', () {
    const resolver = PermissionResolver();

    EventEffectiveAccess buildAccess({
      AuthorizationLoadState loadState = AuthorizationLoadState.ready,
      bool isEnvironmentAdmin = false,
      List<AccessAssignment> assignments = const [],
    }) {
      final ctx = loadState == AuthorizationLoadState.ready
          ? AuthorizationContext(
              userId: userUuid,
              congregationId: congUuid,
              isEnvironmentAdmin: isEnvironmentAdmin,
              isCongregationMember: true,
              membershipActive: true,
              assignments: assignments,
              eventCongregationIds: const {eventUuid: congUuid},
              vehicleEventIds: const {vehicleUuid: eventUuid},
            )
          : const AuthorizationContext();
      return EventEffectiveAccess(
        eventId: eventUuid,
        loadState: loadState,
        isRemote: true,
        context: ctx,
        resolver: resolver,
      );
    }

    AccessAssignment assignmentFor(
      EventAccessRole role, {
      Map<SctPermission, bool> permissions = const {},
      List<String> vehicleIds = const [],
    }) {
      return AccessAssignment(
        id: 'assign-${role.name}',
        congregationId: congUuid,
        userId: userUuid,
        role: role,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: const [eventUuid],
        authorizedVehicleIds: vehicleIds,
        permissions: permissions,
      );
    }

    test('bloqueia em loading, error e idle (fail-closed)', () {
      for (final state in [
        AuthorizationLoadState.idle,
        AuthorizationLoadState.loading,
        AuthorizationLoadState.error,
      ]) {
        final access = buildAccess(loadState: state, isEnvironmentAdmin: true);
        expect(access.isReady, isFalse);
        expect(access.canDeletePassages, isFalse);
      }
    });

    test('libera para Admin do ambiente e Coordenador do evento', () {
      final adminAccess = buildAccess(isEnvironmentAdmin: true);
      final coordAccess = buildAccess(
        assignments: [assignmentFor(EventAccessRole.coordinator)],
      );

      expect(adminAccess.canDeletePassages, isTrue);
      expect(coordAccess.canDeletePassages, isTrue);
    });

    test(
      'para Ajudante de Coordenador exige flag explícita deletePassages (não basta editPassages)',
      () {
        final helperWithDelete = buildAccess(
          assignments: [
            assignmentFor(
              EventAccessRole.coordinatorHelper,
              permissions: const {
                SctPermission.editPassages: true,
                SctPermission.deletePassages: true,
              },
            ),
          ],
        );
        final helperEditOnly = buildAccess(
          assignments: [
            assignmentFor(
              EventAccessRole.coordinatorHelper,
              permissions: const {SctPermission.editPassages: true},
            ),
          ],
        );

        expect(helperWithDelete.canDeletePassages, isTrue);
        expect(helperEditOnly.canDeletePassages, isFalse);
      },
    );

    test(
      'nunca libera automaticamente para Capitão ou Ajudante de Capitão',
      () {
        final captainAccess = buildAccess(
          assignments: [
            assignmentFor(
              EventAccessRole.busCaptain,
              vehicleIds: const [vehicleUuid],
              permissions: const {SctPermission.deletePassages: true},
            ),
          ],
        );
        final captainHelperAccess = buildAccess(
          assignments: [
            assignmentFor(
              EventAccessRole.captainHelper,
              vehicleIds: const [vehicleUuid],
              permissions: const {SctPermission.deletePassages: true},
            ),
          ],
        );

        expect(captainAccess.canDeletePassages, isFalse);
        expect(captainHelperAccess.canDeletePassages, isFalse);
      },
    );
  });
}
