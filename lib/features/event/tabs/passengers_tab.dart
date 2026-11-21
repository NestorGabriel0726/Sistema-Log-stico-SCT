import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/formatters.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/ui_bits.dart';
import '../../../data/providers.dart';
import '../../../domain/models.dart';
import '../colo_responsible_display.dart';
import '../passengers_query.dart';

class PassengersTab extends ConsumerStatefulWidget {
  final String eventId;
  const PassengersTab({super.key, required this.eventId});

  @override
  ConsumerState<PassengersTab> createState() => _PassengersTabState();
}

class _PassengersTabState extends ConsumerState<PassengersTab> {
  PassengersStatusFilter _filter = PassengersStatusFilter.all;
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String _label(PassengersStatusFilter f) => switch (f) {
    PassengersStatusFilter.all => 'Todos',
    PassengersStatusFilter.alpha => 'A–Z',
    PassengersStatusFilter.unpaid => 'Pend. pagamento',
    PassengersStatusFilter.missingDoc => 'Pend. documento',
    PassengersStatusFilter.minor => 'Menor',
    PassengersStatusFilter.student => 'Estudante',
    PassengersStatusFilter.colo => 'COLO',
  };

  @override
  Widget build(BuildContext context) {
    final store = ref.watch(localStoreProvider);
    final event = store.eventById(widget.eventId)!;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;

    // Base do evento (+ restrição de veículo para capitão/ajudante).
    var base = store.passengersForEvent(widget.eventId);
    if (store.user?.role == UserRole.captain ||
        store.user?.role == UserRole.captainHelper) {
      final myVehiclePaxIds = store
          .allocationsForEvent(widget.eventId, activeOnly: false)
          .where((a) => a.vehicleId == store.user?.assignedVehicleId)
          .map((a) => a.passengerId)
          .toSet();
      base = base.where((p) => myVehiclePaxIds.contains(p.id)).toList();
    }

    // Pesquisa antes do filtro de categoria — mesma base dos contadores.
    base = base
        .where((p) => PassengersQuery.matchesSearch(p, _search.text))
        .toList();

    FinancialStatus? statusOfPassage(String passageId) {
      final g = store.passageById(passageId);
      if (g == null) return null;
      return store.financialStatus(g);
    }

    final counts = PassengersQuery.countByFilter(
      passengers: base,
      event: event,
      financialStatusOfPassage: statusOfPassage,
    );

    final list = PassengersQuery.applyFilter(
      passengers: base,
      filter: _filter,
      event: event,
      financialStatusOfPassage: statusOfPassage,
    );

    return Column(
      children: [
        Container(
          color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.sm,
            AppSpacing.md,
            0,
          ),
          child: Column(
            children: [
              TextField(
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: 'Buscar por nome...',
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  suffixIcon: _search.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear, size: 18),
                          onPressed: () {
                            _search.clear();
                            setState(() {});
                          },
                        )
                      : null,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.sm,
                  ),
                  isDense: true,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  children: PassengersStatusFilter.values.map((f) {
                    final count = counts.forFilter(f);
                    return FilterChip(
                      label: Text('${_label(f)} ($count)'),
                      selected: _filter == f,
                      onSelected: (_) => setState(() => _filter = f),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
            ],
          ),
        ),
        Divider(
          height: 1,
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
        Expanded(
          child: list.isEmpty
              ? const EmptyState(
                  icon: Icons.people_outline,
                  title: 'Nenhum passageiro encontrado',
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  itemCount: list.length,
                  separatorBuilder: (_, __) => Divider(
                    height: 1,
                    color: isDark
                        ? AppColors.borderDark
                        : AppColors.borderLight,
                    indent: 56,
                  ),
                  itemBuilder: (context, i) {
                    final p = list[i];
                    final passage = store.passageById(p.passageId);
                    final due = store.expectedCentsForPassenger(p, event);
                    final hasDataIssue = p.hasDataPending;
                    FinancialStatus? st;
                    if (passage != null) st = store.financialStatus(passage);
                    final coloResponsible = p.category == PassengerCategory.colo
                        ? ColoResponsibleDisplay.resolve(
                            colo: p,
                            passengerById: store.passengerById,
                          )
                        : null;

                    return ListTile(
                      isThreeLine: true,
                      visualDensity: VisualDensity.compact,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                        vertical: AppSpacing.xs,
                      ),
                      leading: CircleAvatar(
                        radius: 18,
                        backgroundColor: AppColors.brand.withValues(alpha: 0.1),
                        child: Text(
                          p.name.isNotEmpty ? p.name[0].toUpperCase() : '?',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppColors.brand,
                          ),
                        ),
                      ),
                      title: Row(
                        children: [
                          Expanded(
                            child: Text(
                              p.name,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (hasDataIssue)
                            const Tooltip(
                              message: 'Pendência de dados',
                              child: Icon(
                                Icons.warning_amber_rounded,
                                size: 14,
                                color: AppColors.warning,
                              ),
                            ),
                        ],
                      ),
                      subtitle: Text(
                        [
                          p.category == PassengerCategory.colo
                              ? 'COLO'
                              : p.category.label,
                          if (coloResponsible != null) coloResponsible.label,
                          if (passage != null) 'Passagem: ${passage.buyerName}',
                          '${p.dayIds.length} dia(s)',
                          if (st != null) st.label,
                          if (store.user?.canViewFinance == true)
                            (due == 0
                                ? 'Sem cobrança'
                                : AppFormatters.cents(due)),
                        ].join(' · '),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
