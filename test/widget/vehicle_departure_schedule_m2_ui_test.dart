import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/tabs/vehicle_sheet.dart';
import 'package:transport_logistics/features/event/widgets/vehicle_departure_schedule_section.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore signedStore({
    UserRole role = UserRole.coordinator,
    String? assignedVehicleId,
  }) {
    final store = LocalAppStore();
    store.signIn(
      name: 'Teste $role',
      role: role,
      assignedVehicleId: assignedVehicleId,
    );
    return store;
  }

  VehicleDepartureTimePicker fakePicker(TimeOfDay time) {
    return ({
      required BuildContext context,
      required TimeOfDay initialTime,
      required String helpText,
    }) async => time;
  }

  Future<void> pumpSection(
    WidgetTester tester, {
    required LocalAppStore store,
    required String vehicleId,
    Size size = const Size(430, 900),
    ThemeData? theme,
    bool? canEdit,
    VehicleDepartureTimePicker? timePicker,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final t = theme ?? AppTheme.light;
    final editable = canEdit ?? (store.user?.canManageEvent == true);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MaterialApp(
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: t.brightness == Brightness.dark
              ? ThemeMode.dark
              : ThemeMode.light,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: VehicleDepartureScheduleSection(
                eventId: SeedData.eventId,
                vehicleId: vehicleId,
                vehicleName: store.vehicleById(vehicleId)?.name,
                canEdit: editable,
                timePicker: timePicker,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('todos os dias do evento aparecem', (tester) async {
    final store = signedStore();
    await pumpSection(tester, store: store, vehicleId: 'bus-1');

    for (final day in store.daysForEvent(SeedData.eventId)) {
      expect(
        find.byKey(VehicleDepartureScheduleSection.dayRowKey(day.id)),
        findsOneWidget,
      );
      expect(find.text(day.label), findsOneWidget);
    }
    expect(
      find.byKey(const ValueKey('vehicle-departure-schedule-section')),
      findsOneWidget,
    );
  });

  testWidgets('dias sem horário são identificados', (tester) async {
    final store = signedStore();
    await pumpSection(tester, store: store, vehicleId: 'bus-1');
    final dayCount = store.daysForEvent(SeedData.eventId).length;
    expect(
      find.text(VehicleDepartureScheduleSection.unsetLabel),
      findsNWidgets(dayCount),
    );
    expect(
      find.text(VehicleDepartureScheduleSection.pendingStatus),
      findsNWidgets(dayCount),
    );
  });

  testWidgets('definir horário em um dia não altera outro', (tester) async {
    final store = signedStore();
    await pumpSection(
      tester,
      store: store,
      vehicleId: 'bus-1',
      timePicker: fakePicker(const TimeOfDay(hour: 6, minute: 0)),
    );

    await tester.tap(
      find.byKey(VehicleDepartureScheduleSection.timeButtonKey('day-1')),
    );
    await tester.pumpAndSettle();

    expect(store.departureLabelFor('bus-1', 'day-1'), '06:00');
    expect(store.departureLabelFor('bus-1', 'day-2'), isNull);
    expect(store.departureLabelFor('bus-1', 'day-3'), isNull);
    expect(find.text('06:00'), findsOneWidget);
    expect(
      find.text(VehicleDepartureScheduleSection.unsetLabel),
      findsNWidgets(2),
    );
  });

  testWidgets('alterar horário funciona', (tester) async {
    final store = signedStore();
    store.setVehicleDayDeparture(
      vehicleId: 'bus-1',
      dayId: 'day-1',
      departureMinutes: 360,
    );
    await pumpSection(
      tester,
      store: store,
      vehicleId: 'bus-1',
      timePicker: fakePicker(const TimeOfDay(hour: 7, minute: 15)),
    );
    expect(find.text('06:00'), findsOneWidget);

    await tester.tap(
      find.byKey(VehicleDepartureScheduleSection.timeButtonKey('day-1')),
    );
    await tester.pumpAndSettle();

    expect(store.departureLabelFor('bus-1', 'day-1'), '07:15');
    expect(find.text('07:15'), findsOneWidget);
    expect(store.schedulesForVehicle('bus-1'), hasLength(1));
  });

  testWidgets('limpar horário funciona', (tester) async {
    final store = signedStore();
    store.setVehicleDayDeparture(
      vehicleId: 'bus-1',
      dayId: 'day-2',
      departureMinutes: 390,
    );
    await pumpSection(tester, store: store, vehicleId: 'bus-1');
    expect(find.text('06:30'), findsOneWidget);

    await tester.tap(
      find.byKey(VehicleDepartureScheduleSection.clearButtonKey('day-2')),
    );
    await tester.pumpAndSettle();

    expect(store.departureLabelFor('bus-1', 'day-2'), isNull);
    expect(
      find.byKey(VehicleDepartureScheduleSection.clearButtonKey('day-2')),
      findsNothing,
    );
  });

  testWidgets('usuário sem autorização não consegue alterar', (tester) async {
    final setup = signedStore();
    setup.setVehicleDayDeparture(
      vehicleId: 'bus-1',
      dayId: 'day-1',
      departureMinutes: 360,
    );
    await setup.flushPersist();

    final store = LocalAppStore();
    await store.hydrate();
    store.signIn(name: 'Ajudante', role: UserRole.coordinatorHelper);

    await pumpSection(tester, store: store, vehicleId: 'bus-1', canEdit: false);

    expect(
      find.text('Somente o coordenador pode alterar os horários de saída.'),
      findsOneWidget,
    );
    expect(
      find.byKey(VehicleDepartureScheduleSection.clearButtonKey('day-1')),
      findsNothing,
    );

    final timeButton = tester.widget<TextButton>(
      find.byKey(VehicleDepartureScheduleSection.timeButtonKey('day-1')),
    );
    expect(timeButton.onPressed, isNull);

    expect(
      store
          .setVehicleDayDeparture(
            vehicleId: 'bus-1',
            dayId: 'day-2',
            departureMinutes: 400,
          )
          .ok,
      isFalse,
    );
    expect(store.departureLabelFor('bus-1', 'day-1'), '06:00');
  });

  testWidgets('coordenador consegue alterar conforme padrão existente', (
    tester,
  ) async {
    final store = signedStore(role: UserRole.coordinator);
    await pumpSection(
      tester,
      store: store,
      vehicleId: 'bus-1',
      timePicker: fakePicker(const TimeOfDay(hour: 8, minute: 0)),
    );

    await tester.tap(
      find.byKey(VehicleDepartureScheduleSection.timeButtonKey('day-3')),
    );
    await tester.pumpAndSettle();

    expect(store.departureLabelFor('bus-1', 'day-3'), '08:00');
  });

  testWidgets('seção aparece ao editar veículo existente', (tester) async {
    final store = signedStore();
    final vehicle = store.vehicleById('bus-1')!;

    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) {
                return FilledButton(
                  onPressed: () => showVehicleSheet(
                    context,
                    ref,
                    SeedData.eventId,
                    existing: vehicle,
                  ),
                  child: const Text('Abrir'),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Abrir'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('vehicle-departure-schedule-section')),
      findsOneWidget,
    );
    expect(find.textContaining('Horários de saída'), findsWidgets);
  });

  for (final size in const [
    Size(360, 800),
    Size(430, 900),
    Size(768, 1024),
    Size(1440, 900),
  ]) {
    testWidgets(
      'sem overflow em ${size.width.toInt()}x${size.height.toInt()}',
      (tester) async {
        final store = signedStore();
        store.setVehicleDayDeparture(
          vehicleId: 'bus-1',
          dayId: 'day-1',
          departureMinutes: 360,
        );
        await pumpSection(tester, store: store, vehicleId: 'bus-1', size: size);
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('vehicle-departure-schedule-section')),
          findsOneWidget,
        );
      },
    );
  }

  for (final theme in [AppTheme.light, AppTheme.dark]) {
    testWidgets(
      'tema ${theme.brightness == Brightness.dark ? 'escuro' : 'claro'} funciona',
      (tester) async {
        final store = signedStore();
        store.setVehicleDayDeparture(
          vehicleId: 'bus-1',
          dayId: 'day-1',
          departureMinutes: 360,
        );
        await pumpSection(
          tester,
          store: store,
          vehicleId: 'bus-1',
          theme: theme,
        );
        expect(find.text('06:00'), findsOneWidget);
        expect(
          find.text(VehicleDepartureScheduleSection.configuredStatus),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
}
