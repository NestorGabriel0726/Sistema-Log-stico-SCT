import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/backend_mode.dart';
import '../../../core/formatters.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/receipt_view_modal.dart';
import '../../../core/widgets/ui_bits.dart';
import '../../../data/providers.dart';
import '../../../data/authorization_providers.dart';
import '../../../domain/models.dart';
import '../financial_receipts_query.dart';
import '../operational_typography.dart';
import 'civil_date_field.dart';

const _monthNamesPt = <String>[
  '',
  'janeiro',
  'fevereiro',
  'março',
  'abril',
  'maio',
  'junho',
  'julho',
  'agosto',
  'setembro',
  'outubro',
  'novembro',
  'dezembro',
];

/// Cabeçalho longo em português (`16 de novembro de 2026`).
String receiptsDayHeaderLabel(CivilDate date) {
  final parts = date.value.split('-');
  final year = parts[0];
  final month = int.parse(parts[1]);
  final day = int.parse(parts[2]);
  return '$day de ${_monthNamesPt[month]} de $year';
}

String receiptsMethodLabel(PaymentMethod method) =>
    method == PaymentMethod.pix ? 'Pix' : 'Espécie';

String receiptsPassengersLine(ReceiptTransactionDetail detail) {
  if (detail.beneficiaryNames.isEmpty) {
    return 'Passageiros: sem indicação';
  }
  if (detail.beneficiaryNames.length == 1) {
    return 'Passageiro: ${detail.beneficiaryNames.single}';
  }
  final names = detail.beneficiaryNames;
  if (names.length == 2) {
    return 'Passageiros: ${names[0]} e ${names[1]}';
  }
  final head = names.sublist(0, names.length - 1).join(', ');
  return 'Passageiros: $head e ${names.last}';
}

/// Seção do Dashboard: recebimentos por data de pagamento (Etapa F / 2.11 / UX-D2).
class ReceiptsByDateSection extends ConsumerStatefulWidget {
  final String eventId;

  final List<PassageGroup>? remotePassages;
  final List<EventDay>? remoteDays;

  const ReceiptsByDateSection({super.key, required this.eventId,
    this.remotePassages, this.remoteDays});

  @override
  ConsumerState<ReceiptsByDateSection> createState() =>
      _ReceiptsByDateSectionState();
}

class _ReceiptsByDateSectionState extends ConsumerState<ReceiptsByDateSection> {
  CivilDate? _start;
  CivilDate? _end;

  /// UX-D2: detalhe inicia recolhido para reduzir o scroll do Dashboard.
  bool _sectionExpanded = false;

  void _clearRange() => setState(() {
    _start = null;
    _end = null;
  });

  void _toggleSection() => setState(() => _sectionExpanded = !_sectionExpanded);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final isLocal = ref.watch(backendModeProvider) == BackendMode.local;
    late final List<PassageGroup> passages;
    late final Map<String,String> dayLabels;
    if (isLocal) {
      final store = ref.watch(localStoreProvider);
      passages = store.passagesForEvent(widget.eventId);
      dayLabels = {for (final d in store.daysForEvent(widget.eventId)) d.id: d.label};
    } else {
      final access = ref.watch(eventEffectiveAccessProvider(widget.eventId));
      if (!access.isReady || !access.canViewFinancialData ||
          widget.remotePassages == null || widget.remoteDays == null) {
        return _sectionShell(theme:theme,cs:cs,isDark:isDark,
          child:const Text('Recebimentos remotos indisponíveis.'));
      }
      passages = widget.remotePassages!;
      dayLabels = {for (final d in widget.remoteDays!) d.id:d.label};
    }

    final result = FinancialReceiptsQuery.query(
      passages: passages,
      rangeStart: _start,
      rangeEnd: _end,
      dayLabelsById: dayLabels,
    );
    final hasFilter = _start != null || _end != null;

    return _sectionShell(
      theme: theme,
      cs: cs,
      isDark: isDark,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _CompactSummary(
            result: result,
            expanded: _sectionExpanded,
            onToggle: _toggleSection,
            theme: theme,
            cs: cs,
          ),
          if (_sectionExpanded) ...[
            const SizedBox(height: AppSpacing.md),
            LayoutBuilder(
              builder: (context, constraints) {
                final narrow = constraints.maxWidth < 520;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (narrow) ...[
                      CivilDateField(
                        key: const ValueKey('receipts-filter-start'),
                        label: 'Data inicial',
                        value: _start,
                        onChanged: (d) => setState(() => _start = d),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      CivilDateField(
                        key: const ValueKey('receipts-filter-end'),
                        label: 'Data final',
                        value: _end,
                        onChanged: (d) => setState(() => _end = d),
                      ),
                    ] else
                      Row(
                        children: [
                          Expanded(
                            child: CivilDateField(
                              key: const ValueKey('receipts-filter-start'),
                              label: 'Data inicial',
                              value: _start,
                              onChanged: (d) => setState(() => _start = d),
                            ),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: CivilDateField(
                              key: const ValueKey('receipts-filter-end'),
                              label: 'Data final',
                              value: _end,
                              onChanged: (d) => setState(() => _end = d),
                            ),
                          ),
                        ],
                      ),
                    const SizedBox(height: AppSpacing.sm),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: hasFilter ? _clearRange : null,
                        child: Text(
                          hasFilter ? 'Limpar filtros' : 'Todas as datas',
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: AppSpacing.sm),
            _PeriodIndicators(
              result: result,
              isDark: isDark,
              theme: theme,
              cs: cs,
            ),
            const SizedBox(height: AppSpacing.md),
            if (!result.hasDatedReceipts)
              Text(
                hasFilter
                    ? 'Nenhum recebimento com data neste período.'
                    : 'Nenhum recebimento com data registrada.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              )
            else
              ...result.days.map(
                (day) => Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.md),
                  child: _DayGroup(
                    day: day,
                    isDark: isDark,
                    headerLabel: receiptsDayHeaderLabel(day.date),
                    passengersLine: receiptsPassengersLine,
                  ),
                ),
              ),
            if (result.undated.hasValues) ...[
              const SizedBox(height: AppSpacing.sm),
              _UndatedCard(undated: result.undated, isDark: isDark),
            ],
          ],
        ],
      ),
    );
  }

  Widget _sectionShell({
    required ThemeData theme,
    required ColorScheme cs,
    required bool isDark,
    required Widget child,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Recebimentos por data de pagamento',
          padding: const EdgeInsets.only(bottom: AppSpacing.xs),
        ),
        Text(
          'Agrupados pela data em que o pagamento foi registrado — '
          'não pela data do evento.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: cs.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
            border: Border.all(
              color: isDark ? AppColors.borderDark : AppColors.borderLight,
            ),
          ),
          child: child,
        ),
      ],
    );
  }
}

/// Resumo compacto (UX-D2): usa apenas contagens/rótulos já presentes no resultado.
class _CompactSummary extends StatelessWidget {
  final FinancialReceiptsQueryResult result;
  final bool expanded;
  final VoidCallback onToggle;
  final ThemeData theme;
  final ColorScheme cs;

  const _CompactSummary({
    required this.result,
    required this.expanded,
    required this.onToggle,
    required this.theme,
    required this.cs,
  });

  @override
  Widget build(BuildContext context) {
    final datedCount = result.days.length;
    final txCount = result.periodTransactionCount;
    final dayLabels = result.days
        .map((d) => receiptsDayHeaderLabel(d.date))
        .toList();

    String statusLine;
    if (!result.hasDatedReceipts && !result.undated.hasValues) {
      statusLine = 'Nenhum recebimento com data registrada.';
    } else if (!result.hasDatedReceipts) {
      statusLine =
          'Sem recebimentos datados neste período. Há histórico sem data.';
    } else if (datedCount == 1) {
      statusLine =
          '1 data de pagamento com $txCount '
          '${txCount == 1 ? 'transação' : 'transações'}.';
    } else {
      statusLine =
          '$datedCount datas de pagamento com $txCount '
          '${txCount == 1 ? 'transação' : 'transações'}.';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          statusLine,
          key: const ValueKey('receipts-compact-status'),
          style: OperationalTypography.secondary(
            theme.textTheme,
            color: cs.onSurface,
            weight: FontWeight.w600,
          ),
        ),
        if (dayLabels.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            dayLabels.join(' · '),
            key: const ValueKey('receipts-compact-days'),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: OperationalTypography.meta(
              theme.textTheme,
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
        if (result.undated.hasValues) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Há histórico sem data de pagamento informada '
            '(acessível ao expandir).',
            key: const ValueKey('receipts-compact-undated-hint'),
            style: OperationalTypography.meta(
              theme.textTheme,
              color: cs.onSurfaceVariant,
              weight: FontWeight.w600,
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('receipts-section-toggle'),
            onPressed: onToggle,
            icon: Icon(
              expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
              size: 18,
            ),
            label: Text(expanded ? 'Ocultar recebimentos' : 'Ver recebimentos'),
          ),
        ),
      ],
    );
  }
}

class _PeriodIndicators extends StatelessWidget {
  final FinancialReceiptsQueryResult result;
  final bool isDark;
  final ThemeData theme;
  final ColorScheme cs;

  const _PeriodIndicators({
    required this.result,
    required this.isDark,
    required this.theme,
    required this.cs,
  });

  @override
  Widget build(BuildContext context) {
    final items = <(String, String, Color)>[
      (
        'Total recebido',
        AppFormatters.cents(result.periodTotalCents),
        AppColors.success,
      ),
      ('Pix', AppFormatters.cents(result.periodPixCents), AppColors.brand),
      (
        'Espécie',
        AppFormatters.cents(result.periodCashCents),
        AppColors.success,
      ),
      if (result.periodOtherCents > 0)
        (
          'Outros',
          AppFormatters.cents(result.periodOtherCents),
          cs.onSurfaceVariant,
        ),
      ('Transações', '${result.periodTransactionCount}', AppColors.brand),
      ('Passagens', '${result.uniquePassageCount}', AppColors.brand),
      (
        'Passageiros identificados',
        '${result.uniqueBeneficiaryCount}',
        AppColors.brand,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 700;
        return Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: items
              .map(
                (e) => SizedBox(
                  width: wide
                      ? (constraints.maxWidth - AppSpacing.sm * 3) / 4
                      : (constraints.maxWidth - AppSpacing.sm) / 2,
                  child: Container(
                    padding: const EdgeInsets.all(AppSpacing.sm),
                    decoration: BoxDecoration(
                      color: e.$3.withValues(alpha: isDark ? 0.12 : 0.08),
                      borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          e.$1,
                          style: OperationalTypography.meta(
                            theme.textTheme,
                            color: cs.onSurfaceVariant,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          e.$2,
                          style: OperationalTypography.financialValue(
                            theme.textTheme,
                            color: e.$3,
                          ),
                          maxLines: 2,
                          softWrap: true,
                        ),
                      ],
                    ),
                  ),
                ),
              )
              .toList(),
        );
      },
    );
  }
}

class _DayGroup extends StatelessWidget {
  final ReceiptsByDateBucket day;
  final bool isDark;
  final String headerLabel;
  final String Function(ReceiptTransactionDetail) passengersLine;

  const _DayGroup({
    required this.day,
    required this.isDark,
    required this.headerLabel,
    required this.passengersLine,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          headerLabel,
          key: ValueKey('receipts-day-header-${day.date.value}'),
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        ...day.transactions.map(
          (t) => Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: _TransactionCard(
              detail: t,
              isDark: isDark,
              passengersLine: passengersLine(t),
            ),
          ),
        ),
        Text(
          'Total do dia: ${AppFormatters.cents(day.totalCents)}',
          key: ValueKey('receipts-day-total-${day.date.value}'),
          style: OperationalTypography.financialValue(
            theme.textTheme,
            color: AppColors.success,
          ),
        ),
        if (day.transactionCount > 1)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              '${day.transactionCount} recebimentos',
              style: OperationalTypography.meta(
                theme.textTheme,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }
}

class _TransactionCard extends StatefulWidget {
  final ReceiptTransactionDetail detail;
  final bool isDark;
  final String passengersLine;

  const _TransactionCard({
    required this.detail,
    required this.isDark,
    required this.passengersLine,
  });

  @override
  State<_TransactionCard> createState() => _TransactionCardState();
}

class _TransactionCardState extends State<_TransactionCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final detail = widget.detail;
    final payer = (detail.payerName ?? '').trim().isEmpty
        ? 'Quem pagou não informado'
        : detail.payerName!;
    final hasReceipt =
        detail.receiptPath != null && detail.receiptPath!.isNotEmpty;
    final days = detail.eventDayLabels.isEmpty
        ? null
        : detail.eventDayLabels.join(', ');

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
        border: Border.all(
          color: widget.isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: payer,
                        style: OperationalTypography.primaryInfo(
                          theme.textTheme,
                        ),
                      ),
                      TextSpan(
                        text: ' — ',
                        style: OperationalTypography.content(
                          theme.textTheme,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      TextSpan(
                        text: AppFormatters.cents(detail.amountCents),
                        style: OperationalTypography.financialValue(
                          theme.textTheme,
                          color: AppColors.success,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (hasReceipt)
                IconButton(
                  key: ValueKey(
                    'receipts-open-${detail.passageId}-${detail.amountCents}',
                  ),
                  tooltip: 'Ver comprovante',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => ReceiptViewModal.show(
                    context: context,
                    path: detail.receiptPath,
                    fileName: detail.record.receiptFileName,
                  ),
                  icon: const Icon(Icons.attach_file_rounded, size: 18),
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            widget.passengersLine,
            style: OperationalTypography.content(theme.textTheme),
          ),
          const SizedBox(height: 2),
          Text(
            receiptsMethodLabel(detail.method),
            style: OperationalTypography.meta(
              theme.textTheme,
              color: cs.onSurfaceVariant,
            ),
          ),
          TextButton(
            key: ValueKey(
              'receipts-details-${detail.passageId}-${detail.amountCents}',
            ),
            onPressed: () => setState(() => _expanded = !_expanded),
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(_expanded ? 'Ocultar detalhes' : 'Ver detalhes'),
          ),
          if (_expanded) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              'Responsável da passagem: ${detail.buyerName}',
              style: OperationalTypography.meta(
                theme.textTheme,
                color: cs.onSurfaceVariant,
              ),
            ),
            if (days != null)
              Text(
                'Dias do evento: $days',
                style: OperationalTypography.meta(
                  theme.textTheme,
                  color: cs.onSurfaceVariant,
                ),
              ),
            if ((detail.record.notes ?? '').trim().isNotEmpty)
              Text(
                'Nota: ${detail.record.notes}',
                style: OperationalTypography.meta(
                  theme.textTheme,
                  color: cs.onSurfaceVariant,
                ),
              ),
            if (!hasReceipt)
              Text(
                'Sem comprovante anexado',
                style: OperationalTypography.meta(
                  theme.textTheme,
                  color: cs.onSurfaceVariant,
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _UndatedCard extends StatelessWidget {
  final UndatedReceiptsSummary undated;
  final bool isDark;

  const _UndatedCard({required this.undated, required this.isDark});

  static String _passageCountLabel(int count) =>
      count == 1 ? '1 passagem' : '$count passagens';

  static String _recordCountLabel(int count) =>
      count == 1 ? '1 registro' : '$count registros';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: cs.onSurfaceVariant.withValues(alpha: isDark ? 0.12 : 0.06),
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        border: Border.all(
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Histórico sem data registrada',
            style: theme.textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Estes valores existem, mas não têm data de pagamento. '
            'Eles ficam fora da lista por dia.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          if (undated.recordsWithoutDateCents > 0)
            Text(
              'Transações sem data: '
              '${AppFormatters.cents(undated.recordsWithoutDateCents)} '
              '(${_recordCountLabel(undated.recordsWithoutDateCount)})',
              style: OperationalTypography.primaryInfo(theme.textTheme),
            ),
          if (undated.passagesWithoutRecordsCents > 0)
            Text(
              'Passagens sem rastreamento por método: '
              '${AppFormatters.cents(undated.passagesWithoutRecordsCents)} '
              '(${_passageCountLabel(undated.passagesWithoutRecordsCount)})',
              style: OperationalTypography.primaryInfo(theme.textTheme),
            ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Total histórico sem data: '
            '${AppFormatters.cents(undated.totalCents)}',
            style: OperationalTypography.financialValue(
              theme.textTheme,
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
