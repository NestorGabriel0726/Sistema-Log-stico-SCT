import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/models.dart';
import '../../domain/repositories/events_repository.dart';
import '../operational_read_context.dart';
import 'supabase_error_mapper.dart';
import 'supabase_mappers.dart';
import 'supabase_realtime.dart';
import 'operational_realtime_dependencies.dart';
import 'operational_id_pages.dart';

class SupabaseEventsRepository implements EventsRepository, RemoteEventCheckinSettings {
  SupabaseEventsRepository(this._client, {this.readScope});

  final SupabaseClient _client;
  final OperationalReadScope? Function()? readScope;

  OperationalReadScope? _captureReadScope() {
    if (readScope == null) return null; // standalone SDK / transport harness
    final scope = readScope!();
    if (scope == null) throw StateError('Ambiente operacional indisponível.');
    scope.check();
    return scope;
  }

  @override
  Future<List<TransportEvent>> listEvents({bool includeDeleted = false}) async {
    final scope = _captureReadScope();
    final stamp = SupabaseRealtimeHub.sessionStamp(_client.auth.currentSession);
    void check() {
      scope?.check();
      if (SupabaseRealtimeHub.sessionStamp(_client.auth.currentSession) != stamp) {
        throw StateError('Sessão remota alterada.');
      }
    }

    final rows = await readOperationalIdPages(
      checkScope: check,
      accepts: (row) =>
          (scope == null || row['congregation_id'] == scope.environmentId) &&
          row['status'] is String &&
          (includeDeleted || row['status'] != 'ARCHIVED') &&
          row['start_date'] is String,
      readPage: (cursor, limit) async {
        var query = _client.from('events').select();
        if (scope != null) query = query.eq('congregation_id', scope.environmentId);
        if (!includeDeleted) query = query.neq('status', 'ARCHIVED');
        if (cursor != null) query = query.gt('id', cursor);
        return await query.order('id', ascending: true).limit(limit);
      },
    );
    rows.sort((a, b) {
      final order = (a['start_date'] as String).compareTo(b['start_date'] as String);
      return order != 0 ? order : (a['id'] as String).compareTo(b['id'] as String);
    });
    check();
    return rows.map(eventFromRow).toList();
  }

  @override
  Future<TransportEvent?> getEvent(
    String id, {
    bool includeDeleted = false,
  }) async {
    final scope = _captureReadScope();
    var query = _client.from('events').select().eq('id', id);
    if (scope != null) query = query.eq('congregation_id', scope.environmentId);
    final row = await query.maybeSingle();
    scope?.check();
    if (row == null || (scope != null && row['congregation_id'] != scope.environmentId)) return null;
    final event = eventFromRow(row);
    if (!includeDeleted && event.isDeleted) return null;
    return event;
  }

  @override
  Future<List<EventDay>> daysForEvent(String eventId) async {
    final scope = _captureReadScope();
    final stamp = SupabaseRealtimeHub.sessionStamp(_client.auth.currentSession);
    void check() {
      scope?.check();
      if (SupabaseRealtimeHub.sessionStamp(_client.auth.currentSession) != stamp) {
        throw StateError('Sessão remota alterada.');
      }
    }

    check();
    if (scope != null) await scope.requireEvent(eventId);
    final rows = await readOperationalIdPages(
      checkScope: check,
      accepts: (row) => row['event_id'] == eventId && row['sequence_order'] is int,
      readPage: (cursor, limit) async {
        var query = _client.from('event_days').select().eq('event_id', eventId);
        if (cursor != null) query = query.gt('id', cursor);
        return await query.order('id', ascending: true).limit(limit);
      },
    );
    rows.sort((a, b) {
      final order = (a['sequence_order'] as int).compareTo(b['sequence_order'] as int);
      return order != 0 ? order : (a['id'] as String).compareTo(b['id'] as String);
    });
    if (scope != null) await scope.requireEvent(eventId);
    check();
    return rows.map(eventDayFromRow).toList();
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
    final trimmedId = eventId.trim();
    if (trimmedId.isEmpty) {
      throw const FormatException('Evento inválido para consulta de impacto.');
    }
    final data = await _client.rpc(
      'get_event_deletion_impact',
      params: {'p_event_id': trimmedId},
    );
    if (data is! Map) {
      throw const FormatException(
        'Resposta inválida do servidor ao consultar o impacto do evento.',
      );
    }
    final passengerCount = _parseStrictInt(data['passenger_count']);
    final passageCount = _parseStrictInt(data['passage_count']);
    final vehicleCount = _parseStrictInt(data['vehicle_count']);
    final allocationCount = _parseStrictInt(data['allocation_count']);
    final checkInCount = _parseStrictInt(data['checkin_count']);
    final paymentCount = _parseStrictInt(data['payment_count']);
    final receiptCount = _parseStrictInt(data['receipt_count']);
    final staffCount = _parseStrictInt(data['staff_count']);
    final paidCents = _parseStrictInt(data['paid_cents']);
    final hasFinancialRecords =
        data['has_financial_records'] == true ||
        paidCents > 0 ||
        paymentCount > 0 ||
        receiptCount > 0;

    return EventDeletionImpact(
      eventTheme: data['event_theme']?.toString() ?? '',
      passengerCount: passengerCount,
      passageCount: passageCount,
      vehicleCount: vehicleCount,
      allocationCount: allocationCount,
      checkInCount: checkInCount,
      paidCents: paidCents,
      hasFinancialRecords: hasFinancialRecords,
      paymentCount: paymentCount,
      receiptCount: receiptCount,
      staffCount: staffCount,
    );
  }

  int _parseStrictInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is String) {
      final parsed = int.tryParse(raw.trim());
      if (parsed != null) return parsed;
    }
    throw const FormatException(
      'Resposta inválida do servidor: valor numérico inteiro esperado.',
    );
  }

  @override
  Future<StoreResult> deleteEvent(String id, {bool confirmed = false}) async {
    final trimmedId = id.trim();
    if (trimmedId.isEmpty) {
      return const StoreResult.error('Evento inválido para arquivamento.');
    }
    if (!confirmed) {
      try {
        final impact = await describeDeletionImpact(trimmedId);
        return StoreResult.confirm(
          impact.hasFinancialRecords
              ? 'Este evento possui registros financeiros. O arquivamento preservará integralmente todo o histórico.'
              : 'Deseja realmente arquivar este evento? Todo o histórico será preservado.',
        );
      } catch (e) {
        return mapSupabaseError(e);
      }
    }
    try {
      final data = await _client.rpc(
        'archive_transport_event',
        params: {'p_event_id': trimmedId},
      );
      if (data is! Map || data['success'] != true) {
        return const StoreResult.error(
          'Resposta inválida do servidor ao arquivar o evento.',
        );
      }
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
  }) => patchCheckinSettings(eventId:eventId,captain:captainCheckinEnabled,helper:helperCheckinEnabled);

  @override
  Future<StoreResult> patchCheckinSettings({
    required String eventId, bool? captain, bool? helper,
  }) async {
    if (eventId.trim().isEmpty || (captain==null && helper==null)) {
      return const StoreResult.error('Configuração inválida.');
    }
    try {
      final data=await _client.rpc('patch_event_checkin_settings',params:{
        'p_event_id':eventId,
        'p_captain_checkin_enabled':captain,
        'p_helper_checkin_enabled':helper,
      });
      if(data is! Map || data['success']!=true || data['event_id']!=eventId ||
          data['captain_checkin_enabled'] is! bool || data['helper_checkin_enabled'] is! bool ||
          (captain!=null && data['captain_checkin_enabled']!=captain) ||
          (helper!=null && data['helper_checkin_enabled']!=helper)) {
        return const StoreResult.error('Configuração não confirmada. Atualize o evento.',errorCode:'INVALID_RPC_RESPONSE');
      }
      return const StoreResult.ok();
    } catch(e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Stream<List<TransportEvent>> watchEvents({
    bool includeDeleted = false,
  }) => SupabaseRealtimeHub(_client).watchSnapshots(OperationalRealtimeDependencies.catalog, () => listEvents(includeDeleted: includeDeleted));
}
