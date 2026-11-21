import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/core/widgets/ui_bits.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/check_in_vehicle_team.dart';
import 'package:transport_logistics/features/event/tabs/check_in_tab.dart';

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
      name: role == UserRole.coordinator ? 'Carlos' : 'Capitão Demo',
      role: role,
      assignedVehicleId: assignedVehicleId,
    );
    return store;
  }

  Future<void> pumpTab(
    WidgetTester tester, {
    required LocalAppStore store,
    Size size = const Size(430, 900),
    ThemeData? theme,
    String? vehicleId,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final t = theme ?? AppTheme.light;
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
            body: CheckInTab(
              eventId: SeedData.eventId,
              initialDayId: 'day-1',
              initialVehicleId: vehicleId ?? 'bus-1',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('sem equipe: painel com não designados', (tester) async {
    final store = signedStore();
    await pumpTab(tester, store: store);
    expect(
      find.byKey(const ValueKey('checkin-vehicle-team-panel')),
      findsOneWidget,
    );
    expect(find.text('Equipe do veículo'), findsOneWidget);
    expect(find.text(CheckInVehicleTeam.unsetCaptain), findsOneWidget);
    expect(find.text(CheckInVehicleTeam.unsetHelper), findsOneWidget);
  });

  testWidgets('capitão e ajudante designados', (tester) async {
    final store = signedStore();
    expect(
      store
          .assignVehicleStaff(
            eventId: SeedData.eventId,
            vehicleId: 'bus-1',
            captainPassengerId: 'p1',
            helperPassengerId: 'p2',
          )
          .ok,
      isTrue,
    );
    await pumpTab(tester, store: store);
    expect(find.text(store.passengerById('p1')!.name), findsWidgets);
    expect(find.text(store.passengerById('p2')!.name), findsWidgets);
    expect(find.text(CheckInVehicleTeam.unsetCaptain), findsNothing);
  });

  testWidgets('somente capitão', (tester) async {
    final store = signedStore();
    expect(
      store
          .assignVehicleStaff(
            eventId: SeedData.eventId,
            vehicleId: 'bus-1',
            captainPassengerId: 'p1',
            helperPassengerId: null,
          )
          .ok,
      isTrue,
    );
    await pumpTab(tester, store: store);
    expect(find.text(store.passengerById('p1')!.name), findsWidgets);
    expect(find.text(CheckInVehicleTeam.unsetHelper), findsOneWidget);
  });

  testWidgets('troca de veículo atualiza nomes da equipe', (tester) async {
    final store = signedStore();
    expect(
      store
          .assignVehicleStaff(
            eventId: SeedData.eventId,
            vehicleId: 'bus-1',
            captainPassengerId: 'p1',
            helperPassengerId: 'p2',
          )
          .ok,
      isTrue,
    );
    expect(
      store
          .assignVehicleStaff(
            eventId: SeedData.eventId,
            vehicleId: 'bus-2',
            captainPassengerId: 'p4',
            helperPassengerId: null,
          )
          .ok,
      isTrue,
    );
    await pumpTab(tester, store: store, size: const Size(768, 1024));

    expect(find.text(store.passengerById('p1')!.name), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('checkin-back-vehicles')));
    await tester.pumpAndSettle();
    final bus2 = find.textContaining('Ônibus 02');
    await tester.ensureVisible(bus2.first);
    await tester.tap(bus2.first);
    await tester.pumpAndSettle();

    expect(find.text(CheckInVehicleTeam.unsetHelper), findsOneWidget);
    final captainText = tester
        .widget<Text>(find.byKey(const ValueKey('checkin-team-captain')))
        .data;
    expect(captainText, store.passengerById('p4')!.name);
    expect(captainText, isNot(store.passengerById('p1')!.name));
  });

  testWidgets('troca de dia mantém equipe do veículo', (tester) async {
    final store = signedStore();
    expect(
      store
          .assignVehicleStaff(
            eventId: SeedData.eventId,
            vehicleId: 'bus-1',
            captainPassengerId: 'p1',
            helperPassengerId: 'p2',
          )
          .ok,
      isTrue,
    );
    await pumpTab(tester, store: store, size: const Size(768, 1024));
    final before = tester
        .widget<Text>(find.byKey(const ValueKey('checkin-team-captain')))
        .data;

    final days = store.daysForEvent(SeedData.eventId);
    expect(days.length, greaterThan(1));
    await tester.tap(find.byKey(const ValueKey('checkin-back-vehicles')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('checkin-back-days')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(days[1].label));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Ônibus 01'));
    await tester.pumpAndSettle();

    final after = tester
        .widget<Text>(find.byKey(const ValueKey('checkin-team-captain')))
        .data;
    expect(after, before);
    expect(after, store.passengerById('p1')!.name);
  });

  testWidgets('atualização reativa após assignVehicleStaff', (tester) async {
    final store = signedStore();
    await pumpTab(tester, store: store);
    expect(find.text(CheckInVehicleTeam.unsetCaptain), findsOneWidget);

    expect(
      store
          .assignVehicleStaff(
            eventId: SeedData.eventId,
            vehicleId: 'bus-1',
            captainPassengerId: 'p1',
            helperPassengerId: 'p2',
          )
          .ok,
      isTrue,
    );
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('checkin-team-captain')))
          .data,
      store.passengerById('p1')!.name,
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('checkin-team-helper')))
          .data,
      store.passengerById('p2')!.name,
    );
  });

  testWidgets('capitão só vê veículo atribuído', (tester) async {
    // Designação de equipe exige canManageEvent; depois entra como capitão.
    final store = signedStore();
    expect(
      store
          .assignVehicleStaff(
            eventId: SeedData.eventId,
            vehicleId: 'bus-1',
            captainPassengerId: 'p1',
            helperPassengerId: 'p2',
          )
          .ok,
      isTrue,
    );
    expect(
      store
          .assignVehicleStaff(
            eventId: SeedData.eventId,
            vehicleId: 'bus-2',
            captainPassengerId: 'p4',
            helperPassengerId: null,
          )
          .ok,
      isTrue,
    );
    store.signIn(
      name: 'Capitão Demo',
      role: UserRole.captain,
      assignedVehicleId: 'bus-2',
    );
    // Check-in do capitão exige flag do evento — seed normalmente libera.
    await pumpTab(tester, store: store, vehicleId: 'bus-2');

    expect(find.textContaining('Ônibus 01'), findsNothing);
    expect(find.textContaining('Ônibus 02'), findsWidgets);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('checkin-team-captain')))
          .data,
      store.passengerById('p4')!.name,
    );
  });

  testWidgets('temas claro e escuro', (tester) async {
    for (final theme in [AppTheme.light, AppTheme.dark]) {
      final store = signedStore();
      await pumpTab(tester, store: store, theme: theme);
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('checkin-vehicle-team-panel')),
        findsOneWidget,
      );
    }
  });

  testWidgets('layout 360/430/768/1440 sem truncar a equipe', (tester) async {
    const longCaptain = 'Ana Beatriz da Conceição Albuquerque Ferreira Silva';
    const longHelper = 'Bruno Henrique de Oliveira Santana Costa Júnior';
    for (final size in const [
      Size(360, 800),
      Size(430, 900),
      Size(768, 1024),
      Size(1440, 900),
    ]) {
      final store = signedStore();
      expect(
        store
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: 'bus-1',
              captainPassengerId: 'p1',
              helperPassengerId: 'p2',
            )
            .ok,
        isTrue,
      );
      final renamed = _renameSeedPassengers(store, {
        'p1': longCaptain,
        'p2': longHelper,
      });
      expect(renamed, isTrue);
      await pumpTab(tester, store: store, size: size);
      expect(tester.takeException(), isNull);

      final panel = find.byKey(const ValueKey('checkin-vehicle-team-panel'));
      expect(find.text('Equipe do veículo'), findsOneWidget);
      expect(find.text('Capitão:'), findsOneWidget);
      expect(find.text('Ajudante:'), findsOneWidget);
      expect(find.byKey(const ValueKey('checkin-team-expand')), findsNothing);
      expect(find.byKey(const ValueKey('checkin-team-summary')), findsNothing);

      final captain = tester.widget<Text>(
        find.byKey(const ValueKey('checkin-team-captain')),
      );
      final helper = tester.widget<Text>(
        find.byKey(const ValueKey('checkin-team-helper')),
      );
      expect(captain.data, longCaptain);
      expect(helper.data, longHelper);
      expect(captain.maxLines, isNull);
      expect(helper.maxLines, isNull);
      expect(captain.overflow, isNot(TextOverflow.ellipsis));
      expect(helper.overflow, isNot(TextOverflow.ellipsis));
      expect(
        tester
            .getSize(find.byKey(const ValueKey('checkin-team-captain')))
            .width,
        greaterThan(0),
      );

      final captainIcon = tester.widget<Icon>(
        find.descendant(of: panel, matching: find.byIcon(Icons.shield_rounded)),
      );
      final helperIcon = tester.widget<Icon>(
        find.descendant(
          of: panel,
          matching: find.byIcon(Icons.support_agent_rounded),
        ),
      );
      expect(
        captainIcon.color,
        StaffBadge.colorsFor(UserRole.captain, isDark: false).foreground,
      );
      expect(
        helperIcon.color,
        StaffBadge.colorsFor(UserRole.captainHelper, isDark: false).foreground,
      );
      expect(
        find.descendant(of: panel, matching: find.text(longCaptain)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: panel, matching: find.text(longHelper)),
        findsOneWidget,
      );
    }
  });
}

bool _renameSeedPassengers(LocalAppStore store, Map<String, String> names) {
  final byPassage = <String, List<Passenger>>{};
  for (final passenger in store.passengersForEvent(SeedData.eventId)) {
    byPassage.putIfAbsent(passenger.passageId, () => []).add(passenger);
  }
  for (final entry in byPassage.entries) {
    if (!entry.value.any((p) => names.containsKey(p.id))) continue;
    final passage = store.passageById(entry.key);
    if (passage == null) return false;
    final result = store.updatePassage(
      passageId: passage.id,
      eventId: SeedData.eventId,
      buyerName: passage.buyerName,
      method: PaymentMethod.pix,
      passengers: [
        for (final p in entry.value)
          PassengerDraft(
            id: p.id,
            name: names[p.id] ?? p.name,
            category: p.category,
            birthDate: p.birthDate,
            documentType: p.documentType,
            documentNumber: p.documentNumber,
            responsibleName: p.responsibleName,
            responsiblePassengerId: p.responsiblePassengerId,
            dayIds: p.dayIds,
          ),
      ],
    );
    if (!result.ok) return false;
  }
  return true;
}
