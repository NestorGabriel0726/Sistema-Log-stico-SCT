import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/core/theme/app_colors.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/core/widgets/ui_bits.dart';

Widget _app({
  required Size size,
  required ThemeData theme,
  required Widget home,
  double textScale = 1.0,
}) {
  final isDark = theme.brightness == Brightness.dark;
  return MediaQuery(
    data: MediaQueryData(size: size, textScaler: TextScaler.linear(textScale)),
    child: MaterialApp(
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
      home: home,
    ),
  );
}

Future<void> _pump(
  WidgetTester tester, {
  required Size size,
  required ThemeData theme,
  required Widget home,
  double textScale = 1.0,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    _app(size: size, theme: theme, home: home, textScale: textScale),
  );
  await tester.pumpAndSettle();
}

Widget _financeRow() {
  return Scaffold(
    body: Padding(
      padding: const EdgeInsets.all(16),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stack = constraints.maxWidth < 480;
          final cards = [
            const MetricCard(
              label: 'Esperado',
              value: 'R\$ 450,00',
              accentColor: AppColors.brand,
              icon: Icons.account_balance_wallet_outlined,
            ),
            const MetricCard(
              label: 'Recebido',
              value: 'R\$ 250,00',
              accentColor: AppColors.success,
              icon: Icons.check_circle_outline_rounded,
            ),
            const MetricCard(
              label: 'Pendente',
              value: 'R\$ 200,00',
              accentColor: AppColors.danger,
              icon: Icons.error_outline_rounded,
            ),
          ];
          if (stack) {
            return ListView(
              children: [
                for (var i = 0; i < cards.length; i++) ...[
                  if (i > 0) const SizedBox(height: 8),
                  cards[i],
                ],
              ],
            );
          }
          return Row(
            children: [
              for (var i = 0; i < cards.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                Expanded(child: cards[i]),
              ],
            ],
          );
        },
      ),
    ),
  );
}

Widget _eventsFabScaffold({required bool withFab}) {
  return Scaffold(
    body: CustomScrollView(
      key: const Key('events-scroll'),
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, withFab ? 120 : 16),
          sliver: SliverList(
            delegate: SliverChildListDelegate([
              Container(
                key: const Key('events-last-card-metrics'),
                padding: const EdgeInsets.all(16),
                color: Colors.white,
                child: const Text('métricas do último card'),
              ),
            ]),
          ),
        ),
      ],
    ),
    floatingActionButton: withFab
        ? FloatingActionButton.extended(
            key: const Key('events-fab-new'),
            onPressed: () {},
            icon: const Icon(Icons.add),
            label: const Text('Novo evento'),
          )
        : null,
  );
}

Widget _scrollableTabBar({required List<String> labels}) {
  return DefaultTabController(
    length: labels.length,
    child: Scaffold(
      appBar: AppBar(
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(48),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final narrow = constraints.maxWidth < 600;
              return TabBar(
                key: const Key('event-detail-tab-bar'),
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelPadding: EdgeInsets.symmetric(
                  horizontal: narrow ? 10 : 14,
                ),
                padding: EdgeInsets.symmetric(horizontal: narrow ? 8 : 16),
                tabs: [
                  for (final label in labels)
                    Tab(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.circle, size: 16),
                          const SizedBox(width: 4),
                          Text(label),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
      body: TabBarView(
        children: [for (final label in labels) Center(child: Text(label))],
      ),
    ),
  );
}

void main() {
  final tabLabels = [
    'Visão geral',
    'Ônibus',
    'Passageiros',
    'Passagens',
    'Check-in',
    'Histórico',
    'Configurações',
  ];

  group('P1 — MetricCard rótulos completos', () {
    testWidgets('mostra Esperado/Recebido/Pendente em 360 e 430', (
      tester,
    ) async {
      for (final size in [const Size(360, 800), const Size(430, 900)]) {
        for (final theme in [AppTheme.light, AppTheme.dark]) {
          await _pump(tester, size: size, theme: theme, home: _financeRow());

          expect(find.text('Esperado'), findsOneWidget);
          expect(find.text('Recebido'), findsOneWidget);
          expect(find.text('Pendente'), findsOneWidget);
          expect(find.textContaining('Espera...'), findsNothing);
          expect(find.textContaining('Recebi...'), findsNothing);
          expect(find.textContaining('Pende...'), findsNothing);
          expect(tester.takeException(), isNull);
        }
      }
    });

    testWidgets('rótulo completo com escala de texto 1.5', (tester) async {
      await _pump(
        tester,
        size: const Size(360, 800),
        theme: AppTheme.light,
        textScale: 1.5,
        home: _financeRow(),
      );
      expect(find.text('Esperado'), findsOneWidget);
      expect(find.text('Recebido'), findsOneWidget);
      expect(find.text('Pendente'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('P2 — FAB Eventos e folga inferior', () {
    testWidgets('lista com FAB permite rolar até métricas finais', (
      tester,
    ) async {
      await _pump(
        tester,
        size: const Size(360, 800),
        theme: AppTheme.light,
        home: _eventsFabScaffold(withFab: true),
      );

      expect(find.byKey(const Key('events-fab-new')), findsOneWidget);
      await tester.drag(
        find.byKey(const Key('events-scroll')),
        const Offset(0, -200),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('events-last-card-metrics')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('P4 — TabBar scrollable em larguras estreitas', () {
    testWidgets('todas as abas existem e são alcançáveis em 360', (
      tester,
    ) async {
      await _pump(
        tester,
        size: const Size(360, 800),
        theme: AppTheme.dark,
        home: _scrollableTabBar(labels: tabLabels),
      );

      final tabBar = tester.widget<TabBar>(
        find.byKey(const Key('event-detail-tab-bar')),
      );
      expect(tabBar.isScrollable, isTrue);

      for (final label in tabLabels) {
        final finder = find.text(label);
        expect(finder, findsWidgets);
        await tester.ensureVisible(finder.first);
        await tester.pumpAndSettle();
        expect(tester.getRect(finder.first).width, greaterThan(0));
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('desktop 1440 mantém TabBar sem overflow', (tester) async {
      await _pump(
        tester,
        size: const Size(1440, 900),
        theme: AppTheme.light,
        home: _scrollableTabBar(labels: tabLabels),
      );
      expect(find.byKey(const Key('event-detail-tab-bar')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
