import '../../domain/repositories/notifications_repository.dart';

/// A notification is not a grant. Confirm the current server-visible history
/// and event read using the existing scoped repositories, never a payload URL.
Future<String?> authorizedNotificationDestination({
  required NotificationsRepository repository,
  required String notificationId,
  required bool Function() isCurrent,
  required Future<bool> Function(String eventId) canReadEvent,
}) async {
  bool current() => isCurrent() && repository.isCurrent;
  if (!current()) return null;
  final snapshot = await repository.load();
  if (!current()) return null;
  SctNotification? target;
  for (var offset = 0; offset < snapshot.total; offset += 200) {
    for (final item in snapshot.page(offset: offset, limit: 200)) {
      if (item.id == notificationId) {
        target = item;
        break;
      }
    }
    if (target != null) break;
  }
  final id = target?.eventId;
  if (id == null || target?.audience == 'ACCESS' || !current()) return null;
  if (!await canReadEvent(id) || !current()) return null;
  return id;
}

String notificationBadgeLabel(int count) => count > 99 ? '99+' : '$count';

int notificationPageIndex(int requested, int total, int pageSize) {
  if (requested < 0 || total < 0 || pageSize <= 0) {
    throw ArgumentError('Paginação inválida.');
  }
  final last = total == 0 ? 0 : (total - 1) ~/ pageSize;
  return requested > last ? last : requested;
}
