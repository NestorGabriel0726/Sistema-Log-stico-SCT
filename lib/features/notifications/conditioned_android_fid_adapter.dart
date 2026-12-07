import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../domain/repositories/notification_devices_repository.dart';
import 'push_client_controller.dart';

/// Compile-time gate. Default builds keep the disabled adapter.
const bool kSctF4ConditionedAndroid = bool.fromEnvironment(
  'SCT_F4_CONDITIONED_ANDROID',
  defaultValue: false,
);

/// I10: Android-only FID Keystore bridge. Never talks to Firebase / FCM.
class FidKeystoreBridge {
  FidKeystoreBridge({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('sct.fid.keystore/v1');

  final MethodChannel _channel;

  Future<String> ping() async => (await _channel.invokeMethod<String>('ping'))!;

  Future<String> create({required String installationId}) async =>
      (await _channel.invokeMethod<String>('create', {
        'installationId': installationId,
      }))!;

  Future<String> signProof(Map<String, Object?> args) async =>
      (await _channel.invokeMethod<String>('signProof', args))!;

  Future<void> revoke({required String installationId}) async {
    await _channel.invokeMethod<bool>('revoke', {'installationId': installationId});
  }

  Future<String> probeAttestation({required String challengeHex}) async =>
      (await _channel.invokeMethod<String>('probeAttestation', {
        'challengeHex': challengeHex,
      }))!;
}

/// Conditioned Android push/FID adapter shell.
///
/// - Default DI remains [DisabledPushAdapter].
/// - When `SCT_F4_CONDITIONED_ANDROID=true` **and** running on Android, this
///   adapter may become `available` for explicit enable flows.
/// - Endpoint is a **local fixture** FID shape only — never a Firebase Installation
///   ID from the network. No auto-init, no real send.
class ConditionedAndroidFidAdapter implements SimulatedPushAdapter {
  ConditionedAndroidFidAdapter({
    required this.enabledByFlag,
    required this.isAndroid,
    FidKeystoreBridge? bridge,
    this.fixtureEndpoint = 'cLocalFixtureFidToken01',
  }) : bridge = bridge ?? FidKeystoreBridge();

  final bool enabledByFlag;
  final bool isAndroid;
  final FidKeystoreBridge bridge;
  final String fixtureEndpoint;

  @override
  NotificationDevicePlatform? get platform =>
      isAndroid ? NotificationDevicePlatform.android : null;

  @override
  bool get available => enabledByFlag && isAndroid && platform != null;

  @override
  Future<PushPermission> permission({required bool request}) async {
    // Never request OS / FCM notification permission from this shell.
    if (!available) return PushPermission.unavailable;
    return PushPermission.unavailable;
  }

  @override
  Future<String> endpoint() async {
    if (!available) throw StateError('Adaptador indisponível.');
    if (fixtureEndpoint.length != 22 || !RegExp(r'^[c-f][A-Za-z0-9_-]{21}$').hasMatch(fixtureEndpoint)) {
      throw StateError('Adaptador indisponível.');
    }
    return fixtureEndpoint;
  }

  @override
  Future<String> receiveProof(String challengeId, String endpoint) async {
    if (!available) throw StateError('Adaptador indisponível.');
    if (endpoint != fixtureEndpoint) throw StateError('Adaptador indisponível.');
    // Proof material must still be produced by Keystore on device builds.
    // Unit tests inject a bridge double; production-path still requires server verify.
    throw StateError('Proof via Keystore bridge requires explicit signProof arguments.');
  }

  @override
  Stream<void> get rotations => const Stream<void>.empty();

  @override
  Stream<void> get wakeups => const Stream<void>.empty();
}

/// Resolves the DI adapter. Normal builds always return [DisabledPushAdapter].
SimulatedPushAdapter resolveSimulatedPushAdapter({
  required bool web,
  required TargetPlatform target,
  bool conditionedFlag = kSctF4ConditionedAndroid,
}) {
  final platform = pushPlatform(web: web, target: target);
  if (!conditionedFlag || web || target != TargetPlatform.android) {
    return DisabledPushAdapter(platform);
  }
  return ConditionedAndroidFidAdapter(
    enabledByFlag: true,
    isAndroid: true,
  );
}
