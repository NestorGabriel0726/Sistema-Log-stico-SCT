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

    final channels = <RecoveringPrivateChannel<RealtimeChannel>>[];
    StreamSubscription<void>? authSub;
    late final StreamController<void> controller;
    var stopped = false;
    Future<void>? cleanup;

    bool current() => !stopped && _matches(stamp);
    Future<void> stop() {
      if (cleanup != null) return cleanup!;
      stopped = true;
      final owned = List.of(channels);
      channels.clear();
      // Disable every slot synchronously before awaiting transport cleanup.
      final removals = owned.map((slot) => slot.dispose()).toList();
      cleanup = Future<void>(() async {
        try {
          await authSub?.cancel();
          await Future.wait(removals);
        } finally {
          _stops.remove(stop);
          unawaited(controller.close());
        }
      });
      return cleanup!;
    }

    void signal() {
      if (current() && !controller.isClosed) controller.add(null);
    }

    void unavailable() {
      if (current() && !controller.isClosed) {
        controller.addError(StateError('Transporte remoto temporariamente indisponível.'));
      }
    }

    controller = StreamController<void>.broadcast(
      onListen: () {
        if (!current()) {
          unawaited(stop());
          return;
        }
        _stops.add(stop);
        authSub = _invalidations(stamp!).listen((_) => unawaited(stop()),
            onError: (Object _, StackTrace __) => unawaited(stop()));
        for (final table in tables.toSet().where(publishedTables.contains)) {
          final tableFilter = filter == null
              ? eventFilter(table, eventId)
              : PostgresChangeFilter(
                  type: PostgresChangeFilterType.eq,
                  column: filter.split('=')[0],
                  value: filter.substring(filter.indexOf('=') + 1),
                );
          final slot = RecoveringPrivateChannel<RealtimeChannel>(
            isCurrent: current,
            create: () => _client.channel(
              '$channelPrefix$table-${identityHashCode(this)}-${_sequence++}-${DateTime.now().microsecondsSinceEpoch}',
              opts: channelOptions,
            ),
            subscribe: (channel, status, change) {
              channel.onPostgresChanges(
                event: PostgresChangeEvent.insert, schema: 'public',
                table: table, filter: tableFilter, callback: (_) => change(),
              ).onPostgresChanges(
                event: PostgresChangeEvent.update, schema: 'public',
                table: table, filter: tableFilter, callback: (_) => change(),
              ).subscribe((value, _) => status(value));
            },
            remove: (channel) async {
              if (_client.getChannels().contains(channel)) {
                await _client.removeChannel(channel);
              }
              return !_client.getChannels().contains(channel);
            },
            onSignal: signal,
            onUnavailable: unavailable,
          );
          channels.add(slot);
          slot.start();
        }
      },
      onCancel: () => unawaited(stop()),
    );
    // Recheck at delivery, including a previously paused subscription.
    return controller.stream.where((_) => !stopped && _matches(stamp));
  }

  Stream<T> watchSnapshots<T>(List<String> tables, Future<T> Function() load,
      {String? eventId, bool discardOnSignal = false}) {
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
      discardOnSignal: discardOnSignal,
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


/// One owned private subscription. Give the pinned SDK time to rejoin on
/// timeout/error; recreate only if recovery does not arrive. Closed channels
/// are removed by the SDK and need a fresh instance. No global disconnect,
/// duplicate active slot or public fallback. Delays are capped, not attempts.
class RecoveringPrivateChannel<C extends Object> {
  RecoveringPrivateChannel({
    required this.isCurrent, required this.create, required this.subscribe,
    required this.remove, required this.onSignal, required this.onUnavailable,
    this.retryDelay = defaultRetryDelay,
  });

  final bool Function() isCurrent;
  final C Function() create;
  final void Function(C, void Function(RealtimeSubscribeStatus), void Function()) subscribe;
  final Future<bool> Function(C) remove;
  final void Function() onSignal;
  final void Function() onUnavailable;
  final Duration Function(int) retryDelay;

  static Duration defaultRetryDelay(int attempt) =>
      Duration(seconds: const [5, 10, 20, 40, 60][attempt < 0 ? 0 : (attempt > 4 ? 4 : attempt)]);

  C? _channel;
  Timer? _retry;
  Future<void>? _replacement;
  bool _disposed = false;
  bool _ready = false;
  bool _reported = false;
  int _attempt = 0;
  int _generation = 0;

  bool get _active => !_disposed && isCurrent();

  void start() {
    if (!_active || _channel != null || _replacement != null) return;
    final generation = ++_generation;
    try {
      final channel = create();
      _channel = channel;
      subscribe(channel, (status) {
        if (!_active || generation != _generation) return;
        if (status == RealtimeSubscribeStatus.subscribed) {
          _ready = true;
          _reported = false;
          _attempt = 0;
          _retry?.cancel();
          _retry = null;
          // A join/rejoin is an invalidation, never a replay of missed CDC.
          onSignal();
        } else {
          _failed();
        }
      }, () {
        if (_active && _ready && generation == _generation) onSignal();
      });
    } catch (_) {
      _failed();
    }
  }

  void _failed() {
    if (!_active) return;
    _ready = false;
    if (!_reported) {
      _reported = true;
      onUnavailable();
    }
    _schedule();
  }

  void _schedule() {
    if (!_active || _retry != null) return;
    final delay = retryDelay(_attempt);
    if (_attempt < 4) _attempt++;
    _retry = Timer(delay, () {
      _retry = null;
      if (!_active) return;
      _replacement = _replace().whenComplete(() {
        _replacement = null;
        if (_active && _channel == null) start();
      });
    });
  }

  Future<void> _replace() async {
    ++_generation; // retire callbacks before awaiting unsubscribe
    _ready = false;
    final old = _channel;
    if (old != null) {
      try {
        if (!await remove(old)) {
          _schedule(); // cannot prove removal: never create a duplicate
          return;
        }
      } catch (_) {
        _schedule();
        return;
      }
      _channel = null;
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    ++_generation;
    _ready = false;
    _retry?.cancel();
    _retry = null;
    await _replacement;
    final old = _channel;
    _channel = null;
    if (old != null) {
      try {
        await remove(old);
      } catch (_) {
        // No callbacks or retries survive disposal, even if cleanup fails.
      }
    }
  }
}

/// Read-only synchronization: subscribe before first read, coalesce refreshes,
/// recover from failed requests and reconcile missed events/deletions periodically.
/// No change payload is used as application state. No local fallback.
Stream<T> watchRemoteSnapshots<T>({
  required Future<T> Function() load,
  Stream<void> Function()? signals,
  Duration interval = const Duration(seconds: 10),
  Duration readTimeout = const Duration(seconds: 25),
  bool Function()? isCurrent,
  Stream<void>? invalidations,
  bool discardOnSignal = false,
}) {
  late final StreamController<T> controller;
  StreamSubscription<void>? subscription;
  StreamSubscription<void>? invalidationSub;
  Timer? timer;
  var stopped = false;
  var running = false;
  var dirty = false;
  var transportGeneration = 0;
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
        final generation = transportGeneration;
        try {
          if (!current()) return;
          final snapshot = await load().timeout(readTimeout);
          if (current() && generation == transportGeneration) controller.add(snapshot);
        } catch (error, stack) {
          if (current() &&
              (!discardOnSignal || generation == transportGeneration)) {
            controller.addError(error, stack);
          }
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
          subscription = signals().listen((_) {
            if (discardOnSignal && running) {
              transportGeneration++;
            }
            unawaited(refresh());
          },
            onError: (Object error, StackTrace stack) {
              // Do not publish an in-flight pre-disconnect snapshot. REST
              // remains authoritative even while the private socket recovers.
              transportGeneration++;
              unawaited(refresh());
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
