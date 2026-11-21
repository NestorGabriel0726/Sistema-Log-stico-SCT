import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/tabs/overview_tab.dart';
import 'package:transport_logistics/features/event/widgets/passage_financial_summary.dart';
import 'package:transport_logistics/features/events/event_form_page.dart';
import 'package:transport_logistics/features/events/events_page.dart';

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

  Future<void> pumpSized(
    WidgetTester tester, {
    required Widget child,
    Size size = const Size(360, 800),
    ThemeData? theme,
    double textScale = 1.0,
    LocalAppStore? store,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final t = theme ?? AppTheme.light;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          if (store != null) localStoreProvider.overrideWith((ref) => store),
        ],
        child: MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(textScale),
          ),
          child: MaterialApp(
            theme: AppTheme.light,
            darkTheme: AppTheme.dark,
            themeMode: t.brightness == Brightness.dark
                ? ThemeMode.dark
                : ThemeMode.light,
            home: Scaffold(body: child),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('Etapa 2.13 — ícones do Dashboard', () {
    testWidgets('ícones legíveis em 360/430/768/1440 e temas', (tester) async {
      final store = signedStore();
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        for (final size in const [
          Size(360, 800),
          Size(430, 900),
          Size(768, 1024),
          Size(1440, 900),
        ]) {
          await pumpSized(
            tester,
            store: store,
            theme: theme,
            size: size,
            child: OverviewTab(eventId: SeedData.eventId, showFinance: true),
          );
          expect(tester.takeException(), isNull);
          expect(find.text('Esperado'), findsOneWidget);
          expect(find.text('Recebido'), findsOneWidget);
          expect(find.text('Pendente'), findsOneWidget);
          final icons = find.byKey(const ValueKey('metric-card-icon'));
          expect(icons, findsNWidgets(3));
          for (final el in icons.evaluate()) {
            final box = el.renderObject! as RenderBox;
            expect(box.size.shortestSide, greaterThanOrEqualTo(30));
          }
        }
      }
    });
  });

  group('Etapa 2.13 — resumo financeiro', () {
    testWidgets('sem overflow em 360/430/768/1440 com textScale 1.0–1.5', (
      tester,
    ) async {
      final cases = <PassageFinancialSummaryData>[
        PassageFinancialSummaryData.forCreate(
          expectedCents: 9450,
          receivedNowCents: 3150,
          payingPassengerCount: 3,
          coloPassengerCount: 1,
          dailyFareCents: 3150,
        ),
        PassageFinancialSummaryData.forCreate(
          expectedCents: 6300,
          receivedNowCents: 6300,
          payingPassengerCount: 2,
          coloPassengerCount: 0,
        ),
        PassageFinancialSummaryData.forAdditionalPayment(
          expectedCents: 9450,
          previouslyReceivedCents: 3150,
          receivedNowCents: 8000,
        ),
      ];

      for (final data in cases) {
        for (final theme in [AppTheme.light, AppTheme.dark]) {
          for (final size in const [
            Size(360, 800),
            Size(430, 900),
            Size(768, 1024),
            Size(1440, 900),
          ]) {
            for (final scale in [1.0, 1.3, 1.5]) {
              await pumpSized(
                tester,
                theme: theme,
                size: size,
                textScale: scale,
                child: SingleChildScrollView(
                  child: PassageFinancialSummaryPanel(data: data),
                ),
              );
              expect(tester.takeException(), isNull);
              expect(find.text('Resumo financeiro'), findsOneWidget);
              expect(
                find.byKey(const ValueKey('passage-summary-expected')),
                findsOneWidget,
              );
              expect(
                find.byKey(const ValueKey('passage-summary-outcome')),
                findsOneWidget,
              );
            }
          }
        }
      }
    });
  });

  group('Etapa 2.13 — dropdown de tipo de evento', () {
    testWidgets('cabe em 360–1440 e permite selecionar cada tipo', (
      tester,
    ) async {
      final store = signedStore();
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        for (final size in const [
          Size(360, 800),
          Size(430, 900),
          Size(768, 1024),
          Size(1440, 900),
        ]) {
          await pumpSized(
            tester,
            store: store,
            theme: theme,
            size: size,
            child: EventFormPage(key: ValueKey('create-$theme-$size')),
          );
          expect(tester.takeException(), isNull);
          final dropdown = find.byKey(const ValueKey('event-kind-dropdown'));
          expect(dropdown, findsOneWidget);
          await tester.ensureVisible(dropdown);
          await tester.tap(dropdown);
          await tester.pumpAndSettle();
          for (final kind in EventKind.values) {
            expect(find.text(kind.label).hitTestable(), findsWidgets);
          }
          await tester.tap(find.text(EventKind.circuitAssembly.label).last);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text(EventKind.circuitAssembly.label), findsWidgets);
        }
      }
    });

    testWidgets('edição preserva o tipo previamente salvo', (tester) async {
      final store = signedStore();
      final existing = store.eventById(SeedData.eventId)!;
      expect(existing.kind, EventKind.regionalConvention);
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        await pumpSized(
          tester,
          store: store,
          theme: theme,
          size: const Size(360, 800),
          child: EventFormPage(
            key: ValueKey('edit-${theme.brightness}'),
            existing: existing,
          ),
        );
        final editDropdown = find.byKey(const ValueKey('event-kind-dropdown'));
        expect(editDropdown, findsOneWidget);
        final fieldState = tester.state<FormFieldState<EventKind>>(
          editDropdown,
        );
        expect(fieldState.value, EventKind.regionalConvention);
        expect(find.text(EventKind.regionalConvention.label), findsWidgets);
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('Etapa 2.13 — textos', () {
    testWidgets('exclusão de evento usa passagens no plural correto', (
      tester,
    ) async {
      final store = signedStore();
      await pumpSized(
        tester,
        store: store,
        size: const Size(430, 900),
        child: const EventsPage(),
      );
      final deleteIcon = find.byIcon(Icons.delete_outline);
      expect(deleteIcon, findsWidgets);
      await tester.ensureVisible(deleteIcon.first);
      await tester.tap(deleteIcon.first);
      await tester.pumpAndSettle();

      expect(find.text('Excluir evento'), findsOneWidget);
      expect(find.textContaining('passagem(ns)'), findsNothing);
      expect(find.textContaining('passagemns'), findsNothing);
      expect(find.textContaining('passagens registradas'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
