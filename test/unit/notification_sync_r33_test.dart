import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/domain/repositories/notifications_repository.dart';

String id(int n) => 'e3330000-0000-4000-8000-${n.toString().padLeft(12, '0')}';
Map<String, dynamic> row(int n, {String? env, String? recipient, bool read = false, String? date}) => {
  'id': id(n), 'recipient_user_id': recipient ?? id(90),
  'congregation_id': env ?? id(91), 'event_id': null, 'type': 'ACCESS_CHANGED',
  'title': 'Acesso atualizado', 'body': 'Consulte o SCT.', 'audience': 'ACCESS',
  'priority': 'NORMAL', 'created_at': date ?? '2026-12-04T12:00:00Z',
  'read_at': read ? '2026-12-04T13:00:00Z' : null,
};

class Harness {
  bool active = true;
  int reads = 0;
  final rows = <Map<String, dynamic>>[];
  final signals = StreamController<void>.broadcast();
  final cutoffs = <String>[];
  final marked = <String>[];
  Future<List<Map<String, dynamic>>> Function(String?, int)? overrideRead;
  Future<bool> Function(String)? overrideMark;
  late final repo = NotificationsRepository(
    userId: id(90), environmentId: id(91),
    checkScope: () { if (!active) throw StateError('obsolete'); },
    readPage: (cursor, limit) async {
      reads++;
      if (overrideRead != null) return overrideRead!(cursor, limit);
      final ordered = rows.where((r) => cursor == null || (r['id'] as String).compareTo(cursor) > 0).toList()
        ..sort((a, b) => (a['id'] as String).compareTo(b['id'] as String));
      return ordered.take(limit).map((r) => Map<String,dynamic>.of(r)).toList();
    },
    markOne: (value) async {
      marked.add(value);
      if (overrideMark != null) return overrideMark!(value);
      return true;
    },
    markThrough: (cutoff) async { cutoffs.add(cutoff); return 1; },
    changes: () => signals.stream, pageSize: 2,
    reconcileInterval: const Duration(milliseconds: 40),
  );

  Future<void> close() async {
    repo.dispose();
    await signals.close();
  }
}

Future<void> until(bool Function() predicate) async {
  final end = DateTime.now().add(const Duration(seconds: 3));
  while (!predicate()) {
    if (DateTime.now().isAfter(end)) fail('snapshot did not converge');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  test('history scans every page; chronological tie-break and exact unread count', () async {
    final h = Harness();
    addTearDown(h.close);
    h.rows.addAll([row(1), row(3, read: true), row(2, date: '2026-12-05T12:00:00Z'), row(4)]);
    final snapshot = await h.repo.load();
    expect(h.reads, 3);
    expect(snapshot.total, 4);
    expect(snapshot.unreadCount, 3);
    expect(snapshot.page(limit: 2).map((n) => n.id), [id(2), id(4)]);
    expect(snapshot.page(offset: 2, limit: 2).map((n) => n.id), [id(3), id(1)]);
  });

  test('foreign scope or nonadvancing cursor fails closed', () async {
    final h = Harness();
    addTearDown(h.close);
    h.rows.add(row(1, env: id(99)));
    await expectLater(h.repo.load(), throwsStateError);
    h.rows..clear()..add(row(1, recipient: id(99)));
    await expectLater(h.repo.load(), throwsStateError);
    h.overrideRead = (_, __) async => [row(1)];
    await expectLater(h.repo.load(), throwsStateError);
  });

  test('bulk cutoff uses observed server timestamp, not clock or other lease', () async {
    final h = Harness(), other = Harness();
    addTearDown(h.close);
    addTearDown(other.close);
    h.rows.add(row(1));
    final snapshot = await h.repo.load();
    h.rows.add(row(2, date: '2026-12-05T12:00:00Z'));
    expect(await h.repo.markAllRead(snapshot), 1);
    expect(h.cutoffs, ['2026-12-04T12:00:00Z']);
    await expectLater(other.repo.markAllRead(snapshot), throwsStateError);
    expect(other.cutoffs, isEmpty);
    expect(await h.repo.markRead(id(1)), isTrue);
    h.active = false;
    expect(() => snapshot.unreadCount, throwsStateError);
    await expectLater(h.repo.markRead(id(2)), throwsStateError);
    expect(h.marked, [id(1)]);
  });

  test('late reads and writes cannot complete successfully in obsolete scope', () async {
    final h = Harness();
    addTearDown(h.close);
    final page = Completer<List<Map<String,dynamic>>>();
    final write = Completer<bool>();
    h.overrideRead = (_, __) => page.future;
    h.overrideMark = (_) => write.future;
    final pendingRead = expectLater(h.repo.load(), throwsStateError);
    final pendingWrite = expectLater(h.repo.markRead(id(1)), throwsStateError);
    h.active = false;
    page.complete([row(1)]);
    write.complete(true);
    await Future.wait([pendingRead, pendingWrite]);
  });

  test('duplicate CDC, missed changes and recovery converge to distinct snapshots', () async {
    final h = Harness();
    addTearDown(h.close);
    final counts = <int>[];
    final errors = <Object>[];
    final sub = h.repo.watch().listen((s) => counts.add(s.unreadCount),
        onError: (Object e) => errors.add(e));
    addTearDown(sub.cancel);
    await until(() => counts.isNotEmpty);
    expect(counts, [0]);
    h.rows.add(row(1));
    h.signals..add(null)..add(null)..add(null);
    await until(() => counts.length == 2);
    expect(counts, [0, 1]);
    h.rows.add(row(2));
    await until(() => counts.length == 3);
    expect(counts, [0, 1, 2]);
    h.overrideRead = (_, __) async => throw StateError('offline');
    await until(() => errors.isNotEmpty);
    h.overrideRead = null;
    await until(() => counts.length == 4);
    expect(counts.last, 2);
    h.repo.dispose();
  });
}
