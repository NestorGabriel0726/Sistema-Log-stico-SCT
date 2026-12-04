import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/models.dart';
import '../../domain/repositories/check_in_repository.dart';
import 'supabase_error_mapper.dart';
import 'supabase_mappers.dart';
import 'supabase_realtime.dart';

class SupabaseCheckInRepository implements CheckInRepository {
  SupabaseCheckInRepository(this._client);

  final SupabaseClient _client;

  String _direction(String raw) => switch(raw.trim().toUpperCase()) {
    'OUTBOUND' || 'IDA' => 'OUTBOUND',
    'RETURN' || 'VOLTA' => 'RETURN',
    _ => throw const FormatException('Trecho inválido.'),
  };

  StoreResult _validate(dynamic data,{CheckInOutcome? outcome}) {
    if (data is! Map || data['success']!=true ||
        (outcome!=null && (data['outcome']!=pgCheckInOutcome(outcome) ||
          data['checkin_id'] is! String || (data['checkin_id'] as String).isEmpty))) {
      return const StoreResult.error('Registro não confirmado pelo servidor.',
        errorCode:'INVALID_RPC_RESPONSE');
    }
    return const StoreResult.ok();
  }

  @override
  Future<bool> hasCheckIn(String allocationId, String direction) async {
    final row = await _client
        .from('check_ins')
        .select('id, outcome')
        .eq('passenger_allocation_id', allocationId)
        .eq('trip_direction', _direction(direction))
        .maybeSingle();
    if (row == null) return false;
    return checkInOutcomeFromPg(row['outcome']) == CheckInOutcome.attended;
  }

  @override
  Future<StoreResult> performCheckIn(
    String allocationId,
    String direction, {
    bool confirmEarly = false,
  }) async {
    try {
      final data=await _client.rpc(
        'perform_checkin',
        params: {
          'p_allocation_id': allocationId,
          'p_trip_direction': _direction(direction),
          'p_confirm_early': confirmEarly,
        },
      );
      return _validate(data,outcome:CheckInOutcome.attended);
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<StoreResult> setCheckInOutcome(
    String allocationId,
    String direction,
    CheckInOutcome outcome, {
    bool confirmEarly = false,
  }) async {
    try {
      final data=await _client.rpc(
        'set_checkin_outcome',
        params: {
          'p_allocation_id': allocationId,
          'p_trip_direction': _direction(direction),
          'p_outcome': pgCheckInOutcome(outcome),
          'p_confirm_early': confirmEarly,
        },
      );
      return _validate(data,outcome:outcome);
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<StoreResult> revertCheckIn(
    String allocationId,
    String direction,
  ) async {
    try {
      final data=await _client.rpc(
        'revert_checkin',
        params: {
          'p_allocation_id': allocationId,
          'p_trip_direction': _direction(direction),
        },
      );
      return _validate(data);
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Stream<List<CheckInRecord>> watchCheckIns(String eventId) async* {
    yield await _list(eventId);
    final hub = SupabaseRealtimeHub(_client);
    await for (final _ in hub.watchTables(['check_ins'])) {
      yield await _list(eventId);
    }
  }

  Future<List<CheckInRecord>> _list(String eventId) async {
    final rows = await _client
        .from('operational_checkin_records')
        .select()
        .eq('event_id',eventId);
    return (rows as List).map((row) {
      if (row is! Map<String,dynamic> || row['passenger_allocation_id'] is! String ||
          !const ['OUTBOUND','RETURN'].contains(row['trip_direction']) ||
          !const ['ATTENDED','ABSENT'].contains(row['outcome']) ||
          DateTime.tryParse(row['checked_in_at']?.toString()??'')==null) {
        throw const FormatException('Registro de check-in remoto inválido.');
      }
      return checkInFromRow(row);
    }).toList(growable:false);
  }
}
