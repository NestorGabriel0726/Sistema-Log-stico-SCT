import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/models.dart';
import '../../domain/repositories/passengers_repository.dart';
import 'supabase_error_mapper.dart';
import 'supabase_mappers.dart';
import 'supabase_realtime.dart';

class SupabasePassengersRepository implements PassengersRepository {
  SupabasePassengersRepository(this._client);

  final SupabaseClient _client;

  @override
  Future<List<Passenger>> listPassengers(String eventId) async {
    final rows = await _client
        .from('event_passengers')
        .select(
          '*, passenger_days(event_day_id), passage_passengers(passage_id)',
        )
        .eq('event_id', eventId)
        .neq('status', 'CANCELLED');
    return (rows as List)
        .whereType<Map<String, dynamic>>()
        .map(passengerFromRow)
        .toList();
  }

  @override
  Future<Passenger?> getPassenger(String id) async {
    final row = await _client
        .from('event_passengers')
        .select(
          '*, passenger_days(event_day_id), passage_passengers(passage_id)',
        )
        .eq('id', id)
        .maybeSingle();
    if (row == null) return null;
    return passengerFromRow(row);
  }

  static StoreResult _validateReplacePassengerDaysResponse(dynamic data) {
    if (data is! Map) {
      return const StoreResult.error(
        'Resposta inválida do servidor ao atualizar os dias do passageiro.',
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
        'O servidor não confirmou a atualização dos dias do passageiro.',
        errorCode: 'RPC_OPERATION_NOT_CONFIRMED',
      );
    }
    return const StoreResult.ok();
  }

  @override
  Future<StoreResult> updatePassengerDays({
    required String passengerId,
    required List<String> dayIds,
  }) async {
    try {
      final data = await _client.rpc(
        'replace_passenger_days',
        params: {'p_event_passenger_id': passengerId, 'p_day_ids': dayIds},
      );
      return _validateReplacePassengerDaysResponse(data);
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Stream<List<Passenger>> watchPassengers(String eventId) async* {
    yield await listPassengers(eventId);
    final hub = SupabaseRealtimeHub(_client);
    await for (final _ in hub.watchTables([
      'event_passengers',
      'passenger_days',
      'passage_passengers',
    ])) {
      yield await listPassengers(eventId);
    }
  }
}
