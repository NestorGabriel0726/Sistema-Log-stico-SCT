import 'dart:async';
import 'dart:convert';

import 'package:supabase_flutter/supabase_flutter.dart';

/// Subscribes to Postgres changes and cancels channels on dispose.
class SupabaseRealtimeHub {
  SupabaseRealtimeHub(this._client);

  final SupabaseClient _client;
  final _stops = <Future<void> Function()>{};
  final _disposedSignal = StreamController<void>.broadcast(sync: true);
  var _disposed = false;
  var _sequence = 0;

  // session_id is a correlation identifier, NOT an authorization claim.
  // The server alone validates JWTs and enforces RLS. Keep refreshes in
  // the same session, but reject another login of the same user.
  static Object? sessionStamp(Session? session) => session == null
      ? null
      : sessionStampForToken(session.user.id, session.accessToken);

  static Object sessionStampForToken(String userId, String token) {
    try {
      final parts = token.split('.');
      final claims = jsonDecode(utf8.decode(base64Url.decode(
        base64Url.normalize(parts[1]),
      )));
      if (claims is Map && claims['session_id'] is String &&
          (claims['session_id'] as String).isNotEmpty) {
        return (userId, claims['session_id'] as String);
      }
    } catch (_) {
      // Unknown token shape: fail conservatively on token replacement.
    }
    return (userId, token);
  }

  bool _matches(Object? stamp) =>
      !_disposed && stamp != null &&
      sessionStamp(_client.auth.currentSession) == stamp;

  Stream<void> _invalidations(Object stamp) =>
      _client.auth.onAuthStateChange.where((state) =>
          state.event == AuthChangeEvent.signedOut ||
          sessionStamp(state.session) != stamp).map((_) {});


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
    final stamp = sessionStamp(_client.auth.currentSession);
    if (!_matches(stamp)) return const Stream<void>.empty();

    final channels = <RealtimeChannel>[];
    StreamSubscription<void>? authSub;
    late final StreamController<void> controller;
    var stopped = false;
    Future<void>? cleanup;

    Future<void> stop() {
      if (cleanup != null) return cleanup!;
      stopped = true;
      final owned = List<RealtimeChannel>.of(channels);
      channels.clear();
      cleanup = Future<void>(() async {
        try {
          await authSub?.cancel();
        } finally {
          // Only this stream's channels; never remove another watch's channels.
          for (final channel in owned) {
            try {
              await _client.removeChannel(channel);
            } catch (_) {
              // The local callbacks remain disabled even if transport cleanup
              // fails. Reconnect/error handling is covered separately in R2.3.
            }
          }
          _stops.remove(stop);
          unawaited(controller.close());
        }
      });
      return cleanup!;
    }

    void signal() {
      if (!stopped && _matches(stamp) && !controller.isClosed) {
        controller.add(null);
      }
    }

    controller = StreamController<void>.broadcast(
      onListen: () {
        if (stopped || !_matches(stamp)) {
          unawaited(stop());
          return;
        }
        _stops.add(stop);
        authSub = _invalidations(stamp!).listen((_) => unawaited(stop()),
            onError: (Object _, StackTrace __) => unawaited(stop()));
        try {
          for (final table in tables.toSet().where(publishedTables.contains)) {
            final tableFilter = filter == null
                ? eventFilter(table, eventId)
                : PostgresChangeFilter(
                    type: PostgresChangeFilterType.eq,
                    column: filter.split('=')[0],
                    value: filter.substring(filter.indexOf('=') + 1),
                  );
            var channel = _client.channel(
              '$channelPrefix$table-${identityHashCode(this)}-${_sequence++}-${DateTime.now().microsecondsSinceEpoch}',
              opts: channelOptions,
            );
            channels.add(channel);
            channel = channel.onPostgresChanges(
              event: PostgresChangeEvent.insert,
              schema: 'public',
              table: table,
              filter: tableFilter,
              callback: (_) => signal(),
            );
            channel = channel.onPostgresChanges(
              event: PostgresChangeEvent.update,
              schema: 'public',
              table: table,
              filter: tableFilter,
              callback: (_) => signal(),
            );
            channel.subscribe((status, error) {
              if (status == RealtimeSubscribeStatus.subscribed) signal();
            });
          }
        } catch (_) {
          controller.addError(StateError('Inscrição remota indisponível.'));
          unawaited(stop());
        }
      },
      onCancel: () => unawaited(stop()),
    );
    // Recheck at delivery, including a previously paused subscription.
    return controller.stream.where((_) => !stopped && _matches(stamp));
  }

  Stream<T> watchSnapshots<T>(List<String> tables, Future<T> Function() load,
      {String? eventId}) {
    final stamp = sessionStamp(_client.auth.currentSession);
    if (!_matches(stamp)) {
      return Stream<T>.error(StateError('Sessão remota indisponível.'));
    }
    final invalidations = StreamController<void>.broadcast();
    StreamSubscription<void>? authSub;
    StreamSubscription<void>? disposeSub;
    invalidations.onListen = () {
      authSub = _invalidations(stamp!).listen(invalidations.add,
          onError: (Object _, StackTrace __) => invalidations.add(null));
      disposeSub = _disposedSignal.stream.listen(invalidations.add);
    };
    invalidations.onCancel = () {
      unawaited(authSub?.cancel());
      unawaited(disposeSub?.cancel());
      unawaited(invalidations.close());
    };
    return watchRemoteSnapshots(
      load: load,
      isCurrent: () => _matches(stamp),
      invalidations: invalidations.stream,
      signals: () => watchTables(tables, eventId: eventId),
      interval: const Duration(seconds: 10),
    );
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _disposedSignal.add(null);
    unawaited(_disposedSignal.close());
    await Future.wait(List.of(_stops).map((stop) => stop()));
  }
}

/// Read-only synchronization: subscribe before first read, coalesce refreshes,
/// recover from failed requests and reconcile missed events/deletions periodically.
/// No change payload is used as application state. No local fallback.
Stream<T> watchRemoteSnapshots<T>({
  required Future<T> Function() load,
  Stream<void> Function()? signals,
  Duration interval = const Duration(seconds: 10),
  bool Function()? isCurrent,
  Stream<void>? invalidations,
}) {
  late final StreamController<T> controller;
  StreamSubscription<void>? subscription;
  StreamSubscription<void>? invalidationSub;
  Timer? timer;
  var stopped = false;
  var running = false;
  var dirty = false;
  Future<void> cancelSources() async {
    timer?.cancel();
    await subscription?.cancel();
    await invalidationSub?.cancel();
  }
  void invalidate() {
    if (stopped) return;
    stopped = true;
    controller.addError(StateError('Contexto remoto alterado.'));
    unawaited(cancelSources());
    unawaited(controller.close());
  }
  bool current() {
    if (stopped) return false;
    if (isCurrent != null && !isCurrent()) {
      invalidate();
      return false;
    }
    return true;
  }
  Future<void> refresh() async {
    if (!current()) return;
    if (running) {
      dirty = true;
      return;
    }
    running = true;
    try {
      do {
        dirty = false;
        try {
          if (!current()) return;
          final snapshot = await load();
          if (current()) controller.add(snapshot);
        } catch (error, stack) {
          if (current()) controller.addError(error, stack);
        }
      } while (dirty && !stopped);
    } finally {
      running = false;
    }
  }
  controller = StreamController<T>(
    onListen: () {
      if (!current()) return;
      invalidationSub = invalidations?.listen((_) => invalidate(),
          onError: (Object _, StackTrace __) => invalidate());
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
      await cancelSources();
    },
  );
  return controller.stream.where((_) =>
      !stopped && (isCurrent == null || isCurrent()));
}
