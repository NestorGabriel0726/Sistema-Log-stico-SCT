import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/config/backend_mode.dart';
import '../../core/formatters.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/theme_mode_provider.dart';
import '../../core/widgets/demo_banner.dart';
import '../../core/widgets/ui_bits.dart';
import '../../data/authorization_providers.dart';
import '../../data/providers.dart';
import '../../domain/models.dart';
import '../../domain/authorization/sct_permission.dart';
import '../../domain/repositories/repositories_provider.dart';
import '../notifications/notification_center.dart';
import 'event_tabs.dart';
import 'tabs/remote_event_settings_tab.dart';
import 'passage_form_page.dart';
import '../events/event_form_page.dart';

class EventDetailPage extends ConsumerStatefulWidget {
  final String eventId;
  const EventDetailPage({super.key, required this.eventId});

  @override
  ConsumerState<EventDetailPage> createState() => _EventDetailPageState();
}

class _EventDetailPageState extends ConsumerState<EventDetailPage>
    with SingleTickerProviderStateMixin {
  int _tab = 0;
  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    // Inicializa com número máximo de tabs possível; ajustado no build
    _tabController = TabController(length: 7, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(backendModeProvider) == BackendMode.supabase) {
      return _RemoteEventDetail(eventId: widget.eventId);
    }
    final store = ref.watch(localStoreProvider);
    final access = ref.watch(eventEffectiveAccessProvider(widget.eventId));
    final user = store.user!;
    final event = store.eventById(widget.eventId);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final themeMode = ref.watch(themeModeProvider);
    final themeIcon = switch (themeMode) {
      ThemeMode.light => Icons.light_mode_outlined,
      ThemeMode.dark => Icons.dark_mode_outlined,
      ThemeMode.system => Icons.brightness_auto_outlined,
    };

    if (event == null) {
      return Scaffold(
        appBar: AppBar(
          leading: BackButton(onPressed: () => context.go('/events')),
        ),
        body: const EmptyState(
          icon: Icons.error_outline,
          title: 'Evento não encontrado',
        ),
      );
    }

    final tabs = <_TabSpec>[
      const _TabSpec(
        'Visão geral',
        Icons.space_dashboard_outlined,
        Icons.space_dashboard_rounded,
      ),
      const _TabSpec(
        'Ônibus',
        Icons.directions_bus_outlined,
        Icons.directions_bus_rounded,
      ),
      const _TabSpec('Passageiros', Icons.people_outline, Icons.people_rounded),
      if (user.canViewFinance)
        const _TabSpec(
          'Passagens',
          Icons.receipt_long_outlined,
          Icons.receipt_long_rounded,
        ),
      const _TabSpec(
        'Check-in',
        Icons.how_to_reg_outlined,
        Icons.how_to_reg_rounded,
      ),
      const _TabSpec('Histórico', Icons.history_outlined, Icons.history),
      if (user.canManageEvent)
        const _TabSpec('Configurações', Icons.tune_outlined, Icons.tune),
    ];

    if (_tab >= tabs.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _tab = 0);
      });
    }

    // Recria o TabController se o número de abas mudou
    if (_tabController.length != tabs.length) {
      _tabController.dispose();
      _tabController = TabController(
        length: tabs.length,
        vsync: this,
        initialIndex: _tab.clamp(0, tabs.length - 1),
      );
      _tabController.addListener(() {
        if (mounted) setState(() => _tab = _tabController.index);
      });
    }

    final panes = <Widget>[
      OverviewTab(eventId: widget.eventId, showFinance: user.canViewFinance),
      VehiclesTab(eventId: widget.eventId),
      PassengersTab(eventId: widget.eventId),
      if (user.canViewFinance) PassagesTab(eventId: widget.eventId),
      CheckInTab(eventId: widget.eventId),
      HistoryTab(eventId: widget.eventId),
      if (user.canManageEvent) SettingsTab(event: event),
    ];

    final currentTab = _tab.clamp(0, tabs.length - 1);
    final currentLabel = tabs[currentTab].label;

    return Scaffold(
      backgroundColor: isDark ? AppColors.canvasDark : AppColors.canvasLight,
      floatingActionButton: _fab(
        context,
        ref,
        user,
        access,
        event,
        currentLabel,
      ),
      body: Column(
        children: [
          const DemoBanner(),
          // ─── Cabeçalho do evento ──────────────────────────────────────────
          Container(
            color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
            child: Column(
              children: [
                // Barra de navegação superior
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.xs,
                    AppSpacing.sm,
                    AppSpacing.sm,
                    0,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      IconButton(
                        onPressed: () => context.go('/events'),
                        icon: const Icon(Icons.arrow_back_rounded),
                        tooltip: 'Voltar aos eventos',
                        color: cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(top: AppSpacing.sm),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // Breadcrumb
                              Row(
                                children: [
                                  Text(
                                    'Eventos',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: cs.onSurfaceVariant,
                                    ),
                                  ),
                                  Icon(
                                    Icons.chevron_right,
                                    size: 14,
                                    color: cs.onSurfaceVariant,
                                  ),
                                  Flexible(
                                    child: Text(
                                      event.kind.label,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: cs.onSurfaceVariant,
                                          ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                event.theme.isEmpty
                                    ? '(sem tema)'
                                    : event.theme,
                                style: theme.textTheme.titleLarge,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: AppSpacing.xs),
                              Wrap(
                                spacing: AppSpacing.sm,
                                runSpacing: AppSpacing.xs,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  StatusChip.eventLifecycle(event.lifecycle),
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.calendar_today_outlined,
                                        size: 12,
                                        color: cs.onSurfaceVariant,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        AppFormatters.dateRange(
                                          event.startDate,
                                          event.endDate,
                                        ),
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: cs.onSurfaceVariant,
                                            ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                      // Toggle de tema
                      IconButton(
                        tooltip: 'Alternar tema',
                        icon: Icon(themeIcon, size: 20),
                        color: cs.onSurfaceVariant,
                        onPressed: () =>
                            ref.read(themeModeProvider.notifier).toggle(),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                // ─── TabBar ──────────────────────────────────────────────
                LayoutBuilder(
                  builder: (context, tabConstraints) {
                    final narrow = tabConstraints.maxWidth < 600;
                    return TabBar(
                      key: const Key('event-detail-tab-bar'),
                      controller: _tabController,
                      isScrollable: true,
                      tabAlignment: TabAlignment.start,
                      dividerColor: isDark
                          ? AppColors.borderDark
                          : AppColors.borderLight,
                      indicatorColor: cs.primary,
                      indicatorWeight: 2,
                      labelColor: cs.primary,
                      unselectedLabelColor: cs.onSurfaceVariant,
                      labelStyle: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                      unselectedLabelStyle: theme.textTheme.labelMedium,
                      // Menos padding lateral em telas estreitas para caber
                      // mais abas na viewport sem remover rótulos.
                      labelPadding: EdgeInsets.symmetric(
                        horizontal: narrow ? 10 : 14,
                      ),
                      padding: EdgeInsets.symmetric(
                        horizontal: narrow ? AppSpacing.sm : AppSpacing.md,
                      ),
                      tabs: tabs
                          .map(
                            (t) => Tab(
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _tab == tabs.indexOf(t)
                                        ? t.selectedIcon
                                        : t.icon,
                                    size: 16,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(t.label),
                                ],
                              ),
                            ),
                          )
                          .toList(),
                      onTap: (i) => setState(() => _tab = i),
                    );
                  },
                ),
              ],
            ),
          ),
          // ─── Conteúdo da aba ───────────────────────────────────────────
          Expanded(
            child: IndexedStack(index: currentTab, children: panes),
          ),
        ],
      ),
    );
  }

  Widget? _fab(
    BuildContext context,
    WidgetRef ref,
    AppUser user,
    EventEffectiveAccess access,
    TransportEvent event,
    String tab,
  ) {
    if (tab == 'Passagens') {
      final isLocal = ref.read(backendModeProvider) == BackendMode.local;
      if (!isLocal || !access.isReady || !access.canRegisterPassages) {
        return null;
      }
      return FloatingActionButton.extended(
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => PassageFormPage(eventId: event.id)),
        ),
        icon: const Icon(Icons.add),
        label: const Text('Passagem'),
      );
    }
    if (!user.canEditOperations) return null;
    if (tab == 'Ônibus') {
      return FloatingActionButton.extended(
        onPressed: () => showVehicleSheet(context, ref, event.id),
        icon: const Icon(Icons.add),
        label: const Text('Veículo'),
      );
    }
    if (tab == 'Configurações' && user.canManageEvent) {
      return FloatingActionButton.extended(
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => EventFormPage(existing: event)),
        ),
        icon: const Icon(Icons.edit),
        label: const Text('Editar evento'),
      );
    }
    return null;
  }
}

class _TabSpec {
  final String label;
  final IconData icon;
  final IconData selectedIcon;
  const _TabSpec(this.label, this.icon, this.selectedIcon);
}

/// Detalhe remoto: evento, dias e (quando autorizado) listagem remota de
/// passagens com navegação controlada para edição.
/// Demais abas operacionais, criação, pagamento e exclusão continuam bloqueados.
class _RemoteEventDetail extends ConsumerWidget {
  const _RemoteEventDetail({required this.eventId});

  final String eventId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final eventAsync = ref.watchOperational(eventDetailProvider(eventId));
    final access = ref.watch(eventEffectiveAccessProvider(eventId));
    final canViewPassages = access.isReady && access.canReadPassageRecords;
    final canViewVehicles = access.isReady && access.canViewVehicles;
    final canViewPassengers = access.isReady && access.can(SctPermission.viewPassengerLists);
    final canViewOverview = canViewVehicles && canViewPassengers;
    final canManageSettings = access.isReady && access.canManageEvent;
    final canCheckIn = access.isReady && (access.context.isEnvironmentAdmin ||
        access.can(SctPermission.performCheckIn) || access.can(SctPermission.performCheckOut) ||
        access.authorizedVehicleIds.any((id)=>access.can(SctPermission.performCheckIn,vehicleId:id) ||
          access.can(SctPermission.performCheckOut,vehicleId:id)));
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    Widget buildDetailsBody(TransportEvent event) {
      final daysAsync = ref.watchOperational(eventDaysProvider(eventId));
      return ListView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: [
          Text(
            event.theme.isEmpty ? '(sem tema)' : event.theme,
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(event.kind.label, style: theme.textTheme.bodyMedium),
          const SizedBox(height: AppSpacing.xs),
          Text(
            AppFormatters.dateRange(event.startDate, event.endDate),
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: AppSpacing.xs),
          StatusChip.eventLifecycle(event.lifecycle),
          const SizedBox(height: AppSpacing.lg),
          Text('Dias', style: theme.textTheme.titleMedium),
          const SizedBox(height: AppSpacing.sm),
          daysAsync.when(
            loading: () => const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (error, _) => const Text(
              'Não foi possível ler os dias no Supabase. '
              'Nenhum dia local foi usado.',
            ),
            data: (days) {
              if (days.isEmpty) {
                return const Text('Nenhum dia cadastrado para este evento.');
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final day in days)
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                      child: Text(
                        '${day.label} — ${AppFormatters.date(day.date)}',
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      );
    }

    return eventAsync.when(
      loading: () => Scaffold(
        backgroundColor: isDark ? AppColors.canvasDark : AppColors.canvasLight,
        appBar: AppBar(
          leading: BackButton(onPressed: () => context.go('/events')),
          title: const Text('Evento'),
          actions: const [NotificationBell()],
        ),
        body: const Center(child: CircularProgressIndicator()),
      ),
      error: (error, _) => Scaffold(
        backgroundColor: isDark ? AppColors.canvasDark : AppColors.canvasLight,
        appBar: AppBar(
          leading: BackButton(onPressed: () => context.go('/events')),
          title: const Text('Evento'),
          actions: const [NotificationBell()],
        ),
        body: const EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Detalhe indisponível',
          subtitle:
              'Não foi possível ler o evento no Supabase. '
              'Nenhum dado local foi usado.',
        ),
      ),
      data: (event) {
        if (event == null) {
          return Scaffold(
            backgroundColor: isDark
                ? AppColors.canvasDark
                : AppColors.canvasLight,
            appBar: AppBar(
              leading: BackButton(onPressed: () => context.go('/events')),
              title: const Text('Evento'),
          actions: const [NotificationBell()],
            ),
            body: const EmptyState(
              icon: Icons.error_outline,
              title: 'Evento não encontrado',
              subtitle:
                  'Este identificador não existe no Supabase. '
                  'Nenhum evento local foi usado.',
            ),
          );
        }

        if (!canViewPassages && !canViewVehicles && !canViewPassengers && !canCheckIn && !canManageSettings) {
          return Scaffold(
            backgroundColor: isDark
                ? AppColors.canvasDark
                : AppColors.canvasLight,
            appBar: AppBar(
              leading: BackButton(onPressed: () => context.go('/events')),
              title: const Text('Evento'),
          actions: const [NotificationBell()],
            ),
            body: buildDetailsBody(event),
          );
        }

        return DefaultTabController(
          length: 1 + (canViewPassages ? 1 : 0) + (canViewVehicles ? 1 : 0) + (canViewPassengers ? 1 : 0) + (canCheckIn ? 1 : 0) + (canViewOverview ? 1 : 0) + (canManageSettings ? 2 : 0),
          child: Scaffold(
            backgroundColor: isDark
                ? AppColors.canvasDark
                : AppColors.canvasLight,
            appBar: AppBar(
              leading: BackButton(onPressed: () => context.go('/events')),
              title: const Text('Evento'),
          actions: const [NotificationBell()],
              bottom: TabBar(
                isScrollable: true,
                key: const ValueKey('remote-event-detail-tab-bar'),
                tabs: [
                  const Tab(
                    icon: Icon(Icons.info_outline_rounded, size: 18),
                    text: 'Detalhes',
                  ),
                  if (canViewVehicles)
                    const Tab(icon: Icon(Icons.directions_bus_outlined, size: 18), text: 'Veículos'),
                  if (canViewPassengers)
                    const Tab(icon: Icon(Icons.people_outline, size: 18), text: 'Passageiros'),
                  if (canViewPassages)
                  const Tab(
                    icon: Icon(Icons.receipt_long_outlined, size: 18),
                    text: 'Passagens',
                  ),
                  if (canCheckIn)
                    const Tab(icon:Icon(Icons.how_to_reg_outlined,size:18),text:'Check-in'),
                  if (canViewOverview)
                    const Tab(icon:Icon(Icons.space_dashboard_outlined,size:18),text:'Visão geral'),
                  if (canManageSettings)
                    const Tab(icon:Icon(Icons.history_outlined,size:18),text:'Histórico'),
                  if (canManageSettings)
                    const Tab(icon:Icon(Icons.tune_outlined,size:18),text:'Configurações'),
                ],
              ),
            ),
            body: TabBarView(
              children: [
                buildDetailsBody(event),
                if (canViewVehicles) VehiclesTab(eventId: eventId),
                if (canViewPassengers) PassengersTab(eventId: eventId),
                if (canViewPassages) PassagesTab(eventId: eventId),
                if (canCheckIn) CheckInTab(eventId:eventId),
                if (canViewOverview) OverviewTab(eventId:eventId,showFinance:access.canViewFinancialData),
                if (canManageSettings) HistoryTab(eventId:eventId),
                if (canManageSettings) RemoteEventSettingsTab(eventId:eventId),
              ],
            ),
          ),
        );
      },
    );
  }
}
