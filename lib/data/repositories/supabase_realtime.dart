import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

/// Subscribes to Postgres changes and cancels channels on dispose.
class SupabaseRealtimeHub {
  SupabaseRealtimeHub(this._client);

  final SupabaseClient _client;
  final _channels = <RealtimeChannel>[];

  // Match the server publication. Unpublished dependencies are reconciled
  // by authenticated reads, never by broadening the publication.
  // The database admission policy uses this reserved namespace. It is not
  // a secret or a substitute for row-level authorization.
  static const channelPrefix = 'sct-r21-';
  static const channelOptions = RealtimeChannelConfig(
    private: true,
    replicationReady: true,
  );

  static const publishedTables = {
    'events', 'event_days', 'vehicles', 'vehicle_stops', 'event_passengers',
    'passenger_allocations', 'check_ins', 'passages', 'payments', 'notifications',
  };

  static PostgresChangeFilter? eventFilter(String table, String? eventId) {
    if (eventId == null) return null;
    final column = switch (table) {
      'events' => 'id',
      'event_days' || 'vehicles' || 'event_passengers' ||
      'passages' || 'notifications' => 'event_id',
      _ => null,
    };
    if (column == null) return null;
    return PostgresChangeFilter(
      type: PostgresChangeFilterType.eq, column: column, value: eventId,
    );
  }

  Stream<void> watchTables(List<String> tables, {String? filter, String? eventId}) {
    // No anonymous SDK subscriptions, even if the server is misconfigured.
    // The server-side private-only requirement still protects direct clients.
    if (_client.auth.currentSession == null) {
      return const Stream<void>.empty();
    }
    late StreamController<void> controller;
    controller = StreamController<void>.broadcast(
      onCancel: () async {
        await _removeOwnedChannels();
      },
    );

    for (final table in tables.toSet().where(publishedTables.contains)) {
      final tableFilter = filter == null
          ? eventFilter(table, eventId)
          : PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: filter.split('=')[0],
              value: filter.substring(filter.indexOf('=') + 1),
            );
      var channel = _client.channel(
        '$channelPrefix$table-${identityHashCode(this)}-${DateTime.now().microsecondsSinceEpoch}',
        opts: channelOptions,
      );
      channel = channel.onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: table,
        filter: tableFilter,
        callback: (_) {
          if (!controller.isClosed) controller.add(null);
        },
      );
      // DELETE changes cannot be authorized against a row that no longer
      // exists. Reconcile deletions by RLS-protected reads instead.
      channel = channel.onPostgresChanges(
        event: PostgresChangeEvent.update,
        schema: 'public',
        table: table,
        filter: tableFilter,
        callback: (_) {
          if (!controller.isClosed) controller.add(null);
        },
      );
      channel.subscribe((status, error) {
        if (status == RealtimeSubscribeStatus.subscribed && !controller.isClosed) {
          controller.add(null);
        }
      });
      _channels.add(channel);
    }

    return controller.stream;
  }

  Stream<T> watchSnapshots<T>(List<String> tables, Future<T> Function() load,
      {String? eventId}) {
    final userId = _client.auth.currentUser?.id;
    return watchRemoteSnapshots(
      load: () async {
        if (userId == null || _client.auth.currentUser?.id != userId) {
          throw StateError('Sessão remota indisponível.');
        }
        final result = await load();
        if (_client.auth.currentUser?.id != userId) {
          throw StateError('Sessão remota alterada.');
        }
        return result;
      },
      signals: () => watchTables(tables, eventId: eventId),
      interval: const Duration(seconds: 10),
    );
  }

  Future<void> _removeOwnedChannels() async {
    for (final channel in List<RealtimeChannel>.from(_channels)) {
      await _client.removeChannel(channel);
    }
    _channels.clear();
  }

  Future<void> dispose() => _removeOwnedChannels();
}

/// Read-only synchronization: subscribe before first read, coalesce refreshes,
/// recover from failed requests and reconcile missed events/deletions periodically.
/// No change payload is used as application state. No local fallback.
Stream<T> watchRemoteSnapshots<T>({
  required Future<T> Function() load,
  Stream<void> Function()? signals,
  Duration interval = const Duration(seconds: 10),
}) {
  late final StreamController<T> controller;
  StreamSubscription<void>? subscription;
  Timer? timer;
  var stopped = false;
  var running = false;
  var dirty = false;
  Future<void> refresh() async {
    if (stopped) return;
    if (running) {
      dirty = true;
      return;
    }
    running = true;
    try {
      do {
        dirty = false;
        try {
          final snapshot = await load();
          if (!stopped) controller.add(snapshot);
        } catch (error, stack) {
          if (!stopped) controller.addError(error, stack);
        }
      } while (dirty && !stopped);
    } finally {
      running = false;
    }
  }
  controller = StreamController<T>(
    onListen: () {
      if (signals != null) {
        try {
          subscription = signals().listen((_) => unawaited(refresh()),
            onError: (Object error, StackTrace stack) {
              // A transport notification is optional; periodic reads remain authoritative.
            });
        } catch (_) {
          // The read path must continue even if Realtime is unavailable.
        }
      }
      timer = Timer.periodic(interval, (_) => unawaited(refresh()));
      unawaited(refresh());
    },
    onCancel: () async {
      stopped = true;
      timer?.cancel();
      await subscription?.cancel();
    },
  );
  return controller.stream;
}
