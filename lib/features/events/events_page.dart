import '../../app/operational_ui_boundary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/config/auth_mode.dart';
import '../../core/config/backend_mode.dart';
import '../../core/formatters.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/theme_mode_provider.dart';
import '../../core/widgets/demo_banner.dart';
import '../../core/widgets/ui_bits.dart';
import '../../data/authorization_providers.dart';
import '../../data/identity_providers.dart';
import '../../data/providers.dart';
import '../../data/repositories/supabase_error_mapper.dart';
import '../../domain/models.dart';
import '../../domain/repositories/repositories_provider.dart';
import '../notifications/notification_center.dart';
import 'event_form_page.dart';
import 'events_visuals.dart';

class EventsPage extends ConsumerWidget {
  const EventsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final store = ref.watch(localStoreProvider);
    final catalog = ref.watchOperational(eventsCatalogProvider);
    final isRemote = ref.watch(backendModeProvider) == BackendMode.supabase;
    final user = store.user;
    final creationAccess = isRemote
        ? ref.watch(eventCreationAccessProvider)
        : null;
    final canManageLocal = !isRemote && (user?.canManageEvent ?? false);
    final canCreate = isRemote
        ? (creationAccess != null &&
              creationAccess.isReady &&
              creationAccess.canCreateEvent)
        : canManageLocal;
    final headerName = isRemote ? 'Operação remota' : (user?.name ?? '');
    final headerRole = isRemote
        ? 'Eventos lidos do Supabase'
        : (user?.role.label ?? '');
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;
    final mode = ref.watch(themeModeProvider);
    final themeIcon = switch (mode) {
      ThemeMode.light => Icons.light_mode_outlined,
      ThemeMode.dark => Icons.dark_mode_outlined,
      ThemeMode.system => Icons.brightness_auto_outlined,
    };

    return Scaffold(
      backgroundColor: isDark ? AppColors.canvasDark : AppColors.canvasLight,
      body: Column(
        children: [
          const DemoBanner(),
          Expanded(
            child: CustomScrollView(
              slivers: [
                // ─── AppBar ────────────────────────────────────────────────
                SliverAppBar(
                  floating: true,
                  snap: true,
                  backgroundColor: isDark
                      ? AppColors.surfaceDark
                      : AppColors.surfaceLight,
                  surfaceTintColor: Colors.transparent,
                  elevation: 0,
                  scrolledUnderElevation: 1,
                  shadowColor: isDark
                      ? AppColors.borderDark.withValues(alpha: 0.5)
                      : AppColors.borderLight.withValues(alpha: 0.5),
                  title: const Text('Eventos'),
                  actions: [
                    if (isRemote) const NotificationBell(),
                    IconButton(
                      tooltip: 'Alternar tema',
                      icon: Icon(themeIcon, size: 20),
                      onPressed: () =>
                          ref.read(themeModeProvider.notifier).toggle(),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                  ],
                  bottom: PreferredSize(
                    preferredSize: const Size.fromHeight(1),
                    child: Divider(
                      height: 1,
                      thickness: 1,
                      color: isDark
                          ? AppColors.borderDark
                          : AppColors.borderLight,
                    ),
                  ),
                ),

                // ─── Header de usuário ─────────────────────────────────────
                SliverToBoxAdapter(
                  child: Container(
                    color: isDark
                        ? AppColors.surfaceDark
                        : AppColors.surfaceLight,
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.lg,
                      AppSpacing.md,
                      AppSpacing.lg,
                      AppSpacing.lg,
                    ),
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 20,
                          backgroundColor: AppColors.brand.withValues(
                            alpha: 0.1,
                          ),
                          child: Text(
                            headerName.isNotEmpty
                                ? headerName[0].toUpperCase()
                                : '?',
                            style: const TextStyle(
                              color: AppColors.brand,
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                            ),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                headerName,
                                style: theme.textTheme.titleSmall,
                              ),
                              Text(
                                headerRole,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () async {
                            final authMode = ref.read(authModeProvider);
                            if (authMode == AuthMode.supabase) {
                              await ref
                                  .read(identitySessionControllerProvider)
                                  .signOut();
                            } else {
                              store.signOut();
                            }
                          },
                          icon: const Icon(Icons.logout_outlined, size: 16),
                          label: const Text('Sair'),
                          style: TextButton.styleFrom(
                            foregroundColor: cs.onSurfaceVariant,
                            textStyle: const TextStyle(fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // ─── Divisor ──────────────────────────────────────────────
                SliverToBoxAdapter(
                  child: Divider(
                    height: 1,
                    color: isDark
                        ? AppColors.borderDark
                        : AppColors.borderLight,
                  ),
                ),

                // ─── Padding + conteúdo ───────────────────────────────────
                SliverPadding(
                  // Folga inferior para o FAB extended não cobrir métricas do
                  // último card (lista curta ainda pode rolar até o fim).
                  padding: EdgeInsets.fromLTRB(
                    AppSpacing.lg,
                    AppSpacing.lg,
                    AppSpacing.lg,
                    canCreate ? 120 : AppSpacing.lg,
                  ),
                  sliver: catalog.when(
                    loading: () => const SliverFillRemaining(
                      child: Center(child: CircularProgressIndicator()),
                    ),
                    error: (error, _) => SliverFillRemaining(
                      child: EmptyState(
                        icon: Icons.cloud_off_outlined,
                        title: 'Eventos indisponíveis',
                        subtitle: isRemote
                            ? 'A leitura no Supabase falhou. Nenhum dado local '
                                  'ou de demonstração foi exibido no lugar.'
                            : 'Não foi possível ler os eventos locais.',
                      ),
                    ),
                    data: (events) {
                      if (events.isEmpty) {
                        return SliverFillRemaining(
                          child: EmptyState(
                            icon: Icons.event_busy_outlined,
                            title: isRemote
                                ? 'Nenhum evento no Supabase'
                                : 'Nenhum evento ainda',
                            subtitle: isRemote
                                ? 'A lista remota está vazia. O cadastro local '
                                      'de demonstração não entra nesta tela.'
                                : 'Crie o primeiro congresso ou assembleia para começar a lista de ônibus.',
                          ),
                        );
                      }
                      return SliverList.separated(
                        itemCount: events.length,
                        separatorBuilder: (_, __) =>
                            const SizedBox(height: AppSpacing.sm),
                        itemBuilder: (context, index) {
                          final event = events[index];
                          final canManageRemoteEvent = isRemote
                              ? (() {
                                  final access = ref.watch(
                                    eventEffectiveAccessProvider(event.id),
                                  );
                                  return access.isReady &&
                                      access.canManageEvent;
                                })()
                              : false;
                          final canEditEvent = isRemote
                              ? canManageRemoteEvent
                              : canManageLocal;
                          return _EventRow(
                            event: event,
                            passengers: isRemote
                                ? null
                                : store.passengersForEvent(event.id).length,
                            vehicles: isRemote
                                ? null
                                : store.vehiclesForEvent(event.id).length,
                            passages: isRemote
                                ? null
                                : store.passagesForEvent(event.id).length,
                            onTap: () => context.go('/events/${event.id}'),
                            onEdit: canEditEvent
                                ? () => Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) =>
                                          EventFormPage(existing: event),
                                    ),
                                  )
                                : null,
                            onDelete: isRemote
                                ? (canManageRemoteEvent
                                      ? () => _confirmArchiveRemoteEvent(
                                          context,
                                          ref,
                                          event,
                                        )
                                      : null)
                                : (canManageLocal
                                      ? () => _confirmDeleteEvent(
                                          context,
                                          ref,
                                          event,
                                        )
                                      : null),
                            deleteTooltip: isRemote
                                ? 'Arquivar evento'
                                : 'Excluir evento',
                            deleteIcon: isRemote
                                ? Icons.archive_outlined
                                : Icons.delete_outline,
                            deleteKey: Key('event-action-delete-${event.id}'),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      floatingActionButton: canCreate
          ? FloatingActionButton.extended(
              key: const Key('events-fab-new'),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const EventFormPage()),
              ),
              icon: const Icon(Icons.add),
              label: const Text('Novo evento'),
            )
          : null,
    );
  }

  Future<void> _confirmArchiveRemoteEvent(
    BuildContext context,
    WidgetRef ref,
    TransportEvent event,
  ) async {
    final authMode = ref.read(authModeProvider);
    final access = ref.read(eventEffectiveAccessProvider(event.id));
    if (authMode != AuthMode.supabase ||
        !access.isReady ||
        !access.canManageEvent) {
      if ((context.mounted && OperationalUiBoundary.isCurrent(context))) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Sem permissão para arquivar este evento.'),
          ),
        );
      }
      return;
    }

    final archived = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _RemoteArchiveEventDialog(event: event),
    );

    if (archived == true && (context.mounted && OperationalUiBoundary.isCurrent(context))) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Evento arquivado com segurança.')),
      );
    }
  }

  Future<void> _confirmDeleteEvent(
    BuildContext context,
    WidgetRef ref,
    TransportEvent event,
  ) async {
    final store = ref.read(localStoreProvider);
    final impact = store.describeEventDeletionImpact(event.id);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final dialogTheme = Theme.of(ctx);
        final cs = dialogTheme.colorScheme;
        final isDark = dialogTheme.brightness == Brightness.dark;
        final warning = eventDeletionWarningColors(isDark);

        return AlertDialog(
          title: Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: cs.error),
              const SizedBox(width: AppSpacing.sm),
              const Expanded(
                child: Text(
                  'Excluir evento',
                  softWrap: true,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Tem certeza que deseja excluir "${event.theme}"?',
                  softWrap: true,
                ),
                const SizedBox(height: AppSpacing.md),
                const Text(
                  'Impacto da exclusão:',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text('• ${impact.passengerCount} passageiro(s) vinculado(s)'),
                Text('• ${impact.vehicleCount} veículo(s) cadastrado(s)'),
                Text(
                  impact.passageCount == 1
                      ? '• 1 passagem registrada'
                      : '• ${impact.passageCount} passagens registradas',
                ),
                if (impact.hasFinancialRecords) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Container(
                    key: const Key('event-deletion-financial-warning'),
                    padding: const EdgeInsets.all(AppSpacing.sm),
                    decoration: BoxDecoration(
                      color: warning.background,
                      borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                      border: Border.all(color: warning.foreground),
                    ),
                    child: Text(
                      'Este evento possui ${AppFormatters.cents(impact.paidCents)} recebidos. Para proteger a integridade financeira, o evento será arquivado (exclusão lógica).',
                      style: dialogTheme.textTheme.labelMedium?.copyWith(
                        color: warning.foreground,
                        fontWeight: FontWeight.w600,
                      ),
                      softWrap: true,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: cs.error,
                foregroundColor: cs.onError,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Excluir'),
            ),
          ],
        );
      },
    );

    if (confirmed == true && (context.mounted && OperationalUiBoundary.isCurrent(context))) {
      final res = store.deleteEvent(event.id, confirmed: true);
      await store.flushPersist();
      if ((context.mounted && OperationalUiBoundary.isCurrent(context))) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              res.ok
                  ? (impact.hasFinancialRecords
                        ? 'Evento arquivado com segurança.'
                        : 'Evento excluído.')
                  : res.message,
            ),
          ),
        );
      }
    }
  }
}

class _RemoteArchiveEventDialog extends ConsumerStatefulWidget {
  final TransportEvent event;

  const _RemoteArchiveEventDialog({required this.event});

  @override
  ConsumerState<_RemoteArchiveEventDialog> createState() =>
      _RemoteArchiveEventDialogState();
}

class _RemoteArchiveEventDialogState
    extends ConsumerState<_RemoteArchiveEventDialog> {
  EventDeletionImpact? _impact;
  String? _loadError;
  String? _submitError;
  bool _loadingImpact = true;
  bool _archiving = false;

  @override
  void initState() {
    super.initState();
    _loadImpact();
  }

  Future<void> _loadImpact() async {
    if (!mounted || !OperationalUiBoundary.isCurrent(context)) return;
    setState(() {
      _loadingImpact = true;
      _loadError = null;
      _submitError = null;
    });
    final authMode = ref.read(authModeProvider);
    final access = ref.read(eventEffectiveAccessProvider(widget.event.id));
    if (authMode != AuthMode.supabase ||
        !access.isReady ||
        !access.canManageEvent) {
      if ((!mounted || !OperationalUiBoundary.isCurrent(context))) return;
      setState(() {
        _loadingImpact = false;
        _loadError = 'Sem permissão para arquivar este evento.';
      });
      return;
    }

    try {
      final impact = await ref
          .read(eventsRepositoryProvider)
          .describeDeletionImpact(widget.event.id);
      if ((!mounted || !OperationalUiBoundary.isCurrent(context))) return;
      setState(() {
        _impact = impact;
        _loadingImpact = false;
      });
    } catch (e) {
      if ((!mounted || !OperationalUiBoundary.isCurrent(context))) return;
      setState(() {
        _loadError = mapSupabaseError(e).message;
        _loadingImpact = false;
      });
    }
  }

  Future<void> _submitArchive() async {
    if (!mounted || !OperationalUiBoundary.isCurrent(context) || _archiving) return;

    final authMode = ref.read(authModeProvider);
    final access = ref.read(eventEffectiveAccessProvider(widget.event.id));
    if (authMode != AuthMode.supabase ||
        !access.isReady ||
        !access.canManageEvent) {
      setState(() {
        _submitError = 'Sem permissão para arquivar este evento.';
      });
      return;
    }

    setState(() {
      _archiving = true;
      _submitError = null;
    });

    final res = await ref
        .read(eventsRepositoryProvider)
        .deleteEvent(widget.event.id, confirmed: true);

    if ((!mounted || !OperationalUiBoundary.isCurrent(context))) return;
    if (!res.ok) {
      setState(() {
        _archiving = false;
        _submitError = res.message;
      });
      return;
    }

    ref.invalidate(eventsCatalogProvider);
    ref.invalidateOperationalEventDetail(widget.event.id);
    ref.invalidateOperationalEventDays(widget.event.id);
    if (ref.read(authModeProvider) == AuthMode.supabase) {
      try {
        await ref.read(authorizationHydrationProvider.notifier).refresh();
      } catch (_) {
        // O arquivamento remoto já foi confirmado; falha na atualização
        // auxiliar do snapshot será tratada no próximo ciclo de leitura.
      }
    }

    if ((!mounted || !OperationalUiBoundary.isCurrent(context))) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final dialogTheme = Theme.of(context);
    final cs = dialogTheme.colorScheme;
    final isDark = dialogTheme.brightness == Brightness.dark;
    final warning = eventDeletionWarningColors(isDark);
    final access = ref.watch(eventEffectiveAccessProvider(widget.event.id));
    final authMode = ref.watch(authModeProvider);
    final authorizedNow =
        authMode == AuthMode.supabase &&
        access.isReady &&
        access.canManageEvent;
    final impact = _impact;

    return PopScope(
      canPop: !_archiving,
      child: AlertDialog(
        title: Row(
          children: [
            Icon(Icons.archive_outlined, color: cs.primary),
            const SizedBox(width: AppSpacing.sm),
            const Expanded(
              child: Text(
                'Arquivar evento',
                softWrap: true,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Deseja arquivar "${widget.event.theme}"?',
                softWrap: true,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: AppSpacing.xs),
              const Text(
                'O evento deixará de aparecer na lista operacional ativa, mas nenhum registro será apagado: pagamentos, comprovantes, passagens, passageiros, alocações e check-ins serão preservados no histórico.',
                softWrap: true,
              ),
              const SizedBox(height: AppSpacing.md),
              if (_loadingImpact)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text('Consultando impacto real no servidor...'),
                      ),
                    ],
                  ),
                )
              else if (_loadError != null)
                Text(
                  _loadError!,
                  key: const Key('event-archive-load-error'),
                  style: TextStyle(color: cs.error),
                )
              else if (impact != null) ...[
                const Text(
                  'Registros vinculados preservados no arquivamento:',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text('• ${impact.passengerCount} passageiro(s)'),
                Text('• ${impact.vehicleCount} veículo(s)'),
                Text(
                  impact.passageCount == 1
                      ? '• 1 passagem registrada'
                      : '• ${impact.passageCount} passagens registradas',
                ),
                Text('• ${impact.allocationCount} alocação(ões)'),
                Text('• ${impact.checkInCount} check-in(s)'),
                Text(
                  '• ${impact.paymentCount} pagamento(s) (${AppFormatters.cents(impact.paidCents)})',
                ),
                Text('• ${impact.receiptCount} comprovante(s)'),
                Text('• ${impact.staffCount} membro(s) de equipe'),
                if (impact.hasFinancialRecords) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Container(
                    key: const Key('event-archive-financial-notice'),
                    padding: const EdgeInsets.all(AppSpacing.sm),
                    decoration: BoxDecoration(
                      color: warning.background,
                      borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                      border: Border.all(color: warning.foreground),
                    ),
                    child: Text(
                      'Este evento possui ${AppFormatters.cents(impact.paidCents)} recebidos e registros financeiros que permanecerão preservados com segurança após o arquivamento.',
                      style: dialogTheme.textTheme.labelMedium?.copyWith(
                        color: warning.foreground,
                        fontWeight: FontWeight.w600,
                      ),
                      softWrap: true,
                    ),
                  ),
                ],
              ],
              if (_submitError != null) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  _submitError!,
                  key: const Key('event-archive-submit-error'),
                  style: TextStyle(
                    color: cs.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _archiving
                ? null
                : () => Navigator.of(context).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            key: const Key('event-archive-confirm-button'),
            onPressed:
                (_loadingImpact ||
                    _loadError != null ||
                    impact == null ||
                    _archiving ||
                    !authorizedNow)
                ? null
                : _submitArchive,
            child: _archiving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Arquivar evento'),
          ),
        ],
      ),
    );
  }
}

class _EventRow extends StatelessWidget {
  final TransportEvent event;
  final int? passengers;
  final int? vehicles;
  final int? passages;
  final VoidCallback onTap;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final String deleteTooltip;
  final IconData deleteIcon;
  final Key? deleteKey;

  const _EventRow({
    required this.event,
    required this.passengers,
    required this.vehicles,
    required this.passages,
    required this.onTap,
    this.onEdit,
    this.onDelete,
    this.deleteTooltip = 'Excluir evento',
    this.deleteIcon = Icons.delete_outline,
    this.deleteKey,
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
        onTap: onTap,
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
              // Linha 1: tipo + lifecycle + ações
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: AppSpacing.xs,
                      runSpacing: AppSpacing.xs,
                      children: [
                        StatusChip(
                          label: event.kind.label,
                          background: isDark
                              ? AppColors.infoBgDark
                              : AppColors.infoBg,
                          foreground: AppColors.info,
                          icon: Icons.event_outlined,
                        ),
                        StatusChip.eventLifecycle(event.lifecycle),
                      ],
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (onEdit != null)
                        Tooltip(
                          message: 'Editar evento',
                          child: IconButton(
                            onPressed: onEdit,
                            icon: const Icon(Icons.edit_outlined, size: 18),
                            padding: const EdgeInsets.all(6),
                            constraints: const BoxConstraints(
                              minWidth: 32,
                              minHeight: 32,
                            ),
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      if (onDelete != null)
                        Tooltip(
                          message: deleteTooltip,
                          child: IconButton(
                            key: deleteKey,
                            onPressed: onDelete,
                            icon: Icon(deleteIcon, size: 18),
                            padding: const EdgeInsets.all(6),
                            constraints: const BoxConstraints(
                              minWidth: 32,
                              minHeight: 32,
                            ),
                            color: AppColors.danger,
                          ),
                        ),
                      Tooltip(
                        message: 'Abrir evento',
                        child: IconButton(
                          onPressed: onTap,
                          icon: const Icon(
                            Icons.arrow_forward_rounded,
                            size: 18,
                          ),
                          padding: const EdgeInsets.all(6),
                          constraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                          color: AppColors.brand,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              // Linha 2: tema
              Text(
                event.theme.isEmpty ? '(sem tema)' : event.theme,
                style: theme.textTheme.titleMedium,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: AppSpacing.xs),
              // Linha 3: datas
              Row(
                children: [
                  Icon(
                    Icons.calendar_today_outlined,
                    size: 14,
                    color: cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      AppFormatters.dateRange(event.startDate, event.endDate),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              // Linha 4: estatísticas
              Divider(
                height: 1,
                color: isDark ? AppColors.borderDark : AppColors.borderLight,
              ),
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: [
                  Expanded(
                    child: _Stat(
                      icon: Icons.people_outline,
                      value: passengers == null ? '—' : '$passengers',
                      label: 'passageiros',
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: _Stat(
                      icon: Icons.directions_bus_outlined,
                      value: vehicles == null ? '—' : '$vehicles',
                      label: 'veículos',
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: _Stat(
                      icon: Icons.receipt_long_outlined,
                      value: passages == null ? '—' : '$passages',
                      label: 'passagens',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  final IconData icon;
  final String value;
  final String label;

  const _Stat({required this.icon, required this.value, required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: cs.onSurfaceVariant),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                value,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: cs.onSurfaceVariant,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }
}
