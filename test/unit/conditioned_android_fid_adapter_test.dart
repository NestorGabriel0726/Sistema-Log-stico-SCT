import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/domain/repositories/notification_devices_repository.dart';
import 'package:transport_logistics/features/notifications/conditioned_android_fid_adapter.dart';
import 'package:transport_logistics/features/notifications/push_client_controller.dart';

void main() {
  test('I10: default resolve stays DisabledPushAdapter on every platform', () {
    for (final target in TargetPlatform.values) {
      final adapter = resolveSimulatedPushAdapter(
        web: false,
        target: target,
        conditionedFlag: false,
      );
      expect(adapter, isA<DisabledPushAdapter>());
      expect(adapter.available, isFalse);
    }
    final web = resolveSimulatedPushAdapter(
      web: true,
      target: TargetPlatform.android,
      conditionedFlag: true,
    );
    expect(web, isA<DisabledPushAdapter>());
  });

  test('I10: conditioned Android flag selects shell without FCM permission', () async {
    final adapter = ConditionedAndroidFidAdapter(
      enabledByFlag: true,
      isAndroid: true,
    );
    expect(adapter.available, isTrue);
    expect(adapter.platform, NotificationDevicePlatform.android);
    expect(await adapter.permission(request: true), PushPermission.unavailable);
    expect(await adapter.endpoint(), 'cLocalFixtureFidToken01');
    expect(adapter.rotations, emitsDone);
  });

  test('I10: conditioned shell unavailable off Android or without flag', () async {
    final off = ConditionedAndroidFidAdapter(enabledByFlag: false, isAndroid: true);
    expect(off.available, isFalse);
    final ios = ConditionedAndroidFidAdapter(enabledByFlag: true, isAndroid: false);
    expect(ios.available, isFalse);
    expect(await off.permission(request: true), PushPermission.unavailable);
    expect(() => off.endpoint(), throwsStateError);
  });

  test('I10: compile-time default flag is off', () {
    expect(kSctF4ConditionedAndroid, isFalse);
  });
}
