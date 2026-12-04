import '../../app/operational_ui_boundary.dart';
import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../../domain/models.dart';

// ─────────────────────────────────────────────────────────────────────────────
// StatusChip — chip semântico de estado
// ─────────────────────────────────────────────────────────────────────────────

class StatusChip extends StatelessWidget {
  final String label;
  final Color? background;
  final Color? foreground;
  final IconData? icon;

  const StatusChip({
    super.key,
    required this.label,
    this.background,
    this.foreground,
    this.icon,
  });

  factory StatusChip.finance(FinancialStatus status) {
    return switch (status) {
      FinancialStatus.paid => StatusChip(
        label: status.label,
        background: AppColors.successBg,
        foreground: AppColors.success,
        icon: Icons.check_circle_outline_rounded,
      ),
      FinancialStatus.partial => StatusChip(
        label: status.label,
        background: AppColors.warningBg,
        foreground: AppColors.warning,
        icon: Icons.schedule_rounded,
      ),
      FinancialStatus.unpaid => StatusChip(
        label: status.label,
        background: AppColors.dangerBg,
        foreground: AppColors.danger,
        icon: Icons.error_outline_rounded,
      ),
      FinancialStatus.overpaid => StatusChip(
        label: status.label,
        background: AppColors.infoBg,
        foreground: AppColors.info,
        icon: Icons.arrow_upward_rounded,
      ),
      FinancialStatus.notApplicable => const StatusChip(label: 'N/A'),
    };
  }

  factory StatusChip.eventLifecycle(EventLifecycle lc) {
    return switch (lc) {
      EventLifecycle.draft => const StatusChip(
        label: 'Rascunho',
        icon: Icons.edit_note_rounded,
      ),
      EventLifecycle.open => StatusChip(
        label: lc.label,
        background: AppColors.infoBg,
        foreground: AppColors.info,
        icon: Icons.lock_open_rounded,
      ),
      EventLifecycle.inProgress => StatusChip(
        label: lc.label,
        background: AppColors.successBg,
        foreground: AppColors.success,
        icon: Icons.play_circle_outline_rounded,
      ),
      EventLifecycle.completed => const StatusChip(
        label: 'Concluído',
        icon: Icons.done_all_rounded,
      ),
    };
  }

  /// Mapeia tokens semânticos claros → pares escuros (evita fundo claro no dark).
  static Color resolveBackground(Color? background, bool isDark) {
    if (background == null) {
      return isDark ? AppColors.surfaceElevatedDark : AppColors.surfaceElevated;
    }
    if (!isDark) return background;
    if (background == AppColors.successBg ||
        background == AppColors.successBgDark) {
      return AppColors.successBgDark;
    }
    if (background == AppColors.warningBg ||
        background == AppColors.warningBgDark) {
      return AppColors.warningBgDark;
    }
    if (background == AppColors.dangerBg ||
        background == AppColors.dangerBgDark) {
      return AppColors.dangerBgDark;
    }
    if (background == AppColors.infoBg || background == AppColors.infoBgDark) {
      return AppColors.infoBgDark;
    }
    return AppColors.surfaceElevatedDark;
  }

  static Color resolveForeground(Color? foreground, bool isDark) {
    final fallback = isDark
        ? AppColors.textPrimaryDark
        : AppColors.textSecondaryLight;
    final color = foreground ?? fallback;
    if (!isDark) return color;
    if (color == AppColors.success || color == AppColors.successLight) {
      return AppColors.successLight;
    }
    if (color == AppColors.warning || color == AppColors.warningLight) {
      return AppColors.warningLight;
    }
    if (color == AppColors.danger || color == AppColors.dangerLight) {
      return AppColors.dangerLight;
    }
    if (color == AppColors.info ||
        color == AppColors.infoLight ||
        color == AppColors.brand ||
        color == AppColors.brandLight) {
      return AppColors.infoLight;
    }
    return color;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final bg = resolveBackground(background, isDark);
    final fg = resolveForeground(foreground, isDark);
    final labelStyle =
        theme.textTheme.labelMedium?.copyWith(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: fg,
          letterSpacing: 0.2,
          height: 1.25,
        ) ??
        TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: fg,
          letterSpacing: 0.2,
          height: 1.25,
        );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: fg),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text(
              label,
              style: labelStyle,
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// StaffBadge — distintivo destacado e contrastante para Capitão e Ajudante
// ─────────────────────────────────────────────────────────────────────────────

class StaffBadge extends StatelessWidget {
  final UserRole role;
  final bool compact;

  const StaffBadge({super.key, required this.role, this.compact = false});

  /// Pares de contraste oficialmente definidos para capitão / ajudante.
  static ({Color background, Color foreground}) colorsFor(
    UserRole role, {
    required bool isDark,
  }) {
    final isCaptain = role == UserRole.captain;
    if (isCaptain) {
      return (
        background: isDark
            ? AppColors.captainBadgeBgDark
            : AppColors.captainBadgeBgLight,
        foreground: isDark
            ? AppColors.captainBadgeFgDark
            : AppColors.captainBadgeFgLight,
      );
    }
    return (
      background: isDark
          ? AppColors.helperBadgeBgDark
          : AppColors.helperBadgeBgLight,
      foreground: isDark
          ? AppColors.helperBadgeFgDark
          : AppColors.helperBadgeFgLight,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (role != UserRole.captain && role != UserRole.captainHelper) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isCaptain = role == UserRole.captain;
    final palette = colorsFor(role, isDark: isDark);
    final bg = palette.background;
    final fg = palette.foreground;

    final label = isCaptain ? 'CAPITÃO' : 'AJUDANTE DO CAPITÃO';
    final icon = isCaptain ? Icons.shield_rounded : Icons.support_agent_rounded;
    // Compacto: 12; padrão: 12–13 — sem microtipografia (<12).
    final fontSize = compact ? 12.0 : 13.0;
    final iconSize = compact ? 12.0 : 14.0;
    final labelStyle =
        theme.textTheme.labelMedium?.copyWith(
          fontSize: fontSize,
          fontWeight: FontWeight.w700,
          color: fg,
          letterSpacing: 0.3,
          height: 1.25,
        ) ??
        TextStyle(
          fontSize: fontSize,
          fontWeight: FontWeight.w700,
          color: fg,
          letterSpacing: 0.3,
          height: 1.25,
        );

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 3 : 4,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
        border: Border.all(color: fg.withValues(alpha: 0.45), width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: iconSize, color: fg),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              style: labelStyle,
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
            ),
          ),
        ],
      ),
    );
  }
}

// Alias de compatibilidade
typedef TagChip = StatusChip;

// ─────────────────────────────────────────────────────────────────────────────
// EmptyState — estado vazio padronizado
// ─────────────────────────────────────────────────────────────────────────────

class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;

  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(AppSpacing.lg),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(AppSpacing.radiusXl),
              ),
              child: Icon(icon, size: 40, color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              title,
              style: Theme.of(context).textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            if (subtitle != null) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                subtitle!,
                textAlign: TextAlign.center,
                style: Theme.of(
                  context,
                ).textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: AppSpacing.lg),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// CapacityBar — barra de lotação
// ─────────────────────────────────────────────────────────────────────────────

class CapacityBar extends StatelessWidget {
  final double ratio;
  final String label;
  final String trailing;

  const CapacityBar({
    super.key,
    required this.ratio,
    required this.label,
    required this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isFull = ratio >= 1.0;
    final barColor = isFull ? AppColors.danger : AppColors.brand;

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                ),
              ),
              Text(
                trailing,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: isFull ? AppColors.danger : cs.onSurface,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
            child: LinearProgressIndicator(
              value: ratio.clamp(0, 1),
              minHeight: 6,
              backgroundColor: cs.outlineVariant,
              valueColor: AlwaysStoppedAnimation<Color>(barColor),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// SectionHeader — cabeçalho de seção
// ─────────────────────────────────────────────────────────────────────────────

class SectionHeader extends StatelessWidget {
  final String title;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;

  const SectionHeader({
    super.key,
    required this.title,
    this.trailing,
    this.padding = const EdgeInsets.only(bottom: AppSpacing.sm),
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Row(
        children: [
          Expanded(
            child: Text(title, style: Theme.of(context).textTheme.titleSmall),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// MetricCard — cartão de indicador numérico
// ─────────────────────────────────────────────────────────────────────────────

class MetricCard extends StatelessWidget {
  final String label;
  final String value;
  final Color? accentColor;
  final IconData? icon;
  final String? subtitle;

  const MetricCard({
    super.key,
    required this.label,
    required this.value,
    this.accentColor,
    this.icon,
    this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = accentColor ?? AppColors.brand;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final width = MediaQuery.sizeOf(context).width;
    // Ícones um pouco maiores no mobile, sem alterar a estrutura do card.
    final iconSize = width < 480 ? 22.0 : (width < 768 ? 20.0 : 18.0);
    final iconPad = width < 480 ? 8.0 : 7.0;

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
        borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        border: Border.all(
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Ícone acima do rótulo: evita truncar "Esperado/Recebido/Pendente"
          // quando o card fica estreito em Row (ex.: 430px com 3 colunas).
          if (icon != null) ...[
            Container(
              key: const ValueKey('metric-card-icon'),
              padding: EdgeInsets.all(iconPad),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
              ),
              child: Icon(icon, size: iconSize, color: color),
            ),
            const SizedBox(height: AppSpacing.xs),
          ],
          Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            maxLines: 2,
            softWrap: true,
          ),
          const SizedBox(height: AppSpacing.sm),
          // Valores longos podem reduzir levemente; rótulos não usam FittedBox.
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                color: color,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 2),
            Text(
              subtitle!,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              maxLines: 2,
              softWrap: true,
            ),
          ],
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// ContentCard — cartão de conteúdo genérico
// ─────────────────────────────────────────────────────────────────────────────

class ContentCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final VoidCallback? onTap;
  final Color? borderColor;

  const ContentCard({
    super.key,
    required this.child,
    this.padding,
    this.onTap,
    this.borderColor,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final border =
        borderColor ?? (isDark ? AppColors.borderDark : AppColors.borderLight);

    final card = Container(
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
        borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        border: Border.all(color: border),
      ),
      padding: padding ?? const EdgeInsets.all(AppSpacing.md),
      child: child,
    );

    if (onTap == null) return card;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        child: card,
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// AppDivider — divisor padronizado
// ─────────────────────────────────────────────────────────────────────────────

class AppDivider extends StatelessWidget {
  final double indent;
  const AppDivider({super.key, this.indent = 0});

  @override
  Widget build(BuildContext context) {
    return Divider(
      height: 1,
      thickness: 1,
      indent: indent,
      endIndent: 0,
      color: Theme.of(context).colorScheme.outlineVariant,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Helpers de stores result
// ─────────────────────────────────────────────────────────────────────────────

Future<void> showStoreMessage(BuildContext context, dynamic result) async {
  if ((!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
  final bool isOk = result is String ? true : (result?.ok as bool? ?? true);
  final message = result is String
      ? result
      : (result?.message as String? ?? 'Operação concluída.');
  ScaffoldMessenger.of(context).hideCurrentSnackBar();
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
      backgroundColor: isOk ? null : AppColors.danger,
      duration: Duration(seconds: isOk ? 2 : 4),
    ),
  );
}

Future<bool> confirmDialog(
  BuildContext context,
  String message, {
  String? title,
}) async {
  if (!OperationalUiBoundary.isCurrent(context)) return false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title ?? 'Confirmar ação'),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Confirmar'),
        ),
      ],
    ),
  );
  return context.mounted && OperationalUiBoundary.isCurrent(context) && (ok ?? false);
}
