import '../../../app/operational_ui_boundary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/backend_mode.dart';
import '../../../core/formatters.dart';
import '../../../core/services/receipt_storage_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/utils/passage_deletion_impact.dart';
import '../../../core/utils/passage_financial_calculator.dart';
import '../../../core/widgets/receipt_view_modal.dart';
import '../../../core/widgets/ui_bits.dart';
import '../../../data/authorization_providers.dart';
import '../../../data/local_app_store.dart';
import '../../../data/providers.dart';
import '../../../data/repositories/supabase_error_mapper.dart';
import '../../../domain/models.dart';
import '../../../domain/repositories/repositories_provider.dart';
import '../operational_typography.dart';
import '../passage_form_page.dart';
import '../passages_query.dart';
import '../register_payment_page.dart';
import '../remote_payment_page.dart';
import '../widgets/civil_date_field.dart';

class PassagesTab extends ConsumerStatefulWidget {
  final String eventId;

  /// Filtro inicial por data (útil em testes e deep-links futuros).
  final CivilDate? initialDateFilter;

  const PassagesTab({super.key, required this.eventId, this.initialDateFilter});

  @override
  ConsumerState<PassagesTab> createState() => _PassagesTabState();
}

class _PassagesTabState extends ConsumerState<PassagesTab> {
  PassagesStatusFilter _filter = PassagesStatusFilter.all;
  CivilDate? _dateFilter;
  final _search = TextEditingController();
  String? _deletingPassageId;

  bool get _isDeletingRemotePassage => _deletingPassageId != null;

  @override
  void initState() {
    super.initState();
    _dateFilter = widget.initialDateFilter;
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<Passenger> _passengersOf(LocalAppStore store, PassageGroup g) {
    return g.passengerIds
        .map(store.passengerById)
        .whereType<Passenger>()
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final isLocal = ref.watch(backendModeProvider) == BackendMode.local;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    if (!isLocal) {
      return _buildRemote(context, theme, isDark);
    }

    final store = ref.watch(localStoreProvider);
    final access = ref.watch(eventEffectiveAccessProvider(widget.eventId));
    final canEditPassages = access.isReady && access.canEditPassages;
    final canRegisterPassages = access.isReady && access.canRegisterPassages;
    final eventPassages = store.passagesForEvent(widget.eventId);

    // Base: busca (+ data, quando ativa) — mesma lógica da lista.
    var base = eventPassages.where((g) {
      return PassagesQuery.matchesSearch(
        passage: g,
        query: _search.text,
        passengers: _passengersOf(store, g),
      );
    }).toList();

    PassagesDateQueryResult? dateResult;
    if (_dateFilter != null) {
      dateResult = PassagesQuery.queryByDate(
        passages: base,
        date: _dateFilter!,
      );
      final ids = dateResult.items.map((i) => i.passage.id).toSet();
      base = base.where((g) => ids.contains(g.id)).toList();
    }

    final counts = PassagesQuery.countByStatus(
      passages: base,
      financialStatusOf: store.financialStatus,
      passengersOf: (g) => _passengersOf(store, g),
    );

    final statusFiltered = base.where((g) {
      return PassagesQuery.matchesStatusFilter(
        filter: _filter,
        financialStatus: store.financialStatus(g),
        passengers: _passengersOf(store, g),
      );
    }).toList();

    final dateOccurrencesById = <String, PassageDateOccurrence>{
      if (dateResult != null)
        for (final item in dateResult.items) item.passage.id: item,
    };

    final dateList = _dateFilter == null
        ? const <PassageDateOccurrence>[]
        : statusFiltered
              .map((g) => dateOccurrencesById[g.id])
              .whereType<PassageDateOccurrence>()
              .toList();

    final undatedHint =
        _dateFilter != null &&
        eventPassages.any(PassagesQuery.hasUndatedReceivedValue);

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
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: 'Buscar por comprador ou passageiro...',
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
                  children: [
                    _FilterBtn(
                      label: 'Todas',
                      count: counts.all,
                      selected: _filter == PassagesStatusFilter.all,
                      onTap: () =>
                          setState(() => _filter = PassagesStatusFilter.all),
                    ),
                    _FilterBtn(
                      label: 'Pend. financeira',
                      count: counts.finance,
                      icon: Icons.error_outline,
                      color: AppColors.danger,
                      selected: _filter == PassagesStatusFilter.finance,
                      onTap: () => setState(
                        () => _filter = PassagesStatusFilter.finance,
                      ),
                    ),
                    _FilterBtn(
                      label: 'Pend. de dados',
                      count: counts.data,
                      icon: Icons.warning_amber_rounded,
                      color: AppColors.warning,
                      selected: _filter == PassagesStatusFilter.data,
                      onTap: () =>
                          setState(() => _filter = PassagesStatusFilter.data),
                    ),
                    _FilterBtn(
                      label: 'Tudo OK',
                      count: counts.ok,
                      icon: Icons.check_circle_outline,
                      color: AppColors.success,
                      selected: _filter == PassagesStatusFilter.ok,
                      onTap: () =>
                          setState(() => _filter = PassagesStatusFilter.ok),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: CivilDateField(
                      label: 'Filtrar por data',
                      value: _dateFilter,
                      helperText: _dateFilter == null
                          ? 'Visão consolidada'
                          : 'Cadastros e pagamentos nesta data',
                      onChanged: (d) => setState(() => _dateFilter = d),
                    ),
                  ),
                  if (_dateFilter != null) ...[
                    const SizedBox(width: AppSpacing.xs),
                    IconButton(
                      tooltip: 'Limpar filtro de data',
                      onPressed: () => setState(() => _dateFilter = null),
                      icon: const Icon(Icons.event_busy_outlined),
                    ),
                  ],
                ],
              ),
              if (_dateFilter != null && dateResult != null) ...[
                const SizedBox(height: AppSpacing.sm),
                _DateCountersBanner(result: dateResult),
              ],
              if (undatedHint) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'Há recebimentos históricos sem data registrada; '
                  'eles não entram nesta consulta cronológica.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.sm),
            ],
          ),
        ),
        Divider(
          height: 1,
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
        Expanded(
          child:
              (_dateFilter == null ? statusFiltered.isEmpty : dateList.isEmpty)
              ? EmptyState(
                  icon: Icons.receipt_long_outlined,
                  title: _dateFilter == null
                      ? 'Nenhuma passagem'
                      : 'Nenhum registro nesta data',
                  subtitle: _dateFilter == null
                      ? 'Registre quem pagou e quem viaja — o valor é dias × diária.'
                      : 'Nenhuma passagem cadastrada ou paga em '
                            '${AppFormatters.date(_dateFilter!.asLocalDateTime)}.',
                  action: canRegisterPassages && _dateFilter == null
                      ? FilledButton.icon(
                          onPressed: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) =>
                                  PassageFormPage(eventId: widget.eventId),
                            ),
                          ),
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('Nova passagem'),
                        )
                      : null,
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  itemCount: _dateFilter == null
                      ? statusFiltered.length
                      : dateList.length,
                  separatorBuilder: (_, __) =>
                      const SizedBox(height: AppSpacing.sm),
                  itemBuilder: (context, i) {
                    if (_dateFilter == null) {
                      final g = statusFiltered[i];
                      final expected = store.expectedCentsForPassage(g);
                      final paid = g.paidCents;
                      final pending = expected - paid;
                      final st = store.financialStatus(g);
                      final names = _passengersOf(
                        store,
                        g,
                      ).map((p) => p.name).join(', ');
                      return _PassageCard(
                        group: g,
                        expected: expected,
                        paid: paid,
                        pending: pending,
                        status: st,
                        passengerNames: names,
                        canEdit: canEditPassages,
                        onAction: () => _openPassageActions(context, ref, g),
                      );
                    }

                    final occ = dateList[i];
                    final g = occ.passage;
                    final expected = store.expectedCentsForPassage(g);
                    final names = _passengersOf(
                      store,
                      g,
                    ).map((p) => p.name).join(', ');
                    return _PassageDateCard(
                      occurrence: occ,
                      expected: expected,
                      passengerNames: names,
                      canEdit: canEditPassages,
                      onAction: () => _openPassageActions(context, ref, g),
                    );
                  },
                ),
        ),
      ],
    );
  }

  void _retryRemoteLoad(bool canViewFinancialData) {
    ref.invalidate(eventPassagesProvider(widget.eventId));
    ref.invalidate(eventPassengersProvider(widget.eventId));
    if (canViewFinancialData) {
      ref.invalidateOperationalEventDetail(widget.eventId);
    }
  }

  Future<void> _openRemotePassageEdit(
    BuildContext context,
    PassageGroup group,
  ) async {
    if (!OperationalUiBoundary.isCurrent(context) || _isDeletingRemotePassage) return;
    final access = ref.read(eventEffectiveAccessProvider(widget.eventId));
    if (!access.isReady || !access.canEditPassages) return;
    await Navigator.push<Object?>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            PassageFormPage(eventId: widget.eventId, passageId: group.id),
      ),
    );
  }

  Future<void> _openRemoteFinancial(PassageGroup group) async {
    final access = ref.read(eventEffectiveAccessProvider(widget.eventId));
    if (_isDeletingRemotePassage || !access.isReady || !access.canViewFinancialData) return;
    await Navigator.push<Object?>(context, MaterialPageRoute(
      builder: (_) => RemotePaymentPage(eventId: widget.eventId, passageId: group.id),
    ));
    if ((mounted && OperationalUiBoundary.isCurrent(context))) _retryRemoteLoad(true);
  }

  Future<void> _onRemoteDeletePassagePressed(
    PassageGroup group,
    List<Passenger> passengers,
  ) async {
    if (!OperationalUiBoundary.isCurrent(context) || _isDeletingRemotePassage) return;
    final access = ref.read(eventEffectiveAccessProvider(widget.eventId));
    if (!access.isReady || !access.canDeletePassages) return;

    final confirmed = await _showRemoteDeletionConfirmDialog(
      group: group,
      passengers: passengers,
    );
    if (!confirmed || (!mounted || !OperationalUiBoundary.isCurrent(context)) || _isDeletingRemotePassage) return;

    final latestAccess = ref.read(eventEffectiveAccessProvider(widget.eventId));
    if (!latestAccess.isReady || !latestAccess.canDeletePassages) {
      await showStoreMessage(
        context,
        const StoreResult.error('Sem permissão para esta operação.'),
      );
      return;
    }

    setState(() => _deletingPassageId = group.id);
    late final ({StoreResult result, List<String> orphanReceiptCandidates})
    outcome;
    try {
      outcome = await ref
          .read(passagesRepositoryProvider)
          .deletePassage(passageId: group.id);
    } catch (e) {
      outcome = (
        result: mapSupabaseError(e),
        orphanReceiptCandidates: const <String>[],
      );
    } finally {
      if ((mounted && OperationalUiBoundary.isCurrent(context))) {
        setState(() => _deletingPassageId = null);
      }
    }

    if ((!mounted || !OperationalUiBoundary.isCurrent(context))) return;
    if (!outcome.result.ok) {
      await showStoreMessage(context, outcome.result);
      return;
    }

    ref.invalidate(eventPassagesProvider(widget.eventId));
    ref.invalidate(eventPassengersProvider(widget.eventId));
    if (latestAccess.canViewFinancialData) {
      ref.invalidateOperationalEventDetail(widget.eventId);
    }

    await showStoreMessage(
      context,
      StoreResult.ok(
        outcome.result.message.trim().isNotEmpty
            ? outcome.result.message
            : 'Passagem excluída com sucesso.',
      ),
    );
  }

  Future<bool> _showRemoteDeletionConfirmDialog({
    required PassageGroup group,
    required List<Passenger> passengers,
  }) async {
    final passengerCount = passengers.isNotEmpty
        ? passengers.length
        : group.passengerIds.length;
    final passengerNames = passengers
        .map((p) => p.name.trim())
        .where((name) => name.isNotEmpty)
        .join(', ');

    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Excluir passagem'),
        content: SingleChildScrollView(
          child: Text(
            'Comprador: ${group.buyerName}\n'
            'Passageiros vinculados ($passengerCount)'
            '${passengerNames.isNotEmpty ? ': $passengerNames' : ''}\n'
            '\n'
            'Tem certeza de que deseja excluir esta passagem? '
            'A operação excluirá a passagem e os vínculos dos passageiros '
            'correspondentes neste evento, preservando o cadastro das pessoas '
            'e participações em outros eventos.\n'
            '\n'
            'Pagamentos e comprovantes não são apagados por esta ação: '
            'se houver registros financeiros ou operacionais vinculados, '
            'o servidor bloqueará a exclusão.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Excluir passagem'),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  Widget _buildRemote(BuildContext context, ThemeData theme, bool isDark) {
    final access = ref.watch(eventEffectiveAccessProvider(widget.eventId));

    // Autorização fail-closed: nunca lê dados remotos em loading/erro/sem permissão.
    if (access.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (access.hasError || !access.isReady) {
      return Center(
        child: EmptyState(
          icon: Icons.lock_outline,
          title: 'Permissões indisponíveis',
          subtitle:
              access.errorMessage ??
              'Não foi possível validar suas permissões para este evento.',
        ),
      );
    }

    if (!access.canReadPassageRecords) {
      return const Center(
        child: EmptyState(
          icon: Icons.lock_outline,
          title: 'Sem permissão para visualizar passagens',
          subtitle:
              'Seu nível de acesso neste evento não autoriza a consulta de passagens.',
        ),
      );
    }

    final canEditPassages = access.isReady && access.canEditPassages;
    final canDeletePassages = access.isReady && access.canDeletePassages;
    final canViewFinancialData = access.canViewFinancialData;

    final passagesAsync = ref.watchOperational(eventPassagesProvider(widget.eventId));
    final passengersAsync = ref.watchOperational(eventPassengersProvider(widget.eventId));
    final eventAsync = canViewFinancialData
        ? ref.watchOperational(eventDetailProvider(widget.eventId))
        : null;

    if (passagesAsync.isLoading ||
        passengersAsync.isLoading ||
        (eventAsync?.isLoading ?? false)) {
      return const Center(child: CircularProgressIndicator());
    }

    if (passagesAsync.hasError ||
        passengersAsync.hasError ||
        (eventAsync?.hasError ?? false)) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const EmptyState(
              icon: Icons.cloud_off_outlined,
              title: 'Erro ao carregar passagens',
              subtitle:
                  'Não foi possível carregar as passagens no Supabase. '
                  'Nenhum dado local foi usado.',
            ),
            const SizedBox(height: AppSpacing.sm),
            FilledButton.tonal(
              onPressed: () => _retryRemoteLoad(canViewFinancialData),
              child: const Text('Tentar novamente'),
            ),
          ],
        ),
      );
    }

    final eventPassages = passagesAsync.value ?? const <PassageGroup>[];
    final allPassengers = passengersAsync.value ?? const <Passenger>[];
    final passengerById = {for (final p in allPassengers) p.id: p};
    final remoteEvent = eventAsync?.value;
    final showFinancial = canViewFinancialData && remoteEvent != null;

    List<Passenger> passengersOf(PassageGroup g) => g.passengerIds
        .map((id) => passengerById[id])
        .whereType<Passenger>()
        .toList();

    final effectiveFilter =
        (!showFinancial &&
            (_filter == PassagesStatusFilter.finance ||
                _filter == PassagesStatusFilter.ok))
        ? PassagesStatusFilter.all
        : _filter;

    final base = eventPassages.where((g) {
      return PassagesQuery.matchesSearch(
        passage: g,
        query: _search.text,
        passengers: passengersOf(g),
      );
    }).toList();

    final dataPendingCount = base
        .where((g) => PassagesQuery.hasDataPending(passengersOf(g)))
        .length;

    PassagesFilterCounts? financialCounts;
    if (showFinancial) {
      financialCounts = PassagesQuery.countByStatus(
        passages: base,
        financialStatusOf: (g) => PassageFinancialCalculator.financialStatus(
          passage: g,
          event: remoteEvent,
          passengerById: (id) => passengerById[id],
        ),
        passengersOf: passengersOf,
      );
    }

    final filtered = base.where((g) {
      if (showFinancial) {
        final st = PassageFinancialCalculator.financialStatus(
          passage: g,
          event: remoteEvent,
          passengerById: (id) => passengerById[id],
        );
        return PassagesQuery.matchesStatusFilter(
          filter: effectiveFilter,
          financialStatus: st,
          passengers: passengersOf(g),
        );
      }
      if (effectiveFilter == PassagesStatusFilter.data) {
        return PassagesQuery.hasDataPending(passengersOf(g));
      }
      return true;
    }).toList();

    return PopScope(
      canPop: !_isDeletingRemotePassage,
      child: Column(
        children: [
          Container(
            color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.sm,
              AppSpacing.md,
              AppSpacing.sm,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (access.canRegisterPassages)
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.icon(
                      key: const ValueKey('remote-create-passage'),
                      onPressed: _isDeletingRemotePassage ? null : () async {
                        if (!OperationalUiBoundary.isCurrent(context) || !ref.read(eventEffectiveAccessProvider(widget.eventId)).canRegisterPassages) return;
                        await Navigator.push<Object?>(
                          context,
                          MaterialPageRoute(builder: (_) => PassageFormPage(eventId: widget.eventId)),
                        );
                        if (mounted && context.mounted && OperationalUiBoundary.isCurrent(context)) {
                          _retryRemoteLoad(canViewFinancialData);
                        }
                      },
                      icon: const Icon(Icons.add),
                      label: const Text('Nova passagem'),
                    ),
                  ),
                TextField(
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: showFinancial
                        ? 'Buscar por comprador ou passageiro...'
                        : 'Buscar por responsável ou passageiro...',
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
                    children: [
                      _FilterBtn(
                        label: 'Todas',
                        count: base.length,
                        selected: effectiveFilter == PassagesStatusFilter.all,
                        onTap: () =>
                            setState(() => _filter = PassagesStatusFilter.all),
                      ),
                      if (showFinancial && financialCounts != null)
                        _FilterBtn(
                          label: 'Pend. financeira',
                          count: financialCounts.finance,
                          icon: Icons.error_outline,
                          color: AppColors.danger,
                          selected:
                              effectiveFilter == PassagesStatusFilter.finance,
                          onTap: () => setState(
                            () => _filter = PassagesStatusFilter.finance,
                          ),
                        ),
                      _FilterBtn(
                        label: 'Pend. de dados',
                        count: showFinancial && financialCounts != null
                            ? financialCounts.data
                            : dataPendingCount,
                        icon: Icons.warning_amber_rounded,
                        color: AppColors.warning,
                        selected: effectiveFilter == PassagesStatusFilter.data,
                        onTap: () =>
                            setState(() => _filter = PassagesStatusFilter.data),
                      ),
                      if (showFinancial && financialCounts != null)
                        _FilterBtn(
                          label: 'Tudo OK',
                          count: financialCounts.ok,
                          icon: Icons.check_circle_outline,
                          color: AppColors.success,
                          selected: effectiveFilter == PassagesStatusFilter.ok,
                          onTap: () =>
                              setState(() => _filter = PassagesStatusFilter.ok),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Divider(
            height: 1,
            color: isDark ? AppColors.borderDark : AppColors.borderLight,
          ),
          Expanded(
            child: filtered.isEmpty
                ? EmptyState(
                    icon: Icons.receipt_long_outlined,
                    title: 'Nenhuma passagem',
                    subtitle: eventPassages.isEmpty
                        ? 'Nenhuma passagem registrada para este evento.'
                        : 'Nenhuma passagem encontrada com os filtros atuais.',
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    itemCount: filtered.length,
                    separatorBuilder: (_, __) =>
                        const SizedBox(height: AppSpacing.sm),
                    itemBuilder: (context, i) {
                      final g = filtered[i];
                      final paxList = passengersOf(g);
                      final names = paxList.map((p) => p.name).join(', ');
                      if (showFinancial) {
                        final expected =
                            PassageFinancialCalculator.expectedCentsForPassage(
                              passage: g,
                              event: remoteEvent,
                              passengerById: (id) => passengerById[id],
                            );
                        final paid = g.paidCents;
                        final pending = expected - paid;
                        final st = PassageFinancialCalculator.financialStatus(
                          passage: g,
                          event: remoteEvent,
                          passengerById: (id) => passengerById[id],
                        );
                        return _RemotePassageCard(
                          group: g,
                          passengerNames: names,
                          canEdit: canEditPassages,
                          onEdit: () => _openRemotePassageEdit(context, g),
                          onFinancial: () => _openRemoteFinancial(g),
                          canDelete: canDeletePassages,
                          onDelete: () =>
                              _onRemoteDeletePassagePressed(g, paxList),
                          isDeleting: _isDeletingRemotePassage,
                          isDeletingThis: _deletingPassageId == g.id,
                          expected: expected,
                          paid: paid,
                          pending: pending,
                          status: st,
                          showFinancial: true,
                        );
                      }
                      return _RemotePassageCard(
                        group: g,
                        passengerNames: names,
                        canEdit: canEditPassages,
                        onEdit: () => _openRemotePassageEdit(context, g),
                        canDelete: canDeletePassages,
                        onDelete: () =>
                            _onRemoteDeletePassagePressed(g, paxList),
                        isDeleting: _isDeletingRemotePassage,
                        isDeletingThis: _deletingPassageId == g.id,
                        showFinancial: false,
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _openPassageActions(
    BuildContext context,
    WidgetRef ref,
    PassageGroup group,
  ) async {
    final isLocal = ref.read(backendModeProvider) == BackendMode.local;
    final access = ref.read(eventEffectiveAccessProvider(widget.eventId));
    if (!access.isReady || !access.canEditPassages) return;

    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.md,
                AppSpacing.lg,
                AppSpacing.sm,
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.receipt_long_outlined,
                    color: AppColors.brand,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          group.buyerName,
                          style: Theme.of(ctx).textTheme.titleSmall,
                        ),
                        Text(
                          'Escolha uma ação',
                          style: Theme.of(ctx).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: AppColors.brand.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                ),
                child: const Icon(
                  Icons.edit_outlined,
                  size: 18,
                  color: AppColors.brand,
                ),
              ),
              title: const Text('Editar passagem'),
              subtitle: const Text(
                'Comprador, forma de pagamento e passageiros',
              ),
              onTap: () => Navigator.pop(ctx, 'edit'),
            ),
            if (isLocal) ...[
              ListTile(
                leading: Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: AppColors.success.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                  ),
                  child: const Icon(
                    Icons.payments_outlined,
                    size: 18,
                    color: AppColors.success,
                  ),
                ),
                title: const Text('Registrar pagamento'),
                subtitle: const Text(
                  'Soma ao valor recebido sem apagar o histórico',
                ),
                onTap: () => Navigator.pop(ctx, 'pay'),
              ),
              ListTile(
                leading: Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: AppColors.danger.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                  ),
                  child: const Icon(
                    Icons.delete_outline,
                    size: 18,
                    color: AppColors.danger,
                  ),
                ),
                title: const Text('Excluir passagem'),
                subtitle: const Text(
                  'Remove a passagem, passageiros e histórico financeiro',
                ),
                onTap: () => Navigator.pop(ctx, 'delete'),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
          ],
        ),
      ),
    );
    if ((!context.mounted || !OperationalUiBoundary.isCurrent(context)) || action == null) return;
    if (action == 'edit') {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) =>
              PassageFormPage(eventId: widget.eventId, passageId: group.id),
        ),
      );
      return;
    }
    if (action == 'pay') {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) =>
              RegisterPaymentPage(eventId: widget.eventId, passageId: group.id),
        ),
      );
      return;
    }
    if (action == 'delete') {
      await _onDeletePassagePressed(group);
    }
  }

  Future<void> _onDeletePassagePressed(PassageGroup group) async {
    final isLocal = ref.read(backendModeProvider) == BackendMode.local;
    if (!isLocal) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Exclusão indisponível'),
          content: const Text(
            'A exclusão segura de passagens ainda não está disponível '
            'no modo remoto.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Entendi'),
            ),
          ],
        ),
      );
      return;
    }

    final store = ref.read(localStoreProvider);
    final impact = store.describePassageDeletionImpact(passageId: group.id);
    if (impact == null) {
      await showStoreMessage(
        context,
        const StoreResult.error('Passagem não encontrada.'),
      );
      return;
    }

    if (!impact.canDelete) {
      await _showDeletionBlockedDialog(impact);
      return;
    }

    final confirmed = await _showDeletionConfirmDialog(impact);
    if (!confirmed || (!mounted || !OperationalUiBoundary.isCurrent(context))) return;

    final passageBefore = store.passageById(group.id);
    if (passageBefore == null) return;
    final passengersBefore = passageBefore.passengerIds
        .map(store.passengerById)
        .whereType<Passenger>()
        .toList();
    final passengerIds = passageBefore.passengerIds.toSet();
    final allocationsBefore = store
        .allocationsForEvent(widget.eventId, activeOnly: false)
        .where((a) => passengerIds.contains(a.passengerId))
        .toList();
    final allocationIds = allocationsBefore.map((a) => a.id).toSet();
    final checkInsBefore = store.checkIns
        .where((c) => allocationIds.contains(c.allocationId))
        .toList();

    final outcome = await ref
        .read(passagesRepositoryProvider)
        .deletePassage(passageId: group.id);

    if (!outcome.result.ok) {
      if ((mounted && OperationalUiBoundary.isCurrent(context))) await showStoreMessage(context, outcome.result);
      return;
    }

    await store.flushPersist();
    if ((!mounted || !OperationalUiBoundary.isCurrent(context))) return;

    if (store.lastPersistError != null) {
      store.restoreDeletedPassageInMemory(
        passage: passageBefore,
        passengersSnapshot: passengersBefore,
        allocationsToRestore: allocationsBefore,
        checkInsToRestore: checkInsBefore,
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            store.lastPersistError ??
                'Não foi possível gravar a exclusão. Nada foi confirmado.',
          ),
        ),
      );
      return;
    }

    final failedDeletes = <String>[];
    for (final path in outcome.orphanReceiptCandidates) {
      if (store.isReceiptPathReferenced(path)) continue;
      try {
        await ReceiptStorageService.deleteReceipt(path);
      } catch (_) {
        failedDeletes.add(path.split(RegExp(r'[\\/]')).last);
      }
    }

    if ((!mounted || !OperationalUiBoundary.isCurrent(context))) return;
    await showStoreMessage(context, outcome.result);
    if (failedDeletes.isNotEmpty && (mounted && OperationalUiBoundary.isCurrent(context))) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Passagem excluída, mas a limpeza de arquivos ficou pendente: '
            '${failedDeletes.join(', ')}.',
          ),
        ),
      );
    }
  }

  Future<void> _showDeletionBlockedDialog(PassageDeletionImpact impact) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Exclusão bloqueada'),
        content: SingleChildScrollView(
          child: Text(impact.blockMessages.join('\n\n')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Entendi'),
          ),
        ],
      ),
    );
  }

  Future<bool> _showDeletionConfirmDialog(PassageDeletionImpact impact) async {
    final passengers = impact.passengerNames.isEmpty
        ? 'nenhum'
        : impact.passengerNames.join(', ');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Excluir passagem'),
        content: SingleChildScrollView(
          child: Text(
            'Comprador: ${impact.buyerName}\n'
            'Evento: ${impact.eventTheme}\n'
            'Passageiros (${impact.passengerCount}): $passengers\n'
            'Valor esperado: ${AppFormatters.cents(impact.expectedCents)}\n'
            'Total recebido: ${AppFormatters.cents(impact.paidCents)}\n'
            'Transações financeiras: ${impact.paymentRecordCount}\n'
            'Comprovantes associados: ${impact.receiptPaths.length}\n'
            '\n'
            'Tem certeza de que deseja excluir esta passagem? '
            'A operação removerá a passagem, seus passageiros vinculados '
            'e o histórico financeiro associado. '
            'Os valores recebidos deixarão de integrar os totais do evento. '
            'Esta ação não poderá ser desfeita.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Excluir passagem'),
          ),
        ],
      ),
    );
    return ok ?? false;
  }
}

class _RemotePassageCard extends StatelessWidget {
  final PassageGroup group;
  final String passengerNames;
  final bool canEdit;
  final VoidCallback onEdit;
  final VoidCallback? onFinancial;
  final bool canDelete;
  final VoidCallback? onDelete;
  final bool isDeleting;
  final bool isDeletingThis;
  final bool showFinancial;
  final int? expected;
  final int? paid;
  final int? pending;
  final FinancialStatus? status;

  const _RemotePassageCard({
    required this.group,
    required this.passengerNames,
    required this.canEdit,
    required this.onEdit,
    this.onFinancial,
    this.canDelete = false,
    this.onDelete,
    this.isDeleting = false,
    this.isDeletingThis = false,
    required this.showFinancial,
    this.expected,
    this.paid,
    this.pending,
    this.status,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;

    return Material(
      color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
      borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
      child: InkWell(
        onTap: (canEdit && !isDeleting) ? onEdit : null,
        borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
            border: Border.all(
              color: isDark ? AppColors.borderDark : AppColors.borderLight,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  AppSpacing.md,
                  AppSpacing.sm,
                  AppSpacing.sm,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            group.buyerName,
                            style: OperationalTypography.passengerName(
                              theme.textTheme,
                            ),
                            maxLines: 2,
                            softWrap: true,
                          ),
                          if (showFinancial) ...[
                            const SizedBox(height: 2),
                            Text(
                              [
                                group.paymentMethod.label,
                                if (group.deadlineBypass) 'após prazo',
                              ].join(' · '),
                              style: OperationalTypography.secondary(
                                theme.textTheme,
                                color: cs.onSurfaceVariant,
                              ),
                              maxLines: 2,
                              softWrap: true,
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (showFinancial && status != null)
                      Flexible(child: StatusChip.finance(status!)),
                    if (showFinancial && onFinancial != null)
                      IconButton(
                        key: ValueKey('remote-financial-${group.id}'),
                        onPressed: isDeleting ? null : onFinancial,
                        icon: const Icon(Icons.payments_outlined, size: 18),
                        color: AppColors.brand,
                        tooltip: 'Financeiro da passagem',
                        visualDensity: VisualDensity.compact,
                      ),
                    if (canEdit)
                      IconButton(
                        onPressed: isDeleting ? null : onEdit,
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        color: AppColors.brand,
                        tooltip: 'Editar passagem',
                        visualDensity: VisualDensity.compact,
                      ),
                    if (canDelete)
                      IconButton(
                        onPressed: isDeleting ? null : onDelete,
                        icon: isDeletingThis
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.delete_outline, size: 18),
                        color: AppColors.danger,
                        tooltip: 'Excluir passagem',
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
              ),
              if (passengerNames.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.people_outline,
                        size: 13,
                        color: cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          passengerNames,
                          style: OperationalTypography.content(
                            theme.textTheme,
                            color: cs.onSurfaceVariant,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: AppSpacing.sm),
              if (showFinancial &&
                  expected != null &&
                  paid != null &&
                  pending != null) ...[
                Divider(
                  height: 1,
                  color: isDark ? AppColors.borderDark : AppColors.borderLight,
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.sm,
                  ),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final narrow = constraints.maxWidth < 420;
                      final p = pending!;
                      final items = <Widget>[
                        _FinValue(
                          label: 'Esperado',
                          value: AppFormatters.cents(expected!),
                        ),
                        _FinValue(
                          label: 'Recebido',
                          value: AppFormatters.cents(paid!),
                          color: AppColors.success,
                        ),
                        _FinValue(
                          label: 'Pendente',
                          value: p > 0
                              ? AppFormatters.cents(p)
                              : (p < 0
                                    ? '+ ${AppFormatters.cents(-p)}'
                                    : 'Quitado'),
                          color: p > 0
                              ? AppColors.danger
                              : (p < 0 ? AppColors.info : AppColors.success),
                        ),
                      ];
                      if (narrow) {
                        return Wrap(
                          spacing: AppSpacing.lg,
                          runSpacing: AppSpacing.sm,
                          children: items,
                        );
                      }
                      return Row(
                        children: [
                          for (var i = 0; i < items.length; i++) ...[
                            if (i > 0) const SizedBox(width: AppSpacing.md),
                            Expanded(child: items[i]),
                          ],
                        ],
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _PassageCard extends StatelessWidget {
  final PassageGroup group;
  final int expected;
  final int paid;
  final int pending;
  final FinancialStatus status;
  final String passengerNames;
  final bool canEdit;
  final VoidCallback onAction;

  const _PassageCard({
    required this.group,
    required this.expected,
    required this.paid,
    required this.pending,
    required this.status,
    required this.passengerNames,
    required this.canEdit,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;

    return Material(
      color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
      borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
      child: InkWell(
        onTap: canEdit ? onAction : null,
        borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
            border: Border.all(
              color: isDark ? AppColors.borderDark : AppColors.borderLight,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Cabeçalho
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  AppSpacing.md,
                  AppSpacing.sm,
                  AppSpacing.sm,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            group.buyerName,
                            style: OperationalTypography.passengerName(
                              theme.textTheme,
                            ),
                            maxLines: 2,
                            softWrap: true,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            [
                              group.paymentMethod.label,
                              if (group.deadlineBypass) 'após prazo',
                            ].join(' · '),
                            style: OperationalTypography.secondary(
                              theme.textTheme,
                              color: cs.onSurfaceVariant,
                            ),
                            maxLines: 2,
                            softWrap: true,
                          ),
                        ],
                      ),
                    ),
                    // Flexible: status longo (ex.: "Pagamento parcial") + text
                    // scale não estoura a Row do cabeçalho em ~360px.
                    Flexible(child: StatusChip.finance(status)),
                    if (canEdit)
                      IconButton(
                        onPressed: onAction,
                        icon: const Icon(Icons.more_vert, size: 18),
                        color: cs.onSurfaceVariant,
                        tooltip: 'Ações',
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
              ),
              // Passageiros
              if (passengerNames.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.people_outline,
                        size: 13,
                        color: cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          passengerNames,
                          style: OperationalTypography.content(
                            theme.textTheme,
                            color: cs.onSurfaceVariant,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: AppSpacing.sm),
              // Divisor
              Divider(
                height: 1,
                color: isDark ? AppColors.borderDark : AppColors.borderLight,
              ),
              // Valores financeiros
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.sm,
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    // Row intrínseca estourava ~110px em 360 e ~40px em 430.
                    final narrow = constraints.maxWidth < 420;
                    final items = <Widget>[
                      _FinValue(
                        label: 'Esperado',
                        value: AppFormatters.cents(expected),
                      ),
                      _FinValue(
                        label: 'Recebido',
                        value: AppFormatters.cents(paid),
                        color: AppColors.success,
                      ),
                      _FinValue(
                        label: 'Pendente',
                        value: pending > 0
                            ? AppFormatters.cents(pending)
                            : (pending < 0
                                  ? '+ ${AppFormatters.cents(-pending)}'
                                  : 'Quitado'),
                        color: pending > 0
                            ? AppColors.danger
                            : (pending < 0
                                  ? AppColors.info
                                  : AppColors.success),
                      ),
                    ];
                    if (narrow) {
                      return Wrap(
                        spacing: AppSpacing.lg,
                        runSpacing: AppSpacing.sm,
                        children: items,
                      );
                    }
                    return Row(
                      children: [
                        for (var i = 0; i < items.length; i++) ...[
                          if (i > 0) const SizedBox(width: AppSpacing.md),
                          Expanded(child: items[i]),
                        ],
                      ],
                    );
                  },
                ),
              ),
              if (group.receiptPaths.isNotEmpty) ...[
                Divider(
                  height: 1,
                  color: isDark ? AppColors.borderDark : AppColors.borderLight,
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.attach_file_rounded,
                        size: 14,
                        color: AppColors.primary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${group.receiptPaths.length} comprovante${group.receiptPaths.length > 1 ? 's' : ''}:',
                        style: OperationalTypography.secondary(
                          theme.textTheme,
                          weight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: group.receiptPaths.map((path) {
                              final fileName = path
                                  .split(RegExp(r'[\\/]'))
                                  .last;
                              final isPdf = fileName.toLowerCase().endsWith(
                                '.pdf',
                              );
                              return Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: InkWell(
                                  onTap: () {
                                    ReceiptViewModal.show(
                                      context: context,
                                      filePath: path,
                                      fileName: fileName,
                                    );
                                  },
                                  borderRadius: BorderRadius.circular(4),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: isPdf
                                          ? AppColors.danger.withValues(
                                              alpha: 0.1,
                                            )
                                          : AppColors.primary.withValues(
                                              alpha: 0.1,
                                            ),
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(
                                        color:
                                            (isPdf
                                                    ? AppColors.danger
                                                    : AppColors.primary)
                                                .withValues(alpha: 0.3),
                                        width: 0.5,
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          isPdf
                                              ? Icons.picture_as_pdf
                                              : Icons.image,
                                          size: 12,
                                          color: isPdf
                                              ? AppColors.danger
                                              : AppColors.primary,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          fileName,
                                          style: OperationalTypography.meta(
                                            theme.textTheme,
                                            color: isPdf
                                                ? AppColors.danger
                                                : AppColors.primary,
                                            weight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _FinValue extends StatelessWidget {
  final String label;
  final String value;
  final Color? color;

  const _FinValue({required this.label, required this.value, this.color});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: OperationalTypography.financialLabel(theme.textTheme, cs),
          softWrap: true,
        ),
        Text(
          value,
          style: OperationalTypography.financialValue(
            theme.textTheme,
            color: color ?? cs.onSurface,
          ),
          softWrap: true,
        ),
      ],
    );
  }
}

class _FilterBtn extends StatelessWidget {
  final String label;
  final int count;
  final IconData? icon;
  final Color? color;
  final bool selected;
  final VoidCallback onTap;

  const _FilterBtn({
    required this.label,
    required this.count,
    this.icon,
    this.color,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    // Ícone via avatar + Text no label: evita truncar o rótulo quando um Row
    // interno compete por espaço sob as restrições do RawChip (maxLines: 1).
    return FilterChip(
      avatar: icon != null
          ? Icon(
              icon,
              size: 16,
              color: selected ? (color ?? AppColors.brand) : null,
            )
          : null,
      label: Text('$label ($count)'),
      selected: selected,
      onSelected: (_) => onTap(),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }
}

class _DateCountersBanner extends StatelessWidget {
  final PassagesDateQueryResult result;

  const _DateCountersBanner({required this.result});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: isDark ? AppColors.infoBgDark : AppColors.infoBg,
        borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
        border: Border.all(color: AppColors.info.withValues(alpha: 0.3)),
      ),
      child: Wrap(
        spacing: AppSpacing.md,
        runSpacing: AppSpacing.xs,
        children: [
          Text(
            '${result.uniquePassageCount} passagem${result.uniquePassageCount == 1 ? '' : 'ns'}',
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w700,
              color: AppColors.info,
            ),
          ),
          Text(
            '${result.registeredCount} cadastro${result.registeredCount == 1 ? '' : 's'}',
            style: theme.textTheme.bodySmall?.copyWith(color: AppColors.info),
          ),
          Text(
            '${result.withPaymentsCount} c/ pagamento',
            style: theme.textTheme.bodySmall?.copyWith(color: AppColors.info),
          ),
          Text(
            '${result.transactionCount} transaç${result.transactionCount == 1 ? 'ão' : 'ões'}',
            style: theme.textTheme.bodySmall?.copyWith(color: AppColors.info),
          ),
          Text(
            'Recebido: ${AppFormatters.cents(result.receivedCents)}',
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w700,
              color: AppColors.info,
            ),
          ),
        ],
      ),
    );
  }
}

class _PassageDateCard extends StatelessWidget {
  final PassageDateOccurrence occurrence;
  final int expected;
  final String passengerNames;
  final bool canEdit;
  final VoidCallback onAction;

  const _PassageDateCard({
    required this.occurrence,
    required this.expected,
    required this.passengerNames,
    required this.canEdit,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;
    final g = occurrence.passage;

    return Material(
      color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
      borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
      child: InkWell(
        onTap: canEdit ? onAction : null,
        borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
            border: Border.all(
              color: isDark ? AppColors.borderDark : AppColors.borderLight,
            ),
          ),
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      g.buyerName,
                      style: OperationalTypography.passengerName(
                        theme.textTheme,
                      ),
                    ),
                  ),
                  if (canEdit)
                    IconButton(
                      onPressed: onAction,
                      icon: const Icon(Icons.more_vert, size: 18),
                      color: cs.onSurfaceVariant,
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
              if (passengerNames.isNotEmpty) ...[
                Text(
                  'Passageiros: $passengerNames',
                  style: OperationalTypography.content(
                    theme.textTheme,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
              ],
              Text(
                'Esperado (passagem): ${AppFormatters.cents(expected)}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                'Recebido nesta data: ${AppFormatters.cents(occurrence.receivedOnDateCents)}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: AppColors.success,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                'Acontecimentos',
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (occurrence.registeredOnDate)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '• Cadastro nesta data'
                    '${g.registrationDate != null ? ' (${AppFormatters.date(g.registrationDate!.asLocalDateTime)})' : ''}',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ...occurrence.paymentsOnDate.map((r) {
                final payer = r.payerNameSnapshot ?? 'Pagador não informado';
                final allocs = r.allocations;
                String beneficiaries;
                String daysPaid;
                if (allocs == null) {
                  beneficiaries = 'Destinação histórica desconhecida';
                  daysPaid = '—';
                } else if (allocs.isEmpty) {
                  beneficiaries = 'Sem destinação individual';
                  daysPaid = '—';
                } else {
                  beneficiaries = allocs
                      .map(
                        (a) =>
                            '${a.passengerNameSnapshot} (${AppFormatters.cents(a.amountCents)})',
                      )
                      .join('; ');
                  daysPaid = allocs
                      .map(
                        (a) =>
                            '${a.passengerNameSnapshot}: ${AppFormatters.date(a.eventDate.asLocalDateTime)}',
                      )
                      .join('; ');
                }
                return Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.sm),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(AppSpacing.sm),
                    decoration: BoxDecoration(
                      color: isDark
                          ? AppColors.surfaceElevatedDark
                          : AppColors.canvasLight,
                      borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Pagamento · ${AppFormatters.cents(r.amountCents)} · ${r.method.label}',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          'Pagador: $payer',
                          style: theme.textTheme.bodySmall,
                        ),
                        Text(
                          'Beneficiários: $beneficiaries',
                          style: theme.textTheme.bodySmall,
                        ),
                        Text(
                          'Dias do evento: $daysPaid',
                          style: theme.textTheme.bodySmall,
                        ),
                        if (r.receiptPath != null) ...[
                          const SizedBox(height: 4),
                          InkWell(
                            onTap: () {
                              final path = r.receiptPath!;
                              final fileName = path
                                  .split(RegExp(r'[\\/]'))
                                  .last;
                              ReceiptViewModal.show(
                                context: context,
                                filePath: path,
                                fileName: r.receiptFileName ?? fileName,
                              );
                            },
                            child: Text(
                              'Comprovante: ${r.receiptFileName ?? r.receiptPath!.split(RegExp(r'[\\/]')).last}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: AppColors.primary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              }),
            ],
          ),
        ),
      ),
    );
  }
}
