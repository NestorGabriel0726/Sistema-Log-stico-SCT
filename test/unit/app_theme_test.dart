import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/core/theme/app_colors.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';

void main() {
  group('AppTheme — estrutura claro e escuro', () {
    late ThemeData light;
    late ThemeData dark;

    setUp(() {
      light = AppTheme.light;
      dark = AppTheme.dark;
    });

    test('expõe temas claro e escuro distintos', () {
      expect(light.brightness, Brightness.light);
      expect(dark.brightness, Brightness.dark);
      expect(light.colorScheme.brightness, Brightness.light);
      expect(dark.colorScheme.brightness, Brightness.dark);
    });

    test('ColorScheme usa tokens corretos por tema', () {
      expect(light.colorScheme.primary, AppColors.brand);
      expect(light.colorScheme.onSurface, AppColors.textPrimaryLight);
      expect(light.colorScheme.onSurfaceVariant, AppColors.textSecondaryLight);
      expect(light.colorScheme.surface, AppColors.surfaceLight);

      expect(dark.colorScheme.primary, AppColors.brandLight);
      expect(dark.colorScheme.onSurface, AppColors.textPrimaryDark);
      expect(dark.colorScheme.onSurfaceVariant, AppColors.textSecondaryDark);
      expect(dark.colorScheme.surface, AppColors.surfaceDark);
    });

    test('TextTheme usa família Inter em ambos os temas', () {
      for (final theme in [light, dark]) {
        final family = theme.textTheme.bodyMedium?.fontFamily ?? '';
        expect(
          family.toLowerCase().contains('inter'),
          isTrue,
          reason: 'Esperado Inter, obtido: $family',
        );
        expect(
          theme.textTheme.titleLarge?.fontFamily?.toLowerCase().contains(
            'inter',
          ),
          isTrue,
        );
      }
    });

    test('TextTheme preserva cores do ColorScheme (não herda tema oposto)', () {
      expect(light.textTheme.bodyLarge?.color, AppColors.textPrimaryLight);
      expect(light.textTheme.bodyMedium?.color, AppColors.textPrimaryLight);
      expect(light.textTheme.titleLarge?.color, AppColors.textPrimaryLight);
      expect(light.textTheme.bodySmall?.color, AppColors.textSecondaryLight);
      expect(light.textTheme.labelMedium?.color, AppColors.textSecondaryLight);

      expect(dark.textTheme.bodyLarge?.color, AppColors.textPrimaryDark);
      expect(dark.textTheme.bodyMedium?.color, AppColors.textPrimaryDark);
      expect(dark.textTheme.titleLarge?.color, AppColors.textPrimaryDark);
      expect(dark.textTheme.bodySmall?.color, AppColors.textSecondaryDark);
      expect(dark.textTheme.labelMedium?.color, AppColors.textSecondaryDark);

      expect(
        light.textTheme.bodyMedium?.color,
        isNot(dark.textTheme.bodyMedium?.color),
      );
    });

    test('hierarquia tipográfica global respeita faixas de referência', () {
      void assertRange(String name, double? size, double min, double max) {
        expect(size, isNotNull, reason: name);
        expect(
          size! >= min && size <= max,
          isTrue,
          reason: '$name=$size fora de $min–$max',
        );
      }

      for (final theme in [light, dark]) {
        final t = theme.textTheme;
        assertRange('titleLarge (tela)', t.titleLarge?.fontSize, 20, 22);
        assertRange('titleMedium (seção)', t.titleMedium?.fontSize, 16, 17);
        assertRange('titleSmall (seção)', t.titleSmall?.fontSize, 16, 17);
        assertRange('bodyLarge', t.bodyLarge?.fontSize, 14, 16);
        assertRange('bodyMedium', t.bodyMedium?.fontSize, 14, 16);
        assertRange('bodySmall (secundário)', t.bodySmall?.fontSize, 13, 13);
        assertRange('labelMedium (legenda)', t.labelMedium?.fontSize, 12, 13);
        assertRange('labelSmall (legenda)', t.labelSmall?.fontSize, 12, 13);
        // Sem microtipografia global abaixo de 12
        expect(t.labelSmall!.fontSize! >= 12, isTrue);
      }
    });

    test('componentes globais usam primary do ColorScheme ativo', () {
      Color? resolveBg(ButtonStyle? style) =>
          style?.backgroundColor?.resolve(const {});
      Color? resolveFg(ButtonStyle? style) =>
          style?.foregroundColor?.resolve(const {});

      expect(resolveBg(light.filledButtonTheme.style), AppColors.brand);
      expect(resolveFg(light.filledButtonTheme.style), Colors.white);
      expect(resolveBg(dark.filledButtonTheme.style), AppColors.brandLight);
      expect(resolveFg(dark.filledButtonTheme.style), Colors.white);

      expect(resolveBg(light.elevatedButtonTheme.style), AppColors.brand);
      expect(resolveBg(dark.elevatedButtonTheme.style), AppColors.brandLight);

      expect(resolveFg(light.outlinedButtonTheme.style), AppColors.brand);
      expect(resolveFg(dark.outlinedButtonTheme.style), AppColors.brandLight);
      expect(resolveFg(light.textButtonTheme.style), AppColors.brand);
      expect(resolveFg(dark.textButtonTheme.style), AppColors.brandLight);

      expect(light.floatingActionButtonTheme.backgroundColor, AppColors.brand);
      expect(
        dark.floatingActionButtonTheme.backgroundColor,
        AppColors.brandLight,
      );
      expect(light.floatingActionButtonTheme.foregroundColor, Colors.white);
      expect(dark.floatingActionButtonTheme.foregroundColor, Colors.white);
    });

    test('ProgressIndicator usa track do tema (não borderLight no escuro)', () {
      expect(light.progressIndicatorTheme.color, AppColors.brand);
      expect(
        light.progressIndicatorTheme.linearTrackColor,
        AppColors.borderLight,
      );

      expect(dark.progressIndicatorTheme.color, AppColors.brandLight);
      expect(
        dark.progressIndicatorTheme.linearTrackColor,
        AppColors.borderDark,
      );
      expect(
        dark.progressIndicatorTheme.linearTrackColor,
        isNot(AppColors.borderLight),
      );
    });

    test('ChipTheme e NavigationBar refletem o tema ativo', () {
      expect(light.chipTheme.checkmarkColor, AppColors.brand);
      expect(dark.chipTheme.checkmarkColor, AppColors.brandLight);
      expect(light.chipTheme.labelStyle?.color, AppColors.textPrimaryLight);
      expect(dark.chipTheme.labelStyle?.color, AppColors.textPrimaryDark);

      final lightSelectedIcon = light.navigationBarTheme.iconTheme!.resolve({
        WidgetState.selected,
      })!;
      final darkSelectedIcon = dark.navigationBarTheme.iconTheme!.resolve({
        WidgetState.selected,
      })!;
      expect(lightSelectedIcon.color, AppColors.brand);
      expect(darkSelectedIcon.color, AppColors.brandLight);

      final lightUnselectedLabel = light.navigationBarTheme.labelTextStyle!
          .resolve({})!;
      final darkUnselectedLabel = dark.navigationBarTheme.labelTextStyle!
          .resolve({})!;
      expect(lightUnselectedLabel.color, AppColors.textSecondaryLight);
      expect(darkUnselectedLabel.color, AppColors.textSecondaryDark);
      expect(lightUnselectedLabel.fontSize! >= 12, isTrue);
      expect(darkUnselectedLabel.fontSize! >= 12, isTrue);
    });

    test('SnackBar e InputDecoration respeitam contraste por tema', () {
      expect(light.snackBarTheme.backgroundColor, AppColors.textPrimaryLight);
      expect(dark.snackBarTheme.backgroundColor, AppColors.surfaceElevatedDark);
      expect(
        light.snackBarTheme.contentTextStyle?.color,
        AppColors.textPrimaryDark,
      );
      expect(
        dark.snackBarTheme.contentTextStyle?.color,
        AppColors.textPrimaryDark,
      );
      expect(light.snackBarTheme.actionTextColor, AppColors.brand);
      expect(dark.snackBarTheme.actionTextColor, AppColors.brandLight);

      expect(
        light.inputDecorationTheme.hintStyle?.color,
        AppColors.textMutedLight,
      );
      expect(
        dark.inputDecorationTheme.hintStyle?.color,
        AppColors.textMutedDark,
      );
      expect(
        light.inputDecorationTheme.labelStyle?.color,
        AppColors.textSecondaryLight,
      );
      expect(
        dark.inputDecorationTheme.labelStyle?.color,
        AppColors.textSecondaryDark,
      );
    });

    testWidgets('alternância de tema aplica TextTheme correto na árvore', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: ThemeMode.light,
          home: Builder(
            builder: (context) {
              final theme = Theme.of(context);
              return Text(
                'SCT',
                key: const Key('sample'),
                style: theme.textTheme.bodyMedium,
              );
            },
          ),
        ),
      );

      var text = tester.widget<Text>(find.byKey(const Key('sample')));
      expect(text.style?.color, AppColors.textPrimaryLight);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: ThemeMode.dark,
          home: Builder(
            builder: (context) {
              final theme = Theme.of(context);
              return Text(
                'SCT',
                key: const Key('sample'),
                style: theme.textTheme.bodyMedium,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      text = tester.widget<Text>(find.byKey(const Key('sample')));
      expect(text.style?.color, AppColors.textPrimaryDark);
    });
  });
}
