import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/utils/payment_destination_planner.dart';

/// Confirmação visual compacta do plano de destinação (Etapa 2.7).
class PaymentDestinationBanner extends StatelessWidget {
  final PaymentDestinationPlan plan;

  const PaymentDestinationBanner({super.key, required this.plan});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = plan.primaryMessage;
    final excess = plan.excessDetailMessage;
    if (primary == null && excess == null) return const SizedBox.shrink();

    final Color accent;
    final IconData icon;
    switch (plan.mode) {
      case PaymentDestinationMode.autoComplete:
        accent = AppColors.success;
        icon = Icons.check_circle_outline_rounded;
      case PaymentDestinationMode.autoCoverPending:
        accent = AppColors.warning;
        icon = Icons.info_outline_rounded;
      case PaymentDestinationMode.excessOnly:
        accent = AppColors.warning;
        icon = Icons.info_outline_rounded;
      case PaymentDestinationMode.requireExplicit:
        accent = plan.hasAmbiguousHistory ? AppColors.info : AppColors.primary;
        icon = plan.hasAmbiguousHistory
            ? Icons.help_outline_rounded
            : Icons.person_search_outlined;
      case PaymentDestinationMode.none:
        return const SizedBox.shrink();
    }

    return Container(
      key: const ValueKey('payment-destination-banner'),
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: accent, size: 20),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (primary != null)
                  Text(
                    primary,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: accent,
                    ),
                  ),
                if (excess != null) ...[
                  if (primary != null) const SizedBox(height: 2),
                  Text(
                    excess,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: AppColors.warning,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
