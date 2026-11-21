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
    Size size = const Size(768, 1200),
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
            home: Scaffold(
              body: OverviewTab(eventId: SeedData.eventId, showFinance: true),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('UX-D1 — hierarquia financeira do Dashboard', () {
    testWidgets('indicadores Esperado/Recebido/Pendente e valores do store', (
      tester,
    ) async {
      final store = signedStore();
      final finance = store.financeSummary(SeedData.eventId);
      await pumpOverview(tester, store: store);

      expect(find.text('Esperado'), findsOneWidget);
      expect(find.text('Recebido'), findsOneWidget);
      expect(find.text('Pendente'), findsOneWidget);
      expect(
        find.text(AppFormatters.cents(finance.expectedCents)),
        findsWidgets,
      );
      expect(find.text(AppFormatters.cents(finance.paidCents)), findsWidgets);
      expect(
        find.text(AppFormatters.cents(finance.pendingCents)),
        findsWidgets,
      );
    });

    testWidgets('detalhe por método subordinado sem total duplicado', (
      tester,
    ) async {
      final store = signedStore();
      final byMethod = store.financeSummaryByMethod(SeedData.eventId);
      expect(byMethod.pixCents, greaterThan(0));
      expect(byMethod.cashCents, greaterThan(0));

      await pumpOverview(tester, store: store);

      expect(
        find.byKey(const ValueKey('overview-finance-by-method')),
        findsOneWidget,
      );
      expect(find.text('Detalhe do recebido'), findsOneWidget);
      expect(find.text('Recebimentos por método'), findsNothing);
      expect(find.text('PIX'), findsWidgets);
      expect(find.text('Espécie'), findsWidgets);
      expect(find.text(AppFormatters.cents(byMethod.pixCents)), findsWidgets);
      expect(find.text(AppFormatters.cents(byMethod.cashCents)), findsWidgets);

      // Não recria um segundo "Total recebido" no detalhe por método.
      // O rótulo pode existir na seção Recebimentos por data (fonte distinta).
      final methodCard = find.byKey(
        const ValueKey('overview-finance-by-method'),
      );
      expect(
        find.descendant(of: methodCard, matching: find.text('Total recebido')),
        findsNothing,
      );
    });

    testWidgets('Recebimentos por data permanece presente', (tester) async {
      final store = signedStore();
      await pumpOverview(tester, store: store);
      expect(find.textContaining('Recebimentos por data'), findsOneWidget);
    });

    testWidgets('360/430/768/1440 e temas sem overflow', (tester) async {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        for (final size in const [
          Size(360, 800),
          Size(430, 900),
          Size(768, 1024),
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
            expect(find.text('Esperado'), findsOneWidget);
            expect(find.text('Recebido'), findsOneWidget);
            expect(find.text('Pendente'), findsOneWidget);
            expect(find.text('Detalhe do recebido'), findsOneWidget);
          }
        }
      }
    });
  });
}
