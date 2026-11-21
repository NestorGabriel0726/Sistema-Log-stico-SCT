import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/formatters.dart';
import 'package:transport_logistics/core/theme/app_spacing.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/core/widgets/ui_bits.dart';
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
    required Size size,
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

  Finder metric(String key) => find.byKey(ValueKey(key));

  Size cardSize(WidgetTester tester, String key) => tester.getSize(metric(key));

  group('UI-01 — largura dos indicadores financeiros', () {
    testWidgets(
      'compacto 360: cards empilhados, larguras iguais e quase full-width',
      (tester) async {
        final store = signedStore();
        final finance = store.financeSummary(SeedData.eventId);
        await pumpOverview(tester, store: store, size: const Size(360, 800));

        expect(find.byType(MetricCard), findsNWidgets(3));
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

        final w1 = cardSize(tester, 'overview-metric-esperado').width;
        final w2 = cardSize(tester, 'overview-metric-recebido').width;
        final w3 = cardSize(tester, 'overview-metric-pendente').width;

        expect(w1, closeTo(w2, 0.5));
        expect(w2, closeTo(w3, 0.5));

        // ListView padding = AppSpacing.lg em cada lado.
        final expectedInner = 360 - (AppSpacing.lg * 2);
        expect(w1, closeTo(expectedInner, 1.0));
        expect(w1 / expectedInner, greaterThan(0.95));

        // Empilhados: mesma abscissa, ordenados verticalmente.
        final y1 = tester.getTopLeft(metric('overview-metric-esperado')).dy;
        final y2 = tester.getTopLeft(metric('overview-metric-recebido')).dy;
        final y3 = tester.getTopLeft(metric('overview-metric-pendente')).dy;
        final x1 = tester.getTopLeft(metric('overview-metric-esperado')).dx;
        final x2 = tester.getTopLeft(metric('overview-metric-recebido')).dx;
        expect(x1, closeTo(x2, 0.5));
        expect(y1, lessThan(y2));
        expect(y2, lessThan(y3));

        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('compacto 430 × 900: mesmas larguras e sem overflow', (
      tester,
    ) async {
      final store = signedStore();
      await pumpOverview(tester, store: store, size: const Size(430, 900));

      final w1 = cardSize(tester, 'overview-metric-esperado').width;
      final w2 = cardSize(tester, 'overview-metric-recebido').width;
      final w3 = cardSize(tester, 'overview-metric-pendente').width;
      expect(w1, closeTo(w2, 0.5));
      expect(w2, closeTo(w3, 0.5));
      expect(w1, closeTo(430 - (AppSpacing.lg * 2), 1.0));

      final y1 = tester.getTopLeft(metric('overview-metric-esperado')).dy;
      final y2 = tester.getTopLeft(metric('overview-metric-recebido')).dy;
      expect(y1, lessThan(y2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('tablet/desktop: Row horizontal preservada (não empilha)', (
      tester,
    ) async {
      for (final size in const [
        Size(768, 1024),
        Size(1024, 768),
        Size(1440, 900),
      ]) {
        final store = signedStore();
        await pumpOverview(tester, store: store, size: size);

        final x1 = tester.getTopLeft(metric('overview-metric-esperado')).dx;
        final x2 = tester.getTopLeft(metric('overview-metric-recebido')).dx;
        final x3 = tester.getTopLeft(metric('overview-metric-pendente')).dx;
        expect(x1, lessThan(x2), reason: '$size deve permanecer em Row');
        expect(x2, lessThan(x3), reason: '$size deve permanecer em Row');

        final w1 = cardSize(tester, 'overview-metric-esperado').width;
        final w2 = cardSize(tester, 'overview-metric-recebido').width;
        final w3 = cardSize(tester, 'overview-metric-pendente').width;
        expect(w1, closeTo(w2, 1.0));
        expect(w2, closeTo(w3, 1.0));

        // UX-D4: faixa superior e duas colunas (quando aplicável).
        expect(find.byKey(const ValueKey('overview-top-band')), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('UX-D1 intacta e valores iguais ao store', (tester) async {
      final store = signedStore();
      final finance = store.financeSummary(SeedData.eventId);
      await pumpOverview(tester, store: store, size: const Size(360, 800));

      expect(find.text('Esperado'), findsOneWidget);
      expect(find.text('Recebido'), findsOneWidget);
      expect(find.text('Pendente'), findsOneWidget);
      expect(find.text('Detalhe do recebido'), findsOneWidget);
      expect(
        find.text(AppFormatters.cents(finance.expectedCents)),
        findsWidgets,
      );
      expect(find.text(AppFormatters.cents(finance.paidCents)), findsWidgets);
      expect(
        find.text(AppFormatters.cents(finance.pendingCents)),
        findsWidgets,
      );
      expect(
        find.byKey(const ValueKey('overview-finance-by-method')),
        findsOneWidget,
      );
    });

    testWidgets('temas e textScale sem overflow nos breakpoints UI-01', (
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
              size: size,
              theme: theme,
              textScale: scale,
            );
            expect(tester.takeException(), isNull);
            expect(find.byType(MetricCard), findsNWidgets(3));
            final w1 = cardSize(tester, 'overview-metric-esperado').width;
            final w2 = cardSize(tester, 'overview-metric-recebido').width;
            expect(w1, closeTo(w2, 1.5));
            if (size.width < 480) {
              expect(w1, closeTo(size.width - (AppSpacing.lg * 2), 1.5));
            }
          }
        }
      }
    });
  });
}
