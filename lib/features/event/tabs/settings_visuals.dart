import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../domain/models.dart';

/// Cores do badge de papel na equipe (coordenador / demais).
({Color background, Color foreground}) settingsRoleBadgeColors({
  required UserRole role,
  required bool isDark,
}) {
  if (role == UserRole.coordinator) {
    return (
      background: isDark
          ? AppColors.brandLight.withValues(alpha: 0.16)
          : AppColors.brandSubtle,
      foreground: isDark ? AppColors.brandLight : AppColors.brand,
    );
  }
  return (
    background: isDark
        ? AppColors.infoBgDark
        : AppColors.info.withValues(alpha: 0.12),
    foreground: isDark ? AppColors.infoLight : AppColors.info,
  );
}

/// Cores do chip de permissão concedida/negada.
({Color background, Color foreground}) settingsPermissionChipColors({
  required bool isGranted,
  required bool isDark,
  required ColorScheme colorScheme,
}) {
  if (isGranted) {
    return (
      background: isDark ? AppColors.successBgDark : AppColors.successBg,
      foreground: isDark ? AppColors.successLight : AppColors.success,
    );
  }
  return (
    background: colorScheme.surfaceContainerHighest,
    foreground: colorScheme.onSurfaceVariant,
  );
}
