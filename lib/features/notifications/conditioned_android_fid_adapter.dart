import 'dart:math';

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

/// Arguments required to produce a Keystore-backed proof for [receiveProof].
///
/// External remaining deps (not satisfied by I10 alone):
/// - Real Firebase Installation ID / FCM token issuance
/// - Flutter [DeviceProofRepository] path that submits ECDSA signature (today
///   E/F3 complete accepts nonce-only for simulated proofs)
/// - Server FID complete wiring for signature verification from the Flutter client
typedef ConditionedProofArgsFactory = Map<String, Object?> Function(
  String challengeId,
  String endpoint,
);

/// Conditioned Android push/FID adapter shell with functional Keystore proof hook.
///
/// - Default DI remains [DisabledPushAdapter].
/// - Opt-in via `SCT_F4_CONDITIONED_ANDROID=true` on Android only.
/// - [permission] never requests OS / FCM notification permission. When
///   [localPilotConsent] is true it returns [PushPermission.granted] meaning
///   **local Keystore pilot consent only** — not OS notification rights.
/// - [receiveProof] is functional when [proofArgsFactory] supplies Keystore
///   signProof fields; returns a 64-hex nonce compatible with E complete shape
///   and stores [lastSignatureHex] (128-hex) for experimental gateway paths.
class ConditionedAndroidFidAdapter implements SimulatedPushAdapter {
  ConditionedAndroidFidAdapter({
    required this.enabledByFlag,
    required this.isAndroid,
    FidKeystoreBridge? bridge,
    this.fixtureEndpoint = 'cLocalFixtureFidToken01',
    this.localPilotConsent = false,
    this.proofArgsFactory,
    Random? random,
  })  : bridge = bridge ?? FidKeystoreBridge(),
        _random = random ?? Random.secure();

  final bool enabledByFlag;
  final bool isAndroid;
  final FidKeystoreBridge bridge;
  final String fixtureEndpoint;

  /// Explicit local consent for Keystore pilot flows (not OS notification permission).
  final bool localPilotConsent;

  /// Supplies Keystore signProof arguments for a challenge/endpoint pair.
  final ConditionedProofArgsFactory? proofArgsFactory;

  final Random _random;

  /// Last ECDSA P-256 raw signature (128 hex) from [receiveProof], if any.
  String? lastSignatureHex;

  /// Last nonce (64 hex) returned from [receiveProof].
  String? lastNonceHex;

  @override
  NotificationDevicePlatform? get platform =>
      isAndroid ? NotificationDevicePlatform.android : null;

  @override
  bool get available => enabledByFlag && isAndroid && platform != null;

  @override
  Future<PushPermission> permission({required bool request}) async {
    // Never request OS / FCM notification permission from this shell.
    if (!available) return PushPermission.unavailable;
    if (request) {
      // Explicitly refuse to elevate to OS notification permission.
      return localPilotConsent ? PushPermission.granted : PushPermission.denied;
    }
    return localPilotConsent ? PushPermission.granted : PushPermission.denied;
  }

  @override
  Future<String> endpoint() async {
    if (!available) throw StateError('Adaptador indisponível.');
    if (fixtureEndpoint.length != 22 ||
        !RegExp(r'^[c-f][A-Za-z0-9_-]{21}$').hasMatch(fixtureEndpoint)) {
      throw StateError('Adaptador indisponível.');
    }
    return fixtureEndpoint;
  }

  String _nonce64() {
    final bytes = List<int>.generate(32, (_) => _random.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  @override
  Future<String> receiveProof(String challengeId, String endpoint) async {
    if (!available) throw StateError('Adaptador indisponível.');
    if (endpoint != fixtureEndpoint) throw StateError('Adaptador indisponível.');
    if (!RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    ).hasMatch(challengeId)) {
      throw StateError('Desafio inválido.');
    }
    final factory = proofArgsFactory;
    if (factory == null) {
      throw StateError(
        'I10: proofArgsFactory required for Keystore receiveProof '
        '(FID signature path). Fixture nonce-only simulation is not used here.',
      );
    }
    final args = Map<String, Object?>.from(factory(challengeId, endpoint));
    final nonce = (args['nonce'] as String?) ?? _nonce64();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(nonce)) {
      throw StateError('Prova inválida.');
    }
    args['challengeId'] = challengeId;
    args['nonce'] = nonce;
    final signature = await bridge.signProof(args);
    if (!RegExp(r'^[0-9a-f]{128}$').hasMatch(signature)) {
      throw StateError('Assinatura inválida.');
    }
    lastNonceHex = nonce;
    lastSignatureHex = signature;
    // DeviceProofRepository.complete (E) still consumes nonce-only today.
    return nonce;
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
    // Default: no local consent and no proof factory — structural until wired.
    localPilotConsent: false,
    proofArgsFactory: null,
  );
}
