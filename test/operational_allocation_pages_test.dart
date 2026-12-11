import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/repositories/operational_allocation_pages.dart';

String uid(int n) => 'e4810000-0000-4000-8000-${n.toString().padLeft(12,'0')}';
const event = 'e4800000-0000-4000-8000-000000000001';
const vehicle = 'e4800000-0000-4000-8000-000000000002';
const day = 'e4800000-0000-4000-8000-000000000003';
Map<String,dynamic> row(int n,{String status='ACTIVE'}) => {
  'id':uid(n),'event_id':event,'vehicle_id':vehicle,'event_day_id':day,
  'event_passenger_id':uid(n+10000),'position':1206-n,'status':status,
};
List<Map<String,dynamic>> page(List<Map<String,dynamic>> rows,String? cursor) =>
    rows.where((r)=>cursor==null || (r['id'] as String).compareTo(cursor)>0).take(137).toList();

void main() {
  test('R4.3C collects 1205 active allocations and all history above API cap',() async {
    final rows=List.generate(1205,(i)=>row(i+1))..addAll([
      row(1206,status:'RELOCATED')..['position']=1..['target_vehicle_id']=uid(1300),
      row(1207,status:'DESISTED')..['position']=1..['replacement_passenger_id']=uid(1301),
      row(1208,status:'CANCELLED')..['position']=1..['replaced_passenger_id']=uid(1302),
    ]);
    for(final activeOnly in [true,false]) {
      final expected=rows.where((r)=>!activeOnly || r['status']=='ACTIVE').toList();
      final result=await readOperationalAllocationHistory(
        eventId:event,activeOnly:activeOnly,checkScope:(){},
        readPage:(cursor,limit) async {
          expect(limit, 1000);
          return page(expected,cursor);
        },
      );
      expect(result,expected);
      expect(result.length,activeOnly?1205:1208);
    }
  });

  test('R4.3C vehicle day sorts position and deterministic ID ties without dropping history',() async {
    final rows=[row(1)..['position']=3,row(2,status:'DESISTED')..['position']=1,
      row(3)..['position']=1,row(4,status:'RELOCATED')..['position']=2];
    final result=await readOperationalAllocationHistory(
      eventId:event,vehicleId:vehicle,dayId:day,activeOnly:false,checkScope:(){},
      readPage:(cursor,limit) async=>page(rows,cursor),
    );
    expect(result.map((r)=>r['id']),[uid(2),uid(3),uid(4),uid(1)]);
  });

  test('R4.3C denies foreign event vehicle day and invalid history state',() async {
    final invalid=[
      row(1)..['event_id']=uid(90),
      row(1)..['vehicle_id']=uid(90),
      row(1)..['event_day_id']=uid(90),
      row(1)..['status']='UNKNOWN',
      row(1)..['position']=0,
      row(1)..['event_passenger_id']='',
      row(1,status:'CANCELLED'),
    ];
    for(final value in invalid) {
      await expectLater(readOperationalAllocationHistory(
        eventId:event,vehicleId:vehicle,dayId:day,activeOnly:true,checkScope:(){},
        readPage:(cursor,limit) async=>cursor==null?[value]:[],
      ),throwsFormatException);
    }
  });

  test('R4.3C rejects retired scope and repeated cursor without returning partial history',() async {
    for(final revoke in [true,false]) {
      var current=true;
      await expectLater(readOperationalAllocationHistory(
        eventId:event,activeOnly:false,
        checkScope:(){if(!current) throw StateError('retired');},
        readPage:(cursor,limit) async {
          if(cursor!=null && revoke) current=false;
          return [row(1)];
        },
      ),revoke?throwsStateError:throwsFormatException);
    }
  });
}
