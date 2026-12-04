import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/features/notifications/notification_navigation.dart';
import 'notification_sync_r33_test.dart' as fixture;

void main() {
  test('R3.4 badge and page boundaries', () {
    expect(notificationBadgeLabel(0), '0');
    expect(notificationBadgeLabel(99), '99');
    expect(notificationBadgeLabel(100), '99+');
    expect(notificationPageIndex(3, 21, 20), 1);
    expect(notificationPageIndex(3, 0, 20), 0);
    expect(() => notificationPageIndex(-1, 1, 20), throwsArgumentError);
  });

  test('R3.4 navigation requires fresh visible notification and event', () async {
    final h = fixture.Harness();
    addTearDown(h.close);
    final item = fixture.row(1)..['event_id'] = fixture.id(50)
      ..['audience'] = 'EVENT';
    h.rows.add(item);
    var calls = 0;
    Future<String?> open({bool allowed = true}) => authorizedNotificationDestination(
      repository: h.repo, notificationId: fixture.id(1),
      isCurrent: () => h.active,
      canReadEvent: (id) async { calls++; return allowed; },
    );
    expect(await open(), fixture.id(50));
    expect(await open(allowed: false), isNull);
    item['audience'] = 'ACCESS';
    expect(await open(), isNull);
    h.rows.clear();
    expect(await open(), isNull);
    expect(calls, 2);
  });

  test('R3.4 refuses a late authorized response after lease retirement', () async {
    final h = fixture.Harness();
    addTearDown(h.close);
    h.rows.add(fixture.row(1)..['event_id'] = fixture.id(50)..['audience'] = 'EVENT');
    final entered = Completer<void>(), result = Completer<bool>();
    final pending = authorizedNotificationDestination(
      repository: h.repo, notificationId: fixture.id(1),
      isCurrent: () => h.active,
      canReadEvent: (_) { entered.complete(); return result.future; },
    );
    await entered.future;
    h.active = false;
    result.complete(true);
    expect(await pending, isNull);
  });
}
