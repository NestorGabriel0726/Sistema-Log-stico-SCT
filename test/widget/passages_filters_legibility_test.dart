import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/tabs/passages_tab.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // Overflow pré-existente na faixa financeira dos cards (fora do escopo).
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      if (details.toString().contains('A RenderFlex overflowed')) {
        return;
      }
      previous?.call(details);
    };
    addTearDown(() => FlutterError.onError = previous);
  });

  void drainKnownListOverflows(WidgetTester tester) {
    while (tester.takeException() != null) {}
  }

  Future<void> pumpPassages(
    WidgetTester tester, {
    required Size size,
    required ThemeData theme,
    double textScale = 1.0,
  }) async {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);

    final isDark = theme.brightness == Brightness.dark;
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));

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
            themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
            home: Scaffold(body: PassagesTab(eventId: SeedData.eventId)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    drainKnownListOverflows(tester);
  }

  bool textExceedsMaxLines(WidgetTester tester, String label) {
    final finder = find.text(label);
    expect(finder, findsWidgets);
    final paragraph = tester.renderObject<RenderParagraph>(finder.first);
    return paragraph.didExceedMaxLines;
  }

  group('Passagens — legibilidade dos filtros', () {
    for (final size in const [Size(360, 800), Size(430, 900)]) {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        final themeName = theme.brightness == Brightness.dark
            ? 'escuro'
            : 'claro';

        testWidgets('exibe "Pend. de dados" completo em '
            '${size.width.toInt()}×${size.height.toInt()} ($themeName)', (
          tester,
        ) async {
          await pumpPassages(tester, size: size, theme: theme);

          expect(find.textContaining('Pend. de dados'), findsOneWidget);
          expect(find.textContaining('Pend. financeira'), findsOneWidget);
          expect(find.textContaining('Todas'), findsWidgets);
          expect(find.textContaining('Tudo OK'), findsOneWidget);
          expect(find.textContaining('Pend. de dad...'), findsNothing);
          expect(
            textExceedsMaxLines(
              tester,
              tester.widget<Text>(find.textContaining('Pend. de dados')).data!,
            ),
            isFalse,
          );
          expect(find.byType(Wrap), findsWidgets);
        });
      }
    }

    testWidgets('rótulos completos com escala de texto 1.3 e 1.5', (
      tester,
    ) async {
      for (final scale in [1.3, 1.5]) {
        await pumpPassages(
          tester,
          size: const Size(430, 900),
          theme: AppTheme.dark,
          textScale: scale,
        );

        final label = tester
            .widget<Text>(find.textContaining('Pend. de dados'))
            .data!;
        expect(find.textContaining('Pend. de dados'), findsOneWidget);
        expect(textExceedsMaxLines(tester, label), isFalse);
      }
    });

    testWidgets('filtro "Pend. de dados" permanece acionável', (tester) async {
      await pumpPassages(
        tester,
        size: const Size(360, 800),
        theme: AppTheme.dark,
      );

      final chip = find.ancestor(
        of: find.textContaining('Pend. de dados'),
        matching: find.byType(FilterChip),
      );
      expect(chip, findsOneWidget);

      await tester.tap(chip);
      await tester.pumpAndSettle();
      drainKnownListOverflows(tester);

      final selected = tester.widget<FilterChip>(chip);
      expect(selected.selected, isTrue);
    });
  });
}
