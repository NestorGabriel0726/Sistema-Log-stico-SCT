import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/models.dart';
import '../../domain/repositories/allocations_repository.dart';
import 'supabase_error_mapper.dart';
import 'supabase_mappers.dart';
import 'supabase_realtime.dart';

class SupabaseAllocationsRepository implements AllocationsRepository {
  SupabaseAllocationsRepository(this._client);

  final SupabaseClient _client;

  static const _historyRelations =
      ', relocation_target:passenger_allocations!passenger_allocations_relocated_to_allocation_id_fkey(vehicle_id)'
      ', replacement_source:passenger_allocations!passenger_allocations_replacement_from_allocation_id_fkey(passenger_days(event_passenger_id))';

  static List<Allocation> _readRows(dynamic rows) {
    if (rows is! List) throw const FormatException('Lista remota inválida.');
    return rows.map((row) {
      if (row is! Map<String, dynamic> ||
          row['id'] is! String || row['vehicle_id'] is! String ||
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
      if (rpc == 'substitute_allocated_passenger' &&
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
  }) async {
    var query = _client
        .from('passenger_allocations')
        .select(
          '*, passenger_days!inner(event_day_id, event_passenger_id, event_passengers!inner(event_id))'
          '$_historyRelations',
        )
        .eq('passenger_days.event_passengers.event_id', eventId);
    if (activeOnly) {
      query = query.eq('status', 'ACTIVE');
    }
    final rows = await query;
    return _readRows(rows);
  }

  @override
  Future<List<Allocation>> listForVehicleDay(
    String vehicleId,
    String dayId,
  ) async {
    final rows = await _client
        .from('passenger_allocations')
        .select('*, passenger_days!inner(event_day_id, event_passenger_id)$_historyRelations')
        .eq('vehicle_id', vehicleId)
        .eq('passenger_days.event_day_id', dayId)
        .order('position');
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
        return const StoreResult.error(
          'Cadastre e quite o substituto antes de selecioná-lo no modo remoto.');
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
  Stream<List<Allocation>> watchForEvent(String eventId) async* {
    yield await listForEvent(eventId, activeOnly: false);
    final hub = SupabaseRealtimeHub(_client);
    await for (final _ in hub.watchTables(['passenger_allocations'])) {
      yield await listForEvent(eventId, activeOnly: false);
    }
  }
}
