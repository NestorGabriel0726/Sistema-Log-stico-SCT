import 'package:flutter/material.dart';

import '../core/theme/app_colors.dart';
import '../core/theme/app_spacing.dart';

/// Tela de bloqueio quando o backend remoto foi solicitado e falhou.
class BackendConfigurationErrorPage extends StatelessWidget {
  final String message;

  const BackendConfigurationErrorPage({super.key, required this.message});

  static ({Color background, Color foreground}) warningColors(bool isDark) {
    return (
      background: isDark ? AppColors.warningBgDark : AppColors.warningBg,
      foreground: isDark ? AppColors.warningLight : AppColors.warning,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final warning = warningColors(isDark);
    final errorIcon = isDark ? AppColors.dangerLight : AppColors.danger;

    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 500),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(Icons.cloud_off_rounded, size: 64, color: errorIcon),
                const SizedBox(height: AppSpacing.lg),
                Text(
                  'Falha de Configuração do Backend',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: AppSpacing.xl),
                Card(
                  color: warning.background,
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    child: Row(
                      children: [
                        Icon(Icons.shield_outlined, color: warning.foreground),
                        const SizedBox(width: AppSpacing.md),
                        Expanded(
                          child: Text(
                            'A gravação local silenciosa foi desativada para proteger a integridade dos seus dados em nuvem.',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: warning.foreground,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
