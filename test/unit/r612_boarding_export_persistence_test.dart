import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_builder.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_projector.dart';
import 'package:transport_logistics/features/event/export/passenger_list_projection_models.dart';
import 'package:transport_logistics/features/event/vehicle_operational_query.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('R612 boarding edits and export projections agree across hydrations',
      () async {
    const fare = 12345;
    final store = LocalAppStore(applyOperationalSeed: false);
    store.signIn(name: 'Synthetic operator', role: UserRole.coordinator);
    final created = store.createEvent(
      theme: 'Synthetic boarding and export',
      kind: EventKind.regionalConvention,
      start: DateTime(2027, 7, 10),
      end: DateTime(2027, 7, 11),
      dailyFareCents: fare,
    );
    expect(created.ok, isTrue, reason: created.message);
    final event = created.message;
    final days = store.daysForEvent(event);
    expect(days, hasLength(2));
    final first = days.first.id;
    final second = days.last.id;
    final added = store.addVehicle(
      eventId: event,
      name: 'Synthetic vehicle',
      type: VehicleType.car,
      physicalCapacity: 2,
      localCapacity: 2,
      stops: const [
        VehicleStop(id: 'stop-b', name: 'Ponto B', sequence: 2),
        VehicleStop(id: 'stop-a', name: 'Ponto A', sequence: 1),
      ],
    );
    expect(added.ok, isTrue, reason: added.message);
    final vehicle = store.vehiclesForEvent(event).single.id;
    final pax = <String, String>{};
    final originalPayments = <String, Map<String, dynamic>>{};
    for (final name in ['Ana Sintetica', 'Zelia Sintetica']) {
      final registered = store.createPassage(
        eventId: event,
        buyerName: name,
        paidCents: fare * 2,
        method: PaymentMethod.pix,
        registrationDate: CivilDate.parse('2027-07-01'),
        paymentDate: CivilDate.parse('2027-07-01'),
        passengers: [
          PassengerDraft(
            name: name,
            dayIds: [first, second],
          ),
        ],
        paymentAllocations: [
          for (final day in [first, second])
            PaymentAllocationSpec(
              passengerDraftIndex: 0, dayId: day, amountCents: fare,
            ),
        ],
      );
      expect(registered.ok, isTrue, reason: registered.message);
      final passage = store.passagesForEvent(event)
          .singleWhere((p) => p.buyerName == name);
      pax[name] = passage.passengerIds.single;
      originalPayments[passage.id] = passage.paymentRecords.single.toJson();
    }
    final ana = pax['Ana Sintetica']!;
    final zelia = pax['Zelia Sintetica']!;
    for (final day in [first, second]) {
      for (final id in [ana, zelia]) {
        final atA = day == first ? id == zelia : id == ana;
        final allocated = store.allocate(
          passengerId: id,
          vehicleId: vehicle,
          dayId: day,
          stopId: atA ? 'stop-a' : 'stop-b',
        );
        expect(allocated.ok, isTrue, reason: allocated.message);
      }
      final scheduled = store.setVehicleDayDeparture(
        vehicleId: vehicle,
        dayId: day,
        departureMinutes: day == first ? 360 : 405,
      );
      expect(scheduled.ok, isTrue, reason: scheduled.message);
    }

    Map<String, Map<String, dynamic>> allocations(LocalAppStore current) => {
      for (final day in [first, second])
        for (final row in current.allocationsForVehicleDay(vehicle, day))
          row.id: row.toJson(),
    };

    final initialRows = allocations(store);
    expect(initialRows, hasLength(4));
    final editedId = store.allocationsForVehicleDay(vehicle, first)
        .singleWhere((a) => a.passengerId == ana).id;

    Future<LocalAppStore> reopen(LocalAppStore current) async {
      await current.flushPersist();
      expect(current.lastPersistError, isNull);
      final restored = LocalAppStore(applyOperationalSeed: false);
      await restored.hydrate();
      expect(restored.loadErrors, isEmpty);
      restored.signIn(name: 'Synthetic operator', role: UserRole.coordinator);
      return restored;
    }

    void verify(LocalAppStore current, {required bool edited}) {
      final expectedRows = {
        for (final entry in initialRows.entries)
          entry.key: {
            ...entry.value,
            if (edited && entry.key == editedId) 'stopId': 'stop-a',
          },
      };
      expect(allocations(current), expectedRows);
      expect(current.schedulesForVehicle(vehicle), hasLength(edited ? 1 : 2));
      for (final day in [first, second]) {
        final rows = current.allocationsForVehicleDay(vehicle, day);
        final expectedIds = day == first && !edited
            ? [zelia, ana]
            : [ana, zelia];
        final expectedStops = day == first && edited
            ? ['Ponto A', 'Ponto A']
            : ['Ponto A', 'Ponto B'];
        final minutes = day == first ? (edited ? null : 360) : 405;
        final label = day == first ? (edited ? null : '06:00') : '06:45';
        final prepared = PassengerListExportBuilder.prepare(
          store: current,
          vehicleId: vehicle,
          dayId: day,
          sortMode: PassengerListSortMode.byStop,
        );
        expect(prepared.issues, isEmpty);
        expect(prepared.activeAllocationCount, 2);
        expect(prepared.data.passengers.map((p) => p.passengerId).toList(),
            expectedIds);
        expect(prepared.data.passengers.map((p) => p.stopName).toList(),
            expectedStops);
        expect(prepared.data.passengers.map((p) => p.sequenceNumber).toList(),
            [1, 2]);
        final expectedNames = expectedIds
            .map((id) => current.passengerById(id)!.name).toList();
        final full = PassengerListExportProjector.projectFull(prepared);
        final simple = PassengerListExportProjector.projectSimple(prepared);
        expect(full, isA<FullPassengerListProjectionSuccess>());
        expect(simple, isA<SimplePassengerListProjectionSuccess>());
        final fullData = (full as FullPassengerListProjectionSuccess).data;
        final simpleData = (simple as SimplePassengerListProjectionSuccess).data;
        for (final header in [
          prepared.data.header, fullData.header, simpleData.header,
        ]) {
          expect(header.stopNames, ['Ponto A', 'Ponto B']);
          expect(header.departureMinutes, minutes);
          expect(header.departureLabel, label);
          expect(header.passengerCount, 2);
        }
        expect(fullData.rows.map((r) => r.fullName).toList(), expectedNames);
        expect(simpleData.rows.map((r) => r.fullName).toList(), expectedNames);
        expect(fullData.rows.map((r) => r.stopName).toList(), expectedStops);
        expect(simpleData.rows.map((r) => r.stopName).toList(), expectedStops);
        final occupancy = VehicleOperationalQuery(rows).contextualOccupancy(
          vehicle, day, current.passengerById,
          event: current.eventById(event),
        );
        expect([occupancy.occupiedSeats, occupancy.peopleTransported], [2, 2]);
        expect(current.vehicleDayStats(event)
            .singleWhere((s) => s.dayId == day && s.vehicleId == vehicle)
            .occupied, 2);
      }
      expect(allocations(current), expectedRows);
      final payments = {
        for (final p in current.passagesForEvent(event))
          p.id: p.paymentRecords.single.toJson(),
      };
      expect(payments, originalPayments);
      final summary = current.financeSummary(event);
      expect([summary.expectedCents, summary.paidCents, summary.pendingCents],
          [49380, 49380, 0]);
    }

    verify(store, edited: false);
    final restored = await reopen(store);
    verify(restored, edited: false);
    final updated = restored.updateAllocationStop(
      allocationId: editedId, stopId: 'stop-a',
    );
    expect(updated.ok, isTrue, reason: updated.message);
    final cleared = restored.clearVehicleDayDeparture(
      vehicleId: vehicle, dayId: first,
    );
    expect(cleared.ok, isTrue, reason: cleared.message);
    verify(restored, edited: true);
    verify(await reopen(restored), edited: true);
  });
}
