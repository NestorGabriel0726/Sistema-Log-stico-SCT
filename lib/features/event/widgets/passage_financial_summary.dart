import 'package:flutter/material.dart';

import '../../../core/formatters.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/utils/domain_calculations.dart';
import '../../../domain/models.dart';

/// Snapshot financeiro de uma passagem/operação, sempre em centavos inteiros.
@immutable
class PassageFinancialSummaryData {
  final int expectedCents;
  final int previouslyReceivedCents;
  final int receivedNowCents;
  final int payingPassengerCount;
  final int coloPassengerCount;
  final int? dailyFareCents;
  final bool showPassengerCounts;
  final bool showPreviouslyReceived;
  final bool showReceivedNow;

  /// Histórico com pagamentos sem destinação identificável por dia.
  /// Não altera expected/paid; só a apresentação da quitação vs. distribuição.
  final bool hasAmbiguousDayDestination;

  const PassageFinancialSummaryData({
    required this.expectedCents,
    required this.previouslyReceivedCents,
    required this.receivedNowCents,
    this.payingPassengerCount = 0,
    this.coloPassengerCount = 0,
    this.dailyFareCents,
    this.showPassengerCounts = true,
    this.showPreviouslyReceived = true,
    this.showReceivedNow = true,
    this.hasAmbiguousDayDestination = false,
  });

  /// Criação de passagem: ainda não há recebimento anterior.
  factory PassageFinancialSummaryData.forCreate({
    required int expectedCents,
    required int receivedNowCents,
    required int payingPassengerCount,
    required int coloPassengerCount,
    int? dailyFareCents,
  }) {
    return PassageFinancialSummaryData(
      expectedCents: expectedCents,
      previouslyReceivedCents: 0,
      receivedNowCents: receivedNowCents < 0 ? 0 : receivedNowCents,
      payingPassengerCount: payingPassengerCount,
      coloPassengerCount: coloPassengerCount,
      dailyFareCents: dailyFareCents,
      showPassengerCounts: true,
      showPreviouslyReceived: true,
      showReceivedNow: true,
    );
  }

  /// Pagamento adicional sobre uma passagem já existente.
  factory PassageFinancialSummaryData.forAdditionalPayment({
    required int expectedCents,
    required int previouslyReceivedCents,
    required int receivedNowCents,
    int payingPassengerCount = 0,
    int coloPassengerCount = 0,
    bool showPassengerCounts = false,
    bool hasAmbiguousDayDestination = false,
  }) {
    return PassageFinancialSummaryData(
      expectedCents: expectedCents,
      previouslyReceivedCents: previouslyReceivedCents < 0
          ? 0
          : previouslyReceivedCents,
      receivedNowCents: receivedNowCents < 0 ? 0 : receivedNowCents,
      payingPassengerCount: payingPassengerCount,
      coloPassengerCount: coloPassengerCount,
      showPassengerCounts: showPassengerCounts,
      showPreviouslyReceived: true,
      showReceivedNow: true,
      hasAmbiguousDayDestination: hasAmbiguousDayDestination,
    );
  }

  int get totalReceivedCents => previouslyReceivedCents + receivedNowCents;

  int get pendingCents {
    final diff = expectedCents - totalReceivedCents;
    return diff > 0 ? diff : 0;
  }

  int get excessCents {
    final diff = totalReceivedCents - expectedCents;
    return diff > 0 ? diff : 0;
  }

  FinancialStatus get status => AppFormatters.fromCode(
    DomainCalculations.calculateFinancialStatus(
      expectedCents: expectedCents,
      paidCents: totalReceivedCents,
    ),
  );

  bool get isComplete =>
      expectedCents > 0 && totalReceivedCents == expectedCents;

  bool get isPartial =>
      expectedCents > 0 &&
      totalReceivedCents > 0 &&
      totalReceivedCents < expectedCents;

  bool get hasExcess => excessCents > 0;
}

/// Painel reutilizável de resumo financeiro (criação e pagamento adicional).
class PassageFinancialSummaryPanel extends StatelessWidget {
  final PassageFinancialSummaryData data;
  final Key? panelKey;

  const PassageFinancialSummaryPanel({
    super.key,
    required this.data,
    this.panelKey,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    // Empilha cabeçalho/métricas em telas estreitas ou com texto ampliado.
    final stackHeader = width < 480 || textScale >= 1.3;
    final stackMetrics = width < 520 || textScale >= 1.3;

    return Container(
      key: panelKey ?? const ValueKey('passage-financial-summary-panel'),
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
          if (stackHeader) ...[
            Row(
              children: [
                const Icon(
                  Icons.account_balance_wallet_outlined,
                  size: 18,
                  color: AppColors.primary,
                ),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Text(
                    'Resumo financeiro',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            _StatusChip(data: data, isDark: isDark),
          ] else
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.account_balance_wallet_outlined,
                  size: 18,
                  color: AppColors.primary,
                ),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Text(
                    'Resumo financeiro',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                Flexible(
                  child: _StatusChip(data: data, isDark: isDark),
                ),
              ],
            ),
          const SizedBox(height: AppSpacing.sm),
          _HeroExpected(cents: data.expectedCents, theme: theme),
          if (data.dailyFareCents != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              'Tarifa por dia: ${AppFormatters.cents(data.dailyFareCents!)}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
          ],
          if (data.showPassengerCounts) ...[
            const SizedBox(height: AppSpacing.sm),
            if (stackMetrics) ...[
              _MetricLine(
                label: 'Passageiros pagantes',
                value: '${data.payingPassengerCount}',
                theme: theme,
                stacked: true,
              ),
              _MetricLine(
                label: 'Passageiros Colo',
                value: '${data.coloPassengerCount}',
                theme: theme,
                stacked: true,
              ),
            ] else
              Row(
                children: [
                  Expanded(
                    child: _MetricLine(
                      label: 'Passageiros pagantes',
                      value: '${data.payingPassengerCount}',
                      theme: theme,
                    ),
                  ),
                  Expanded(
                    child: _MetricLine(
                      label: 'Passageiros Colo',
                      value: '${data.coloPassengerCount}',
                      theme: theme,
                    ),
                  ),
                ],
              ),
          ],
          const SizedBox(height: AppSpacing.sm),
          const Divider(height: 1),
          const SizedBox(height: AppSpacing.sm),
          if (data.showPreviouslyReceived)
            _MetricLine(
              label: 'Total já recebido',
              value: AppFormatters.cents(data.previouslyReceivedCents),
              theme: theme,
              stacked: stackMetrics,
            ),
          if (data.showReceivedNow)
            _MetricLine(
              label: 'Valor recebido agora',
              value: AppFormatters.cents(data.receivedNowCents),
              theme: theme,
              stacked: stackMetrics,
            ),
          _MetricLine(
            label: 'Total recebido',
            value: AppFormatters.cents(data.totalReceivedCents),
            theme: theme,
            emphasize: true,
            stacked: stackMetrics,
          ),
          const SizedBox(height: AppSpacing.sm),
          _OutcomeBanner(data: data, isDark: isDark, theme: theme),
        ],
      ),
    );
  }
}

class _HeroExpected extends StatelessWidget {
  final int cents;
  final ThemeData theme;

  const _HeroExpected({required this.cents, required this.theme});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Valor esperado',
          style: theme.textTheme.labelMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            AppFormatters.cents(cents),
            key: const ValueKey('passage-summary-expected'),
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w800,
              color: AppColors.primary,
            ),
          ),
        ),
      ],
    );
  }
}

class _MetricLine extends StatelessWidget {
  final String label;
  final String value;
  final ThemeData theme;
  final bool emphasize;
  final bool stacked;

  const _MetricLine({
    required this.label,
    required this.value,
    required this.theme,
    this.emphasize = false,
    this.stacked = false,
  });

  @override
  Widget build(BuildContext context) {
    final labelStyle = theme.textTheme.bodyMedium?.copyWith(
      fontWeight: emphasize ? FontWeight.w700 : FontWeight.w400,
    );
    final valueStyle = theme.textTheme.bodyMedium?.copyWith(
      fontWeight: emphasize ? FontWeight.w800 : FontWeight.w600,
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: stacked
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: labelStyle, softWrap: true),
                const SizedBox(height: 2),
                Text(value, style: valueStyle, softWrap: true),
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 3,
                  child: Text(label, style: labelStyle, softWrap: true),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  flex: 2,
                  child: Text(
                    value,
                    style: valueStyle,
                    softWrap: true,
                    textAlign: TextAlign.end,
                  ),
                ),
              ],
            ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  final PassageFinancialSummaryData data;
  final bool isDark;

  const _StatusChip({required this.data, required this.isDark});

  @override
  Widget build(BuildContext context) {
    final (label, bg, fg) = switch (data.status) {
      FinancialStatus.paid => (
        data.hasAmbiguousDayDestination
            ? 'Passagem quitada'
            : 'Pagamento completo',
        isDark ? AppColors.successBgDark : AppColors.successBg,
        isDark ? AppColors.successLight : AppColors.success,
      ),
      FinancialStatus.partial => (
        'Pagamento parcial',
        isDark ? AppColors.warningBgDark : AppColors.warningBg,
        isDark ? AppColors.warningLight : AppColors.warning,
      ),
      FinancialStatus.overpaid => (
        'Valor a mais',
        isDark ? AppColors.infoBgDark : AppColors.infoBg,
        isDark ? AppColors.infoLight : AppColors.info,
      ),
      FinancialStatus.unpaid => (
        'Ainda falta receber',
        isDark ? AppColors.warningBgDark : AppColors.warningBg,
        isDark ? AppColors.warningLight : AppColors.warning,
      ),
      FinancialStatus.notApplicable => (
        'Sem valor esperado',
        isDark ? AppColors.surfaceElevatedDark : AppColors.surfaceElevated,
        Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    };

    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
        ),
        child: Text(
          label,
          softWrap: true,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: fg,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _OutcomeBanner extends StatelessWidget {
  final PassageFinancialSummaryData data;
  final bool isDark;
  final ThemeData theme;

  const _OutcomeBanner({
    required this.data,
    required this.isDark,
    required this.theme,
  });

  @override
  Widget build(BuildContext context) {
    late final String text;
    late final Color bg;
    late final Color fg;
    late final IconData icon;
    String? secondaryText;

    if (data.expectedCents <= 0 && data.totalReceivedCents <= 0) {
      text = 'Nenhum valor esperado no momento.';
      bg = isDark ? AppColors.surfaceElevatedDark : AppColors.surfaceElevated;
      fg = theme.colorScheme.onSurfaceVariant;
      icon = Icons.info_outline;
    } else if (data.hasExcess) {
      text =
          'Valor recebido a mais: ${AppFormatters.cents(data.excessCents)}. '
          'O excedente não será distribuído automaticamente.';
      bg = isDark ? AppColors.infoBgDark : AppColors.infoBg;
      fg = isDark ? AppColors.infoLight : AppColors.info;
      icon = Icons.add_circle_outline;
      if (data.hasAmbiguousDayDestination) {
        secondaryText =
            'Há pagamentos anteriores sem destinação identificável por dia.';
      }
    } else if (data.isComplete && data.hasAmbiguousDayDestination) {
      text = 'O total devido pela passagem está quitado.';
      secondaryText =
          'Existem pagamentos anteriores cuja destinação por dia '
          'não está identificada.';
      bg = isDark ? AppColors.infoBgDark : AppColors.infoBg;
      fg = isDark ? AppColors.infoLight : AppColors.info;
      icon = Icons.info_outline;
    } else if (data.isComplete) {
      text = 'Pagamento completo. Nada a receber.';
      bg = isDark ? AppColors.successBgDark : AppColors.successBg;
      fg = isDark ? AppColors.successLight : AppColors.success;
      icon = Icons.check_circle_outline;
    } else if (data.pendingCents > 0) {
      text = 'Ainda falta receber: ${AppFormatters.cents(data.pendingCents)}';
      bg = isDark ? AppColors.warningBgDark : AppColors.warningBg;
      fg = isDark ? AppColors.warningLight : AppColors.warning;
      icon = Icons.schedule;
      if (data.hasAmbiguousDayDestination) {
        secondaryText =
            'Há pagamentos anteriores sem destinação identificável por dia.';
      }
    } else {
      text = 'Situação financeira atualizada.';
      bg = isDark ? AppColors.surfaceElevatedDark : AppColors.surfaceElevated;
      fg = theme.colorScheme.onSurfaceVariant;
      icon = Icons.info_outline;
    }

    return Container(
      key: const ValueKey('passage-summary-outcome'),
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: fg),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  text,
                  key: const ValueKey('passage-summary-outcome-primary'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: fg,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (secondaryText != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    secondaryText,
                    key: const ValueKey('passage-summary-outcome-destination'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w500,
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
