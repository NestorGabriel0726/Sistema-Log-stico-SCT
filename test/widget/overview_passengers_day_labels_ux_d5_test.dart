import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/formatters.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/tabs/overview_tab.dart';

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
    String eventId = SeedData.eventId,
    Size size = const Size(768, 1200),
    ThemeData? theme,
    double textScale = 1.0,
    bool showFinance = true,
  }) async {
    final view = tester.view;
    view.physicalSize = size;
    view.devicePixelRatio = 1.0;
    addTearDown(view.resetPhysicalSize);
    addTearDown(view.resetDevicePixelRatio);
    final t = theme ?? AppTheme.light;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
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
          builder: (context, child) {
            final mq = MediaQuery.of(context);
            return MediaQuery(
              data: mq.copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            );
          },
          home: Scaffold(
            body: OverviewTab(eventId: eventId, showFinance: showFinance),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('UX-D5 — helpers de rótulo', () {
    test('não corta Sexta-feira e inclui data curta', () {
      final parts = passengersDayChartLabelParts(
        label: 'Sexta-feira',
        date: DateTime(2026, 10, 16),
      );
      expect(parts.name, 'Sexta-feira');
      expect(parts.date, '16/10');
      expect(parts.name.contains('feira'), isTrue);
    });

    test('Sábado e Domingo preservam o nome completo', () {
      expect(
        passengersDayChartLabelParts(
          label: 'Sábado',
          date: DateTime(2026, 10, 17),
        ).name,
        'Sábado',
      );
      expect(
        passengersDayChartLabelParts(
          label: 'Domingo',
          date: DateTime(2026, 10, 18),
        ).date,
        '18/10',
      );
    });
  });

  group('UX-D5 — Passageiros por dia no Dashboard', () {
    testWidgets('todos os dias com nome completo, data e valor da fonte', (
      tester,
    ) async {
      final store = signedStore();
      final perDay = store.passengersPerDay(SeedData.eventId);
      final days = store.daysForEvent(SeedData.eventId);
      expect(perDay.length, days.length);
      expect(perDay.length, greaterThanOrEqualTo(3));

      await pumpOverview(tester, store: store);

      for (var i = 0; i < perDay.length; i++) {
        final d = perDay[i];
        final eventDay = days.firstWhere((e) => e.id == d.dayId);
        expect(d.label, eventDay.label);
        expect(
          find.byKey(ValueKey('overview-passengers-day-${d.dayId}')),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey('overview-passengers-name-${d.dayId}')),
          findsOneWidget,
        );
        expect(find.text(d.label), findsWidgets);
        // Não deve aparecer o corte antigo "Sexta" isolado no lugar de Sexta-feira
        // quando o label completo é Sexta-feira.
        if (d.label == 'Sexta-feira') {
          expect(find.text('Sexta-feira'), findsWidgets);
        }
        expect(
          find.byKey(ValueKey('overview-passengers-date-${d.dayId}')),
          findsOneWidget,
        );
        expect(find.text(AppFormatters.dayMonth(eventDay.date)), findsWidgets);
        expect(
          find.byKey(ValueKey('overview-passengers-count-${d.dayId}')),
          findsOneWidget,
        );
        final countText = tester
            .widget<Text>(
              find.byKey(ValueKey('overview-passengers-count-${d.dayId}')),
            )
            .data;
        expect(countText, '${d.passengers}');
      }

      // Ordem cronológica: posições X crescentes.
      for (var i = 0; i < perDay.length - 1; i++) {
        final a = tester.getTopLeft(
          find.byKey(ValueKey('overview-passengers-day-${perDay[i].dayId}')),
        );
        final b = tester.getTopLeft(
          find.byKey(
            ValueKey('overview-passengers-day-${perDay[i + 1].dayId}'),
          ),
        );
        expect(a.dx, lessThan(b.dx));
      }
    });

    testWidgets('muitos dias sem overflow (1 e 2 colunas)', (tester) async {
      final store = signedStore();
      final start = DateTime(2026, 11, 1);
      final created = store.createEvent(
        theme: 'UX-D5 muitos dias',
        kind: EventKind.circuitAssembly,
        start: start,
        end: start.add(const Duration(days: 6)),
        dailyFareCents: 3000,
      );
      expect(created.ok, isTrue);
      final eventId = created.message;
      final perDay = store.passengersPerDay(eventId);
      expect(perDay.length, 7);

      for (final size in const [
        Size(360, 800),
        Size(768, 1024),
        Size(1024, 768),
        Size(1440, 900),
      ]) {
        await pumpOverview(tester, store: store, eventId: eventId, size: size);
        expect(tester.takeException(), isNull);
        for (final d in perDay) {
          expect(
            find.byKey(ValueKey('overview-passengers-day-${d.dayId}')),
            findsOneWidget,
          );
          expect(find.text(d.label), findsWidgets);
        }
        final section = find.byKey(
          const ValueKey('overview-passengers-section'),
        );
        expect(section, findsOneWidget);
        final sectionSize = tester.getSize(section);
        expect(sectionSize.width, lessThanOrEqualTo(size.width));
      }
    });

    testWidgets('temas, textScale e tamanhos definidos sem overflow', (
      tester,
    ) async {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        for (final size in const [
          Size(360, 800),
          Size(430, 900),
          Size(768, 1024),
          Size(1024, 768),
          Size(1440, 900),
        ]) {
          for (final scale in [1.0, 1.5]) {
            final store = signedStore();
            await pumpOverview(
              tester,
              store: store,
              theme: theme,
              size: size,
              textScale: scale,
            );
            expect(tester.takeException(), isNull);
            final section = find.byKey(
              const ValueKey('overview-passengers-section'),
              skipOffstage: false,
            );
            expect(section, findsOneWidget);
            final scrollable = find.byType(Scrollable);
            if (scrollable.evaluate().isNotEmpty) {
              await tester.scrollUntilVisible(
                section,
                240,
                scrollable: scrollable.first,
              );
              await tester.pumpAndSettle();
            }
            expect(tester.takeException(), isNull);
            expect(
              find.text('Sexta-feira', skipOffstage: false),
              findsWidgets,
            );
            expect(find.text('Sábado', skipOffstage: false), findsWidgets);
            expect(find.text('Domingo', skipOffstage: false), findsWidgets);
          }
        }
      }
    });

    testWidgets('valores idênticos a passengersPerDay (não alocações)', (
      tester,
    ) async {
      final store = signedStore();
      final perDay = store.passengersPerDay(SeedData.eventId);
      // Seed: passageiros por dayIds ≠ necessariamente alocações ativas.
      await pumpOverview(tester, store: store);
      for (final d in perDay) {
        final shown = tester
            .widget<Text>(
              find.byKey(ValueKey('overview-passengers-count-${d.dayId}')),
            )
            .data;
        expect(shown, '${d.passengers}');
      }
    });
  });
}
