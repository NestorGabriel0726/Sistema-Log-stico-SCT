import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';

/// Cores da caixa de advertência financeira no diálogo de exclusão.
({Color background, Color foreground}) eventDeletionWarningColors(bool isDark) {
  return (
    background: isDark ? AppColors.warningBgDark : AppColors.warningBg,
    foreground: isDark ? AppColors.warningLight : AppColors.warning,
  );
}
