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
    Size size = const Size(1024, 1200),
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
            body: OverviewTab(
              eventId: SeedData.eventId,
              showFinance: showFinance,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> reveal(WidgetTester tester, Finder target) async {
    final scrollable = find.byType(Scrollable);
    if (scrollable.evaluate().isNotEmpty) {
      await tester.scrollUntilVisible(
        target,
        240,
        scrollable: scrollable.first,
      );
      await tester.pumpAndSettle();
    }
  }

  Offset topLeft(WidgetTester tester, Finder f) => tester.getTopLeft(f);

  group('UX-D4 — layout do Dashboard', () {
    testWidgets('faixa superior com prazos e indicadores em largura total', (
      tester,
    ) async {
      final store = signedStore();
      final finance = store.financeSummary(SeedData.eventId);
      await pumpOverview(tester, store: store, size: const Size(1440, 900));

      expect(find.byKey(const ValueKey('overview-top-band')), findsOneWidget);
      expect(find.textContaining('Passagens:'), findsOneWidget);
      expect(find.text('Esperado'), findsOneWidget);
      expect(find.text('Recebido'), findsOneWidget);
      expect(find.text('Pendente'), findsOneWidget);
      expect(
        find.text(AppFormatters.cents(finance.expectedCents)),
        findsWidgets,
      );
      expect(
        find.byKey(const ValueKey('overview-finance-by-method')),
        findsOneWidget,
      );

      final top = topLeft(
        tester,
        find.byKey(const ValueKey('overview-top-band')),
      );
      final main = topLeft(
        tester,
        find.byKey(const ValueKey('overview-main-two-column')),
      );
      expect(top.dy, lessThan(main.dy));
    });

    testWidgets('duas colunas em 1024+ com ordem esquerda/direita', (
      tester,
    ) async {
      final store = signedStore();
      await pumpOverview(tester, store: store, size: const Size(1024, 768));

      expect(
        find.byKey(const ValueKey('overview-main-two-column')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('overview-main-single-column')),
        findsNothing,
      );

      final left = find.byKey(const ValueKey('overview-col-left'));
      final right = find.byKey(const ValueKey('overview-col-right'));
      expect(left, findsOneWidget);
      expect(right, findsOneWidget);

      // Recebimentos e passageiros na esquerda.
      expect(
        find.descendant(
          of: left,
          matching: find.textContaining('Recebimentos por data'),
        ),
        findsWidgets,
      );
      expect(
        find.descendant(
          of: left,
          matching: find.byKey(const ValueKey('overview-passengers-section')),
        ),
        findsOneWidget,
      );

      // Capacidade e atividades na direita.
      expect(
        find.descendant(
          of: right,
          matching: find.byKey(const ValueKey('overview-capacity-section')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: right,
          matching: find.byKey(const ValueKey('overview-activity-section')),
        ),
        findsOneWidget,
      );

      final leftX = topLeft(tester, left).dx;
      final rightX = topLeft(tester, right).dx;
      expect(leftX, lessThan(rightX));

      // Larguras de coluna equilibradas (metade ± folga do gap).
      final leftW = tester.getSize(left).width;
      final rightW = tester.getSize(right).width;
      expect((leftW - rightW).abs(), lessThan(8));
      expect(leftW, greaterThan(350));

      final receiptsY = topLeft(
        tester,
        find
            .descendant(
              of: left,
              matching: find.textContaining('Recebimentos por data'),
            )
            .first,
      ).dy;
      final passengersY = topLeft(
        tester,
        find.descendant(
          of: left,
          matching: find.byKey(const ValueKey('overview-passengers-section')),
        ),
      ).dy;
      expect(receiptsY, lessThan(passengersY));

      final capacityY = topLeft(
        tester,
        find.descendant(
          of: right,
          matching: find.byKey(const ValueKey('overview-capacity-section')),
        ),
      ).dy;
      final activityY = topLeft(
        tester,
        find.descendant(
          of: right,
          matching: find.byKey(const ValueKey('overview-activity-section')),
        ),
      ).dy;
      expect(capacityY, lessThan(activityY));
    });

    testWidgets('uma coluna em 360/430/768', (tester) async {
      for (final size in const [
        Size(360, 800),
        Size(430, 900),
        Size(768, 1024),
      ]) {
        final store = signedStore();
        await pumpOverview(tester, store: store, size: size);
        expect(
          find.byKey(const ValueKey('overview-main-single-column')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('overview-main-two-column')),
          findsNothing,
        );
        expect(find.textContaining('Recebimentos por data'), findsWidgets);
        expect(
          find.byKey(const ValueKey('overview-passengers-section')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('overview-capacity-section')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('overview-activity-section')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('UX-D2 compacto e expansão preservados no layout', (
      tester,
    ) async {
      final store = signedStore();
      await pumpOverview(tester, store: store, size: const Size(1440, 900));

      expect(find.text('Ver recebimentos'), findsOneWidget);
      expect(find.text('Data inicial'), findsNothing);

      final toggle = find.byKey(const ValueKey('receipts-section-toggle'));
      await reveal(tester, toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text('Ocultar recebimentos'), findsOneWidget);
      expect(find.text('Data inicial'), findsOneWidget);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text('Ver recebimentos'), findsOneWidget);
    });

    testWidgets('UX-D3 expansão independente dentro da coluna', (tester) async {
      final store = signedStore();
      await pumpOverview(tester, store: store, size: const Size(1440, 900));

      final first = SeedData.vehicles[0].id;
      final second = SeedData.vehicles[1].id;
      final t1 = find.byKey(ValueKey('overview-capacity-toggle-$first'));
      await reveal(tester, t1);
      await tester.tap(t1);
      await tester.pumpAndSettle();

      expect(
        find.byKey(ValueKey('overview-capacity-day-$first-day-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('overview-capacity-day-$second-day-1')),
        findsNothing,
      );

      // Grade interna de veículos não assume tela cheia: na coluna ~700px
      // pode haver Wrap só se a coluna for larga o bastante.
      final capacityInRight = find.descendant(
        of: find.byKey(const ValueKey('overview-col-right')),
        matching: find.byKey(const ValueKey('overview-capacity-section')),
      );
      expect(capacityInRight, findsOneWidget);
      final colW = tester
          .getSize(find.byKey(const ValueKey('overview-col-right')))
          .width;
      expect(colW, lessThan(800));
    });

    testWidgets('sem showFinance: seções restantes e banner', (tester) async {
      final store = signedStore();
      await pumpOverview(
        tester,
        store: store,
        size: const Size(1440, 900),
        showFinance: false,
      );
      expect(
        find.text('Resumo financeiro restrito à coordenação.'),
        findsOneWidget,
      );
      expect(find.textContaining('Recebimentos por data'), findsNothing);
      expect(
        find.byKey(const ValueKey('overview-passengers-section')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('overview-capacity-section')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('overview-main-two-column')),
        findsOneWidget,
      );
    });

    testWidgets('temas, textScale e tamanhos sem overflow', (tester) async {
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
            expect(
              tester.takeException(),
              isNull,
              reason: 'theme=${theme.brightness} size=$size scale=$scale',
            );
            expect(
              find.byKey(const ValueKey('overview-top-band')),
              findsOneWidget,
              reason: 'theme=${theme.brightness} size=$size scale=$scale',
            );
            final mqSize = MediaQuery.of(
              tester.element(find.byType(OverviewTab)),
            ).size;
            final wide = mqSize.width >= kOverviewTwoColumnMinWidth;
            final layoutKey = wide
                ? 'overview-main-two-column'
                : 'overview-main-single-column';
            expect(
              find.byKey(ValueKey(layoutKey), skipOffstage: false),
              findsOneWidget,
              reason:
                  'expected $layoutKey at pumped=$size mq=$mqSize scale=$scale',
            );
          }
        }
      }
    });
  });
}
