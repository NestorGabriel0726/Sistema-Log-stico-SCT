import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/features/event/operational_typography.dart';

Widget _app({
  required ThemeData theme,
  required Widget home,
  double textScale = 1.0,
}) {
  final isDark = theme.brightness == Brightness.dark;
  return MaterialApp(
    theme: AppTheme.light,
    darkTheme: AppTheme.dark,
    themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
    builder: (context, child) {
      return MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      );
    },
    home: home,
  );
}

void main() {
  group('OperationalTypography — hierarquia', () {
    test('tamanhos mínimos alinhados ao TextTheme', () {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        final t = theme.textTheme;
        final cs = theme.colorScheme;

        expect(
          OperationalTypography.effectiveSize(
            OperationalTypography.passengerName(t),
          ),
          greaterThanOrEqualTo(16),
        );
        expect(
          OperationalTypography.effectiveSize(OperationalTypography.content(t)),
          greaterThanOrEqualTo(14),
        );
        expect(
          OperationalTypography.effectiveSize(
            OperationalTypography.secondary(t),
          ),
          greaterThanOrEqualTo(13),
        );
        expect(
          OperationalTypography.effectiveSize(OperationalTypography.meta(t)),
          greaterThanOrEqualTo(OperationalTypography.minReadable),
        );
        expect(
          OperationalTypography.effectiveSize(
            OperationalTypography.financialLabel(t, cs),
          ),
          greaterThanOrEqualTo(OperationalTypography.minReadable),
        );
        expect(
          OperationalTypography.effectiveSize(
            OperationalTypography.financialValue(t),
          ),
          greaterThanOrEqualTo(14),
        );
        expect(
          OperationalTypography.effectiveSize(
            OperationalTypography.activityTitle(t),
          ),
          greaterThanOrEqualTo(14),
        );
        expect(
          OperationalTypography.effectiveSize(
            OperationalTypography.chartLabel(t, cs),
          ),
          greaterThanOrEqualTo(OperationalTypography.minReadable),
        );
        expect(
          OperationalTypography.effectiveSize(
            OperationalTypography.checkAction(t, color: cs.primary),
          ),
          greaterThanOrEqualTo(14),
        );
        expect(
          OperationalTypography.effectiveSize(
            OperationalTypography.formBanner(t, color: cs.error),
          ),
          greaterThanOrEqualTo(13),
        );
      }
    });

    test('nenhum estilo operacional relevante fica abaixo de 12', () {
      final t = AppTheme.light.textTheme;
      final cs = AppTheme.light.colorScheme;
      final styles = [
        OperationalTypography.passengerName(t),
        OperationalTypography.primaryInfo(t),
        OperationalTypography.content(t),
        OperationalTypography.secondary(t),
        OperationalTypography.meta(t),
        OperationalTypography.sectionTitle(t),
        OperationalTypography.financialLabel(t, cs),
        OperationalTypography.financialValue(t),
        OperationalTypography.activityTitle(t),
        OperationalTypography.activityMeta(t, cs),
        OperationalTypography.chartValue(t),
        OperationalTypography.chartLabel(t, cs),
        OperationalTypography.checkAction(t, color: cs.primary),
        OperationalTypography.formHint(t, cs),
        OperationalTypography.formBanner(t, color: cs.primary),
      ];

      for (final style in styles) {
        expect(
          OperationalTypography.effectiveSize(style),
          greaterThanOrEqualTo(OperationalTypography.minReadable),
        );
      }
    });
  });

  group('Renderização operacional', () {
    testWidgets('check-in: nome e metadados legíveis nos dois temas', (
      tester,
    ) async {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        final t = theme.textTheme;
        final cs = theme.colorScheme;
        await tester.pumpWidget(
          _app(
            theme: theme,
            home: Scaffold(
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Maria Silva',
                    style: OperationalTypography.passengerName(t),
                  ),
                  Text(
                    'Parada Centro',
                    style: OperationalTypography.secondary(
                      t,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    'Ida',
                    style: OperationalTypography.checkAction(
                      t,
                      color: cs.primary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          tester.widget<Text>(find.text('Maria Silva')).style?.fontSize,
          greaterThanOrEqualTo(16),
        );
        expect(
          tester.widget<Text>(find.text('Parada Centro')).style?.fontSize,
          greaterThanOrEqualTo(13),
        );
        expect(
          tester.widget<Text>(find.text('Ida')).style?.fontSize,
          greaterThanOrEqualTo(14),
        );
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('passagens: hierarquia financeira', (tester) async {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        final t = theme.textTheme;
        final cs = theme.colorScheme;
        await tester.pumpWidget(
          _app(
            theme: theme,
            home: Scaffold(
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'João Comprador',
                    style: OperationalTypography.passengerName(t),
                  ),
                  Text(
                    'Esperado',
                    style: OperationalTypography.financialLabel(t, cs),
                  ),
                  Text(
                    'R\$ 100,00',
                    style: OperationalTypography.financialValue(t),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final labelSize =
            tester.widget<Text>(find.text('Esperado')).style?.fontSize ?? 0;
        final valueSize =
            tester.widget<Text>(find.text('R\$ 100,00')).style?.fontSize ?? 0;
        expect(labelSize, greaterThanOrEqualTo(12));
        expect(valueSize, greaterThanOrEqualTo(14));
        expect(valueSize, greaterThan(labelSize));
      }
    });

    testWidgets('histórico/overview: atividade com hierarquia', (tester) async {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        final t = theme.textTheme;
        final cs = theme.colorScheme;
        await tester.pumpWidget(
          _app(
            theme: theme,
            home: Scaffold(
              body: ListTile(
                title: Text(
                  'Check-in de ida registrado',
                  style: OperationalTypography.activityTitle(t),
                ),
                subtitle: Text(
                  'Ana · 01/01/2026',
                  style: OperationalTypography.activityMeta(t, cs),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final titleSize =
            tester
                .widget<Text>(find.text('Check-in de ida registrado'))
                .style
                ?.fontSize ??
            0;
        final metaSize =
            tester
                .widget<Text>(find.text('Ana · 01/01/2026'))
                .style
                ?.fontSize ??
            0;
        expect(titleSize, greaterThanOrEqualTo(14));
        expect(metaSize, greaterThanOrEqualTo(13));
        expect(titleSize, greaterThanOrEqualTo(metaSize));
      }
    });

    testWidgets('layouts compactos sem overflow (360 e 430)', (tester) async {
      for (final size in [const Size(360, 800), const Size(430, 900)]) {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final t = AppTheme.light.textTheme;
        final cs = AppTheme.light.colorScheme;
        await tester.pumpWidget(
          _app(
            theme: AppTheme.light,
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Passageiro com nome bem longo para validar quebra',
                      style: OperationalTypography.passengerName(t),
                    ),
                    Text(
                      'Veículo 1 · Parada Portão Principal · DOC: 123',
                      style: OperationalTypography.secondary(
                        t,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Esperado',
                            style: OperationalTypography.financialLabel(t, cs),
                          ),
                        ),
                        Text(
                          'R\$ 250,00',
                          style: OperationalTypography.financialValue(t),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('escala de texto 1.3 e 1.5 sem overflow', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      for (final scale in [1.3, 1.5]) {
        final t = AppTheme.dark.textTheme;
        final cs = AppTheme.dark.colorScheme;
        await tester.pumpWidget(
          _app(
            theme: AppTheme.dark,
            textScale: scale,
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Nome do passageiro',
                      style: OperationalTypography.passengerName(t),
                    ),
                    Text(
                      'Mensagem de validação de idade e isenção para o evento.',
                      style: OperationalTypography.formBanner(
                        t,
                        color: cs.primary,
                      ),
                    ),
                    Text('12', style: OperationalTypography.chartValue(t)),
                    Text(
                      'Sábado',
                      style: OperationalTypography.chartLabel(t, cs),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('desktop 1440 mantém densidade sem esticar demais', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1440, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final t = AppTheme.light.textTheme;
      await tester.pumpWidget(
        _app(
          theme: AppTheme.light,
          home: Scaffold(
            body: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Text(
                  'Painel operacional',
                  style: OperationalTypography.sectionTitle(t),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.text('Painel operacional')).style?.fontSize,
        lessThanOrEqualTo(17),
      );
      expect(tester.takeException(), isNull);
    });
  });
}
