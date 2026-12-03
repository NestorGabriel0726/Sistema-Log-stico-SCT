import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/models.dart';
import '../../domain/repositories/events_repository.dart';
import 'supabase_error_mapper.dart';
import 'supabase_mappers.dart';
import 'supabase_realtime.dart';

class SupabaseEventsRepository implements EventsRepository {
  SupabaseEventsRepository(this._client);

  final SupabaseClient _client;

  @override
  Future<List<TransportEvent>> listEvents({bool includeDeleted = false}) async {
    var query = _client.from('events').select();
    if (!includeDeleted) {
      query = query.neq('status', 'ARCHIVED');
    }
    final rows = await query.order('start_date');
    return (rows as List)
        .whereType<Map<String, dynamic>>()
        .map(eventFromRow)
        .toList();
  }

  @override
  Future<TransportEvent?> getEvent(
    String id, {
    bool includeDeleted = false,
  }) async {
    final row = await _client
        .from('events')
        .select()
        .eq('id', id)
        .maybeSingle();
    if (row == null) return null;
    final event = eventFromRow(row);
    if (!includeDeleted && event.isDeleted) return null;
    return event;
  }

  @override
  Future<List<EventDay>> daysForEvent(String eventId) async {
    final rows = await _client
        .from('event_days')
        .select()
        .eq('event_id', eventId)
        .order('sequence_order');
    return (rows as List)
        .whereType<Map<String, dynamic>>()
        .map(eventDayFromRow)
        .toList();
  }

  @override
  Future<StoreResult> createEvent({
    required String theme,
    required EventKind kind,
    required DateTime start,
    required DateTime end,
    required int dailyFareCents,
    int minimumPayingAge = 6,
    DateTime? passageDeadline,
    DateTime? preliminaryListDeadline,
    DateTime? finalListDeadline,
  }) async {
    final trimmedTheme = theme.trim();
    if (trimmedTheme.isEmpty) {
      return const StoreResult.error('Informe o tema do evento.');
    }
    if (end.isBefore(start)) {
      return const StoreResult.error(
        'Data de término não pode ser anterior ao início.',
      );
    }
    if (dailyFareCents < 0) {
      return const StoreResult.error('Valor inválido.');
    }
    if (minimumPayingAge < 0) {
      return const StoreResult.error(
        'Informe uma idade mínima para cobrança válida (0 ou mais).',
      );
    }
    try {
      final data = await _client.rpc(
        'create_transport_event',
        params: {
          'p_theme': trimmedTheme,
          'p_type': pgEventType(kind),
          'p_start_date': start.toIso8601String().split('T').first,
          'p_end_date': end.toIso8601String().split('T').first,
          'p_daily_fare_cents': dailyFareCents,
          'p_minimum_paying_age': minimumPayingAge,
          'p_passage_deadline': passageDeadline?.toIso8601String(),
          'p_preliminary_list_deadline': preliminaryListDeadline
              ?.toIso8601String(),
          'p_final_list_deadline': finalListDeadline?.toIso8601String(),
        },
      );
      if (data is! Map || data['success'] != true) {
        return const StoreResult.error(
          'Resposta inválida do servidor ao criar o evento.',
        );
      }
      final eventId = data['event_id']?.toString().trim() ?? '';
      if (eventId.isEmpty) {
        return const StoreResult.error(
          'O servidor não retornou o identificador do evento criado.',
        );
      }
      return StoreResult.ok(eventId);
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<StoreResult> updateEvent(TransportEvent event) async {
    final trimmedId = event.id.trim();
    if (trimmedId.isEmpty) {
      return const StoreResult.error('Evento inválido para atualização.');
    }
    final trimmedTheme = event.theme.trim();
    if (trimmedTheme.isEmpty) {
      return const StoreResult.error('Informe o tema do evento.');
    }
    if (event.endDate.isBefore(event.startDate)) {
      return const StoreResult.error(
        'Data de término não pode ser anterior ao início.',
      );
    }
    if (event.dailyFareCents < 0) {
      return const StoreResult.error('Valor inválido.');
    }
    if (event.minimumPayingAge < 0) {
      return const StoreResult.error(
        'Informe uma idade mínima para cobrança válida (0 ou mais).',
      );
    }
    try {
      final data = await _client.rpc(
        'update_transport_event',
        params: {
          'p_event_id': trimmedId,
          'p_theme': trimmedTheme,
          'p_type': pgEventType(event.kind),
          'p_start_date': event.startDate.toIso8601String().split('T').first,
          'p_end_date': event.endDate.toIso8601String().split('T').first,
          'p_daily_fare_cents': event.dailyFareCents,
          'p_minimum_paying_age': event.minimumPayingAge,
          'p_passage_deadline': event.passageDeadline?.toIso8601String(),
          'p_preliminary_list_deadline': event.preliminaryListDeadline
              ?.toIso8601String(),
          'p_final_list_deadline': event.finalListDeadline?.toIso8601String(),
          'p_captain_checkin_enabled': event.captainCheckinEnabled,
          'p_helper_checkin_enabled': event.helperCheckinEnabled,
          'p_status': pgEventStatus(event),
        },
      );
      if (data is! Map || data['success'] != true) {
        return const StoreResult.error(
          'Resposta inválida do servidor ao atualizar o evento.',
        );
      }
      return const StoreResult.ok();
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<EventDeletionImpact> describeDeletionImpact(String eventId) async {
    final event = await getEvent(eventId, includeDeleted: true);
    final passengers = await _client
        .from('event_passengers')
        .select('id')
        .eq('event_id', eventId);
    final passages = await _client
        .from('passages')
        .select('id')
        .eq('event_id', eventId);
    final vehicles = await _client
        .from('vehicles')
        .select('id')
        .eq('event_id', eventId);
    final payments = await _client
        .from('payments')
        .select('amount_cents, passages!inner(event_id)')
        .eq('passages.event_id', eventId);
    var paid = 0;
    for (final row in payments) {
      paid += (row['amount_cents'] as num?)?.toInt() ?? 0;
    }
    return EventDeletionImpact(
      eventTheme: event?.theme ?? '',
      passengerCount: (passengers as List).length,
      passageCount: (passages as List).length,
      vehicleCount: (vehicles as List).length,
      allocationCount: 0,
      checkInCount: 0,
      paidCents: paid,
      hasFinancialRecords: paid > 0,
    );
  }

  @override
  Future<StoreResult> deleteEvent(String id, {bool confirmed = false}) async {
    if (!confirmed) {
      final impact = await describeDeletionImpact(id);
      return StoreResult.confirm(
        impact.hasFinancialRecords
            ? 'Este evento possui registros financeiros. O arquivamento preservará o histórico.'
            : 'Deseja realmente arquivar este evento?',
      );
    }
    try {
      await _client.rpc('archive_transport_event', params: {'p_event_id': id});
      return const StoreResult.ok();
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<List<EventStaffMember>> getEventTeam(String eventId) async {
    try {
      final rows = await _client.rpc(
        'get_event_team_details',
        params: {'p_event_id': eventId},
      );
      return (rows as List)
          .whereType<Map<String, dynamic>>()
          .map(EventStaffMember.fromJson)
          .toList();
    } catch (e) {
      return [];
    }
  }

  @override
  Future<StoreResult> updateStaffPermissions(
    String eventId,
    String userId,
    Map<String, bool> permissions,
  ) async {
    try {
      await _client.rpc(
        'update_staff_permissions',
        params: {
          'p_event_id': eventId,
          'p_user_id': userId,
          'p_permissions': permissions,
        },
      );
      return const StoreResult.ok();
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<StoreResult> removeEventStaff(String eventId, String userId) async {
    try {
      await _client.rpc(
        'remove_event_staff',
        params: {'p_event_id': eventId, 'p_user_id': userId},
      );
      return const StoreResult.ok();
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<StoreResult> updateCheckInSettings({
    required String eventId,
    required bool captainCheckinEnabled,
    required bool helperCheckinEnabled,
  }) async {
    try {
      await _client
          .from('events')
          .update({
            'captain_checkin_enabled': captainCheckinEnabled,
            'helper_checkin_enabled': helperCheckinEnabled,
          })
          .eq('id', eventId);
      return const StoreResult.ok();
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Stream<List<TransportEvent>> watchEvents({
    bool includeDeleted = false,
  }) async* {
    yield await listEvents(includeDeleted: includeDeleted);
    final hub = SupabaseRealtimeHub(_client);
    await for (final _ in hub.watchTables(['events', 'event_days'])) {
      yield await listEvents(includeDeleted: includeDeleted);
    }
  }
}
