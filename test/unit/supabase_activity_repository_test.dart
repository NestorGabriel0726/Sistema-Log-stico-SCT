import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/repositories/supabase_activity_repository.dart';
void main(){
  test('remote audit mapper exposes only known display labels',(){
    final row=<String,dynamic>{'id':'a','event_id':'e','action':'RECORD_PAYMENT',
      'actor_name':'Coordenação','created_at':'2026-12-04T12:00:00Z','after_data':{'amount_cents':100}};
    expect(activityFromRemoteRow(row,'e').message,'Recebimento registrado');
    expect(activityFromRemoteRow({...row,'action':'sensitive payload'},'e').message,'Operação registrada');
    expect(()=>activityFromRemoteRow(row,'another'),throwsFormatException);
    expect(()=>activityFromRemoteRow({...row,'created_at':'invalid'},'e'),throwsFormatException);
  });
}
