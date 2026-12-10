import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/repositories/operational_vehicle_pages.dart';

String uid(int n) => 'e4710000-0000-4000-8000-${n.toString().padLeft(12,'0')}';
const event = 'e4700000-0000-4000-8000-000000000001';
Map<String,dynamic> root(int n) => {
  'id':uid(n),'event_id':event,'name':'Vehicle ${(1206-n).toString().padLeft(4,'0')}','status':'ACTIVE',
};
List<Map<String,dynamic>> after(List<Map<String,dynamic>> rows,String? cursor) =>
    rows.where((r)=>cursor==null || (r['id'] as String).compareTo(cursor)>0).take(137).toList();

void main() {
  test('R4.3B paginates roots and independently capped children',() async {
    final roots=List.generate(1205,(i)=>root(1205-i));
    final stops=List.generate(1205,(i)=><String,dynamic>{
      'id':uid(i+1),'vehicle_id':uid(1),'name':'Stop','sequence':1205-i,
    });
    final schedules=List.generate(1205,(i)=><String,dynamic>{
      'vehicle_id':uid(1),'event_day_id':uid(i+1),'departure_minutes':360,
    })..add({'vehicle_id':uid(2),'event_day_id':uid(1),'departure_minutes':420});
    final graph=await readOperationalVehicleGraph(
      eventId:event,activeOnly:true,checkScope:(){},
      readRoots:(name,cursor,limit) async=>roots.skip(cursor==null?0:roots.indexWhere((r)=>r['id']==cursor)+1).take(137).toList(),
      readStops:(parents,cursor,limit) async {
        expect(parents.length,lessThanOrEqualTo(100));
        return after(stops.where((r)=>parents.contains(r['vehicle_id'])).toList(),cursor);
      },
      readSchedules:(parents,v,d,limit) async=>schedules.where((r) {
        final vehicle=r['vehicle_id'] as String;
        final day=r['event_day_id'] as String;
        return parents.contains(vehicle) && (v==null || vehicle.compareTo(v)>0 ||
            (vehicle==v && day.compareTo(d!)>0));
      }).take(137).toList(),
    );
    expect(graph.length,1205);
    expect(graph.first['id'],uid(1205));
    final first=graph.singleWhere((r)=>r['id']==uid(1));
    expect((first['vehicle_stops'] as List).map((r)=>r['id']),
        List.generate(1205,(i)=>uid(1205-i)));
    expect((first['vehicle_day_schedules'] as List).map((r)=>r['event_day_id']),
        List.generate(1205,(i)=>uid(i+1)));
    expect(graph.singleWhere((r)=>r['id']==uid(2))['vehicle_day_schedules'],hasLength(1));
  });

  test('R4.3B rejects foreign stop and duplicate schedule cursor',() async {
    for(final foreign in [true,false]) {
      await expectLater(readOperationalVehicleGraph(
        eventId:event,activeOnly:true,checkScope:(){},
        readRoots:(name,cursor,limit) async=>cursor==null?[root(1)]:[],
        readStops:(parents,cursor,limit) async=>foreign?
            [{'id':uid(1),'vehicle_id':uid(2),'name':'Stop','sequence':1}]:[],
        readSchedules:(parents,v,d,limit) async=>[
          {'vehicle_id':uid(1),'event_day_id':uid(1),'departure_minutes':360},
        ],
      ),throwsFormatException);
    }
  });

  test('R4.3B rejects retired scope during child fetch',() async {
    var current=true;
    await expectLater(readOperationalVehicleGraph(
      eventId:event,activeOnly:true,
      checkScope:(){if(!current) throw StateError('retired');},
      readRoots:(name,cursor,limit) async=>cursor==null?[root(1)]:[],
      readStops:(parents,cursor,limit) async {current=false;return [];},
      readSchedules:(parents,v,d,limit) async=>[],
    ),throwsStateError);
  });

  test('R4.3B retains inactive targeted history but excludes inactive list roots',() async {
    final inactive=root(1)..['status']='INACTIVE';
    for(final activeOnly in [true,false]) {
      final future=readOperationalVehicleGraph(
        eventId:event,activeOnly:activeOnly,checkScope:(){},
        readRoots:(name,cursor,limit) async=>cursor==null?[inactive]:[],
        readStops:(parents,cursor,limit) async=>[],
        readSchedules:(parents,v,d,limit) async=>[],
      );
      if(activeOnly) {
        await expectLater(future,throwsFormatException);
      } else {
        expect((await future).single['id'],uid(1));
      }
    }
  });
  test('R4.3B preserves server collation and same-name ties without local sort',() async {
    // Deliberately model a server ordering that differs from Dart compareTo.
    final serverOrder=[
      root(3)..['name']='Água',
      root(1)..['name']='Ônibus, "A"',
      root(2)..['name']='Ônibus, "A"',
      root(4)..['name']='Zebra',
    ];
    final graph=await readOperationalVehicleGraph(
      eventId:event,activeOnly:true,checkScope:(){},
      readRoots:(name,cursor,limit) async {
        final offset=cursor==null?0:serverOrder.indexWhere((r)=>r['id']==cursor)+1;
        if(offset>0) expect(name,serverOrder[offset-1]['name']);
        return serverOrder.skip(offset).take(1).toList();
      },
      readStops:(parents,cursor,limit) async=>[],
      readSchedules:(parents,v,d,limit) async=>[],
    );
    expect(graph.map((r)=>r['id']),serverOrder.map((r)=>r['id']));
  });

}
