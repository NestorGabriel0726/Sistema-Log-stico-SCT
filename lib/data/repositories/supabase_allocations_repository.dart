import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/models.dart';
import '../../core/utils/document_type_codec.dart';
import '../../domain/repositories/allocations_repository.dart';
import '../operational_read_context.dart';
import 'operational_allocation_pages.dart';
import 'supabase_error_mapper.dart';
import 'supabase_mappers.dart';
import 'supabase_realtime.dart';
import 'operational_realtime_dependencies.dart';

class SupabaseAllocationsRepository implements AllocationsRepository, RemoteAllocationSubstitution {
  SupabaseAllocationsRepository(this._client, {this.readScope});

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

  // Resolve the pair using normal RLS, never the allocation view as proof
  // of environment access. A caller authorized in two environments still
  // cannot read a foreign vehicle/day through the selected scope.
  Future<String> _requireVehicleDay(OperationalReadScope scope,
      String vehicleId, String dayId, void Function() check) async {
    check();
    final vehicle = await _client.from('vehicles').select('id,event_id')
        .eq('id', vehicleId).maybeSingle();
    check();
    if (vehicle == null || vehicle['id'] != vehicleId ||
        vehicle['event_id'] is! String) {
      throw StateError('Veículo indisponível no contexto operacional.');
    }
    final eventId = vehicle['event_id'] as String;
    await scope.requireEvent(eventId);
    final day = await _client.from('event_days').select('id,event_id')
        .eq('id', dayId).eq('event_id', eventId).maybeSingle();
    check();
    if (day == null || day['id'] != dayId || day['event_id'] != eventId) {
      throw StateError('Dia indisponível no contexto operacional.');
    }
    return eventId;
  }

  static List<Allocation> _readRows(dynamic rows) {
    if (rows is! List) throw const FormatException('Lista remota inválida.');
    return rows.map((row) {
      if (row is! Map<String, dynamic> ||
          row['id'] is! String || row['vehicle_id'] is! String ||
          row['event_passenger_id'] is! String || row['event_day_id'] is! String ||
          !const ['ACTIVE', 'RELOCATED', 'DESISTED', 'CANCELLED'].contains(row['status'])) {
        throw const FormatException('Alocação remota inválida.');
      }
      final allocation = allocationFromRow(row);
      if (allocation.passengerId.isEmpty || allocation.dayId.isEmpty ||
          allocation.id.isEmpty || allocation.vehicleId.isEmpty) {
        throw const FormatException('Vínculos de alocação remota incompletos.');
      }
      return allocation;
    }).toList(growable: false);
  }

  Future<StoreResult> _mutate(String rpc, Map<String, dynamic> params, {
    String? idKey, String? expectedId, int? count,
  }) async {
    try {
      final data = await _client.rpc(rpc, params: params);
      if (data is! Map || data['success'] != true ||
          (idKey != null && (data[idKey] is! String ||
            (data[idKey] as String).isEmpty ||
            (expectedId != null && data[idKey] != expectedId))) ||
          (count != null && data['count'] != count)) {
        return const StoreResult.error(
          'Operação não confirmada. Atualize a lista antes de repetir.',
          errorCode: 'INVALID_RPC_RESPONSE',
        );
      }
      if ((rpc == 'substitute_allocated_passenger' || rpc == 'substitute_with_relocation' || rpc == 'substitute_new_passenger') &&
          (data['allocation_id'] is! String || (data['allocation_id'] as String).isEmpty)) {
        return const StoreResult.error('Substituição não confirmada. Atualize a lista.',
          errorCode: 'INVALID_RPC_RESPONSE');
      }
      if (rpc == 'update_allocation_stop' && data['stop_id'] != params['p_stop_id']) {
        return const StoreResult.error('Alteração do embarque não confirmada. Atualize a lista.',
          errorCode: 'INVALID_RPC_RESPONSE');
      }
      if (rpc == 'relocate_travel_group') {
        final ids = data['allocation_ids'];
        if (ids is! List || ids.length != count ||
            ids.any((id) => id is! String || id.isEmpty) ||
            ids.toSet().length != count) {
          return const StoreResult.error(
            'Realocação não confirmada. Atualize a lista.',
            errorCode: 'INVALID_RPC_RESPONSE',
          );
        }
      }
      return const StoreResult.ok();
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<List<Allocation>> listForEvent(
    String eventId, {
    bool activeOnly = true,
    void Function(OperationalPageDiag diag)? onPage,
  }) async {
    final scope = _captureScope();
    final check = _guard(scope);
    check();
    if (scope != null) await scope.requireEvent(eventId);
    final rows = await readOperationalAllocationHistory(
      eventId: eventId, activeOnly: activeOnly, checkScope: check,
      onPage: onPage,
      readPage: (cursor, limit) async {
        var query = _client.from('operational_allocation_history').select()
            .eq('event_id', eventId);
        if (activeOnly) query = query.eq('status', 'ACTIVE');
        if (cursor != null) query = query.gt('id', cursor);
        return await query.order('id', ascending: true).limit(limit);
      },
    );
    if (scope != null) await scope.requireEvent(eventId);
    check();
    return _readRows(rows);
  }

  @override
  Future<List<Allocation>> listForVehicleDay(
    String vehicleId,
    String dayId, {
    void Function(OperationalPageDiag diag)? onPage,
  }) async {
    final scope = _captureScope();
    final check = _guard(scope);
    final eventId = scope == null ? null :
        await _requireVehicleDay(scope, vehicleId, dayId, check);
    final rows = await readOperationalAllocationHistory(
      eventId: eventId, vehicleId: vehicleId, dayId: dayId,
      activeOnly: false, checkScope: check, onPage: onPage,
      readPage: (cursor, limit) async {
        var query = _client.from('operational_allocation_history').select()
            .eq('vehicle_id', vehicleId).eq('event_day_id', dayId);
        // The verified vehicle/day pair already identifies the event under
        // RLS and the database's allocation context integrity trigger.
        // Repeating the joined event predicate causes a costly plan in the
        // history view (R43C_PLAN). The captured event is still validated
        // for every returned row, and the pair is reauthorized after paging.
        if (cursor != null) query = query.gt('id', cursor);
        return await query.order('id', ascending: true).limit(limit);
      },
    );
    if (scope != null) {
      final verifiedEvent = await _requireVehicleDay(scope, vehicleId, dayId, check);
      if (verifiedEvent != eventId) {
        throw StateError('Contexto de alocação alterado.');
      }
    }
    check();
    return _readRows(rows);
  }

  @override
  Future<StoreResult> allocate({
    required String passengerId,
    required String vehicleId,
    required String dayId,
    String? stopId,
  }) async => _mutate('allocate_passenger_for_day', {
    'p_passenger_id': passengerId, 'p_event_day_id': dayId,
    'p_vehicle_id': vehicleId, 'p_stop_id': stopId,
  }, idKey: 'allocation_id');

  @override
  Future<StoreResult> relocate({
    required String allocationId,
    required String targetVehicleId,
    String? targetStopId,
    bool confirmed = false,
  }) => relocateGroup(allocationIds: [allocationId],
    targetVehicleId: targetVehicleId, targetStopId: targetStopId, confirmed: confirmed);

  @override
  Future<StoreResult> relocateGroup({
    required List<String> allocationIds,
    required String targetVehicleId,
    String? targetStopId,
    bool confirmed = false,
  }) async {
    if (allocationIds.isEmpty || allocationIds.toSet().length != allocationIds.length) {
      return const StoreResult.error('Grupo de viagem inválido.');
    }
    if (!confirmed) return const StoreResult.confirm('Confirmar realocação dos passageiros selecionados?');
    return _mutate('relocate_travel_group', {
      'p_allocation_ids': allocationIds,
      'p_target_vehicle_id': targetVehicleId, 'p_stop_id': targetStopId,
    }, count: allocationIds.length);
  }

  @override
  Future<StoreResult> markDesisted({
    required String allocationId,
    PassengerDraft? substitute,
    String? substituteStopId,
    bool confirmRelocate = false,
    bool confirmGroup = false,
  }) async {
    if (confirmGroup) return const StoreResult.error('Informe todos os membros do grupo.');
    if (substitute != null) {
      final id = substitute.id?.trim();
      if (id == null || id.isEmpty) {
        return _mutate('substitute_new_passenger', {
          'p_allocation_id': allocationId,
          'p_name': substitute.name.trim(),
          'p_category': switch (substitute.category) {
            PassengerCategory.adult => 'ADULT',
            PassengerCategory.student => 'STUDENT',
            PassengerCategory.minor => 'MINOR',
            PassengerCategory.colo => 'COLO',
          },
          'p_document_type': DocumentTypeCodec.normalize(substitute.documentType),
          'p_document_number': substitute.documentNumber?.trim(),
          'p_birth_date': substitute.birthDate?.toIso8601String().split('T').first,
          'p_responsible_passenger_id': substitute.responsiblePassengerId,
          'p_stop_id': substituteStopId,
        }, idKey: 'replaced_allocation_id', expectedId: allocationId);
      }
      return _mutate('substitute_allocated_passenger', {
        'p_allocation_id': allocationId, 'p_substitute_passenger_id': id,
        'p_stop_id': substituteStopId,
      }, idKey: 'replaced_allocation_id', expectedId: allocationId);
    }
    return _mutate('mark_passenger_desisted', {
      'p_allocation_id': allocationId, 'p_reason': 'Desistência',
    });
  }

  @override
  Future<StoreResult> substituteWithRelocation({
    required String allocationId,
    required String substitutePassengerId,
    required List<String> substituteAllocationIds,
    String? stopId,
    bool confirmed = false,
  }) async {
    if (substituteAllocationIds.isEmpty ||
        substituteAllocationIds.toSet().length != substituteAllocationIds.length) {
      return const StoreResult.error('Grupo de viagem inválido.');
    }
    if (!confirmed) return const StoreResult.confirm('Confirmar transferência do grupo substituto?');
    return _mutate('substitute_with_relocation', {
      'p_allocation_id': allocationId,
      'p_substitute_passenger_id': substitutePassengerId,
      'p_substitute_allocation_ids': substituteAllocationIds,
      'p_stop_id': stopId,
    }, idKey: 'replaced_allocation_id', expectedId: allocationId, count: substituteAllocationIds.length);
  }

  @override
  Future<StoreResult> markDesistedGroup({
    required List<String> allocationIds,
    bool confirmed = false,
  }) async {
    if (allocationIds.isEmpty || allocationIds.toSet().length != allocationIds.length) {
      return const StoreResult.error('Grupo de viagem inválido.');
    }
    if (!confirmed) return const StoreResult.confirm('Confirmar desistência coletiva do grupo?');
    return _mutate('mark_travel_group_desisted', {
      'p_allocation_ids': allocationIds, 'p_reason': 'Desistência coletiva',
    }, count: allocationIds.length);
  }

  @override
  Future<StoreResult> updateAllocationStop({
    required String allocationId,
    required String? stopId,
  }) => _mutate('update_allocation_stop', {
    'p_allocation_id': allocationId, 'p_stop_id': stopId,
  }, idKey: 'allocation_id', expectedId: allocationId);

  @override
  Stream<List<Allocation>> watchForEvent(String eventId) => SupabaseRealtimeHub(_client).watchSnapshots(OperationalRealtimeDependencies.allocations, () => listForEvent(eventId, activeOnly: false), eventId: eventId);
}
