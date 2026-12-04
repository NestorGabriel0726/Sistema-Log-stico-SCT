import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/overview_snapshot.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('remote projection reproduces local Dashboard totals and capacities', () {
    final store=LocalAppStore();
    addTearDown(store.dispose);
    store.signIn(name:'Coordinator',role:UserRole.coordinator);
    final id=SeedData.eventId;
    final event=store.eventById(id)!;
    final days=store.daysForEvent(id);
    final pax=store.passengersForEvent(id);
    final vehicles=store.vehiclesForEvent(id);
    final allocations=store.allocationsForEvent(id,activeOnly:false);
    final passages=store.passagesForEvent(id);
    final snapshot=OverviewSnapshot.fromData(event:event,days:days,passengers:pax,
      vehicles:vehicles,allocations:allocations,passages:passages);
    final finance=store.financeSummary(id);
    final methods=store.financeSummaryByMethod(id);
    expect(snapshot.finance.expectedCents,finance.expectedCents);
    expect(snapshot.finance.paidCents,finance.paidCents);
    expect(snapshot.finance.pendingCents,finance.pendingCents);
    expect(snapshot.byMethod.pixCents,methods.pixCents);
    expect(snapshot.byMethod.cashCents,methods.cashCents);
    expect(snapshot.byMethod.unknownCents,methods.unknownCents);
    expect(snapshot.perDay.map((d)=>d.passengers),store.passengersPerDay(id).map((d)=>d.passengers));
    final localStats=store.vehicleDayStats(id);
    expect(snapshot.stats.map((s)=>(s.vehicleId,s.dayId,s.occupied,s.peopleTransported,s.coloCount)),
      localStats.map((s)=>(s.vehicleId,s.dayId,s.occupied,s.peopleTransported,s.coloCount)));
    final restricted=OverviewSnapshot.fromData(event:event,days:days,passengers:pax,
      vehicles:vehicles,allocations:allocations,passages:null);
    expect(restricted.finance.paidCents,0);
    expect(restricted.byMethod.totalCents,0);
    expect(restricted.perDay.map((d)=>d.passengers),snapshot.perDay.map((d)=>d.passengers));
    expect(() => OverviewSnapshot.fromData(event:event,days:days,passengers:pax,
      vehicles:vehicles,allocations:allocations,passages:[]),throwsFormatException);
  });
}
