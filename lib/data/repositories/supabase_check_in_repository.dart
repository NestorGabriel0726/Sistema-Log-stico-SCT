import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/models.dart';
import '../../domain/repositories/check_in_repository.dart';
import '../operational_read_context.dart';
import 'operational_checkin_pages.dart';
import 'supabase_error_mapper.dart';
import 'supabase_mappers.dart';
import 'supabase_realtime.dart';
import 'operational_realtime_dependencies.dart';

class SupabaseCheckInRepository implements CheckInRepository {
  SupabaseCheckInRepository(this._client, {this.readScope});

  final SupabaseClient _client;
  final OperationalReadScope? Function()? readScope;

  OperationalReadScope? _captureScope() {
    final scope = readScope?.call();
    if (readScope != null && scope == null) {
      throw StateError('Contexto operacional indisponível.');
    }
    if (scope != null && !identical(scope.client, _client)) {
      throw StateError('Cliente operacional alterado.');
    }
    scope?.check();
    return scope;
  }

  void Function() _guard(OperationalReadScope? scope) {
    final stamp = SupabaseRealtimeHub.sessionStamp(_client.auth.currentSession);
    return () {
      scope?.check();
      if (SupabaseRealtimeHub.sessionStamp(_client.auth.currentSession) != stamp) {
        throw StateError('Sessão remota alterada.');
      }
    };
  }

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
    final scope = _captureScope();
    final check = _guard(scope);
    final segment = _direction(direction);
    check();
    String? eventId;
    if (scope != null) {
      final allocation = await _client.from('operational_allocation_history')
          .select('id,event_id').eq('id', allocationId).maybeSingle();
      check();
      if (allocation == null) return false;
      if (allocation['id'] != allocationId || allocation['event_id'] is! String) {
        throw const FormatException('Contexto de check-in inválido.');
      }
      eventId = allocation['event_id'] as String;
      await scope.requireEvent(eventId);
    }
    var query = _client.from('operational_checkin_records')
        .select('id,outcome,event_id,passenger_allocation_id,trip_direction')
        .eq('passenger_allocation_id', allocationId)
        .eq('trip_direction', segment);
    if (eventId != null) query = query.eq('event_id', eventId);
    final row = await query.maybeSingle();
    if (scope != null && eventId != null) await scope.requireEvent(eventId);
    check();
    if (row == null) return false;
    if (row['id'] is! String || row['passenger_allocation_id'] != allocationId ||
        row['trip_direction'] != segment ||
        (eventId != null && row['event_id'] != eventId) ||
        !const ['ATTENDED','ABSENT'].contains(row['outcome'])) {
      throw const FormatException('Registro de check-in remoto inválido.');
    }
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
  Stream<List<CheckInRecord>> watchCheckIns(String eventId) => SupabaseRealtimeHub(_client).watchSnapshots(OperationalRealtimeDependencies.checkIns, () => _list(eventId), eventId: eventId);

  Future<List<CheckInRecord>> _list(String eventId) async {
    final scope = _captureScope();
    final check = _guard(scope);
    check();
    if (scope != null) await scope.requireEvent(eventId);
    final rows = await readOperationalCheckInPages(
      eventId: eventId, checkScope: check,
      readPage: (cursor, limit) async {
        var query = _client.from('operational_checkin_records')
            .select().eq('event_id', eventId);
        if (cursor != null) query = query.gt('id', cursor);
        return await query.order('id', ascending: true).limit(limit);
      },
    );
    if (scope != null) await scope.requireEvent(eventId);
    check();
    return rows.map(checkInFromRow).toList(growable: false);
  }
}
