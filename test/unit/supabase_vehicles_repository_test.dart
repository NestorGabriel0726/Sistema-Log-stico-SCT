import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/data/repositories/supabase_error_mapper.dart';
import 'package:transport_logistics/data/repositories/supabase_mappers.dart';
import 'package:transport_logistics/data/repositories/supabase_vehicles_repository.dart';
import 'package:transport_logistics/domain/models.dart';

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
  final List<String> fromCalls = <String>[];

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

  @override
  SupabaseQueryBuilder from(String table) {
    fromCalls.add(table);
    throw StateError('Tabela "$table" não deve ser acessada diretamente.');
  }
}

void main() {
  const eventId = '11111111-1111-4111-8111-111111111111';
  const vehicleId = '22222222-2222-4222-8222-222222222222';
  const stop1Id = '33333333-3333-4333-8333-333333333331';
  const stop2Id = '33333333-3333-4333-8333-333333333332';

  group('SupabaseVehiclesRepository — contrato RPC e validação JSONB', () {
    test(
      'addVehicle chama upsert_vehicle_with_stops e valida success == true + vehicle_id',
      () async {
        final client = _FakeSupabaseClient(
          onRpc: (fn, params) async => {
            'success': true,
            'vehicle_id': vehicleId,
          },
        );
        final repo = SupabaseVehiclesRepository(client);

        final res = await repo.addVehicle(
          eventId: eventId,
          name: '  Ônibus Central  ',
          type: VehicleType.bus,
          physicalCapacity: 46,
          localCapacity: 40,
          stops: const [
            VehicleStop(
              id: stop1Id,
              name: '  Praça Central  ',
              reference: ' Em frente ao banco ',
              sequence: 1,
            ),
          ],
        );

        expect(res.ok, isTrue);
        expect(res.message, vehicleId);
        expect(client.fromCalls, isEmpty);
        expect(client.rpcCalls, hasLength(1));
        final call = client.rpcCalls.single;
        expect(call.fn, 'upsert_vehicle_with_stops');
        expect(call.params?['p_vehicle_id'], isNull);
        expect(call.params?['p_event_id'], eventId);
        expect(call.params?['p_name'], 'Ônibus Central');
        expect(call.params?['p_type'], 'BUS');
        expect(call.params?['p_physical_capacity'], 46);
        expect(call.params?['p_local_capacity'], 40);
        expect(call.params?['p_reassign_stops'], isEmpty);
        final sentStops = call.params?['p_stops'] as List;
        expect(sentStops, hasLength(1));
        expect(sentStops.first['name'], 'Praça Central');
        expect(sentStops.first['reference'], 'Em frente ao banco');
      },
    );

    test(
      'updateVehicle envia p_vehicle_id, paradas e p_reassign_stops e valida retorno',
      () async {
        final client = _FakeSupabaseClient(
          onRpc: (fn, params) async => {
            'success': true,
            'vehicle_id': vehicleId,
          },
        );
        final repo = SupabaseVehiclesRepository(client);

        final res = await repo.updateVehicle(
          const Vehicle(
            id: vehicleId,
            eventId: eventId,
            name: '  Carro 2  ',
            type: VehicleType.car,
            physicalCapacity: 5,
            localCapacity: 4,
            stops: [
              VehicleStop(id: stop2Id, name: 'Terminal Sul', sequence: 1),
            ],
          ),
          reassignStops: const {stop1Id: stop2Id},
        );

        expect(res.ok, isTrue);
        expect(res.message, vehicleId);
        expect(client.rpcCalls, hasLength(1));
        final call = client.rpcCalls.single;
        expect(call.fn, 'upsert_vehicle_with_stops');
        expect(call.params?['p_vehicle_id'], vehicleId);
        expect(call.params?['p_name'], 'Carro 2');
        expect(call.params?['p_type'], 'CAR');
        expect(call.params?['p_reassign_stops'], const {stop1Id: stop2Id});
      },
    );

    test(
      'rejeita resposta JSONB inválida (null, tipo não-Map, sem vehicle_id ou divergente)',
      () async {
        final invalidPayloads = <dynamic>[
          null,
          'ok',
          const ['success'],
          <String, dynamic>{'success': true},
          <String, dynamic>{'success': true, 'vehicle_id': '   '},
        ];

        for (final payload in invalidPayloads) {
          final repo = SupabaseVehiclesRepository(
            _FakeSupabaseClient(onRpc: (_, _) async => payload),
          );
          final res = await repo.addVehicle(
            eventId: eventId,
            name: 'Ônibus 1',
            type: VehicleType.bus,
            physicalCapacity: 40,
            localCapacity: 40,
          );
          expect(res.ok, isFalse, reason: 'Payload inválido: $payload');
          expect(res.errorCode, 'INVALID_RPC_RESPONSE');
        }

        // vehicle_id divergente em updateVehicle
        final mismatchedRepo = SupabaseVehiclesRepository(
          _FakeSupabaseClient(
            onRpc: (_, _) async => {
              'success': true,
              'vehicle_id': '99999999-9999-4999-8999-999999999999',
            },
          ),
        );
        final mismatchRes = await mismatchedRepo.updateVehicle(
          const Vehicle(
            id: vehicleId,
            eventId: eventId,
            name: 'Ônibus 1',
            type: VehicleType.bus,
            physicalCapacity: 40,
            localCapacity: 40,
          ),
        );
        expect(mismatchRes.ok, isFalse);
        expect(mismatchRes.errorCode, 'INVALID_RPC_RESPONSE');
      },
    );

    test('rejeita resposta quando success é diferente de true', () async {
      final nonTruePayloads = <Map<String, dynamic>>[
        {'success': false, 'vehicle_id': vehicleId},
        {'success': null, 'vehicle_id': vehicleId},
        {'success': 'true', 'vehicle_id': vehicleId},
        {'vehicle_id': vehicleId},
      ];

      for (final payload in nonTruePayloads) {
        final repo = SupabaseVehiclesRepository(
          _FakeSupabaseClient(onRpc: (_, _) async => payload),
        );
        final res = await repo.addVehicle(
          eventId: eventId,
          name: 'Ônibus 1',
          type: VehicleType.bus,
          physicalCapacity: 40,
          localCapacity: 40,
        );
        expect(res.ok, isFalse, reason: 'Payload: $payload');
        expect(res.errorCode, 'RPC_OPERATION_NOT_CONFIRMED');
      }

      // Se a resposta trouxer success=false com código conhecido, preserva o código
      final codedRepo = SupabaseVehiclesRepository(
        _FakeSupabaseClient(
          onRpc: (_, _) async => {
            'success': false,
            'code': 'STOP_HAS_PASSENGERS',
          },
        ),
      );
      final codedRes = await codedRepo.addVehicle(
        eventId: eventId,
        name: 'Ônibus 1',
        type: VehicleType.bus,
        physicalCapacity: 40,
        localCapacity: 40,
      );
      expect(codedRes.ok, isFalse);
      expect(codedRes.errorCode, 'STOP_HAS_PASSENGERS');
    });

    test(
      'propaga erros da RPC mapeados corretamente sem fallback local',
      () async {
        final d2aCases = <String, String>{
          'PERMISSION_DENIED': 'Sem permissão',
          'EVENT_NOT_FOUND': 'Evento não encontrado',
          'EVENT_NOT_ACCEPTING_OPERATIONS': 'encerrado ou arquivado',
          'INVALID_VEHICLE_NAME': 'nome do veículo',
          'INVALID_STOP_NAME': 'nome de todos os pontos de parada',
          'INVALID_STOP_SEQUENCE': 'sequência dos pontos de parada',
          'VEHICLE_NOT_FOUND': 'Veículo não encontrado',
          'VEHICLE_DOES_NOT_BELONG_TO_EVENT': 'não pertence a este evento',
          'CAPACITY_LESS_THAN_OCCUPANCY': 'menor que a ocupação atual',
          'STOP_HAS_PASSENGERS': 'passageiros vinculados',
          'OLD_STOP_DOES_NOT_BELONG_TO_VEHICLE':
              'ponto de parada original informado',
          'NEW_STOP_DOES_NOT_BELONG_TO_VEHICLE':
              'ponto de parada de destino informado',
        };

        for (final entry in d2aCases.entries) {
          final repo = SupabaseVehiclesRepository(
            _FakeSupabaseClient(
              onRpc: (_, _) async {
                throw PostgrestException(message: entry.key, code: 'P0001');
              },
            ),
          );

          final res = await repo.updateVehicle(
            const Vehicle(
              id: vehicleId,
              eventId: eventId,
              name: 'Ônibus 1',
              type: VehicleType.bus,
              physicalCapacity: 40,
              localCapacity: 40,
            ),
          );

          expect(res.ok, isFalse, reason: 'Código ${entry.key}');
          expect(
            res.errorCode,
            entry.key,
            reason: 'Deve preservar código técnico ${entry.key}',
          );
          expect(
            res.message.toLowerCase(),
            contains(entry.value.toLowerCase()),
            reason: 'Mensagem clara esperada para ${entry.key}',
          );
        }
      },
    );

    test('mapSupabaseError preserva códigos técnicos D.2A diretamente', () {
      final res = mapSupabaseError(
        const PostgrestException(
          message: 'CAPACITY_LESS_THAN_OCCUPANCY',
          code: 'P0001',
        ),
      );
      expect(res.ok, isFalse);
      expect(res.errorCode, 'CAPACITY_LESS_THAN_OCCUPANCY');
      expect(res.message, contains('ocupação atual'));
    });
  });

  group('SupabaseVehiclesRepository — assignVehicleStaff (D.3)', () {
    const personCapId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
    const personHlpId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2';
    const eventPassengerId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1';

    test(
      'envia p_captain_person_id e p_helper_person_id (people.id) e valida access_granted=false',
      () async {
        String? capturedFn;
        Map<String, dynamic>? capturedParams;
        final repo = SupabaseVehiclesRepository(
          _FakeSupabaseClient(
            onRpc: (fn, params) async {
              capturedFn = fn;
              capturedParams = params;
              return {
                'success': true,
                'vehicle_id': vehicleId,
                'operational_captain_person_id': personCapId,
                'operational_helper_person_id': personHlpId,
                'access_granted': false,
                'event_staff_created': false,
              };
            },
          ),
        );

        final res = await repo.assignVehicleStaff(
          eventId: eventId,
          vehicleId: vehicleId,
          captainPersonId: personCapId,
          helperPersonId: personHlpId,
        );

        expect(res.ok, isTrue);
        expect(capturedFn, 'assign_vehicle_staff');
        expect(capturedParams, {
          'p_event_id': eventId,
          'p_vehicle_id': vehicleId,
          'p_captain_user_id': null,
          'p_helper_user_id': null,
          'p_captain_person_id': personCapId,
          'p_helper_person_id': personHlpId,
        });
      },
    );

    test(
      'rejeita passagem de event_passengers.id sem captainPersonId/helperPersonId (sem conversão implícita)',
      () async {
        var rpcCalled = false;
        final repo = SupabaseVehiclesRepository(
          _FakeSupabaseClient(
            onRpc: (_, _) async {
              rpcCalled = true;
              return {'success': true};
            },
          ),
        );

        final resCap = await repo.assignVehicleStaff(
          eventId: eventId,
          vehicleId: vehicleId,
          captainPassengerId: eventPassengerId,
        );
        expect(resCap.ok, isFalse);
        expect(resCap.errorCode, 'MISSING_PERSON_ID');
        expect(rpcCalled, isFalse);

        final resHlp = await repo.assignVehicleStaff(
          eventId: eventId,
          vehicleId: vehicleId,
          helperPassengerId: eventPassengerId,
        );
        expect(resHlp.ok, isFalse);
        expect(resHlp.errorCode, 'MISSING_PERSON_ID');
        expect(rpcCalled, isFalse);
      },
    );

    test(
      'rejeita payload inválido ou com access_granted/event_staff_created inesperado',
      () async {
        final cases = <(dynamic, String)>[
          (null, 'INVALID_RPC_RESPONSE'),
          ('ok', 'INVALID_RPC_RESPONSE'),
          ({'success': false}, 'RPC_OPERATION_NOT_CONFIRMED'),
          (
            {
              'success': true,
              'vehicle_id': vehicleId,
              'access_granted': true,
              'event_staff_created': false,
            },
            'INVALID_RPC_RESPONSE',
          ),
          (
            {
              'success': true,
              'vehicle_id': vehicleId,
              'access_granted': false,
              'event_staff_created': true,
            },
            'INVALID_RPC_RESPONSE',
          ),
        ];

        for (final (payload, expectedCode) in cases) {
          final repo = SupabaseVehiclesRepository(
            _FakeSupabaseClient(onRpc: (_, _) async => payload),
          );
          final res = await repo.assignVehicleStaff(
            eventId: eventId,
            vehicleId: vehicleId,
            captainPersonId: personCapId,
          );
          expect(res.ok, isFalse, reason: 'Payload: $payload');
          expect(res.errorCode, expectedCode, reason: 'Payload: $payload');
        }
      },
    );

    test('mapeia códigos de erro D.3 preservando errorCode', () async {
      final d3Cases = <String, String>{
        'PERSON_NOT_FOUND': 'pessoa não encontrada',
        'PERSON_DOES_NOT_BELONG_TO_CONGREGATION': 'congregação',
        'PERSON_NOT_IN_EVENT':
            'não está cadastrada como passageiro deste evento',
        'PERSON_INACTIVE_IN_EVENT': 'inativa ou cancelada neste evento',
        'SAME_USER_CANNOT_BE_CAPTAIN_AND_HELPER': 'mesma pessoa',
        'OPERATIONAL_DESIGNATION_REQUIRES_PERSON': 'pessoa válida',
        'VEHICLE_INACTIVE': 'inativo',
        'VEHICLE_DOES_NOT_BELONG_TO_EVENT': 'não pertence a este evento',
        'EVENT_NOT_ACCEPTING_OPERATIONS': 'encerrado ou arquivado',
        'PERMISSION_DENIED': 'Sem permissão',
      };

      for (final entry in d3Cases.entries) {
        final repo = SupabaseVehiclesRepository(
          _FakeSupabaseClient(
            onRpc: (_, _) async {
              throw PostgrestException(message: entry.key, code: 'P0001');
            },
          ),
        );
        final res = await repo.assignVehicleStaff(
          eventId: eventId,
          vehicleId: vehicleId,
          captainPersonId: personCapId,
        );
        expect(res.ok, isFalse, reason: entry.key);
        expect(res.errorCode, entry.key);
        expect(
          res.message.toLowerCase(),
          contains(entry.value.toLowerCase()),
          reason: entry.key,
        );
      }
    });
  });

  group('Mappers remotos D.3 — vehicleFromRow e passengerFromRow', () {
    test(
      'vehicleFromRow separa captainPersonId/helperPersonId de captainPassengerId/helperPassengerId',
      () {
        const personCap = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
        const personHlp = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2';
        const epCap = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1';
        const epHlp = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2';

        final vehicle = vehicleFromRow({
          'id': vehicleId,
          'event_id': eventId,
          'name': 'Ônibus 1',
          'vehicle_type': 'BUS',
          'physical_capacity': 46,
          'local_capacity': 40,
          'operational_captain_person_id': personCap,
          'operational_captain_name': 'Capitão Remoto',
          'operational_helper_person_id': personHlp,
          'operational_helper_name': 'Ajudante Remoto',
        });

        expect(vehicle.captainPersonId, personCap);
        expect(vehicle.helperPersonId, personHlp);
        expect(vehicle.captainPassengerId, isNull);
        expect(vehicle.helperPassengerId, isNull);
        expect(vehicle.captainName, 'Capitão Remoto');
        expect(vehicle.helperName, 'Ajudante Remoto');

        final paxCap = passengerFromRow({
          'id': epCap,
          'person_id': personCap,
          'event_id': eventId,
          'passage_id': 'pass-1',
          'name': 'Capitão Remoto',
          'category': 'ADULT',
          'status': 'ACTIVE',
        });
        final paxHlp = passengerFromRow({
          'id': epHlp,
          'person_id': personHlp,
          'event_id': eventId,
          'passage_id': 'pass-2',
          'name': 'Ajudante Remoto',
          'category': 'ADULT',
          'status': 'ACTIVE',
        });

        expect(paxCap.id, epCap);
        expect(paxCap.personId, personCap);
        expect(vehicle.isCaptainPassenger(paxCap), isTrue);
        expect(vehicle.isHelperPassenger(paxCap), isFalse);
        expect(vehicle.isHelperPassenger(paxHlp), isTrue);
        expect(vehicle.isCaptainPassenger(paxHlp), isFalse);
      },
    );
  });
}
