import '../../domain/repositories/notifications_repository.dart';
import '../operational_read_context.dart';
import 'supabase_realtime.dart';

/// The existing R1/R2 lease and R3.2 RLS/RPC contracts remain authoritative.
NotificationsRepository createSupabaseNotificationsRepository(
    OperationalReadScope scope, SupabaseRealtimeHub hub,
    {Duration reconcileInterval = const Duration(seconds: 10), int pageSize = 100}) {
  final client = scope.client;
  return NotificationsRepository(
    userId: scope.userId,
    environmentId: scope.environmentId,
    checkScope: scope.check,
    reconcileInterval: reconcileInterval,
    pageSize: pageSize,
    readPage: (after, limit) async {
      var query = client.from('notifications')
          .select('id,recipient_user_id,congregation_id,event_id,type,title,body,audience,priority,created_at,read_at')
          .eq('recipient_user_id', scope.userId)
          .eq('congregation_id', scope.environmentId);
      if (after != null) query = query.gt('id', after);
      return await query.order('id', ascending: true).limit(limit);
    },
    changes: () => hub.watchTables(['notifications'],
        filter: 'congregation_id=${scope.environmentId}'),
    markOne: (id) async {
      final result = await client.rpc('mark_notification_read', params: {
        'p_congregation_id': scope.environmentId,
        'p_notification_id': id,
      });
      if (result is! bool) throw StateError('Resposta de leitura inválida.');
      return result;
    },
    markThrough: (cutoff) async {
      final result = await client.rpc('mark_all_notifications_read', params: {
        'p_congregation_id': scope.environmentId,
        'p_through': cutoff,
      });
      if (result is! int) throw StateError('Resposta de leitura inválida.');
      return result;
    },
  );
}
