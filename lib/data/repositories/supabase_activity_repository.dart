import 'package:supabase_flutter/supabase_flutter.dart';
import '../../domain/models.dart';
import 'supabase_realtime.dart';
import '../operational_read_context.dart';
import 'operational_chronological_pages.dart';

/// Never expose before_data, after_data, metadata, or raw identity documents.
ActivityEntry activityFromRemoteRow(Map<String,dynamic> row,String eventId) {
  final id=row['id'], action=row['action'], actor=row['actor_name'];
  final at=DateTime.tryParse(row['created_at']?.toString()??'');
  if(id is! String || id.isEmpty || row['event_id']!=eventId ||
      action is! String || actor is! String || at==null){
    throw const FormatException('Registro de histórico inválido.');
  }
  final message=switch(action){
    'CREATE_PASSAGE' || 'CREATE_PASSAGE_GROUP' => 'Passagem cadastrada',
    'UPDATE_PASSAGE' || 'UPDATE_PASSAGE_GROUP' => 'Passagem atualizada',
    'DELETE_PASSAGE' => 'Passagem removida',
    'RECORD_PAYMENT' => 'Recebimento registrado',
    'RECONCILE_PAYMENT_ALLOCATIONS' => 'Destinação do pagamento revisada',
    'VOID_PAYMENT' => 'Pagamento estornado',
    'ALLOCATE_PASSENGER' => 'Passageiro alocado',
    'RELOCATE_PASSENGER' || 'RELOCATE_TRAVEL_GROUP' => 'Realocação registrada',
    'MARK_PASSENGER_DESISTED' || 'MARK_TRAVEL_GROUP_DESISTED' => 'Desistência registrada',
    'SUBSTITUTE_PASSENGER' => 'Substituição registrada',
    'SET_VEHICLE_DAY_DEPARTURE' => 'Horário de saída alterado',
    'UPDATE_ALLOCATION_STOP' => 'Ponto de embarque alterado',
    'SET_CHECKIN_OUTCOME' || 'PERFORM_CHECKIN' => 'Check-in atualizado',
    'REVERT_CHECKIN' => 'Check-in revertido',
    'UPDATE_CHECKIN_SETTINGS' => 'Configurações de check-in atualizadas',
    'CREATE_VEHICLE' => 'Veículo cadastrado',
    'UPDATE_VEHICLE' => 'Veículo atualizado',
    'ARCHIVE_EVENT' => 'Evento arquivado',
    _ => 'Operação registrada',
  };
  return ActivityEntry(id:id,eventId:eventId,message:message,at:at.toLocal(),actorName:actor);
}
class SupabaseActivityRepository {
  SupabaseActivityRepository(this._client, {this.readScope});
  final SupabaseClient _client;
  final OperationalReadScope? Function()? readScope;

  Future<List<ActivityEntry>> list(String eventId,int count) async {
    final scope = readScope?.call();
    if (readScope != null && (scope == null || !identical(scope.client, _client))) {
      throw StateError('Contexto operacional indisponível.');
    }
    final stamp = SupabaseRealtimeHub.sessionStamp(_client.auth.currentSession);
    void check() {
      scope?.check();
      if (SupabaseRealtimeHub.sessionStamp(_client.auth.currentSession) != stamp) {
        throw StateError('Sessão remota alterada.');
      }
    }
    Future<void> requireAudit() async {
      check();
      if (scope != null) await scope.requireEvent(eventId);
      final coordinator = await _client.rpc('is_event_coordinator',
          params: {'p_event_id': eventId});
      check();
      if (coordinator == true) return;
      final allowed = await _client.rpc('has_event_permission',
          params: {'p_event_id': eventId, 'p_permission': 'view_audit_log'});
      check();
      if (allowed != true) throw StateError('Leitura do histórico não autorizada.');
    }
    await requireAudit();
    final rows = await readOperationalChronologicalPages(
      ascending: false, maxRows: count, checkScope: check,
      accepts: (row) => row['event_id'] == eventId,
      readPage: (timestamp, id, limit) async {
        final query = _client.from('event_activity_history')
            .select('id,event_id,action,created_at,actor_name').eq('event_id', eventId);
        if (timestamp != null) {
          final tied = await _client.from('event_activity_history')
              .select('id,event_id,action,created_at,actor_name').eq('event_id', eventId)
              .eq('created_at', timestamp).lt('id', id!)
              .order('id', ascending: false).limit(limit);
          check();
          if (tied.isNotEmpty) return tied;
          return await query.lt('created_at', timestamp)
              .order('created_at', ascending: false).order('id', ascending: false).limit(limit);
        }
        return await query.order('created_at', ascending: false)
            .order('id', ascending: false).limit(limit);
      },
    );
    await requireAudit();
    check();
    return rows.map((row)=>activityFromRemoteRow(row,eventId)).toList(growable:false);
  }
  Stream<List<ActivityEntry>> watch(String eventId,int count) =>
    SupabaseRealtimeHub(_client).watchSnapshots([],()=>list(eventId,count));
}
