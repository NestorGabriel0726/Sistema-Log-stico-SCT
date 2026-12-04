import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/formatters.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/utils/passage_financial_calculator.dart';
import '../../../core/widgets/ui_bits.dart';
import '../../../data/authorization_providers.dart';
import '../../../domain/authorization/sct_permission.dart';
import '../../../domain/models.dart';
import '../../../domain/repositories/repositories_provider.dart';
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
    PassengersStatusFilter.colo => 'Colo',
  };

  @override
  Widget build(BuildContext context) {
    final access = ref.watch(eventEffectiveAccessProvider(widget.eventId));
    if (access.isLoading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: AppSpacing.md),
            Text('Verificando permissões do evento...'),
          ],
        ),
      );
    }
    if (access.hasError) {
      return EmptyState(
        icon: Icons.lock_outline,
        title: 'Autorização indisponível',
        subtitle:
            access.errorMessage ??
            'Não foi possível confirmar suas permissões para este evento.',
      );
    }
    if (!access.hasEventAccess ||
        !access.can(SctPermission.viewPassengerLists)) {
      return const EmptyState(
        icon: Icons.lock_outline,
        title: 'Acesso não autorizado',
        subtitle:
            'Você não possui permissão para visualizar os passageiros deste evento.',
      );
    }

    final canViewFinance = access.canViewFinancialData;
    final eventAsync = ref.watchOperational(eventDetailProvider(widget.eventId));
    final passengersAsync = ref.watchOperational(eventPassengersProvider(widget.eventId));
    final allocationsAsync = access.hasVehicleScopeRestriction
        ? ref.watchOperational(eventAllocationsProvider(widget.eventId))
        : null;
    final passagesAsync = canViewFinance
        ? ref.watchOperational(eventPassagesProvider(widget.eventId))
        : null;

    final firstError =
        eventAsync.asError?.error ??
        passengersAsync.asError?.error ??
        allocationsAsync?.asError?.error ??
        passagesAsync?.asError?.error;
    if (firstError != null) {
      return EmptyState(
        icon: Icons.error_outline,
        title: 'Não foi possível carregar os passageiros',
        subtitle: firstError.toString(),
        action: OutlinedButton.icon(
          onPressed: () {
            ref.invalidateOperationalEventDetail(widget.eventId);
            ref.invalidate(eventPassengersProvider(widget.eventId));
            if (access.hasVehicleScopeRestriction) {
              ref.invalidate(eventAllocationsProvider(widget.eventId));
            }
            if (canViewFinance) {
              ref.invalidate(eventPassagesProvider(widget.eventId));
            }
          },
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Tentar novamente'),
        ),
      );
    }

    final isLoading =
        !eventAsync.hasValue ||
        !passengersAsync.hasValue ||
        (allocationsAsync != null && !allocationsAsync.hasValue) ||
        (passagesAsync != null && !passagesAsync.hasValue);
    if (isLoading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: AppSpacing.md),
            Text('Carregando passageiros...'),
          ],
        ),
      );
    }

    final event = eventAsync.requireValue;
    if (event == null) {
      return const EmptyState(
        icon: Icons.event_busy_outlined,
        title: 'Evento não encontrado',
        subtitle: 'O evento selecionado não está disponível.',
      );
    }

    final allPassengers = passengersAsync.requireValue;
    final passengersById = <String, Passenger>{
      for (final p in allPassengers) p.id: p,
    };
    final passagesById = canViewFinance
        ? <String, PassageGroup>{
            for (final g in passagesAsync!.requireValue) g.id: g,
          }
        : const <String, PassageGroup>{};

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;

    // Base do evento (+ restrição de veículo para perfis com escopo restrito).
    var base = allPassengers;
    if (access.hasVehicleScopeRestriction) {
      final authorizedVehicles = access.authorizedVehicleIds.toSet();
      final myVehiclePaxIds = allocationsAsync!.requireValue
          .where((a) => authorizedVehicles.contains(a.vehicleId))
          .map((a) => a.passengerId)
          .toSet();
      base = base.where((p) => myVehiclePaxIds.contains(p.id)).toList();
    }

    // Pesquisa antes do filtro de categoria — mesma base dos contadores.
    base = base
        .where((p) => PassengersQuery.matchesSearch(p, _search.text))
        .toList();

    FinancialStatus? statusOfPassage(String passageId) {
      if (!canViewFinance) return null;
      final g = passagesById[passageId];
      if (g == null) return null;
      return PassageFinancialCalculator.financialStatus(
        passage: g,
        event: event,
        passengerById: (id) => passengersById[id],
      );
    }

    final availableFilters = canViewFinance
        ? PassengersStatusFilter.values
        : PassengersStatusFilter.values
              .where((f) => f != PassengersStatusFilter.unpaid)
              .toList(growable: false);
    final activeFilter =
        (!canViewFinance && _filter == PassengersStatusFilter.unpaid)
        ? PassengersStatusFilter.all
        : _filter;

    final counts = PassengersQuery.countByFilter(
      passengers: base,
      event: event,
      financialStatusOfPassage: statusOfPassage,
    );

    final list = PassengersQuery.applyFilter(
      passengers: base,
      filter: activeFilter,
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
                  children: availableFilters.map((f) {
                    final count = counts.forFilter(f);
                    return FilterChip(
                      label: Text('${_label(f)} ($count)'),
                      selected: activeFilter == f,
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
                    final passage = canViewFinance
                        ? passagesById[p.passageId]
                        : null;
                    final due = canViewFinance
                        ? PassageFinancialCalculator.expectedCentsForPassenger(
                            p,
                            event,
                          )
                        : null;
                    final hasDataIssue = p.hasDataPending;
                    final st = (canViewFinance && passage != null)
                        ? PassageFinancialCalculator.financialStatus(
                            passage: passage,
                            event: event,
                            passengerById: (id) => passengersById[id],
                          )
                        : null;
                    final coloResponsible = p.category == PassengerCategory.colo
                        ? ColoResponsibleDisplay.resolve(
                            colo: p,
                            passengerById: (id) => passengersById[id],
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
                              ? 'Colo'
                              : p.category.label,
                          if (coloResponsible != null) coloResponsible.label,
                          if (canViewFinance && passage != null)
                            'Passagem: ${passage.buyerName}',
                          '${p.dayIds.length} dia(s)',
                          if (canViewFinance && st != null) st.label,
                          if (canViewFinance && due != null)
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
