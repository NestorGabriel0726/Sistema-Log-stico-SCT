import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/core/widgets/ui_bits.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/tabs/overview_tab.dart';
import 'package:transport_logistics/features/event/widgets/vehicle_capacity_section.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore signedStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    return store;
  }

  Future<void> pumpOverview(
    WidgetTester tester, {
    required LocalAppStore store,
    Size size = const Size(768, 1600),
    ThemeData? theme,
    double textScale = 1.0,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final t = theme ?? AppTheme.light;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(textScale),
          ),
          child: MaterialApp(
            key: UniqueKey(),
            theme: AppTheme.light,
            darkTheme: AppTheme.dark,
            themeMode: t.brightness == Brightness.dark
                ? ThemeMode.dark
                : ThemeMode.light,
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [Locale('pt', 'BR')],
            // Sem financeiro: seção de lotação fica acessível sem scroll longo.
            home: Scaffold(
              body: OverviewTab(eventId: SeedData.eventId, showFinance: false),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pumpSection(
    WidgetTester tester, {
    required List<VehicleDayStats> stats,
    Size size = const Size(768, 1200),
    ThemeData? theme,
    double textScale = 1.0,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final t = theme ?? AppTheme.light;
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: MaterialApp(
          key: UniqueKey(),
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: t.brightness == Brightness.dark
              ? ThemeMode.dark
              : ThemeMode.light,
          home: Scaffold(
            body: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: VehicleCapacitySection(key: UniqueKey(), stats: stats),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> revealInScroll(WidgetTester tester, Finder target) async {
    final scrollable = find.byType(Scrollable);
    if (scrollable.evaluate().isNotEmpty) {
      await tester.scrollUntilVisible(
        target,
        200,
        scrollable: scrollable.first,
      );
      await tester.pumpAndSettle();
    }
  }

  Future<void> expandVehicle(WidgetTester tester, String vehicleId) async {
    final toggle = find.byKey(ValueKey('overview-capacity-toggle-$vehicleId'));
    expect(toggle, findsOneWidget);
    await revealInScroll(tester, toggle);
    if (find
        .descendant(of: toggle, matching: find.text('Ocultar dias'))
        .evaluate()
        .isEmpty) {
      await tester.tap(toggle);
      await tester.pumpAndSettle();
    }
  }

  Future<void> collapseVehicle(WidgetTester tester, String vehicleId) async {
    final toggle = find.byKey(ValueKey('overview-capacity-toggle-$vehicleId'));
    await revealInScroll(tester, toggle);
    if (find
        .descendant(of: toggle, matching: find.text('Ver dias'))
        .evaluate()
        .isEmpty) {
      await tester.tap(toggle);
      await tester.pumpAndSettle();
    }
  }

  group('UX-D3 — agrupamento e helpers', () {
    test('agrupa por veículo preservando ordem e valores por dia', () {
      const stats = [
        VehicleDayStats(
          vehicleId: 'v1',
          vehicleName: 'Ônibus A',
          dayId: 'd1',
          dayLabel: 'Sex',
          occupied: 2,
          capacity: 20,
        ),
        VehicleDayStats(
          vehicleId: 'v2',
          vehicleName: 'Ônibus B',
          dayId: 'd1',
          dayLabel: 'Sex',
          occupied: 0,
          capacity: 10,
        ),
        VehicleDayStats(
          vehicleId: 'v1',
          vehicleName: 'Ônibus A',
          dayId: 'd2',
          dayLabel: 'Sáb',
          occupied: 5,
          capacity: 18,
        ),
      ];
      final groups = groupVehicleDayStats(stats);
      expect(groups.length, 2);
      expect(groups[0].vehicleId, 'v1');
      expect(groups[0].days.length, 2);
      expect(groups[0].days[0].capacity, 20);
      expect(groups[0].days[1].capacity, 18);
      expect(groups[1].vehicleId, 'v2');
      expect(groups[1].days.single.occupied, 0);
      expect(
        vehicleCapacityCompactSummary(groups[0].days),
        'Sex Pessoas 0 · COLO 0 · livres 18 · 2/20 vagas · '
        'Sáb Pessoas 0 · COLO 0 · livres 13 · 5/18 vagas',
      );
    });
  });

  group('UX-D3 — lotação no Dashboard', () {
    testWidgets('todos os veículos e resumos por dia a partir do store', (
      tester,
    ) async {
      final store = signedStore();
      final stats = store.vehicleDayStats(SeedData.eventId);
      final groups = groupVehicleDayStats(stats);
      expect(groups.length, SeedData.vehicles.length);

      await pumpOverview(tester, store: store);

      expect(find.text('Lotação dos veículos'), findsOneWidget);
      for (final g in groups) {
        expect(
          find.byKey(ValueKey('overview-capacity-vehicle-${g.vehicleId}')),
          findsOneWidget,
        );
        expect(find.text(g.vehicleName), findsWidgets);
        expect(
          find.byKey(ValueKey('overview-capacity-summary-${g.vehicleId}')),
          findsOneWidget,
        );
        expect(
          find.text(vehicleCapacityCompactSummary(g.days)),
          findsOneWidget,
        );
      }
    });

    testWidgets('capacidade e ocupação por dia idênticas à fonte', (
      tester,
    ) async {
      final store = signedStore();
      final stats = store.vehicleDayStats(SeedData.eventId);
      await pumpOverview(tester, store: store);

      for (final s in stats) {
        await expandVehicle(tester, s.vehicleId);
        final dayFinder = find.byKey(
          ValueKey('overview-capacity-day-${s.vehicleId}-${s.dayId}'),
        );
        expect(dayFinder, findsOneWidget);
        final bar = tester.widget<CapacityBar>(dayFinder);
        expect(bar.trailing, '${s.occupied}/${s.capacity} vagas');
        expect(bar.ratio, s.ratio);
        expect(bar.label, contains(s.dayLabel));
        expect(bar.label, contains('Pessoas ${s.peopleTransported}'));
        expect(bar.label, contains('COLO ${s.coloCount}'));
      }
    });

    testWidgets('capacidades diferentes entre dias no mesmo veículo', (
      tester,
    ) async {
      const stats = [
        VehicleDayStats(
          vehicleId: 'vx',
          vehicleName: 'Flex Bus',
          dayId: 'd1',
          dayLabel: 'Sexta',
          occupied: 10,
          capacity: 20,
          peopleTransported: 10,
          coloCount: 0,
        ),
        VehicleDayStats(
          vehicleId: 'vx',
          vehicleName: 'Flex Bus',
          dayId: 'd2',
          dayLabel: 'Sábado',
          occupied: 8,
          capacity: 15,
          peopleTransported: 8,
          coloCount: 0,
        ),
      ];
      await pumpSection(tester, stats: stats);
      expect(
        find.text(vehicleCapacityCompactSummary(stats)),
        findsOneWidget,
      );
      await expandVehicle(tester, 'vx');
      final d1 = tester.widget<CapacityBar>(
        find.byKey(const ValueKey('overview-capacity-day-vx-d1')),
      );
      final d2 = tester.widget<CapacityBar>(
        find.byKey(const ValueKey('overview-capacity-day-vx-d2')),
      );
      expect(d1.trailing, '10/20 vagas');
      expect(d2.trailing, '8/15 vagas');
      expect(find.text('25/35'), findsNothing);
      expect(find.textContaining('Total'), findsNothing);
    });

    testWidgets('veículo sem ocupação permanece visível', (tester) async {
      final store = signedStore();
      final stats = store.vehicleDayStats(SeedData.eventId);
      final empty = groupVehicleDayStats(
        stats,
      ).firstWhere((g) => g.days.every((d) => d.occupied == 0));
      await pumpOverview(tester, store: store);
      expect(
        find.byKey(ValueKey('overview-capacity-vehicle-${empty.vehicleId}')),
        findsOneWidget,
      );
      expect(
        find.text(vehicleCapacityCompactSummary(empty.days)),
        findsOneWidget,
      );
      await expandVehicle(tester, empty.vehicleId);
      for (final d in empty.days) {
        final bar = tester.widget<CapacityBar>(
          find.byKey(
            ValueKey('overview-capacity-day-${empty.vehicleId}-${d.dayId}'),
          ),
        );
        expect(bar.trailing, '0/${d.capacity} vagas');
      }
    });

    testWidgets('expandir um veículo não expande os demais', (tester) async {
      final store = signedStore();
      final groups = groupVehicleDayStats(
        store.vehicleDayStats(SeedData.eventId),
      );
      expect(groups.length, greaterThanOrEqualTo(2));
      await pumpOverview(tester, store: store);

      final first = groups[0].vehicleId;
      final second = groups[1].vehicleId;
      await expandVehicle(tester, first);

      expect(
        find.byKey(
          ValueKey(
            'overview-capacity-day-$first-${groups[0].days.first.dayId}',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(
          ValueKey(
            'overview-capacity-day-$second-${groups[1].days.first.dayId}',
          ),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(ValueKey('overview-capacity-toggle-$second')),
          matching: find.text('Ver dias'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('recolher preserva dados e oculta barras do dia', (
      tester,
    ) async {
      final store = signedStore();
      final stats = store.vehicleDayStats(SeedData.eventId);
      final first = groupVehicleDayStats(stats).first;
      await pumpOverview(tester, store: store);

      await expandVehicle(tester, first.vehicleId);
      expect(
        find.byKey(
          ValueKey(
            'overview-capacity-day-${first.vehicleId}-${first.days.first.dayId}',
          ),
        ),
        findsOneWidget,
      );

      await collapseVehicle(tester, first.vehicleId);
      expect(
        find.byKey(
          ValueKey(
            'overview-capacity-day-${first.vehicleId}-${first.days.first.dayId}',
          ),
        ),
        findsNothing,
      );
      expect(
        find.text(vehicleCapacityCompactSummary(first.days)),
        findsOneWidget,
      );
      // Fonte do store inalterada.
      expect(
        store
            .vehicleDayStats(SeedData.eventId)
            .map((s) => '${s.vehicleId}-${s.dayId}-${s.occupied}/${s.capacity}')
            .toList(),
        stats
            .map((s) => '${s.vehicleId}-${s.dayId}-${s.occupied}/${s.capacity}')
            .toList(),
      );
    });

    testWidgets('expansão lista todos os dias do veículo', (tester) async {
      final store = signedStore();
      final groups = groupVehicleDayStats(
        store.vehicleDayStats(SeedData.eventId),
      );
      await pumpOverview(tester, store: store);
      for (final g in groups) {
        await expandVehicle(tester, g.vehicleId);
        for (final d in g.days) {
          expect(
            find.byKey(
              ValueKey('overview-capacity-day-${g.vehicleId}-${d.dayId}'),
            ),
            findsOneWidget,
          );
        }
      }
    });

    testWidgets('360–1440, temas e textScale sem overflow', (tester) async {
      final store = signedStore();
      final stats = store.vehicleDayStats(SeedData.eventId);
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        for (final size in const [
          Size(360, 800),
          Size(430, 900),
          Size(768, 1024),
          Size(1440, 900),
        ]) {
          for (final scale in [1.0, 1.5]) {
            await pumpSection(
              tester,
              stats: stats,
              theme: theme,
              size: size,
              textScale: scale,
            );
            expect(tester.takeException(), isNull);
            expect(find.text('Lotação dos veículos'), findsOneWidget);
            final firstId = SeedData.vehicles.first.id;
            await expandVehicle(tester, firstId);
            expect(tester.takeException(), isNull);
          }
        }
      }
    });

    testWidgets('grade de duas colunas a partir de 768', (tester) async {
      final store = signedStore();
      final stats = store.vehicleDayStats(SeedData.eventId);
      await pumpSection(tester, stats: stats, size: const Size(768, 1024));
      expect(
        find.byKey(const ValueKey('overview-capacity-section')),
        findsOneWidget,
      );
      expect(find.byType(Wrap), findsOneWidget);

      await pumpSection(tester, stats: stats, size: const Size(360, 800));
      expect(find.byType(Wrap), findsNothing);
      expect(
        find.byKey(
          ValueKey('overview-capacity-vehicle-${SeedData.vehicles.first.id}'),
        ),
        findsOneWidget,
      );
    });
  });
}
