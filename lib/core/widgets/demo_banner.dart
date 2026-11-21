import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';

class DemoBanner extends ConsumerWidget {
  const DemoBanner({super.key});

  /// Cores do strip de erro de persistência — pares coerentes por tema.
  static ({Color background, Color foreground}) persistErrorColors(
    bool isDark,
  ) {
    return (
      background: isDark ? AppColors.dangerBgDark : AppColors.dangerBg,
      foreground: isDark ? AppColors.dangerLight : AppColors.danger,
    );
  }

  /// Cores do aviso de modo local.
  static ({Color background, Color foreground, Color border}) localModeColors(
    bool isDark,
  ) {
    return (
      background: isDark
          ? AppColors.brandLight.withValues(alpha: 0.12)
          : AppColors.brandSubtle,
      foreground: isDark ? AppColors.brandLight : AppColors.brandDark,
      border: isDark
          ? AppColors.brandLight.withValues(alpha: 0.28)
          : AppColors.brand.withValues(alpha: 0.12),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final persistError = ref.watch(
      localStoreProvider.select((s) => s.lastPersistError),
    );
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final local = localModeColors(isDark);
    final bodyStyle =
        theme.textTheme.bodySmall?.copyWith(
          fontWeight: FontWeight.w500,
          height: 1.35,
        ) ??
        const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w500,
          height: 1.35,
        );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            color: local.background,
            border: Border(bottom: BorderSide(color: local.border)),
          ),
          child: Row(
            children: [
              Icon(
                Icons.offline_bolt_rounded,
                size: 16,
                color: local.foreground,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  'Modo local — dados neste dispositivo (sem sincronização com nuvem)',
                  style: bodyStyle.copyWith(color: local.foreground),
                ),
              ),
            ],
          ),
        ),
        if (persistError != null)
          Builder(
            builder: (context) {
              final error = persistErrorColors(isDark);
              return Container(
                color: error.background,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.sm,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.save_outlined,
                      color: error.foreground,
                      size: 16,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        persistError,
                        style: bodyStyle.copyWith(color: error.foreground),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Dispensar',
                      icon: Icon(
                        Icons.close,
                        size: 16,
                        color: error.foreground,
                      ),
                      padding: const EdgeInsets.all(4),
                      constraints: const BoxConstraints(
                        minWidth: 28,
                        minHeight: 28,
                      ),
                      onPressed: () =>
                          ref.read(localStoreProvider).clearPersistError(),
                    ),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }
}
