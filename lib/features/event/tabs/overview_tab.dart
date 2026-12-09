import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/formatters.dart';
import '../../../core/config/backend_mode.dart';
import '../../../core/config/supabase_client.dart';
import '../../../data/authorization_providers.dart';
import '../../../domain/authorization/sct_permission.dart';
import '../../../domain/repositories/repositories_provider.dart';
import '../overview_snapshot.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/ui_bits.dart';
import '../../../data/providers.dart';
import '../../../domain/models.dart';
import '../operational_typography.dart';
import '../widgets/receipts_by_date_section.dart';
import '../widgets/vehicle_capacity_section.dart';

/// Largura mínima do conteúdo (já com padding) para duas colunas no Dashboard.
/// Alinhado a [AppSpacing.breakpointTablet]: em 768px as colunas ficariam
/// ~360px e comprimem recebimentos/lotação; a partir de 1024px há folga.
const double kOverviewTwoColumnMinWidth = AppSpacing.breakpointTablet;

/// Rótulo do gráfico Passageiros por dia (UX-D5): nome completo + data curta.
///
/// Não usa `split('-')` — em português isso cortaria "Sexta-feira" para "Sexta".
({String name, String? date}) passengersDayChartLabelParts({
  required String label,
  DateTime? date,
}) {
  return (
    name: label.trim(),
    date: date == null ? null : AppFormatters.dayMonth(date),
  );
}

class OverviewTab extends ConsumerStatefulWidget {
  final String eventId;
  final bool showFinance;
  const OverviewTab({
    super.key,
    required this.eventId,
    required this.showFinance,
  });

  @override
  ConsumerState<OverviewTab> createState() => _OverviewTabState();
}

class _OverviewTabState extends ConsumerState<OverviewTab> {
  /// UX-D4.1: GlobalKeys estáveis movem o Element/State entre os ramos
  /// 1↔2 colunas sem descartar expansão, filtros ou detalhes.
  final GlobalKey _receiptsSectionKey = GlobalKey(
    debugLabel: 'overview-receipts-section',
  );
  final GlobalKey _capacitySectionKey = GlobalKey(
    debugLabel: 'overview-capacity-section',
  );

  @override
  Widget build(BuildContext context) {
    final remote = ref.watch(backendModeProvider) == BackendMode.supabase;
    late final TransportEvent event;
    late final FinanceSummary finance;
    late final FinanceSummaryByMethod byMethod;
    late final List<DayCount> perDay;
    late final Map<String, DateTime> dayDatesById;
    late final List<VehicleDayStats> stats;
    late final List<ActivityEntry> activity;
    late final bool showFinance;
    List<PassageGroup>? remotePassages;
    List<EventDay>? remoteDays;
    AsyncValue<List<ActivityEntry>>? remoteActivity;
    if (remote) {
      final access = ref.watch(eventEffectiveAccessProvider(widget.eventId));
      if (access.isLoading) return const Center(child: CircularProgressIndicator());
      if (!access.isReady || !access.canViewVehicles ||
          !access.can(SctPermission.viewPassengerLists)) {
        return const EmptyState(icon: Icons.lock_outline,
          title: 'Visão geral indisponível', subtitle: 'Sem acesso autorizado a este evento.');
      }
      showFinance = widget.showFinance && access.canViewFinancialData && access.canViewPassages;
      final eventData = ref.watchOperational(eventDetailProvider(widget.eventId));
      final daysData = ref.watchOperational(eventDaysProvider(widget.eventId));
      final passengersData = ref.watchOperational(eventPassengersProvider(widget.eventId));
      final vehiclesData = ref.watchOperational(eventVehiclesProvider(widget.eventId));
      final allocationsData = ref.watchOperational(eventAllocationsProvider(widget.eventId));
      // If explicitly enabled, both financial values come from the very
      // same AsyncValue, not two independently scheduled projections.
      final transactional = showFinance && ref.watch(financialSnapshotLoaderProvider) != null
          ? ref.watchOperational(eventTransactionalFinancialSnapshotProvider(widget.eventId)) : null;
      final passagesData = transactional != null
          ? transactional.whenData((value) => value.groups)
          : showFinance ? ref.watchOperational(eventPassagesProvider(widget.eventId)) : null;
      final totalsData = transactional != null
          ? transactional.whenData((value) => value.totals)
          : showFinance && ref.watch(supabaseClientProvider) != null
              ? ref.watchOperational(eventFinancialTotalsProvider(widget.eventId)) : null;
      final sources = <AsyncValue<dynamic>>[eventData, daysData, passengersData, vehiclesData,
        allocationsData, if (passagesData != null) passagesData,
        if (totalsData != null) totalsData];
      Widget unavailable() => EmptyState(icon: Icons.cloud_off_outlined,
        title: 'Visão geral indisponível', subtitle: 'Não foi possível confirmar os dados remotos.',
        action: OutlinedButton(onPressed: () {
          ref.invalidateOperationalEventDetail(widget.eventId);
          ref.invalidateOperationalEventDays(widget.eventId);
          ref.invalidate(eventPassengersProvider(widget.eventId));
          ref.invalidate(eventVehiclesProvider(widget.eventId));
          ref.invalidate(eventAllocationsProvider(widget.eventId));
          if (showFinance) {
            ref.invalidate(eventTransactionalFinancialSnapshotProvider(widget.eventId));
            ref.invalidate(eventPassagesProvider(widget.eventId));
            ref.invalidate(eventFinancialTotalsProvider(widget.eventId));
          }
        }, child: const Text('Tentar novamente')));
      if (sources.any((s) => s.hasError)) return unavailable();
      if (sources.any((s) => s.isLoading || !s.hasValue)) {
        return const Center(child: CircularProgressIndicator());
      }
      final loadedEvent = eventData.requireValue;
      if (loadedEvent == null || loadedEvent.id != widget.eventId) return unavailable();
      event = loadedEvent;
      remoteDays = daysData.requireValue;
      remotePassages = passagesData?.requireValue;
      try {
        final snapshot = OverviewSnapshot.fromData(event: event, days: remoteDays,
          passengers: passengersData.requireValue, vehicles: vehiclesData.requireValue,
          allocations: allocationsData.requireValue, passages: remotePassages,
          serverTotals: totalsData?.requireValue);
        finance = snapshot.finance;
        byMethod = snapshot.byMethod;
        perDay = snapshot.perDay;
        dayDatesById = {for (final d in remoteDays) d.id: d.date};
        stats = snapshot.stats;
      } on FormatException {
        return unavailable();
      }
      remoteActivity = access.canManageEvent ? ref.watchOperational(eventActivityProvider((widget.eventId,8))) : null;
      activity = remoteActivity?.hasError == false ? (remoteActivity?.valueOrNull ?? const []) : const [];
    } else {
      final store = ref.watch(localStoreProvider);
      event = store.eventById(widget.eventId)!;
      finance = store.financeSummary(widget.eventId);
      byMethod = store.financeSummaryByMethod(widget.eventId);
      perDay = store.passengersPerDay(widget.eventId);
      dayDatesById = {for (final d in store.daysForEvent(widget.eventId)) d.id: d.date};
      stats = store.vehicleDayStats(widget.eventId);
      activity = store.activityForEvent(widget.eventId).take(8).toList();
      showFinance = widget.showFinance;
    }
    final maxDay = perDay.fold<int>(
      1,
      (m, d) => d.passengers > m ? d.passengers : m,
    );
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        // ── Faixa superior (largura total) ────────────────────────────────
        Column(
          key: const ValueKey('overview-top-band'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (event.passageDeadline != null ||
                event.preliminaryListDeadline != null ||
                event.finalListDeadline != null) ...[
              _DeadlineStrip(event: event),
              const SizedBox(height: AppSpacing.lg),
            ],
            if (showFinance) ...[
              _FinanceMetricsRow(finance: finance),
              const SizedBox(height: AppSpacing.sm),
              _FinanceByMethodCard(
                byMethod: byMethod,
                isDark: isDark,
                theme: theme,
                cs: cs,
              ),
            ] else
              _FinanceRestrictedBanner(isDark: isDark, theme: theme, cs: cs),
          ],
        ),
        const SizedBox(height: AppSpacing.xl),

        // ── Conteúdo principal (1 ou 2 colunas) ───────────────────────────
        LayoutBuilder(
          builder: (context, constraints) {
            // Viewport ≥1024 e largura útil suficiente para duas colunas ~350px+.
            final screenWide =
                MediaQuery.sizeOf(context).width >= kOverviewTwoColumnMinWidth;
            final twoColumns = screenWide && constraints.maxWidth >= 700;
            final receipts = showFinance
                ? ReceiptsByDateSection(
                    key: _receiptsSectionKey,
                    eventId: widget.eventId,
                    remotePassages: remotePassages,
                    remoteDays: remoteDays,
                  )
                : null;
            final passengers = _PassengersPerDaySection(
              perDay: perDay,
              dayDatesById: dayDatesById,
              maxDay: maxDay,
              isDark: isDark,
              theme: theme,
              cs: cs,
            );
            final capacity = stats.isNotEmpty
                ? VehicleCapacitySection(key: _capacitySectionKey, stats: stats)
                : null;
            final recent = remote && (remoteActivity == null || remoteActivity.hasError || remoteActivity.isLoading)
                ? Text(remoteActivity == null ? 'Atividade recente restrita à coordenação.'
                    : remoteActivity.hasError ? 'Histórico remoto indisponível.' : 'Carregando atividade recente…')
                : _RecentActivitySection(
                    activity: activity, isDark: isDark, theme: theme, cs: cs,
                  );

            if (!twoColumns) {
              return Column(
                key: const ValueKey('overview-main-single-column'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (receipts != null) ...[
                    receipts,
                    const SizedBox(height: AppSpacing.xl),
                  ],
                  passengers,
                  const SizedBox(height: AppSpacing.xl),
                  if (capacity != null) ...[
                    capacity,
                    const SizedBox(height: AppSpacing.xl),
                  ],
                  recent,
                  const SizedBox(height: AppSpacing.xl),
                ],
              );
            }

            return Row(
              key: const ValueKey('overview-main-two-column'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    key: const ValueKey('overview-col-left'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (receipts != null) ...[
                        receipts,
                        const SizedBox(height: AppSpacing.xl),
                      ],
                      passengers,
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.lg),
                Expanded(
                  child: Column(
                    key: const ValueKey('overview-col-right'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (capacity != null) ...[
                        capacity,
                        const SizedBox(height: AppSpacing.xl),
                      ],
                      recent,
                    ],
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: AppSpacing.xl),
      ],
    );
  }
}

class _FinanceMetricsRow extends StatelessWidget {
  final FinanceSummary finance;
  const _FinanceMetricsRow({required this.finance});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Empilha abaixo de ~480px: em 430px a Row de 3 cards deixa
        // cada coluna estreita demais para rótulos + ícone.
        final isVeryNarrow = constraints.maxWidth < 480;
        if (isVeryNarrow) {
          // stretch: cards usam a largura útil do Dashboard (não a intrínseca).
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              MetricCard(
                key: const ValueKey('overview-metric-esperado'),
                label: 'Esperado',
                value: AppFormatters.cents(finance.expectedCents),
                accentColor: AppColors.brand,
                icon: Icons.account_balance_wallet_outlined,
              ),
              const SizedBox(height: AppSpacing.sm),
              MetricCard(
                key: const ValueKey('overview-metric-recebido'),
                label: 'Recebido',
                value: AppFormatters.cents(finance.paidCents),
                accentColor: AppColors.success,
                icon: Icons.check_circle_outline_rounded,
              ),
              const SizedBox(height: AppSpacing.sm),
              MetricCard(
                key: const ValueKey('overview-metric-pendente'),
                label: 'Pendente',
                value: AppFormatters.cents(finance.pendingCents),
                accentColor: finance.pendingCents > 0
                    ? AppColors.danger
                    : AppColors.success,
                icon: finance.pendingCents > 0
                    ? Icons.error_outline_rounded
                    : Icons.done_all_rounded,
              ),
            ],
          );
        }
        return Row(
          children: [
            Expanded(
              child: MetricCard(
                key: const ValueKey('overview-metric-esperado'),
                label: 'Esperado',
                value: AppFormatters.cents(finance.expectedCents),
                accentColor: AppColors.brand,
                icon: Icons.account_balance_wallet_outlined,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: MetricCard(
                key: const ValueKey('overview-metric-recebido'),
                label: 'Recebido',
                value: AppFormatters.cents(finance.paidCents),
                accentColor: AppColors.success,
                icon: Icons.check_circle_outline_rounded,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: MetricCard(
                key: const ValueKey('overview-metric-pendente'),
                label: 'Pendente',
                value: AppFormatters.cents(finance.pendingCents),
                accentColor: finance.pendingCents > 0
                    ? AppColors.danger
                    : AppColors.success,
                icon: finance.pendingCents > 0
                    ? Icons.error_outline_rounded
                    : Icons.done_all_rounded,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _FinanceRestrictedBanner extends StatelessWidget {
  final bool isDark;
  final ThemeData theme;
  final ColorScheme cs;

  const _FinanceRestrictedBanner({
    required this.isDark,
    required this.theme,
    required this.cs,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
        borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        border: Border.all(
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.lock_outline, size: 18, color: cs.onSurfaceVariant),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              'Resumo financeiro restrito à coordenação.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PassengersPerDaySection extends StatelessWidget {
  final List<DayCount> perDay;
  final Map<String, DateTime> dayDatesById;
  final int maxDay;
  final bool isDark;
  final ThemeData theme;
  final ColorScheme cs;

  const _PassengersPerDaySection({
    required this.perDay,
    required this.dayDatesById,
    required this.maxDay,
    required this.isDark,
    required this.theme,
    required this.cs,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const ValueKey('overview-passengers-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(
          title: 'Passageiros por dia',
          padding: const EdgeInsets.only(bottom: AppSpacing.md),
        ),
        if (perDay.isEmpty)
          Text(
            'Nenhum dia cadastrado.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          )
        else
          Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
              borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
              border: Border.all(
                color: isDark ? AppColors.borderDark : AppColors.borderLight,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final d in perDay)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: _PassengersDayBar(
                        day: d,
                        date: dayDatesById[d.dayId],
                        maxDay: maxDay,
                        isDark: isDark,
                        theme: theme,
                        cs: cs,
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _PassengersDayBar extends StatelessWidget {
  final DayCount day;
  final DateTime? date;
  final int maxDay;
  final bool isDark;
  final ThemeData theme;
  final ColorScheme cs;

  const _PassengersDayBar({
    required this.day,
    required this.date,
    required this.maxDay,
    required this.isDark,
    required this.theme,
    required this.cs,
  });

  @override
  Widget build(BuildContext context) {
    final parts = passengersDayChartLabelParts(label: day.label, date: date);
    final semanticsLabel = [
      parts.name,
      if (parts.date != null) parts.date!,
      '${day.passengers} passageiros',
    ].join(', ');

    return Semantics(
      label: semanticsLabel,
      child: Column(
        key: ValueKey('overview-passengers-day-${day.dayId}'),
        children: [
          Text(
            '${day.passengers}',
            key: ValueKey('overview-passengers-count-${day.dayId}'),
            style: OperationalTypography.chartValue(
              theme.textTheme,
              color: isDark ? AppColors.brandLight : AppColors.brand,
            ),
          ),
          const SizedBox(height: 4),
          AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            height: 12 + (64 * (day.passengers / maxDay)),
            decoration: BoxDecoration(
              color: AppColors.brand.withValues(alpha: 0.75),
              borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
            ),
          ),
          const SizedBox(height: 6),
          // UX-D5: nome completo do dia + data curta (duas linhas).
          Text(
            parts.name,
            key: ValueKey('overview-passengers-name-${day.dayId}'),
            textAlign: TextAlign.center,
            maxLines: 2,
            softWrap: true,
            overflow: TextOverflow.ellipsis,
            style: OperationalTypography.chartLabel(theme.textTheme, cs),
          ),
          if (parts.date != null)
            Text(
              parts.date!,
              key: ValueKey('overview-passengers-date-${day.dayId}'),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: OperationalTypography.meta(
                theme.textTheme,
                color: cs.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}

class _RecentActivitySection extends StatelessWidget {
  final List<ActivityEntry> activity;
  final bool isDark;
  final ThemeData theme;
  final ColorScheme cs;

  const _RecentActivitySection({
    required this.activity,
    required this.isDark,
    required this.theme,
    required this.cs,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const ValueKey('overview-activity-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(
          title: 'Atividade recente',
          padding: const EdgeInsets.only(bottom: AppSpacing.sm),
        ),
        if (activity.isEmpty)
          Text(
            'Nenhuma atividade registrada.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          )
        else
          Material(
            color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
              side: BorderSide(
                color: isDark ? AppColors.borderDark : AppColors.borderLight,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: ListView.separated(
              physics: const NeverScrollableScrollPhysics(),
              shrinkWrap: true,
              itemCount: activity.length,
              separatorBuilder: (_, __) => Divider(
                height: 1,
                color: isDark ? AppColors.borderDark : AppColors.borderLight,
              ),
              itemBuilder: (context, i) {
                final a = activity[i];
                return ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.xs,
                  ),
                  leading: CircleAvatar(
                    radius: 15,
                    backgroundColor: AppColors.brand.withValues(alpha: 0.1),
                    child: Text(
                      a.actorName.isNotEmpty
                          ? a.actorName[0].toUpperCase()
                          : '?',
                      style: OperationalTypography.meta(
                        theme.textTheme,
                        color: isDark ? AppColors.brandLight : AppColors.brand,
                        weight: FontWeight.w700,
                      ),
                    ),
                  ),
                  title: Text(
                    a.message,
                    style: OperationalTypography.activityTitle(theme.textTheme),
                  ),
                  subtitle: Text(
                    '${a.actorName} · ${AppFormatters.date(a.at)}',
                    style: OperationalTypography.activityMeta(
                      theme.textTheme,
                      cs,
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}

class _DeadlineStrip extends StatelessWidget {
  final TransportEvent event;
  const _DeadlineStrip({required this.event});

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final items = [
      ('Passagens', event.passageDeadline),
      ('Lista prévia', event.preliminaryListDeadline),
      ('Lista definitiva', event.finalListDeadline),
    ].where((e) => e.$2 != null);

    if (items.isEmpty) return const SizedBox.shrink();

    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: items.map((e) {
        final late = now.isAfter(e.$2!);
        return StatusChip(
          label: '${e.$1}: ${AppFormatters.date(e.$2!)}',
          background: late ? AppColors.dangerBg : AppColors.infoBg,
          foreground: late ? AppColors.danger : AppColors.info,
          icon: late ? Icons.warning_amber_rounded : Icons.event_outlined,
        );
      }).toList(),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Detalhe do recebido por método (UX-D1 — subordinado ao MetricCard Recebido)
// ─────────────────────────────────────────────────────────────────────────────

class _FinanceByMethodCard extends StatelessWidget {
  final FinanceSummaryByMethod byMethod;
  final bool isDark;
  final ThemeData theme;
  final ColorScheme cs;

  const _FinanceByMethodCard({
    required this.byMethod,
    required this.isDark,
    required this.theme,
    required this.cs,
  });

  @override
  Widget build(BuildContext context) {
    if (byMethod.totalCents == 0) return const SizedBox.shrink();

    final methodRows = <Widget>[
      if (byMethod.pixCents > 0)
        _MethodRow(
          icon: Icons.qr_code_rounded,
          label: 'PIX',
          amount: byMethod.pixCents,
          color: AppColors.brand,
          theme: theme,
          cs: cs,
        ),
      if (byMethod.cashCents > 0)
        _MethodRow(
          icon: Icons.payments_outlined,
          label: 'Espécie',
          amount: byMethod.cashCents,
          color: AppColors.success,
          theme: theme,
          cs: cs,
        ),
      if (byMethod.unknownCents > 0)
        _MethodRow(
          icon: Icons.help_outline_rounded,
          label: 'Sem método',
          amount: byMethod.unknownCents,
          color: cs.onSurfaceVariant,
          theme: theme,
          cs: cs,
          subtitle: 'Registros anteriores sem rastreamento por método',
        ),
    ];

    return Container(
      key: const ValueKey('overview-finance-by-method'),
      width: double.infinity,
      decoration: BoxDecoration(
        color: isDark
            ? AppColors.canvasDark.withValues(alpha: 0.55)
            : AppColors.canvasLight.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        border: Border.all(
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            child: Container(
              width: 3,
              color: AppColors.success.withValues(alpha: 0.75),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.sm + 3,
              AppSpacing.sm,
              AppSpacing.md,
              AppSpacing.sm,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Detalhe do recebido',
                  key: const ValueKey('overview-finance-by-method-title'),
                  style: OperationalTypography.meta(
                    theme.textTheme,
                    color: cs.onSurfaceVariant,
                    weight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Composição por método de pagamento',
                  style: OperationalTypography.meta(
                    theme.textTheme,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                ...[
                  for (var i = 0; i < methodRows.length; i++) ...[
                    if (i > 0) const SizedBox(height: 2),
                    methodRows[i],
                  ],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MethodRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final int amount;
  final Color color;
  final ThemeData theme;
  final ColorScheme cs;
  final String? subtitle;

  const _MethodRow({
    required this.icon,
    required this.label,
    required this.amount,
    required this.color,
    required this.theme,
    required this.cs,
    this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: OperationalTypography.secondary(
                    theme.textTheme,
                    color: cs.onSurface,
                    weight: FontWeight.w600,
                  ),
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: OperationalTypography.meta(
                      theme.textTheme,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          Flexible(
            child: Text(
              AppFormatters.cents(amount),
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: OperationalTypography.financialValue(
                theme.textTheme,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Veículos
// ─────────────────────────────────────────────────────────────────────────────
