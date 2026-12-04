import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/data/notification_providers.dart';
import 'package:transport_logistics/domain/repositories/notifications_repository.dart';
import 'package:transport_logistics/features/notifications/notification_center.dart';
import '../unit/notification_sync_r33_test.dart' as fixture;

class _UiHarness {
  final rows = <Map<String,dynamic>>[];
  final changes = StreamController<void>.broadcast();
  bool active = true, offline = false;
  int reads = 0, writes = 0;
  late final repo = NotificationsRepository(
    userId: fixture.id(90), environmentId: fixture.id(91),
    checkScope: () { if (!active) throw StateError('retired'); },
    readPage: (after, limit) async {
      reads++;
      if (offline) throw StateError('offline');
      return rows.where((r) => after == null || (r['id'] as String).compareTo(after) > 0)
        .take(limit).map((r) => Map<String,dynamic>.of(r)).toList();
    },
    markOne: (id) async {
      writes++;
      final r = rows.singleWhere((r) => r['id'] == id);
      r['read_at'] = '2026-12-04T13:00:00Z';
      return true;
    },
    markThrough: (cutoff) async {
      writes++;
      var count = 0;
      for (final r in rows) {
        if (r['read_at'] == null && (r['created_at'] as String).compareTo(cutoff) <= 0) {
          r['read_at'] = '2026-12-04T13:00:00Z';
          count++;
        }
      }
      return count;
    },
    changes: () => changes.stream,
    reconcileInterval: const Duration(days: 1),
  );

  Widget app({bool local = false, bool dark = false}) => ProviderScope(
    overrides: [
      backendModeProvider.overrideWithValue(local ? BackendMode.local : BackendMode.supabase),
      notificationsRepositoryProvider.overrideWith((_) => repo),
    ],
    child: MaterialApp(
      theme: dark ? ThemeData.dark() : ThemeData.light(),
      home: Scaffold(appBar: AppBar(actions: const [NotificationBell()])),
    ),
  );
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    repo.dispose();
    await changes.close();
  }
}

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('notification-bell')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('R3.4 mobile bell opens history; individual and bulk read persist', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final h = _UiHarness();
    h.rows.addAll([fixture.row(1), fixture.row(2)]);
    try {
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      expect(find.byTooltip('Notificações: 2 não lidas'), findsOneWidget);
      await _open(tester);
      expect(find.text('2 não lidas · 2 no histórico'), findsOneWidget);
      expect(find.text('Não lida'), findsWidgets);
      await tester.tap(find.byKey(ValueKey('notification-read-${fixture.id(2)}')));
      await tester.pumpAndSettle();
      expect(h.writes, 1);
      expect(find.text('1 não lidas · 2 no histórico'), findsOneWidget);
      expect(find.text('Lida'), findsWidgets);
      await tester.tap(find.byKey(const Key('notifications-mark-all')));
      await tester.pumpAndSettle();
      expect(h.writes, 2);
      expect(find.text('0 não lidas · 2 no histórico'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byTooltip('Notificações: 0 não lidas'), findsOneWidget);
    } finally { await h.close(tester); }
  });

  testWidgets('R3.4 desktop dark history pagination and error hides prior data', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final h = _UiHarness();
    h.rows.addAll([for (var i = 1; i <= 21; i++) fixture.row(i)]);
    try {
      await tester.pumpWidget(h.app(dark: true));
      await tester.pumpAndSettle();
      await _open(tester);
      expect(find.text('Página 1 de 2'), findsOneWidget);
      await tester.tap(find.byKey(const Key('notifications-next')));
      await tester.pumpAndSettle();
      expect(find.text('Página 2 de 2'), findsOneWidget);
      expect(find.byKey(ValueKey(fixture.id(1))), findsOneWidget);
      expect(tester.takeException(), isNull);
      h.offline = true;
      h.changes.add(null);
      await tester.pumpAndSettle();
      expect(find.text('Notificações indisponíveis'), findsOneWidget);
      expect(find.text('Acesso atualizado'), findsNothing);
      h.offline = false;
      h.changes.add(null);
      await tester.pumpAndSettle();
      expect(find.text('Página 2 de 2'), findsOneWidget);
      h.rows.clear();
      h.changes.add(null);
      await tester.pumpAndSettle();
      expect(find.text('Nenhuma notificação'), findsOneWidget);
      expect(find.text('Acesso atualizado'), findsNothing);
    } finally { await h.close(tester); }
  });

  testWidgets('R3.4 no notification access in local mode or retired lease', (tester) async {
    final h = _UiHarness();
    try {
      await tester.pumpWidget(h.app(local: true));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('notification-bell')), findsNothing);
      expect(h.reads, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      await _open(tester);
      expect(find.text('Nenhuma notificação'), findsOneWidget);
      h.active = false;
      h.changes.add(null);
      await tester.pumpAndSettle();
      expect(find.text('Nenhuma notificação'), findsNothing);
      expect(find.text('Notificações indisponíveis'), findsOneWidget);
    } finally { await h.close(tester); }
  });
}
