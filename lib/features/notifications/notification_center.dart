import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/operational_ui_boundary.dart';
import '../../core/config/backend_mode.dart';
import '../../core/theme/app_spacing.dart';
import '../../data/notification_providers.dart';
import '../../data/operational_read_context.dart';
import '../../domain/repositories/notifications_repository.dart';
import '../../domain/repositories/repositories_provider.dart';
import 'notification_navigation.dart';
import 'push_preferences.dart';

/// Only an authenticated remote lease may display a badge or open history.
class NotificationBell extends ConsumerWidget {
  const NotificationBell({super.key, this.onOpenEvent});

  final ValueChanged<String>? onOpenEvent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(backendModeProvider) != BackendMode.supabase) {
      return const SizedBox.shrink();
    }
    final repo = ref.watch(notificationsRepositoryProvider);
    if (repo == null || !repo.isCurrent ||
        !OperationalUiBoundary.isCurrent(context)) {
      return const SizedBox.shrink();
    }
    final count = withoutObsoleteOperationalData(
      ref.watch(unreadNotificationsProvider),
    ).valueOrNull;
    final label = count == null
        ? 'Notificações'
        : 'Notificações: $count não lidas';
    return Semantics(
      label: label,
      button: true,
      child: IconButton(
        key: const Key('notification-bell'),
        tooltip: label,
        icon: Badge(
          isLabelVisible: count != null && count > 0,
          label: Text(notificationBadgeLabel(count ?? 0)),
          child: const Icon(Icons.notifications_outlined),
        ),
        onPressed: () {
          if (!repo.isCurrent || !OperationalUiBoundary.isCurrent(context)) return;
          Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => NotificationCenterPage(
              repository: repo,
              onOpenEvent: (id) {
                if (context.mounted && repo.isCurrent &&
                    OperationalUiBoundary.isCurrent(context)) {
                  final open = onOpenEvent;
                  if (open != null) {
                    open(id);
                  } else {
                    context.go('/events/$id');
                  }
                }
              },
            ),
          ));
        },
      ),
    );
  }
}

class NotificationCenterPage extends ConsumerStatefulWidget {
  const NotificationCenterPage({
    super.key, required this.repository, required this.onOpenEvent,
  });

  final NotificationsRepository repository;
  final void Function(String eventId) onOpenEvent;

  @override
  ConsumerState<NotificationCenterPage> createState() => _NotificationCenterPageState();
}

class _NotificationCenterPageState extends ConsumerState<NotificationCenterPage> {
  static const _pageSize = 20;
  int _page = 0;
  bool _busy = false;

  bool get _current => mounted && widget.repository.isCurrent &&
      OperationalUiBoundary.isCurrent(context) &&
      identical(ref.read(notificationsRepositoryProvider), widget.repository);

  void _message(String message) {
    if (_current) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _perform(Future<void> Function() action) async {
    if (_busy || !_current) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (_) {
      _message('Não foi possível concluir. Tente novamente.');
    } finally {
      if (_current) setState(() => _busy = false);
    }
  }

  Future<void> _open(SctNotification item) async {
    final eventRepository = ref.read(eventsRepositoryProvider);
    final id = await authorizedNotificationDestination(
      repository: widget.repository,
      notificationId: item.id,
      isCurrent: () => _current,
      canReadEvent: (id) async => (await eventRepository.getEvent(id)) != null,
    );
    if (!_current) return;
    if (id == null) {
      _message('O evento não está mais disponível para seu acesso.');
      return;
    }
    final open = widget.onOpenEvent;
    Navigator.of(context).pop();
    open(id);
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(notificationsRepositoryProvider);
    final available = identical(repo, widget.repository) &&
        widget.repository.isCurrent && OperationalUiBoundary.isCurrent(context);
    final value = available
        ? withoutObsoleteOperationalData(ref.watch(notificationsProvider))
        : AsyncError<NotificationSnapshot>(StateError('Contexto indisponível.'), StackTrace.current);
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Notificações'), actions: const [PushPreferencesButton()]),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: SizedBox.expand(
              child: value.when(
                loading: () => const Center(
                  child: CircularProgressIndicator(semanticsLabel: 'Carregando notificações'),
                ),
                error: (_, __) => _NotificationState(
                  icon: Icons.cloud_off_outlined,
                  title: 'Notificações indisponíveis',
                  message: available
                      ? 'A sincronização tentará recuperar a conexão automaticamente.'
                      : 'O contexto foi alterado. Feche esta tela e abra novamente.',
                ),
                data: (snapshot) {
                  if (snapshot.total == 0) {
                    return const _NotificationState(
                      icon: Icons.notifications_none_outlined,
                      title: 'Nenhuma notificação',
                      message: 'As atualizações do seu ambiente aparecerão aqui.',
                    );
                  }
                  final index = notificationPageIndex(_page, snapshot.total, _pageSize);
                  final totalPages = (snapshot.total + _pageSize - 1) ~/ _pageSize;
                  final items = snapshot.page(offset: index * _pageSize, limit: _pageSize);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(AppSpacing.md),
                        child: Wrap(
                          spacing: AppSpacing.md,
                          runSpacing: AppSpacing.sm,
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text('${snapshot.unreadCount} não lidas · ${snapshot.total} no histórico',
                              style: Theme.of(context).textTheme.titleSmall),
                            OutlinedButton.icon(
                              key: const Key('notifications-mark-all'),
                              onPressed: _busy || snapshot.unreadCount == 0 ? null : () => _perform(() async {
                                await widget.repository.markAllRead(snapshot);
                              }),
                              icon: const Icon(Icons.done_all),
                              label: const Text('Marcar todas como lidas'),
                            ),
                          ],
                        ),
                      ),
                      if (_busy) const LinearProgressIndicator(),
                      const Divider(height: 1),
                      Expanded(
                        child: ListView.separated(
                          key: ValueKey('notification-page-$index'),
                          padding: const EdgeInsets.all(AppSpacing.md),
                          itemCount: items.length,
                          separatorBuilder: (_, __) => const SizedBox(height: AppSpacing.sm),
                          itemBuilder: (_, i) {
                            final item = items[i];
                            return _NotificationTile(
                              key: ValueKey(item.id),
                              item: item,
                              busy: _busy,
                              mark: () => _perform(() async {
                                if (!await widget.repository.markRead(item.id)) {
                                  _message('Esta notificação não está mais disponível.');
                                }
                              }),
                              open: item.eventId == null || item.audience == 'ACCESS'
                                  ? null : () => _perform(() => _open(item)),
                            );
                          },
                        ),
                      ),
                      const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.sm),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            IconButton(
                              key: const Key('notifications-prev'),
                              tooltip: 'Página anterior',
                              onPressed: index == 0 || _busy ? null : () => setState(() => _page = index - 1),
                              icon: const Icon(Icons.chevron_left),
                            ),
                            Flexible(child: Text('Página ${index + 1} de $totalPages',
                              style: TextStyle(color: cs.onSurfaceVariant))),
                            IconButton(
                              key: const Key('notifications-next'),
                              tooltip: 'Próxima página',
                              onPressed: index + 1 >= totalPages || _busy ? null : () => setState(() => _page = index + 1),
                              icon: const Icon(Icons.chevron_right),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NotificationState extends StatelessWidget {
  const _NotificationState({required this.icon, required this.title, required this.message});
  final IconData icon;
  final String title, message;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 44, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(height: AppSpacing.md),
            Text(title, style: theme.textTheme.titleLarge, textAlign: TextAlign.center),
            const SizedBox(height: AppSpacing.sm),
            Text(message, textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
          ],
        ),
      ),
    );
  }
}

class _NotificationTile extends StatelessWidget {
  const _NotificationTile({super.key, required this.item, required this.busy,
    required this.mark, required this.open});
  final SctNotification item;
  final bool busy;
  final VoidCallback mark;
  final VoidCallback? open;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final local = item.createdAt.toLocal();
    final locale = MaterialLocalizations.of(context);
    final date = '${locale.formatShortDate(local)} · ${locale.formatTimeOfDay(TimeOfDay.fromDateTime(local))}';
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: item.isUnread ? cs.primaryContainer.withValues(alpha: 0.38) : cs.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        side: BorderSide(color: item.isUnread ? cs.primary : cs.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Icon(item.isUnread ? Icons.mark_email_unread_outlined : Icons.mark_email_read_outlined,
                  size: 18, color: item.isUnread ? cs.primary : cs.onSurfaceVariant),
                Text(item.isUnread ? 'Não lida' : 'Lida', style: theme.textTheme.labelMedium),
                if (item.priority == 'HIGH')
                  Text('Prioridade alta', style: theme.textTheme.labelMedium?.copyWith(color: cs.error)),
                Text(date, style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(item.title, style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: item.isUnread ? FontWeight.w700 : FontWeight.w500)),
            const SizedBox(height: AppSpacing.xs),
            Text(item.body, style: theme.textTheme.bodyMedium),
            if (item.isUnread || open != null)
              Wrap(
                spacing: AppSpacing.sm,
                children: [
                  if (item.isUnread)
                    TextButton(
                      key: ValueKey('notification-read-${item.id}'),
                      onPressed: busy ? null : mark,
                      child: const Text('Marcar como lida'),
                    ),
                  if (open != null)
                    TextButton.icon(
                      key: ValueKey('notification-open-${item.id}'),
                      onPressed: busy ? null : open,
                      icon: const Icon(Icons.arrow_forward, size: 18),
                      label: const Text('Abrir evento'),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
