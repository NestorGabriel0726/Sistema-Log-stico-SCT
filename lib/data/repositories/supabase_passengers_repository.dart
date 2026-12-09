import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/models.dart';
import '../../domain/repositories/passengers_repository.dart';
import '../operational_read_context.dart';
import 'supabase_error_mapper.dart';
import 'supabase_mappers.dart';
import 'supabase_realtime.dart';
import 'operational_realtime_dependencies.dart';

class SupabasePassengersRepository implements PassengersRepository {
  SupabasePassengersRepository(this._client, {this.readScope});

  final SupabaseClient _client;
  final OperationalReadScope? Function()? readScope;

  @override
  Future<List<Passenger>> listPassengers(String eventId) async {
    final scope = readScope?.call();
    if (readScope != null && scope == null) {
      throw StateError('Contexto operacional indisponível.');
    }
    final stamp = SupabaseRealtimeHub.sessionStamp(_client.auth.currentSession);
    void check() {
      scope?.check();
      if (SupabaseRealtimeHub.sessionStamp(_client.auth.currentSession) != stamp) {
        throw StateError('Sessão remota alterada.');
      }
    }

    check();
    if (scope != null) await scope.requireEvent(eventId);
    final passengers = await readPassengerPages(
      eventId: eventId,
      checkScope: check,
      readPage: (cursor, limit) async {
        var query = _client.from('event_passengers')
            .select(
              '*, passenger_days(event_day_id), passage_passengers(passage_id)',
            )
            .eq('event_id', eventId)
            .neq('status', 'CANCELLED');
        if (cursor != null) query = query.gt('id', cursor);
        return await query.order('id', ascending: true).limit(limit);
      },
    );
    if (scope != null) await scope.requireEvent(eventId);
    check();
    return passengers;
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
  Stream<List<Passenger>> watchPassengers(String eventId) => SupabaseRealtimeHub(_client).watchSnapshots(OperationalRealtimeDependencies.passengers, () => listPassengers(eventId), eventId: eventId);
}

/// Read all root passenger rows in a stable immutable-ID order. Do not
/// publish a partial snapshot, even if the server caps a requested page.
/// Concurrent writes are reconciled by the existing authenticated CDC/polling
/// path; this is not a transactionally consistent multi-request snapshot.
Future<List<Passenger>> readPassengerPages({
  required String eventId,
  required void Function() checkScope,
  required Future<List<Map<String, dynamic>>> Function(String? cursor, int limit)
      readPage,
}) async {
  const pageSize = 200;
  const budget = Duration(seconds: 20);
  final clock = Stopwatch()..start();
  final uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
  final passengers = <Passenger>[];
  String? cursor;
  while (true) {
    checkScope();
    final remaining = budget - clock.elapsed;
    if (remaining <= Duration.zero) {
      throw TimeoutException('Tempo de leitura dos passageiros excedido.');
    }
    final rows = await readPage(cursor, pageSize).timeout(remaining);
    checkScope();
    if (rows.length > pageSize) {
      throw const FormatException('Página de passageiros inválida.');
    }
    if (rows.isEmpty) return passengers;
    for (final row in rows) {
      final id = row['id'];
      if (id is! String || !uuid.hasMatch(id) ||
          row['event_id'] != eventId ||
          row['status'] is! String || row['status'] == 'CANCELLED' ||
          (cursor != null && id.compareTo(cursor) <= 0)) {
        throw const FormatException('Página de passageiros fora do contexto ou cursor inválido.');
      }
      passengers.add(passengerFromRow(row));
      cursor = id;
    }
  }
}
