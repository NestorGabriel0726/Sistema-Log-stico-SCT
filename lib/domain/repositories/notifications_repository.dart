import 'dart:async';
import 'dart:convert';

import '../../data/repositories/operational_realtime_dependencies.dart';
import '../../data/repositories/supabase_realtime.dart';

/// Server-owned notification. No audit payload or device information.
class SctNotification {
  SctNotification.fromRow(Map<String, dynamic> row)
      : id = row['id'] as String,
        recipientId = row['recipient_user_id'] as String,
        environmentId = row['congregation_id'] as String,
        eventId = row['event_id'] as String?,
        type = row['type'] as String,
        title = row['title'] as String,
        body = row['body'] as String,
        audience = row['audience'] as String,
        priority = row['priority'] as String,
        createdAt = DateTime.parse(row['created_at'] as String).toUtc(),
        serverCreatedAt = row['created_at'] as String,
        readAt = row['read_at'] == null
            ? null : DateTime.parse(row['read_at'] as String).toUtc();

  final String id, recipientId, environmentId, type, title, body, audience, priority;
  final String? eventId;
  final DateTime createdAt;
  final String serverCreatedAt;
  final DateTime? readAt;
  bool get isUnread => readAt == null;

  List<Object?> get _fingerprint => [
    id, recipientId, environmentId, eventId, type, title, body, audience,
    priority, serverCreatedAt, readAt?.toIso8601String(),
  ];
}

/// Immutable, generation-bound projection. Paging uses a stable snapshot;
/// count is over all visible rows, not just the current page.
class NotificationSnapshot {
  NotificationSnapshot._(this._owner, this._check, List<SctNotification> rows)
      : _rows = List.unmodifiable(rows);

  final Object _owner;
  final void Function() _check;
  final List<SctNotification> _rows;

  int get total { _check(); return _rows.length; }
  int get unreadCount { _check(); return _rows.where((n) => n.isUnread).length; }

  List<SctNotification> page({int offset = 0, int limit = 50}) {
    _check();
    if (offset < 0 || limit < 1 || limit > 200) {
      throw ArgumentError('Paginação inválida.');
    }
    return List.unmodifiable(_rows.skip(offset).take(limit));
  }

  String get _fingerprint => jsonEncode(_rows.map((n) => n._fingerprint).toList());
}

typedef NotificationPageReader = Future<List<Map<String, dynamic>>> Function(
    String? afterId, int limit);
typedef NotificationMarkOne = Future<bool> Function(String id);
typedef NotificationMarkThrough = Future<int> Function(String cutoff);

/// All operations belong to one immutable authority/session/environment lease.
/// CDC and local writes only invalidate authenticated snapshots. No local
/// persistence, optimistic reads, direct table mutations or public fallback.
class NotificationsRepository {
  NotificationsRepository({
    required this.userId,
    required this.environmentId,
    required void Function() checkScope,
    required NotificationPageReader readPage,
    required NotificationMarkOne markOne,
    required NotificationMarkThrough markThrough,
    required Stream<void> Function() changes,
    this.reconcileInterval = const Duration(seconds: 10),
    this.pageSize = 100,
  }) : _checkScope = checkScope, _readPage = readPage, _markOne = markOne,
       _markThrough = markThrough, _changes = changes {
    if (pageSize < 1 || pageSize > 200) throw ArgumentError('pageSize');
  }

  final String userId, environmentId;
  final void Function() _checkScope;
  final NotificationPageReader _readPage;
  final NotificationMarkOne _markOne;
  final NotificationMarkThrough _markThrough;
  final Stream<void> Function() _changes;
  final Duration reconcileInterval;
  final int pageSize;
  final _writes = StreamController<void>.broadcast();
  final _retire = StreamController<void>.broadcast(sync: true);
  bool _disposed = false;

  void check() {
    if (_disposed) throw StateError('Contexto de notificações encerrado.');
    _checkScope();
  }

  bool get isCurrent {
    try { check(); return true; } on StateError { return false; }
  }

  /// Keyset scan of immutable IDs, avoiding offset drift and API row caps.
  /// Rows are then ordered chronologically, with ID as deterministic tie-break.
  /// Concurrent commits are reconciled by CDC and periodic authenticated reads.
  Future<NotificationSnapshot> load() async {
    check();
    final byId = <String, SctNotification>{};
    String? cursor;
    while (true) {
      check();
      final rows = await _readPage(cursor, pageSize);
      check();
      if (rows.isEmpty) break;
      for (final row in rows) {
        final n = SctNotification.fromRow(row);
        if (n.recipientId != userId || n.environmentId != environmentId ||
            !RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$').hasMatch(n.id)) {
          throw StateError('Notificação fora do contexto autorizado.');
        }
        if (cursor != null && n.id.compareTo(cursor) <= 0) {
          throw StateError('Cursor de notificações inválido.');
        }
        byId[n.id] = n;
        cursor = n.id;
      }
    }
    final items = byId.values.toList()..sort((a, b) {
      final date = b.createdAt.compareTo(a.createdAt);
      return date == 0 ? b.id.compareTo(a.id) : date;
    });
    check();
    return NotificationSnapshot._(this, check, items);
  }

  Stream<void> _signals() {
    late final StreamController<void> controller;
    StreamSubscription<void>? transport;
    StreamSubscription<void>? writes;
    controller = StreamController<void>(
      onListen: () {
        writes = _writes.stream.listen(controller.add);
        try {
          transport = _changes().listen(controller.add,
              onError: controller.addError);
        } catch (error, stack) {
          controller.addError(error, stack);
        }
      },
      onCancel: () async {
        await writes?.cancel();
        await transport?.cancel();
      },
    );
    return controller.stream;
  }

  /// A content-free wake-up requests an authenticated snapshot, never marks read.
  void requestReconciliation() {
    check();
    _writes.add(null);
  }

  Stream<NotificationSnapshot> watch() {
    check();
    return distinctOperationalSnapshots(
      watchRemoteSnapshots(
        load: load,
        signals: _signals,
        interval: reconcileInterval,
        isCurrent: () => isCurrent,
        invalidations: _retire.stream,
      ),
      (snapshot) => snapshot._fingerprint,
    );
  }

  Future<bool> markRead(String id) async {
    check();
    try {
      final result = await _markOne(id);
      check();
      return result;
    } finally {
      if (isCurrent) _writes.add(null);
    }
  }

  /// Use the newest server timestamp actually observed by this lease, not
  /// the device clock. A newer occurrence is excluded from this operation.
  Future<int> markAllRead(NotificationSnapshot snapshot) async {
    check();
    if (!identical(snapshot._owner, this)) {
      throw StateError('Histórico de outra sessão ou ambiente.');
    }
    snapshot._check();
    if (snapshot._rows.isEmpty) return 0;
    final cutoff = snapshot._rows.first.serverCreatedAt;
    try {
      final result = await _markThrough(cutoff);
      check();
      return result;
    } finally {
      if (isCurrent) _writes.add(null);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _retire.add(null);
    unawaited(_retire.close());
    unawaited(_writes.close());
  }
}
