import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/tabs/check_in_tab.dart';
import 'package:transport_logistics/features/event/tabs/passengers_tab.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<
    ({LocalAppStore store, String eventId, String dayId, String vehicleId})
  >
  seedWithColo() async {
    final store = LocalAppStore();
    store.signIn(name: 'Coord E4 UI', role: UserRole.coordinator);
    final created = store.createEvent(
      theme: 'E4 UI',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 12, 12),
      end: DateTime(2026, 12, 12),
      dailyFareCents: 3150,
    );
    expect(created.ok, isTrue);
    final eventId = created.message;
    final dayId = store.daysForEvent(eventId).single.id;
    expect(
      store
          .addVehicle(
            eventId: eventId,
            name: 'Van UI',
            type: VehicleType.car,
            physicalCapacity: 4,
            localCapacity: 4,
          )
          .ok,
      isTrue,
    );
    final vehicleId = store.vehiclesForEvent(eventId).single.id;
    final passage = store.createPassage(
      eventId: eventId,
      buyerName: 'Família',
      paidCents: 3150,
      method: PaymentMethod.pix,
      confirmBypass: true,
      registrationDate: CivilDate.parse('2026-11-20'),
      paymentDate: CivilDate.parse('2026-11-20'),
      payerNameSnapshot: 'Família',
      paymentAllocations: [
        PaymentAllocationSpec(
          passengerDraftIndex: 0,
          dayId: dayId,
          amountCents: 3150,
        ),
      ],
      passengers: [
        PassengerDraft(
          name: 'João',
          category: PassengerCategory.adult,
          dayIds: [dayId],
        ),
      ],
    );
    expect(passage.ok, isTrue, reason: passage.message);
    final adult = store
        .passengersForEvent(eventId)
        .firstWhere((p) => p.name == 'João');
    final colo = store.addPassenger(
      passageId: store.passagesForEvent(eventId).single.id,
      newPassenger: PassengerDraft(
        name: 'Ana',
        category: PassengerCategory.colo,
        birthDate: DateTime(2024, 2, 2),
        documentType: 'Certidão',
        documentNumber: 'UI-COLO',
        responsiblePassengerId: adult.id,
        dayIds: [dayId],
      ),
    );
    expect(colo.ok, isTrue, reason: colo.message);
    expect(
      store
          .allocate(passengerId: adult.id, vehicleId: vehicleId, dayId: dayId)
          .ok,
      isTrue,
    );
    expect(
      store
          .allocate(
            passengerId: colo.message,
            vehicleId: vehicleId,
            dayId: dayId,
          )
          .ok,
      isTrue,
    );
    return (store: store, eventId: eventId, dayId: dayId, vehicleId: vehicleId);
  }

  testWidgets('PassengersTab identifica COLO e responsável por ID', (
    tester,
  ) async {
    final seeded = await seedWithColo();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => seeded.store)],
        child: MaterialApp(
          home: Scaffold(body: PassengersTab(eventId: seeded.eventId)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('COLO'), findsWidgets);
    expect(find.textContaining('Responsável: João'), findsOneWidget);
  });

  testWidgets(
    'CheckInTab lista COLO com responsável e métricas de pessoas/vagas',
    (tester) async {
      final seeded = await seedWithColo();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [localStoreProvider.overrideWith((ref) => seeded.store)],
          child: MaterialApp(
            home: Scaffold(body: CheckInTab(eventId: seeded.eventId)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Seleciona dia e veículo.
      await tester.tap(find.byKey(ValueKey('checkin-day-${seeded.dayId}')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('checkin-vehicle-${seeded.vehicleId}')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Ana'), findsWidgets);
      expect(find.textContaining('Responsável: João'), findsOneWidget);
      expect(find.text('COLO'), findsWidgets);
      expect(find.text('Pessoas na lista'), findsOneWidget);
    expect(find.textContaining('COLO 1 · Vagas 1/4 · livres 3'), findsWidgets);
    },
  );
}
