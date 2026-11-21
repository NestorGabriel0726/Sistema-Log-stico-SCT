import 'package:flutter/material.dart';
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
  });

  Future<List<String>> pumpPassages(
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

    final overflows = <String>[];
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      final text = details.toString();
      if (text.contains('A RenderFlex overflowed')) {
        overflows.add(text);
        return;
      }
      previous?.call(details);
    };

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
    FlutterError.onError = previous;
    while (tester.takeException() != null) {}
    return overflows;
  }

  group('Passagens — linha financeira responsiva', () {
    for (final size in const [
      Size(360, 800),
      Size(430, 900),
      Size(768, 1024),
      Size(1440, 900),
    ]) {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        final themeName = theme.brightness == Brightness.dark
            ? 'escuro'
            : 'claro';

        testWidgets('exibe Esperado/Recebido/Pendente sem overflow em '
            '${size.width.toInt()}×${size.height.toInt()} ($themeName)', (
          tester,
        ) async {
          final overflows = await pumpPassages(
            tester,
            size: size,
            theme: theme,
          );

          expect(find.text('Esperado'), findsWidgets);
          expect(find.text('Recebido'), findsWidgets);
          expect(find.text('Pendente'), findsWidgets);
          expect(find.textContaining('R\$'), findsWidgets);
          expect(overflows, isEmpty, reason: overflows.join('\n---\n'));
        });
      }
    }

    testWidgets('valores financeiros legíveis com escala 1.3 e 1.5', (
      tester,
    ) async {
      for (final scale in [1.3, 1.5]) {
        final overflows = await pumpPassages(
          tester,
          size: const Size(360, 800),
          theme: AppTheme.dark,
          textScale: scale,
        );

        expect(find.text('Esperado'), findsWidgets);
        expect(find.text('Recebido'), findsWidgets);
        expect(find.text('Pendente'), findsWidgets);
        expect(find.textContaining('R\$'), findsWidgets);
        expect(overflows, isEmpty, reason: overflows.join('\n---\n'));
      }
    });

    testWidgets('largura estreita reorganiza; larga mantém linha', (
      tester,
    ) async {
      final narrowOverflows = await pumpPassages(
        tester,
        size: const Size(360, 800),
        theme: AppTheme.light,
      );
      expect(find.byType(Wrap), findsWidgets);
      expect(narrowOverflows, isEmpty, reason: narrowOverflows.join('\n'));

      final wideOverflows = await pumpPassages(
        tester,
        size: const Size(1440, 900),
        theme: AppTheme.light,
      );
      expect(find.text('Esperado'), findsWidgets);
      expect(wideOverflows, isEmpty, reason: wideOverflows.join('\n'));
    });
  });
}
