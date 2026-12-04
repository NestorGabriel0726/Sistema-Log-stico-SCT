import 'package:supabase_flutter/supabase_flutter.dart';
import '../../domain/models.dart';
import 'supabase_realtime.dart';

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
  SupabaseActivityRepository(this._client);
  final SupabaseClient _client;
  Future<List<ActivityEntry>> list(String eventId,int count) async {
    final rows=await _client.from('event_activity_history').select()
      .eq('event_id',eventId).order('created_at',ascending:false)
      .order('id',ascending:false).limit(count);
    return rows.map((row)=>activityFromRemoteRow(row,eventId)).toList(growable:false);
  }
  Stream<List<ActivityEntry>> watch(String eventId,int count) =>
    SupabaseRealtimeHub(_client).watchSnapshots([],()=>list(eventId,count));
}
