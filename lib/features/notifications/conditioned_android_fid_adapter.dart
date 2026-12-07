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

/// Immutable binding between challenge, nonce, signature, installation and session.
///
/// I10: proofs must not be rebound via mutable "last signature" fields. Callers
/// that need the cryptographic association must use [FidProofBundle] as a whole.
@immutable
class FidProofBundle {
  const FidProofBundle({
    required this.challengeId,
    required this.nonce,
    required this.signatureHex,
    required this.installationId,
    required this.sessionId,
    required this.endpoint,
  });

  final String challengeId;
  final String nonce;
  final String signatureHex;
  final String installationId;
  final String sessionId;
  final String endpoint;

  Map<String, String> toBindingMap() => {
        'challengeId': challengeId,
        'nonce': nonce,
        'signatureHex': signatureHex,
        'installationId': installationId,
        'sessionId': sessionId,
        'endpoint': endpoint,
      };
}

/// Conditioned Android push/FID adapter shell with functional Keystore proof hook.
///
/// - Default DI remains [DisabledPushAdapter].
/// - Opt-in via `SCT_F4_CONDITIONED_ANDROID=true` on Android only.
/// - [permission] never requests OS / FCM notification permission. When
///   [localPilotConsent] is true it returns [PushPermission.granted] meaning
///   **local Keystore pilot consent only** — not OS notification rights.
/// - [receiveProof] requires [localPilotConsent] and [proofArgsFactory]; returns
///   a 64-hex nonce for E complete compatibility and publishes an immutable
///   [FidProofBundle] for challenge↔nonce↔signature↔installation↔session.
class ConditionedAndroidFidAdapter implements SimulatedPushAdapter {
  ConditionedAndroidFidAdapter({
    required this.enabledByFlag,
    required this.isAndroid,
    FidKeystoreBridge? bridge,
    this.fixtureEndpoint = 'cLocalFixtureFidToken1',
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

  FidProofBundle? _authorizedProof;

  /// Last authorized immutable proof binding, if any.
  FidProofBundle? get lastAuthorizedProof => _authorizedProof;

  /// Convenience getter over [lastAuthorizedProof]; not a mutable rebinding surface.
  String? get lastSignatureHex => _authorizedProof?.signatureHex;

  /// Convenience getter over [lastAuthorizedProof].
  String? get lastNonceHex => _authorizedProof?.nonce;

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
    final bundle = await receiveAuthorizedProof(challengeId, endpoint);
    return bundle.nonce;
  }

  /// Produces an immutable proof binding only when local pilot consent is set.
  Future<FidProofBundle> receiveAuthorizedProof(
    String challengeId,
    String endpoint,
  ) async {
    if (!available) throw StateError('Adaptador indisponível.');
    if (!localPilotConsent) {
      throw StateError(
        'I10: localPilotConsent required — receiveProof cannot mint proofs '
        'without authorized consent.',
      );
    }
    final validatedEndpoint = await this.endpoint();
    if (endpoint != validatedEndpoint) throw StateError('Adaptador indisponível.');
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
    final installationId = args['installationId'] as String?;
    final sessionId = args['sessionId'] as String?;
    if (installationId == null ||
        !RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
        ).hasMatch(installationId)) {
      throw StateError('I10: installationId required in proofArgsFactory.');
    }
    if (sessionId == null ||
        !RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
        ).hasMatch(sessionId)) {
      throw StateError('I10: sessionId required in proofArgsFactory.');
    }
    final nonce = (args['nonce'] as String?) ?? _nonce64();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(nonce)) {
      throw StateError('Prova inválida.');
    }
    args['challengeId'] = challengeId;
    args['nonce'] = nonce;
    args['installationId'] = installationId;
    args['sessionId'] = sessionId;
    final signature = await bridge.signProof(args);
    if (!RegExp(r'^[0-9a-f]{128}$').hasMatch(signature)) {
      throw StateError('Assinatura inválida.');
    }
    final bundle = FidProofBundle(
      challengeId: challengeId,
      nonce: nonce,
      signatureHex: signature,
      installationId: installationId,
      sessionId: sessionId,
      endpoint: endpoint,
    );
    // Replace the whole binding atomically — never mutate fields in place.
    _authorizedProof = bundle;
    // DeviceProofRepository.complete (E) still consumes nonce-only today.
    return bundle;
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
