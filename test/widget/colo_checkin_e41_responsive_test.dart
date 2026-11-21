import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/tabs/check_in_tab.dart';
import 'package:transport_logistics/features/event/tabs/passengers_tab.dart';
import 'package:transport_logistics/features/event/tabs/vehicles_tab.dart';
import 'package:transport_logistics/features/event/widgets/vehicle_capacity_section.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  const sizes = <Size>[
    Size(360, 800),
    Size(430, 900),
    Size(768, 1024),
    Size(1440, 900),
  ];

  Future<
    ({LocalAppStore store, String eventId, String dayId, String vehicleId})
  >
  seed() async {
    final store = LocalAppStore();
    store.signIn(name: 'Coord E4.1 UI', role: UserRole.coordinator);
    final created = store.createEvent(
      theme: 'E4.1 UI',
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
            name: 'Van R',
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
      paidCents: 3150 * 2,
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
        PaymentAllocationSpec(
          passengerDraftIndex: 1,
          dayId: dayId,
          amountCents: 3150,
        ),
      ],
      passengers: [
        PassengerDraft(
          name: 'João Responsável',
          category: PassengerCategory.adult,
          dayIds: [dayId],
        ),
        PassengerDraft(
          name: 'Maria Pagante',
          category: PassengerCategory.adult,
          dayIds: [dayId],
        ),
      ],
    );
    expect(passage.ok, isTrue, reason: passage.message);
    final adult = store
        .passengersForEvent(eventId)
        .firstWhere((p) => p.name == 'João Responsável');
    final colo = store.addPassenger(
      passageId: store.passagesForEvent(eventId).single.id,
      newPassenger: PassengerDraft(
        name: 'Ana COLO',
        category: PassengerCategory.colo,
        birthDate: DateTime(2024, 5, 5),
        documentType: 'Certidão',
        documentNumber: 'E41-UI',
        responsiblePassengerId: adult.id,
        dayIds: [dayId],
      ),
    );
    expect(colo.ok, isTrue, reason: colo.message);
    for (final p in store.passengersForEvent(eventId)) {
      expect(
        store
            .allocate(passengerId: p.id, vehicleId: vehicleId, dayId: dayId)
            .ok,
        isTrue,
      );
    }
    return (store: store, eventId: eventId, dayId: dayId, vehicleId: vehicleId);
  }

  Future<void> setSize(WidgetTester tester, Size size) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
  }

  Future<void> expectNoOverflow(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
  }

  testWidgets('PassengersTab responsivo: COLO, responsável e filtros', (
    tester,
  ) async {
    final seeded = await seed();
    for (final size in sizes) {
      await setSize(tester, size);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [localStoreProvider.overrideWith((ref) => seeded.store)],
          child: MediaQuery(
            data: MediaQueryData(size: size),
            child: MaterialApp(
              theme: AppTheme.light,
              home: Scaffold(body: PassengersTab(eventId: seeded.eventId)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('COLO'), findsWidgets);
      expect(
        find.textContaining('Responsável: João Responsável'),
        findsOneWidget,
      );
      expect(find.textContaining('Todos ('), findsOneWidget);
      expect(find.textContaining('COLO ('), findsWidgets);
      expect(find.text('Ana COLO'), findsOneWidget);
      await expectNoOverflow(tester);
    }
  });

  testWidgets('CheckInTab responsivo: banner e identificação COLO', (
    tester,
  ) async {
    final seeded = await seed();
    for (final size in sizes) {
      await setSize(tester, size);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [localStoreProvider.overrideWith((ref) => seeded.store)],
          child: MediaQuery(
            data: MediaQueryData(size: size),
            child: MaterialApp(
              theme: AppTheme.light,
              home: Scaffold(
                body: CheckInTab(
                  eventId: seeded.eventId,
                  initialDayId: seeded.dayId,
                  initialVehicleId: seeded.vehicleId,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Ana COLO'), findsWidgets);
      expect(
        find.textContaining('Responsável: João Responsável'),
        findsOneWidget,
      );
      expect(find.textContaining('COLO'), findsWidgets);
      expect(find.text('Pessoas na lista'), findsOneWidget);
      expect(find.textContaining('Vagas'), findsWidgets);
      await expectNoOverflow(tester);
    }
  });

  testWidgets('VehiclesTab responsivo: lista e capacidade', (tester) async {
    final seeded = await seed();
    for (final size in sizes) {
      await setSize(tester, size);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [localStoreProvider.overrideWith((ref) => seeded.store)],
          child: MediaQuery(
            data: MediaQueryData(size: size),
            child: MaterialApp(
              theme: AppTheme.light,
              home: Scaffold(body: VehiclesTab(eventId: seeded.eventId)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Van R'), findsWidgets);
      expect(find.textContaining('COLO'), findsWidgets);
      expect(find.textContaining('Resp: João Responsável'), findsOneWidget);
      expect(find.text('Ana COLO'), findsOneWidget);
      await expectNoOverflow(tester);
    }
  });

  testWidgets('VehicleCapacitySection responsivo: pessoas/COLO/vagas', (
    tester,
  ) async {
    final seeded = await seed();
    final stats = seeded.store.vehicleDayStats(seeded.eventId);
    for (final size in sizes) {
      await setSize(tester, size);
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(size: size),
          child: MaterialApp(
            theme: AppTheme.light,
            home: Scaffold(
              body: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: VehicleCapacitySection(stats: stats),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Lotação dos veículos'), findsOneWidget);
      final expand = find.byKey(
        ValueKey('overview-capacity-vehicle-${seeded.vehicleId}'),
      );
      expect(expand, findsOneWidget);
      await tester.tap(expand);
      await tester.pumpAndSettle();
      expect(find.textContaining('COLO'), findsWidgets);
      expect(find.textContaining('Pessoas'), findsWidgets);
      await expectNoOverflow(tester);
    }
  });
}
