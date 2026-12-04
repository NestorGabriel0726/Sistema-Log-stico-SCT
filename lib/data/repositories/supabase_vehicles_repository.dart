import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/models.dart';
import '../../domain/repositories/vehicles_repository.dart';
import 'supabase_error_mapper.dart';
import 'supabase_mappers.dart';
import 'supabase_realtime.dart';

class SupabaseVehiclesRepository implements VehiclesRepository, RemoteVehicleDepartureRepository {
  SupabaseVehiclesRepository(this._client);

  final SupabaseClient _client;

  @override
  Future<List<Vehicle>> listVehicles(String eventId) async {
    final rows = await _client
        .from('vehicles')
        .select('*, vehicle_stops(*), vehicle_day_schedules(*)')
        .eq('event_id', eventId)
        .neq('status', 'INACTIVE')
        .order('name');
    return (rows as List)
        .whereType<Map<String, dynamic>>()
        .map(vehicleFromRow)
        .toList();
  }

  @override
  Future<Vehicle?> getVehicle(String id) async {
    final row = await _client
        .from('vehicles')
        .select('*, vehicle_stops(*), vehicle_day_schedules(*)')
        .eq('id', id)
        .maybeSingle();
    if (row == null) return null;
    return vehicleFromRow(row);
  }

  static StoreResult _validateUpsertVehicleResponse(
    dynamic data, {
    required bool isCreate,
    String? expectedVehicleId,
  }) {
    if (data is! Map) {
      return const StoreResult.error(
        'Resposta inválida do servidor ao salvar o veículo.',
        errorCode: 'INVALID_RPC_RESPONSE',
      );
    }

    if (data['success'] != true) {
      final rawCode = data['code'] ?? data['error'];
      if (rawCode != null && rawCode.toString().trim().isNotEmpty) {
        final mapped = mapSupabaseError(rawCode.toString());
        if (mapped.errorCode != null) {
          return mapped;
        }
      }
      return StoreResult.error(
        isCreate
            ? 'O servidor não confirmou o cadastro do veículo.'
            : 'O servidor não confirmou a atualização do veículo.',
        errorCode: 'RPC_OPERATION_NOT_CONFIRMED',
      );
    }

    final vehicleId = data['vehicle_id']?.toString().trim() ?? '';
    if (vehicleId.isEmpty) {
      return const StoreResult.error(
        'O servidor não retornou o identificador do veículo salvo.',
        errorCode: 'INVALID_RPC_RESPONSE',
      );
    }

    final expected = expectedVehicleId?.trim() ?? '';
    if (!isCreate && expected.isNotEmpty && vehicleId != expected) {
      return const StoreResult.error(
        'O identificador retornado pelo servidor não corresponde ao veículo editado.',
        errorCode: 'INVALID_RPC_RESPONSE',
      );
    }

    return StoreResult.ok(vehicleId);
  }

  static List<Map<String, dynamic>> _serializeStops(List<VehicleStop> stops) {
    return stops
        .map(
          (s) => {
            'id': s.id,
            'name': s.name.trim(),
            'reference': s.reference?.trim(),
            'sequence': s.sequence,
          },
        )
        .toList();
  }

  @override
  Future<StoreResult> addVehicle({
    required String eventId,
    required String name,
    required VehicleType type,
    required int physicalCapacity,
    required int localCapacity,
    List<VehicleStop> stops = const [],
  }) async {
    try {
      final data = await _client.rpc(
        'upsert_vehicle_with_stops',
        params: {
          'p_vehicle_id': null,
          'p_event_id': eventId,
          'p_name': name.trim(),
          'p_type': pgVehicleType(type),
          'p_physical_capacity': physicalCapacity,
          'p_local_capacity': localCapacity,
          'p_stops': _serializeStops(stops),
          'p_reassign_stops': <String, String>{},
        },
      );
      return _validateUpsertVehicleResponse(data, isCreate: true);
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<StoreResult> updateVehicle(
    Vehicle vehicle, {
    Map<String, String>? reassignStops,
  }) async {
    try {
      final data = await _client.rpc(
        'upsert_vehicle_with_stops',
        params: {
          'p_vehicle_id': vehicle.id,
          'p_event_id': vehicle.eventId,
          'p_name': vehicle.name.trim(),
          'p_type': pgVehicleType(vehicle.type),
          'p_physical_capacity': vehicle.physicalCapacity,
          'p_local_capacity': vehicle.localCapacity,
          'p_stops': _serializeStops(vehicle.stops),
          'p_reassign_stops': reassignStops ?? <String, String>{},
        },
      );
      return _validateUpsertVehicleResponse(
        data,
        isCreate: false,
        expectedVehicleId: vehicle.id,
      );
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  static StoreResult _validateAssignStaffResponse(dynamic data) {
    if (data is! Map) {
      return const StoreResult.error(
        'Resposta inválida do servidor ao designar equipe do veículo.',
        errorCode: 'INVALID_RPC_RESPONSE',
      );
    }
    if (data['success'] != true) {
      final rawCode = data['code'] ?? data['error'];
      if (rawCode != null && rawCode.toString().trim().isNotEmpty) {
        final mapped = mapSupabaseError(rawCode.toString());
        if (mapped.errorCode != null) {
          return mapped;
        }
      }
      return const StoreResult.error(
        'O servidor não confirmou a atualização da equipe do veículo.',
        errorCode: 'RPC_OPERATION_NOT_CONFIRMED',
      );
    }
    if (data['access_granted'] != false ||
        data['event_staff_created'] != false) {
      return const StoreResult.error(
        'Resposta inesperada de segurança ao designar equipe do veículo.',
        errorCode: 'INVALID_RPC_RESPONSE',
      );
    }
    return const StoreResult.ok('Equipe do veículo atualizada com sucesso.');
  }

  @override
  Future<StoreResult> assignVehicleStaff({
    required String eventId,
    required String vehicleId,
    String? captainPassengerId,
    String? captainPersonId,
    String? captainUserId,
    String? helperPassengerId,
    String? helperPersonId,
    String? helperUserId,
  }) async {
    final normalizedCaptainPersonId = captainPersonId?.trim();
    final normalizedHelperPersonId = helperPersonId?.trim();

    if ((normalizedCaptainPersonId == null ||
            normalizedCaptainPersonId.isEmpty) &&
        captainPassengerId != null &&
        captainPassengerId.trim().isNotEmpty) {
      return const StoreResult.error(
        'Identificador da pessoa (people.id) ausente para a designação remota do capitão.',
        errorCode: 'MISSING_PERSON_ID',
      );
    }
    if ((normalizedHelperPersonId == null ||
            normalizedHelperPersonId.isEmpty) &&
        helperPassengerId != null &&
        helperPassengerId.trim().isNotEmpty) {
      return const StoreResult.error(
        'Identificador da pessoa (people.id) ausente para a designação remota do ajudante.',
        errorCode: 'MISSING_PERSON_ID',
      );
    }

    try {
      final data = await _client.rpc(
        'assign_vehicle_staff',
        params: {
          'p_event_id': eventId,
          'p_vehicle_id': vehicleId,
          'p_captain_user_id': captainUserId,
          'p_helper_user_id': helperUserId,
          'p_captain_person_id':
              (normalizedCaptainPersonId == null ||
                  normalizedCaptainPersonId.isEmpty)
              ? null
              : normalizedCaptainPersonId,
          'p_helper_person_id':
              (normalizedHelperPersonId == null ||
                  normalizedHelperPersonId.isEmpty)
              ? null
              : normalizedHelperPersonId,
        },
      );
      return _validateAssignStaffResponse(data);
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<StoreResult> setDeparture({
    required String vehicleId, required String dayId, required int? departureMinutes,
  }) async {
    if (departureMinutes != null && !VehicleDaySchedule.isValidDepartureMinutes(departureMinutes)) {
      return const StoreResult.error('Horário de saída inválido.');
    }
    try {
      final data = await _client.rpc('set_vehicle_day_departure', params: {
        'p_vehicle_id': vehicleId, 'p_event_day_id': dayId, 'p_departure_minutes': departureMinutes,
      });
      if (data is! Map || data['success'] != true || data['vehicle_id'] != vehicleId ||
          data['event_day_id'] != dayId || !data.containsKey('departure_minutes') ||
          data['departure_minutes'] != departureMinutes) {
        return const StoreResult.error('Horário não confirmado. Atualize a lista.',
          errorCode: 'INVALID_RPC_RESPONSE');
      }
      return const StoreResult.ok();
    } catch (e) { return mapSupabaseError(e); }
  }

  @override
  Stream<List<Vehicle>> watchVehicles(String eventId) async* {
    yield await listVehicles(eventId);
    final hub = SupabaseRealtimeHub(_client);
    await for (final _ in hub.watchTables(['vehicles', 'vehicle_stops'])) {
      yield await listVehicles(eventId);
    }
  }
}
