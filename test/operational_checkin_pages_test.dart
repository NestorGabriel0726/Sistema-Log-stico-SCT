import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/repositories/operational_checkin_pages.dart';

String uid(int n) => 'e4910000-0000-4000-8000-${n.toString().padLeft(12,'0')}';
const event='e4900000-0000-4000-8000-000000000001';
Map<String,dynamic> row(int n) => {
  'id':uid(n),'event_id':event,'passenger_allocation_id':uid(10000+(n+1)~/2),
  'trip_direction':n.isOdd?'OUTBOUND':'RETURN',
  'outcome':n.isOdd?'ATTENDED':'ABSENT','checked_in_at':'2026-12-10T00:00:00Z',
};
void main() {
  test('R4.3D collects 2410 persisted outbound and return outcomes beyond cap',() async {
    final rows=List.generate(2410,(i)=>row(i+1));
    final actual=await readOperationalCheckInPages(
      eventId:event,checkScope:(){},
      readPage:(cursor,limit) async=>rows.where((r)=>cursor==null ||
          (r['id'] as String).compareTo(cursor)>0).take(137).toList(),
    );
    expect(actual,rows);
    expect(actual.where((r)=>r['outcome']=='ABSENT'),hasLength(1205));
    expect(actual.where((r)=>r['trip_direction']=='OUTBOUND'),hasLength(1205));
  });
  test('R4.3D rejects wrong event invalid direction outcome time and allocation',() async {
    for(final invalid in [
      row(1)..['event_id']=uid(99),
      row(1)..['trip_direction']='UNKNOWN',
      row(1)..['outcome']='UNKNOWN',
      row(1)..['checked_in_at']='invalid',
      row(1)..['passenger_allocation_id']='',
    ]) {
      await expectLater(readOperationalCheckInPages(
        eventId:event,checkScope:(){},
        readPage:(cursor,limit) async=>[invalid],
      ),throwsFormatException);
    }
  });
  test('R4.3D rejects duplicate allocation segment across pages',() async {
    await expectLater(readOperationalCheckInPages(
      eventId:event,checkScope:(){},
      readPage:(cursor,limit) async=>cursor==null?[row(1)]:[row(1)..['id']=uid(2)],
    ),throwsFormatException);
  });
  test('R4.3D rejects retired scope and repeated UUID before publishing',() async {
    for(final revoke in [true,false]) {
      var current=true;
      await expectLater(readOperationalCheckInPages(
        eventId:event,
        checkScope:(){if(!current) throw StateError('retired');},
        readPage:(cursor,limit) async {
          if(cursor!=null && revoke) current=false;
          return [row(1)];
        },
      ),revoke?throwsStateError:throwsFormatException);
    }
  });
}
