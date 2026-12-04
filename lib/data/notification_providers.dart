import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/repositories/notifications_repository.dart';
import 'operational_read_context.dart';
import 'repositories/supabase_notifications_repository.dart';
import 'repositories/supabase_realtime.dart';

/// No demo/local fallback for remote notification data.
final notificationsRepositoryProvider = Provider.autoDispose<NotificationsRepository?>((ref) {
  final scope = ref.watch(operationalReadScopeProvider);
  if (scope == null) return null;
  final hub = SupabaseRealtimeHub(scope.client);
  final repo = createSupabaseNotificationsRepository(scope, hub);
  ref.onDispose(() {
    repo.dispose();
    unawaited(hub.dispose());
  });
  return repo;
});

final _notificationStreamProvider = StreamProvider.autoDispose<NotificationSnapshot>((ref) {
  final repo = ref.watch(notificationsRepositoryProvider);
  if (repo == null) return Stream.error(StateError('Notificações indisponíveis.'));
  return repo.watch();
});

/// Public presentation contract deliberately strips previous AsyncValue data
/// during reloading/error and refuses an obsolete authority lease.
final notificationsProvider = Provider.autoDispose<AsyncValue<NotificationSnapshot>>((ref) {
  final repo = ref.watch(notificationsRepositoryProvider);
  if (repo == null || !repo.isCurrent) {
    return AsyncError(StateError('Notificações indisponíveis.'), StackTrace.current);
  }
  return withoutObsoleteOperationalData(ref.watch(_notificationStreamProvider));
});

final unreadNotificationsProvider = Provider.autoDispose<AsyncValue<int>>((ref) {
  return ref.watch(notificationsProvider).whenData((snapshot) => snapshot.unreadCount);
});
