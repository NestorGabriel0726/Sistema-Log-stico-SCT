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

  test('R612 local two-day family preserves finance and occupancy after hydrate',
      () async {
    final store = LocalAppStore(applyOperationalSeed: false);
    store.signIn(name: 'Synthetic operator', role: UserRole.coordinator);
    const fare = 12345;
    final event = store.createEvent(
      theme: 'R612 synthetic rehearsal',
      kind: EventKind.regionalConvention,
      start: DateTime(2027, 7, 10),
      end: DateTime(2027, 7, 11),
      dailyFareCents: fare,
      minimumPayingAge: 6,
    );
    expect(event.ok, isTrue, reason: event.message);
    final eventId = event.message;
    final days = store.daysForEvent(eventId);
    expect(days, hasLength(2));
    final first = days.first.id;
    final second = days.last.id;
    final both = [first, second];

    final vehicle = store.addVehicle(
      eventId: eventId, name: 'Synthetic bus', type: VehicleType.bus,
      physicalCapacity: 3, localCapacity: 3,
    );
    expect(vehicle.ok, isTrue, reason: vehicle.message);
    final vehicleId = store.vehiclesForEvent(eventId).single.id;
    final created = store.createPassage(
      eventId: eventId, buyerName: 'Synthetic family',
      paidCents: 74070, method: PaymentMethod.pix,
      registrationDate: CivilDate.parse('2027-07-01'),
      paymentDate: CivilDate.parse('2027-07-01'),
      passengers: [
        PassengerDraft(id: 'guardian', name: 'Guardian',
          category: PassengerCategory.adult, dayIds: both),
        PassengerDraft(name: 'Minor', category: PassengerCategory.minor,
          responsibleName: 'Guardian', dayIds: [first]),
        PassengerDraft(name: 'Student', category: PassengerCategory.student,
          responsibleName: 'Guardian', dayIds: [second]),
        PassengerDraft(name: 'Exempt Colo', category: PassengerCategory.colo,
          birthDate: DateTime(2021, 7, 11), documentType: 'CPF',
          documentNumber: 'R612-EXEMPT', responsiblePassengerId: 'guardian',
          dayIds: both),
        PassengerDraft(name: 'Paying Colo', category: PassengerCategory.colo,
          birthDate: DateTime(2021, 7, 10), documentType: 'CPF',
          documentNumber: 'R612-PAYING', responsiblePassengerId: 'guardian',
          dayIds: both),
      ],
      paymentAllocations: [
        for (final day in both)
          PaymentAllocationSpec(passengerDraftIndex: 0, dayId: day,
            amountCents: fare),
        PaymentAllocationSpec(passengerDraftIndex: 1, dayId: first,
          amountCents: fare),
        PaymentAllocationSpec(passengerDraftIndex: 2, dayId: second,
          amountCents: fare),
        for (final day in both)
          PaymentAllocationSpec(passengerDraftIndex: 4, dayId: day,
            amountCents: fare),
      ],
    );
    expect(created.ok, isTrue, reason: created.message);
    final passage = store.passagesForEvent(eventId).single;
    final ids = passage.passengerIds;
    expect(ids, hasLength(5));
    for (final day in both) {
      for (final id in [ids[0], day == first ? ids[1] : ids[2], ids[4], ids[3]]) {
        final allocated = store.allocate(
          passengerId: id, vehicleId: vehicleId, dayId: day,
        );
        expect(allocated.ok, isTrue, reason: allocated.message);
      }
    }

    void verify(LocalAppStore current) {
      final persisted = current.passageById(passage.id)!;
      expect(persisted.passengerIds, ids);
      expect(current.passengersForEvent(eventId), hasLength(5));
      expect(current.expectedCentsForPassage(persisted), 74070);
      expect(persisted.paidCents, 74070);
      expect(current.financialStatus(persisted), FinancialStatus.paid);
      final payment = persisted.paymentRecords.single;
      expect(payment.allocatedCents, 74070);
      expect(payment.unallocatedCents, 0);
      expect(payment.allocations, hasLength(6));
      expect(payment.paymentDate!.value, '2027-07-01');
      expect(current.passengerById(ids[3])!.responsiblePassengerId, ids[0]);
      expect(current.passengerById(ids[4])!.responsiblePassengerId, ids[0]);
      final finance = current.financeSummary(eventId);
      expect([finance.expectedCents, finance.paidCents, finance.pendingCents],
          [74070, 74070, 0]);
      expect(current.vehicleDayStats(eventId), hasLength(2));
      for (final day in both) {
        final stat = current.vehicleDayStats(eventId).singleWhere(
          (value) => value.dayId == day && value.vehicleId == vehicleId,
        );
        expect([stat.occupied, stat.peopleTransported, stat.coloCount],
            [3, 4, 2]);
        final rows = current.allocationsForVehicleDay(vehicleId, day);
        expect(rows.map((a) => a.passengerId).toSet(),
            {ids[0], day == first ? ids[1] : ids[2], ids[3], ids[4]});
        final metrics = CheckInListMetrics.fromDisplayList(
          displayList: rows, store: current,
        );
        expect([metrics.occupiedSeats, metrics.peopleTransported,
          metrics.coloCount], [3, 4, 2]);
        final manifest = PassengerListExportBuilder.prepare(
          store: current, vehicleId: vehicleId, dayId: day,
          sortMode: PassengerListSortMode.alphabetical,
        );
        expect(manifest.data.header.passengerCount, 3);
        expect(manifest.data.header.coloCount, 2);
        expect(manifest.data.header.seatedColoCount, 1);
        expect(manifest.data.passengers, hasLength(4));
      }
    }

    verify(store);
    await store.flushPersist();
    expect(store.lastPersistError, isNull);
    final reloaded = LocalAppStore(applyOperationalSeed: false);
    await reloaded.hydrate();
    expect(reloaded.loadErrors, isEmpty);
    verify(reloaded);
  });
}
