import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/check_in_metrics.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_builder.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  ({LocalAppStore store, String eventId, String dayId, String vehicleId,
    String guardian, String below, String equal}) fixture(int capacity) {
    final store = LocalAppStore(applyOperationalSeed: false);
    store.signIn(name: 'R53', role: UserRole.coordinator);
    final event = store.createEvent(theme: 'R53', kind: EventKind.circuitAssembly,
      start: DateTime(2027,7,10), end: DateTime(2027,7,10),
      dailyFareCents: 0, minimumPayingAge: 6);
    expect(event.ok, isTrue, reason: event.message);
    final eventId = event.message;
    final dayId = store.daysForEvent(eventId).single.id;
    final v = store.addVehicle(eventId: eventId, name: 'Bus', type: VehicleType.bus,
      physicalCapacity: capacity, localCapacity: capacity);
    expect(v.ok, isTrue, reason: v.message);
    final vehicleId = store.vehiclesForEvent(eventId).single.id;
    final passage = store.createPassage(eventId: eventId, buyerName: 'Family',
      paidCents: 0, method: PaymentMethod.pix, passengers: [
        PassengerDraft(id: 'guardian', name: 'Guardian', category: PassengerCategory.adult, dayIds: [dayId]),
        PassengerDraft(name: 'Below', category: PassengerCategory.colo, birthDate: DateTime(2021,7,11),
          documentType: 'CPF', documentNumber: 'R53-B', responsiblePassengerId: 'guardian', dayIds: [dayId]),
        PassengerDraft(name: 'Equal', category: PassengerCategory.colo, birthDate: DateTime(2021,7,10),
          documentType: 'CPF', documentNumber: 'R53-E', responsiblePassengerId: 'guardian', dayIds: [dayId]),
      ]);
    expect(passage.ok, isTrue, reason: passage.message);
    String id(String name) => store.passengersForEvent(eventId).singleWhere((p)=>p.name==name).id;
    return (store:store,eventId:eventId,dayId:dayId,vehicleId:vehicleId,
      guardian:id('Guardian'),below:id('Below'),equal:id('Equal'));
  }

  test('R53 local full vehicle allows exempt Colo but rejects paid Colo at zero fare', () {
    final s = fixture(1);
    StoreResult alloc(String id) => s.store.allocate(passengerId:id, vehicleId:s.vehicleId, dayId:s.dayId);
    expect(alloc(s.guardian).ok, isTrue);
    expect(alloc(s.below).ok, isTrue);
    expect(alloc(s.equal).ok, isFalse);
    final stat = s.store.vehicleDayStats(s.eventId).single;
    expect(stat.occupied, 1);
    expect(stat.peopleTransported, 2);
    expect(stat.coloCount, 1);
    final before = s.store.eventById(s.eventId)!;
    final changed = s.store.updateEvent(before.copyWith(minimumPayingAge:5));
    expect(changed.ok, isFalse);
    expect(s.store.eventById(s.eventId)!.minimumPayingAge, 6);
    expect(s.store.vehicleDayStats(s.eventId).single.occupied, 1);
  });

  test('R53 local stats, check-in and manifest agree for paid and exempt Colo', () {
    final s = fixture(2);
    for(final id in [s.guardian,s.below,s.equal]) {
      expect(s.store.allocate(passengerId:id,vehicleId:s.vehicleId,dayId:s.dayId).ok,isTrue);
    }
    final stat = s.store.vehicleDayStats(s.eventId).single;
    expect([stat.occupied,stat.peopleTransported,stat.coloCount],[2,3,2]);
    final metrics = CheckInListMetrics.fromDisplayList(
      displayList:s.store.allocationsForVehicleDay(s.vehicleId,s.dayId),store:s.store);
    expect([metrics.occupiedSeats,metrics.peopleTransported,metrics.coloCount],[2,3,2]);
    final manifest = PassengerListExportBuilder.prepare(store:s.store,
      vehicleId:s.vehicleId,dayId:s.dayId,sortMode:PassengerListSortMode.alphabetical);
    expect(manifest.data.header.passengerCount,2);
    expect(manifest.data.header.coloCount,2);
    expect(manifest.data.header.seatedColoCount,1);
    expect(manifest.data.passengers,hasLength(3));
  });
}
