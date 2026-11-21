import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/core/theme/app_colors.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/core/widgets/demo_banner.dart';
import 'package:transport_logistics/core/widgets/ui_bits.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/domain/models.dart';

class _StoreWithPersistError extends LocalAppStore {
  _StoreWithPersistError(this._error);

  final String _error;

  @override
  String? get lastPersistError => _error;
}

Widget _wrap({
  required ThemeData theme,
  required Widget child,
  LocalAppStore? store,
  double textScale = 1.0,
}) {
  final isDark = theme.brightness == Brightness.dark;
  return ProviderScope(
    overrides: [
      if (store != null) localStoreProvider.overrideWith((ref) => store),
    ],
    child: MaterialApp(
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        );
      },
      home: Scaffold(body: Center(child: child)),
    ),
  );
}

TextStyle? _labelStyle(WidgetTester tester, String text) {
  return tester.widget<Text>(find.text(text)).style;
}

Color? _chipBackground(WidgetTester tester) {
  final chipElement = find.byType(StatusChip);
  final container = tester.widget<Container>(
    find.descendant(of: chipElement, matching: find.byType(Container)).first,
  );
  final decoration = container.decoration;
  if (decoration is BoxDecoration) return decoration.color;
  return container.color;
}

Future<void> _pumpTheme(
  WidgetTester tester, {
  required ThemeData theme,
  required Widget child,
  LocalAppStore? store,
  double textScale = 1.0,
}) async {
  await tester.pumpWidget(
    _wrap(theme: theme, child: child, store: store, textScale: textScale),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('StatusChip.resolveBackground / resolveForeground', () {
    test('tema claro preserva tokens semânticos claros', () {
      expect(
        StatusChip.resolveBackground(AppColors.successBg, false),
        AppColors.successBg,
      );
      expect(
        StatusChip.resolveForeground(AppColors.success, false),
        AppColors.success,
      );
      expect(
        StatusChip.resolveBackground(AppColors.dangerBg, false),
        AppColors.dangerBg,
      );
      expect(
        StatusChip.resolveForeground(AppColors.danger, false),
        AppColors.danger,
      );
    });

    test('tema escuro mapeia fundos claros para pares *BgDark', () {
      expect(
        StatusChip.resolveBackground(AppColors.successBg, true),
        AppColors.successBgDark,
      );
      expect(
        StatusChip.resolveBackground(AppColors.warningBg, true),
        AppColors.warningBgDark,
      );
      expect(
        StatusChip.resolveBackground(AppColors.dangerBg, true),
        AppColors.dangerBgDark,
      );
      expect(
        StatusChip.resolveBackground(AppColors.infoBg, true),
        AppColors.infoBgDark,
      );
      expect(
        StatusChip.resolveBackground(null, true),
        AppColors.surfaceElevatedDark,
      );
    });

    test('tema escuro usa foregrounds claros semânticos', () {
      expect(
        StatusChip.resolveForeground(AppColors.success, true),
        AppColors.successLight,
      );
      expect(
        StatusChip.resolveForeground(AppColors.warning, true),
        AppColors.warningLight,
      );
      expect(
        StatusChip.resolveForeground(AppColors.danger, true),
        AppColors.dangerLight,
      );
      expect(
        StatusChip.resolveForeground(AppColors.info, true),
        AppColors.infoLight,
      );
    });
  });

  group('StatusChip widgets', () {
    testWidgets('finance paid — claro e escuro com contraste coerente', (
      tester,
    ) async {
      await _pumpTheme(
        tester,
        theme: AppTheme.light,
        child: StatusChip.finance(FinancialStatus.paid),
      );
      expect(_chipBackground(tester), AppColors.successBg);
      expect(
        _labelStyle(tester, FinancialStatus.paid.label)?.color,
        AppColors.success,
      );
      expect(_labelStyle(tester, FinancialStatus.paid.label)?.fontSize, 12);

      await _pumpTheme(
        tester,
        theme: AppTheme.dark,
        child: StatusChip.finance(FinancialStatus.paid),
      );
      expect(_chipBackground(tester), AppColors.successBgDark);
      expect(
        _labelStyle(tester, FinancialStatus.paid.label)?.color,
        AppColors.successLight,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('finance unpaid / partial / overpaid nos dois temas', (
      tester,
    ) async {
      final cases = <(FinancialStatus, Color, Color, Color, Color)>[
        (
          FinancialStatus.unpaid,
          AppColors.dangerBg,
          AppColors.danger,
          AppColors.dangerBgDark,
          AppColors.dangerLight,
        ),
        (
          FinancialStatus.partial,
          AppColors.warningBg,
          AppColors.warning,
          AppColors.warningBgDark,
          AppColors.warningLight,
        ),
        (
          FinancialStatus.overpaid,
          AppColors.infoBg,
          AppColors.info,
          AppColors.infoBgDark,
          AppColors.infoLight,
        ),
      ];

      for (final c in cases) {
        await _pumpTheme(
          tester,
          theme: AppTheme.light,
          child: StatusChip.finance(c.$1),
        );
        expect(_chipBackground(tester), c.$2);
        expect(_labelStyle(tester, c.$1.label)?.color, c.$3);

        await _pumpTheme(
          tester,
          theme: AppTheme.dark,
          child: StatusChip.finance(c.$1),
        );
        expect(_chipBackground(tester), c.$4);
        expect(_labelStyle(tester, c.$1.label)?.color, c.$5);
      }
    });

    testWidgets('lifecycle open / inProgress nos dois temas', (tester) async {
      await _pumpTheme(
        tester,
        theme: AppTheme.light,
        child: StatusChip.eventLifecycle(EventLifecycle.open),
      );
      expect(_chipBackground(tester), AppColors.infoBg);
      expect(
        _labelStyle(tester, EventLifecycle.open.label)?.color,
        AppColors.info,
      );

      await _pumpTheme(
        tester,
        theme: AppTheme.dark,
        child: StatusChip.eventLifecycle(EventLifecycle.inProgress),
      );
      expect(_chipBackground(tester), AppColors.successBgDark);
      expect(
        _labelStyle(tester, EventLifecycle.inProgress.label)?.color,
        AppColors.successLight,
      );
    });

    testWidgets('escala de texto ampliada sem overflow', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await _pumpTheme(
        tester,
        theme: AppTheme.dark,
        textScale: 1.5,
        child: StatusChip.finance(FinancialStatus.paid),
      );
      expect(tester.takeException(), isNull);
      expect(find.text(FinancialStatus.paid.label), findsOneWidget);
    });
  });

  group('StaffBadge', () {
    test('colorsFor usa pares light/dark corretos', () {
      final captainLight = StaffBadge.colorsFor(
        UserRole.captain,
        isDark: false,
      );
      expect(captainLight.background, AppColors.captainBadgeBgLight);
      expect(captainLight.foreground, AppColors.captainBadgeFgLight);

      final captainDark = StaffBadge.colorsFor(UserRole.captain, isDark: true);
      expect(captainDark.background, AppColors.captainBadgeBgDark);
      expect(captainDark.foreground, AppColors.captainBadgeFgDark);

      final helperDark = StaffBadge.colorsFor(
        UserRole.captainHelper,
        isDark: true,
      );
      expect(helperDark.background, AppColors.helperBadgeBgDark);
      expect(helperDark.foreground, AppColors.helperBadgeFgDark);
    });

    testWidgets('capitão e ajudante nos dois temas com tipografia ≥12', (
      tester,
    ) async {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        final isDark = theme.brightness == Brightness.dark;
        await _pumpTheme(
          tester,
          theme: theme,
          child: const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              StaffBadge(role: UserRole.captain),
              StaffBadge(role: UserRole.captainHelper, compact: true),
            ],
          ),
        );

        final captainStyle = _labelStyle(tester, 'CAPITÃO')!;
        final helperStyle = _labelStyle(tester, 'AJUDANTE DO CAPITÃO')!;
        expect(captainStyle.fontSize, 13);
        expect(helperStyle.fontSize, 12);
        expect(captainStyle.fontSize!, greaterThanOrEqualTo(12));
        expect(helperStyle.fontSize!, greaterThanOrEqualTo(12));
        expect(
          captainStyle.color,
          StaffBadge.colorsFor(UserRole.captain, isDark: isDark).foreground,
        );
        expect(
          helperStyle.color,
          StaffBadge.colorsFor(
            UserRole.captainHelper,
            isDark: isDark,
          ).foreground,
        );
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('coordenador não renderiza badge', (tester) async {
      await _pumpTheme(
        tester,
        theme: AppTheme.light,
        child: const StaffBadge(role: UserRole.coordinator),
      );
      expect(find.text('CAPITÃO'), findsNothing);
    });
  });

  group('DemoBanner', () {
    test('persistErrorColors usa dangerLight no escuro', () {
      final light = DemoBanner.persistErrorColors(false);
      expect(light.background, AppColors.dangerBg);
      expect(light.foreground, AppColors.danger);

      final dark = DemoBanner.persistErrorColors(true);
      expect(dark.background, AppColors.dangerBgDark);
      expect(dark.foreground, AppColors.dangerLight);
      expect(dark.foreground, isNot(AppColors.danger));
    });

    testWidgets('modo local — cores coerentes claro/escuro', (tester) async {
      final store = LocalAppStore();
      const label =
          'Modo local — dados neste dispositivo (sem sincronização com nuvem)';

      await _pumpTheme(
        tester,
        theme: AppTheme.light,
        store: store,
        child: const DemoBanner(),
      );
      expect(_labelStyle(tester, label)?.color, AppColors.brandDark);

      await _pumpTheme(
        tester,
        theme: AppTheme.dark,
        store: store,
        child: const DemoBanner(),
      );
      expect(_labelStyle(tester, label)?.color, AppColors.brandLight);
      expect(tester.takeException(), isNull);
    });

    testWidgets('strip de erro de persistência — contraste no escuro', (
      tester,
    ) async {
      const message = 'Falha de gravação simulada';
      final store = _StoreWithPersistError(message);

      await _pumpTheme(
        tester,
        theme: AppTheme.dark,
        store: store,
        child: const DemoBanner(),
      );

      expect(_labelStyle(tester, message)?.color, AppColors.dangerLight);
      expect(
        tester.widget<Icon>(find.byIcon(Icons.save_outlined)).color,
        AppColors.dangerLight,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('escala 1.4 sem overflow no banner', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await _pumpTheme(
        tester,
        theme: AppTheme.dark,
        store: LocalAppStore(),
        textScale: 1.4,
        child: const DemoBanner(),
      );
      expect(tester.takeException(), isNull);
    });
  });
}
