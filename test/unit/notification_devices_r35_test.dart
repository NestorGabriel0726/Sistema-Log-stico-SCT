import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/domain/repositories/notification_devices_repository.dart';

Map<String,dynamic> response({int revision = 0}) => {
  'device_id': 'synthetic-device', 'generation': 1, 'revision': revision,
  'active': revision > 0,
};

void main() {
  test('R3.5 scoped register, rotate and unregister; no token returned', () async {
    final calls = <String>[];
    final repo = NotificationDevicesRepository(environmentId: 'env',
      checkScope: () {},
      rpc: (name, params) async {
        calls.add(name);
        expect(params['p_congregation_id'], 'env');
        if (name == 'open_notification_device_context') return response();
        if (name == 'unregister_notification_device') return true;
        expect(params['p_platform'], 'ANDROID');
        return (params['p_revision'] as int) + 1;
      });
    final initial = await repo.open();
    final first = await repo.register(context: initial,
      platform: NotificationDevicePlatform.android, token: 'synthetic-token-first');
    expect(first.revision, 1);
    await expectLater(repo.register(context: initial,
      platform: NotificationDevicePlatform.android, token: 'synthetic-token-stale'), throwsStateError);
    final second = await repo.register(context: first,
      platform: NotificationDevicePlatform.android, token: 'synthetic-token-second');
    expect(second.revision, 2);
    expect(second.deviceId, initial.deviceId);
    expect(await repo.unregister(second), isTrue);
    expect(calls.length, 4);
  });

  test('R3.5 rejects concurrent and obsolete completion', () async {
    var active = true;
    final pending = Completer<Object?>();
    final repo = NotificationDevicesRepository(environmentId: 'env',
      checkScope: () { if (!active) throw StateError('retired'); },
      rpc: (_, __) => pending.future);
    final opening = expectLater(repo.open(), throwsStateError);
    await expectLater(repo.open(), throwsStateError);
    active = false;
    pending.complete(response());
    await opening;
    await expectLater(repo.open(), throwsStateError);
  });

  test('R3.5 invalid token and foreign context rejected before RPC', () async {
    var calls = 0;
    NotificationDevicesRepository build() => NotificationDevicesRepository(
      environmentId: 'env', checkScope: () {},
      rpc: (_, __) async { calls++; return response(); });
    final repo = build(), other = build();
    final initial = await repo.open();
    await other.open();
    await expectLater(other.register(context: initial,
      platform: NotificationDevicePlatform.web, token: 'synthetic-token-valid'), throwsStateError);
    await expectLater(repo.register(context: initial,
      platform: NotificationDevicePlatform.web, token: 'short'), throwsArgumentError);
    expect(calls, 2);
  });
}
