import 'package:flutter/material.dart';

import 'app_colors.dart';
import 'app_spacing.dart';

abstract class AppTheme {
  // ─── Paleta claro ────────────────────────────────────────────────────────
  static final _colorSchemeLight = ColorScheme(
    brightness: Brightness.light,
    primary: AppColors.brand,
    onPrimary: Colors.white,
    primaryContainer: AppColors.brandSubtle,
    onPrimaryContainer: AppColors.brandDark,
    secondary: AppColors.accent,
    onSecondary: Colors.white,
    secondaryContainer: const Color(0xFFE6F4F3),
    onSecondaryContainer: const Color(0xFF0D4A44),
    tertiary: AppColors.warning,
    onTertiary: Colors.white,
    error: AppColors.danger,
    onError: Colors.white,
    errorContainer: AppColors.dangerBg,
    onErrorContainer: AppColors.danger,
    surface: AppColors.surfaceLight,
    onSurface: AppColors.textPrimaryLight,
    onSurfaceVariant: AppColors.textSecondaryLight,
    outline: AppColors.borderLight,
    outlineVariant: AppColors.borderMuted,
    surfaceContainerHighest: AppColors.surfaceElevated,
    surfaceContainerHigh: AppColors.surfaceElevated,
    surfaceContainer: AppColors.canvasLight,
    surfaceContainerLow: AppColors.canvasLight,
    surfaceContainerLowest: Colors.white,
    scrim: const Color(0x44000000),
    inverseSurface: AppColors.surfaceDark,
    onInverseSurface: AppColors.textPrimaryDark,
    inversePrimary: AppColors.brandLight,
  );

  // ─── Paleta escura ────────────────────────────────────────────────────────
  static final _colorSchemeDark = ColorScheme(
    brightness: Brightness.dark,
    primary: AppColors.brandLight,
    onPrimary: Colors.white,
    primaryContainer: const Color(0xFF0E3568),
    onPrimaryContainer: AppColors.brandLight,
    secondary: const Color(0xFF47B5AA),
    onSecondary: Colors.white,
    secondaryContainer: const Color(0xFF0C302C),
    onSecondaryContainer: const Color(0xFF7FD9D0),
    tertiary: const Color(0xFFE09A40),
    onTertiary: Colors.white,
    error: const Color(0xFFE07070),
    onError: Colors.white,
    errorContainer: AppColors.dangerBgDark,
    onErrorContainer: const Color(0xFFE07070),
    surface: AppColors.surfaceDark,
    onSurface: AppColors.textPrimaryDark,
    onSurfaceVariant: AppColors.textSecondaryDark,
    outline: AppColors.borderDark,
    outlineVariant: AppColors.borderMutedDark,
    surfaceContainerHighest: AppColors.surfaceElevatedDark,
    surfaceContainerHigh: AppColors.surfaceElevatedDark,
    surfaceContainer: AppColors.canvasDark,
    surfaceContainerLow: AppColors.canvasDark,
    surfaceContainerLowest: const Color(0xFF0A1220),
    scrim: const Color(0x88000000),
    inverseSurface: AppColors.surfaceLight,
    onInverseSurface: AppColors.textPrimaryLight,
    inversePrimary: AppColors.brand,
  );

  static ThemeData get light => _build(Brightness.light);
  static ThemeData get dark => _build(Brightness.dark);

  /// Refine um estilo Inter preservando família, cor e demais propriedades.
  static TextStyle _refine(
    TextStyle? style, {
    required double fontSize,
    FontWeight? fontWeight,
    double? letterSpacing,
    double? height,
    Color? color,
  }) {
    assert(style != null, 'TextTheme base deve fornecer o estilo Inter.');
    return style!.copyWith(
      fontSize: fontSize,
      fontWeight: fontWeight ?? style.fontWeight,
      letterSpacing: letterSpacing ?? style.letterSpacing,
      height: height ?? style.height,
      color: color ?? style.color,
    );
  }

  /// Aplica a família Inter preservando as cores já presentes em [base].
  ///
  /// A tipografia é definida via `fontFamily` + `copyWith` (não via
  /// `GoogleFonts.inter(fontSize: …)`), para não descartar cores do
  /// ColorScheme. O carregamento do arquivo Inter fica em `main.dart`
  /// (`GoogleFonts.pendingFonts`), desacoplado da construção do ThemeData.
  static TextTheme _interTextTheme(TextTheme base) {
    return base.apply(fontFamily: 'Inter');
  }

  /// Constrói o TextTheme com Inter sem descartar cores do ColorScheme.
  ///
  /// Fluxo: ThemeData gera estilos com cores do scheme →
  /// `_interTextTheme` aplica a família preservando cores →
  /// `_refine` ajusta tamanho/peso via `copyWith` (não recria do zero).
  static TextTheme _buildTextTheme(TextTheme base, ColorScheme cs) {
    final inter = _interTextTheme(base);

    return inter.copyWith(
      displayLarge: _refine(
        inter.displayLarge,
        fontSize: 57,
        fontWeight: FontWeight.w300,
        letterSpacing: -0.25,
        height: 1.12,
        color: cs.onSurface,
      ),
      displayMedium: _refine(
        inter.displayMedium,
        fontSize: 45,
        fontWeight: FontWeight.w300,
        height: 1.16,
        color: cs.onSurface,
      ),
      displaySmall: _refine(
        inter.displaySmall,
        fontSize: 36,
        fontWeight: FontWeight.w300,
        height: 1.22,
        color: cs.onSurface,
      ),
      headlineLarge: _refine(
        inter.headlineLarge,
        fontSize: 32,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.5,
        height: 1.25,
        color: cs.onSurface,
      ),
      headlineMedium: _refine(
        inter.headlineMedium,
        fontSize: 28,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.25,
        height: 1.29,
        color: cs.onSurface,
      ),
      headlineSmall: _refine(
        inter.headlineSmall,
        fontSize: 24,
        fontWeight: FontWeight.w600,
        height: 1.33,
        color: cs.onSurface,
      ),
      // Título de tela / destaque — faixa 20–22
      titleLarge: _refine(
        inter.titleLarge,
        fontSize: 21,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.1,
        height: 1.3,
        color: cs.onSurface,
      ),
      // Título de seção — faixa 16–17
      titleMedium: _refine(
        inter.titleMedium,
        fontSize: 16,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.1,
        height: 1.35,
        color: cs.onSurface,
      ),
      titleSmall: _refine(
        inter.titleSmall,
        fontSize: 16,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.1,
        height: 1.35,
        color: cs.onSurface,
      ),
      // Corpo principal — 14–16
      bodyLarge: _refine(
        inter.bodyLarge,
        fontSize: 16,
        fontWeight: FontWeight.w400,
        letterSpacing: 0.15,
        height: 1.45,
        color: cs.onSurface,
      ),
      bodyMedium: _refine(
        inter.bodyMedium,
        fontSize: 14,
        fontWeight: FontWeight.w400,
        letterSpacing: 0.25,
        height: 1.45,
        color: cs.onSurface,
      ),
      // Texto secundário — 13
      bodySmall: _refine(
        inter.bodySmall,
        fontSize: 13,
        fontWeight: FontWeight.w400,
        letterSpacing: 0.3,
        height: 1.4,
        color: cs.onSurfaceVariant,
      ),
      // Labels / legendas — mínimo 12
      labelLarge: _refine(
        inter.labelLarge,
        fontSize: 14,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.1,
        height: 1.35,
        color: cs.onSurface,
      ),
      labelMedium: _refine(
        inter.labelMedium,
        fontSize: 12,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.4,
        height: 1.35,
        color: cs.onSurfaceVariant,
      ),
      labelSmall: _refine(
        inter.labelSmall,
        fontSize: 12,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.4,
        height: 1.35,
        color: cs.onSurfaceVariant,
      ),
    );
  }

  static ThemeData _build(Brightness brightness) {
    final isLight = brightness == Brightness.light;
    final cs = isLight ? _colorSchemeLight : _colorSchemeDark;

    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: cs,
      scaffoldBackgroundColor: isLight
          ? AppColors.canvasLight
          : AppColors.canvasDark,
    );

    final textTheme = _buildTextTheme(base.textTheme, cs);

    return base.copyWith(
      textTheme: textTheme,
      primaryTextTheme: _buildTextTheme(base.primaryTextTheme, cs),

      // ─── AppBar ───────────────────────────────────────────────────────────
      appBarTheme: AppBarTheme(
        backgroundColor: cs.surface,
        foregroundColor: cs.onSurface,
        elevation: 0,
        scrolledUnderElevation: 1,
        shadowColor: cs.outline.withValues(alpha: 0.5),
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
        titleTextStyle: _refine(
          textTheme.titleLarge,
          fontSize: 20,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.1,
          color: cs.onSurface,
        ),
        iconTheme: IconThemeData(color: cs.onSurfaceVariant),
      ),

      // ─── Card ─────────────────────────────────────────────────────────────
      cardTheme: CardThemeData(
        color: cs.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
          side: BorderSide(color: cs.outline, width: 1),
        ),
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
      ),

      // ─── Botões ───────────────────────────────────────────────────────────
      // primary do ColorScheme já é brand (claro) / brandLight (escuro).
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: cs.primary,
          foregroundColor: cs.onPrimary,
          disabledBackgroundColor: cs.onSurface.withValues(alpha: 0.12),
          disabledForegroundColor: cs.onSurface.withValues(alpha: 0.38),
          minimumSize: const Size(88, 44),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          ),
          textStyle: textTheme.labelLarge?.copyWith(color: cs.onPrimary),
          elevation: 0,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: cs.primary,
          foregroundColor: cs.onPrimary,
          disabledBackgroundColor: cs.onSurface.withValues(alpha: 0.12),
          disabledForegroundColor: cs.onSurface.withValues(alpha: 0.38),
          minimumSize: const Size(88, 44),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          ),
          textStyle: textTheme.labelLarge?.copyWith(color: cs.onPrimary),
          elevation: 0,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: cs.primary,
          disabledForegroundColor: cs.onSurface.withValues(alpha: 0.38),
          minimumSize: const Size(88, 44),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          ),
          side: BorderSide(color: cs.primary),
          textStyle: textTheme.labelLarge?.copyWith(color: cs.primary),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: cs.primary,
          disabledForegroundColor: cs.onSurface.withValues(alpha: 0.38),
          minimumSize: const Size(64, 36),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
          ),
          textStyle: textTheme.labelLarge?.copyWith(color: cs.primary),
        ),
      ),

      // ─── FAB ──────────────────────────────────────────────────────────────
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: cs.primary,
        foregroundColor: cs.onPrimary,
        elevation: 2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        ),
      ),

      // ─── Input ───────────────────────────────────────────────────────────
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isLight
            ? AppColors.surfaceLight
            : AppColors.surfaceElevatedDark,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          borderSide: BorderSide(color: cs.outline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          borderSide: BorderSide(color: cs.outline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          borderSide: BorderSide(color: cs.primary, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          borderSide: BorderSide(color: cs.error),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          borderSide: BorderSide(color: cs.error, width: 2),
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 12,
        ),
        labelStyle: textTheme.bodyMedium?.copyWith(
          color: cs.onSurfaceVariant,
          fontWeight: FontWeight.w500,
        ),
        hintStyle: textTheme.bodyMedium?.copyWith(
          color: isLight ? AppColors.textMutedLight : AppColors.textMutedDark,
        ),
        floatingLabelStyle: textTheme.bodyMedium?.copyWith(
          color: cs.primary,
          fontWeight: FontWeight.w500,
        ),
        isDense: false,
      ),

      // ─── Navigation bar (mobile) ──────────────────────────────────────────
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: cs.surface,
        indicatorColor: cs.primary.withValues(alpha: 0.12),
        height: 68,
        elevation: 0,
        shadowColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        iconTheme: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return IconThemeData(color: cs.primary, size: 22);
          }
          return IconThemeData(color: cs.onSurfaceVariant, size: 22);
        }),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return textTheme.labelMedium!.copyWith(
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? cs.primary : cs.onSurfaceVariant,
          );
        }),
      ),

      // ─── Navigation rail (desktop) ────────────────────────────────────────
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: cs.surface,
        indicatorColor: cs.primary.withValues(alpha: 0.1),
        selectedIconTheme: IconThemeData(color: cs.primary, size: 22),
        unselectedIconTheme: IconThemeData(
          color: cs.onSurfaceVariant,
          size: 22,
        ),
        selectedLabelTextStyle: textTheme.labelMedium?.copyWith(
          fontWeight: FontWeight.w600,
          color: cs.primary,
        ),
        unselectedLabelTextStyle: textTheme.labelMedium?.copyWith(
          fontWeight: FontWeight.w500,
          color: cs.onSurfaceVariant,
        ),
        elevation: 0,
        labelType: NavigationRailLabelType.all,
      ),

      // ─── Divider ─────────────────────────────────────────────────────────
      dividerTheme: DividerThemeData(color: cs.outline, thickness: 1, space: 1),

      // ─── Chip ─────────────────────────────────────────────────────────────
      chipTheme: ChipThemeData(
        backgroundColor: cs.surfaceContainerHighest,
        selectedColor: cs.primary.withValues(alpha: 0.12),
        disabledColor: cs.onSurface.withValues(alpha: 0.08),
        checkmarkColor: cs.primary,
        labelStyle: textTheme.labelMedium?.copyWith(
          fontSize: 13,
          fontWeight: FontWeight.w500,
          color: cs.onSurface,
        ),
        secondaryLabelStyle: textTheme.labelMedium?.copyWith(
          fontSize: 13,
          fontWeight: FontWeight.w500,
          color: cs.primary,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
          side: BorderSide(color: cs.outline),
        ),
        side: BorderSide(color: cs.outline),
        elevation: 0,
        pressElevation: 0,
      ),

      // ─── ListTile ─────────────────────────────────────────────────────────
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xs,
        ),
        minLeadingWidth: 24,
        iconColor: cs.onSurfaceVariant,
        textColor: cs.onSurface,
        titleTextStyle: textTheme.bodyMedium?.copyWith(
          fontWeight: FontWeight.w500,
          color: cs.onSurface,
        ),
        subtitleTextStyle: textTheme.bodySmall?.copyWith(
          color: cs.onSurfaceVariant,
        ),
      ),

      // ─── BottomSheet ──────────────────────────────────────────────────────
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: cs.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppSpacing.radiusXl),
          ),
        ),
        elevation: 4,
        modalBackgroundColor: cs.surface,
        dragHandleColor: cs.outline,
        showDragHandle: true,
      ),

      // ─── Dialog ───────────────────────────────────────────────────────────
      dialogTheme: DialogThemeData(
        backgroundColor: cs.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusXl),
        ),
        elevation: 8,
        titleTextStyle: textTheme.titleLarge?.copyWith(
          fontWeight: FontWeight.w700,
          color: cs.onSurface,
        ),
        contentTextStyle: textTheme.bodyMedium?.copyWith(color: cs.onSurface),
      ),

      // ─── SnackBar ─────────────────────────────────────────────────────────
      snackBarTheme: SnackBarThemeData(
        backgroundColor: isLight
            ? AppColors.textPrimaryLight
            : AppColors.surfaceElevatedDark,
        contentTextStyle: textTheme.bodySmall?.copyWith(
          fontWeight: FontWeight.w500,
          color: AppColors.textPrimaryDark,
        ),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        ),
        elevation: 4,
        actionTextColor: cs.primary,
      ),

      // ─── Switch / Checkbox ────────────────────────────────────────────────
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) {
          if (s.contains(WidgetState.selected)) return cs.onPrimary;
          return cs.onSurfaceVariant;
        }),
        trackColor: WidgetStateProperty.resolveWith((s) {
          if (s.contains(WidgetState.selected)) return cs.primary;
          return cs.outline;
        }),
      ),

      // ─── PopupMenu ────────────────────────────────────────────────────────
      popupMenuTheme: PopupMenuThemeData(
        color: isLight ? AppColors.surfaceLight : AppColors.surfaceElevatedDark,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          side: BorderSide(color: cs.outline),
        ),
        elevation: 4,
        textStyle: textTheme.bodyMedium?.copyWith(color: cs.onSurface),
      ),

      // ─── Progress Indicator ───────────────────────────────────────────────
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: cs.primary,
        linearTrackColor: cs.outline,
        circularTrackColor: cs.outline.withValues(alpha: 0.35),
      ),
    );
  }
}
