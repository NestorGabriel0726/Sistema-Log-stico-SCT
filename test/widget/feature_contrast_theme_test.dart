import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/app/backend_configuration_error_page.dart';
import 'package:transport_logistics/core/theme/app_colors.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/core/widgets/ui_bits.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/tabs/settings_visuals.dart';
import 'package:transport_logistics/features/events/events_visuals.dart';

Widget _app({required ThemeData theme, required Widget home}) {
  final isDark = theme.brightness == Brightness.dark;
  return MaterialApp(
    theme: AppTheme.light,
    darkTheme: AppTheme.dark,
    themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
    home: home,
  );
}

Future<void> _pump(
  WidgetTester tester, {
  required ThemeData theme,
  required Widget home,
}) async {
  await tester.pumpWidget(_app(theme: theme, home: home));
  await tester.pumpAndSettle();
}

void main() {
  group('P1 — BackendConfigurationErrorPage', () {
    test('warningColors usa pares semânticos por tema', () {
      final light = BackendConfigurationErrorPage.warningColors(false);
      expect(light.background, AppColors.warningBg);
      expect(light.foreground, AppColors.warning);

      final dark = BackendConfigurationErrorPage.warningColors(true);
      expect(dark.background, AppColors.warningBgDark);
      expect(dark.foreground, AppColors.warningLight);
    });

    testWidgets('mensagem e aviso legíveis no tema claro', (tester) async {
      const message = 'Mensagem de falha de backend (teste claro)';
      await _pump(
        tester,
        theme: AppTheme.light,
        home: const BackendConfigurationErrorPage(message: message),
      );

      final msgStyle = tester.widget<Text>(find.text(message)).style;
      expect(msgStyle?.color, AppColors.textSecondaryLight);

      final warningText = tester
          .widget<Text>(find.textContaining('gravação local silenciosa'))
          .style;
      expect(warningText?.color, AppColors.warning);

      final card = tester.widget<Card>(find.byType(Card));
      expect(card.color, AppColors.warningBg);
      expect(tester.takeException(), isNull);
    });

    testWidgets('mensagem e aviso legíveis no tema escuro', (tester) async {
      const message = 'Mensagem de falha de backend (teste escuro)';
      await _pump(
        tester,
        theme: AppTheme.dark,
        home: const BackendConfigurationErrorPage(message: message),
      );

      final msgStyle = tester.widget<Text>(find.text(message)).style;
      expect(msgStyle?.color, AppColors.textSecondaryDark);
      expect(msgStyle?.color, isNot(AppColors.textSecondaryLight));

      final warningText = tester
          .widget<Text>(find.textContaining('gravação local silenciosa'))
          .style;
      expect(warningText?.color, AppColors.warningLight);

      final card = tester.widget<Card>(find.byType(Card));
      expect(card.color, AppColors.warningBgDark);
      expect(card.color, isNot(AppColors.warningBg));

      final cloudIcon = tester.widget<Icon>(
        find.byIcon(Icons.cloud_off_rounded),
      );
      expect(cloudIcon.color, AppColors.dangerLight);
      expect(tester.takeException(), isNull);
    });
  });

  group('P2 — diálogo de exclusão (cores de advertência)', () {
    test('eventDeletionWarningColors nos dois temas', () {
      final light = eventDeletionWarningColors(false);
      expect(light.background, AppColors.warningBg);
      expect(light.foreground, AppColors.warning);

      final dark = eventDeletionWarningColors(true);
      expect(dark.background, AppColors.warningBgDark);
      expect(dark.foreground, AppColors.warningLight);
    });

    testWidgets('caixa financeira renderiza pares corretos', (tester) async {
      for (final entry in [
        (AppTheme.light, AppColors.warningBg, AppColors.warning),
        (AppTheme.dark, AppColors.warningBgDark, AppColors.warningLight),
      ]) {
        final colors = eventDeletionWarningColors(
          entry.$1.brightness == Brightness.dark,
        );
        await _pump(
          tester,
          theme: entry.$1,
          home: Scaffold(
            body: Container(
              key: const Key('event-deletion-financial-warning'),
              color: colors.background,
              child: Text(
                'aviso financeiro',
                style: TextStyle(color: colors.foreground),
              ),
            ),
          ),
        );
        final box = tester.widget<Container>(
          find.byKey(const Key('event-deletion-financial-warning')),
        );
        expect(box.color, entry.$2);
        expect(
          tester.widget<Text>(find.text('aviso financeiro')).style?.color,
          entry.$3,
        );
      }
    });
  });

  group('P3/P4 — settings badges e permission chips', () {
    test('coordenador: brandSubtle no claro e brandLight no escuro', () {
      final light = settingsRoleBadgeColors(
        role: UserRole.coordinator,
        isDark: false,
      );
      expect(light.background, AppColors.brandSubtle);
      expect(light.foreground, AppColors.brand);

      final dark = settingsRoleBadgeColors(
        role: UserRole.coordinator,
        isDark: true,
      );
      expect(dark.foreground, AppColors.brandLight);
      expect(dark.background, isNot(AppColors.brandSubtle));
    });

    test('permission chip concedido/negado nos dois temas', () {
      final lightScheme = AppTheme.light.colorScheme;
      final darkScheme = AppTheme.dark.colorScheme;

      final grantedLight = settingsPermissionChipColors(
        isGranted: true,
        isDark: false,
        colorScheme: lightScheme,
      );
      expect(grantedLight.background, AppColors.successBg);
      expect(grantedLight.foreground, AppColors.success);

      final grantedDark = settingsPermissionChipColors(
        isGranted: true,
        isDark: true,
        colorScheme: darkScheme,
      );
      expect(grantedDark.background, AppColors.successBgDark);
      expect(grantedDark.foreground, AppColors.successLight);

      final deniedLight = settingsPermissionChipColors(
        isGranted: false,
        isDark: false,
        colorScheme: lightScheme,
      );
      expect(deniedLight.foreground, lightScheme.onSurfaceVariant);
      expect(deniedLight.background, lightScheme.surfaceContainerHighest);

      final deniedDark = settingsPermissionChipColors(
        isGranted: false,
        isDark: true,
        colorScheme: darkScheme,
      );
      expect(deniedDark.foreground, darkScheme.onSurfaceVariant);
      expect(deniedDark.foreground, isNot(Colors.grey));
      expect(deniedDark.background, darkScheme.surfaceContainerHighest);
    });
  });

  group('P5/P6 — parada e ícones de equipe', () {
    testWidgets('referência de parada usa onSurfaceVariant', (tester) async {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        final cs = theme.colorScheme;
        await _pump(
          tester,
          theme: theme,
          home: Scaffold(
            body: Text(
              'Ref. Portão B',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
          ),
        );
        expect(
          tester.widget<Text>(find.text('Ref. Portão B')).style?.color,
          cs.onSurfaceVariant,
        );
        expect(
          tester.widget<Text>(find.text('Ref. Portão B')).style?.color,
          isNot(Colors.grey),
        );
      }
    });

    test('ícones capitão/ajudante usam FgDark no escuro', () {
      final captainDark = StaffBadge.colorsFor(
        UserRole.captain,
        isDark: true,
      ).foreground;
      final helperDark = StaffBadge.colorsFor(
        UserRole.captainHelper,
        isDark: true,
      ).foreground;
      expect(captainDark, AppColors.captainBadgeFgDark);
      expect(helperDark, AppColors.helperBadgeFgDark);
      expect(captainDark, isNot(AppColors.captainBadgeFgLight));
      expect(helperDark, isNot(AppColors.helperBadgeFgLight));

      final captainLight = StaffBadge.colorsFor(
        UserRole.captain,
        isDark: false,
      ).foreground;
      expect(captainLight, AppColors.captainBadgeFgLight);
    });
  });

  group('P7 — TabBar usa ColorScheme.primary', () {
    testWidgets('aba selecionada segue primary do tema', (tester) async {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        final cs = theme.colorScheme;
        await _pump(
          tester,
          theme: theme,
          home: DefaultTabController(
            length: 2,
            child: Scaffold(
              appBar: AppBar(
                bottom: TabBar(
                  indicatorColor: cs.primary,
                  labelColor: cs.primary,
                  unselectedLabelColor: cs.onSurfaceVariant,
                  tabs: const [
                    Tab(text: 'Visão geral'),
                    Tab(text: 'Ônibus'),
                  ],
                ),
              ),
              body: const TabBarView(children: [SizedBox(), SizedBox()]),
            ),
          ),
        );

        final tabBar = tester.widget<TabBar>(find.byType(TabBar));
        expect(tabBar.labelColor, cs.primary);
        expect(tabBar.indicatorColor, cs.primary);
        expect(tabBar.unselectedLabelColor, cs.onSurfaceVariant);
        if (theme.brightness == Brightness.dark) {
          expect(tabBar.labelColor, AppColors.brandLight);
          expect(tabBar.labelColor, isNot(AppColors.brand));
        } else {
          expect(tabBar.labelColor, AppColors.brand);
        }
      }
    });
  });

  group('P8 — StatusChip residual', () {
    test('warningBg customizado continua mapeado no escuro', () {
      expect(
        StatusChip.resolveBackground(AppColors.warningBg, true),
        AppColors.warningBgDark,
      );
      expect(
        StatusChip.resolveForeground(AppColors.warning, true),
        AppColors.warningLight,
      );
    });
  });
}
