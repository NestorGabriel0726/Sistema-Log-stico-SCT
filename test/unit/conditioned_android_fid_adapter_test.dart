import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/features/notifications/conditioned_android_fid_adapter.dart';
import 'package:transport_logistics/features/notifications/push_client_controller.dart';

class _FakeBridge extends FidKeystoreBridge {
  _FakeBridge() : super(channel: const MethodChannel('test.unused'));

  Map<String, Object?>? lastArgs;
  @override
  Future<String> signProof(Map<String, Object?> args) async {
    lastArgs = args;
    return 'ab' * 64;
  }
}

Map<String, Object?> _proofArgs(String challenge, String endpoint) => {
      'scopeId': '11111111-1111-4111-8111-111111111111',
      'sessionId': '22222222-2222-4222-8222-222222222222',
      'userId': '33333333-3333-4333-8333-333333333333',
      'environmentId': '44444444-4444-4444-8444-444444444444',
      'deviceId': '55555555-5555-4555-8555-555555555555',
      'generation': 1,
      'revision': 0,
      'project': 'sct-fixture',
      'app': 'com.projeto_nestor.transport_logistics',
      'installationId': '66666666-6666-4666-8666-666666666666',
      'keyHash': 'aa' * 32,
      'fidHash': 'bb' * 32,
    };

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

  test('I10: conditioned shell never requests OS permission; consent is local-only', () async {
    final denied = ConditionedAndroidFidAdapter(
      enabledByFlag: true,
      isAndroid: true,
      localPilotConsent: false,
    );
    expect(await denied.permission(request: true), PushPermission.denied);

    final consented = ConditionedAndroidFidAdapter(
      enabledByFlag: true,
      isAndroid: true,
      localPilotConsent: true,
    );
    expect(await consented.permission(request: false), PushPermission.granted);
    expect(await consented.permission(request: true), PushPermission.granted);
    expect(await consented.endpoint(), 'cLocalFixtureFidToken1');
  });

  test('I10: fixture FID format is enforced before endpoint or proof', () async {
    final bridge = _FakeBridge();
    for (final invalid in [
      'cLocalFixtureFidToken01', // 23 characters
      'cLocalFixtureFidToken', // 21 characters
      'aLocalFixtureFidToken1', // invalid first character
      'cLocalFixtureFidToken!', // invalid alphabet
    ]) {
      final adapter = ConditionedAndroidFidAdapter(
        enabledByFlag: true,
        isAndroid: true,
        bridge: bridge,
        fixtureEndpoint: invalid,
        localPilotConsent: true,
        proofArgsFactory: _proofArgs,
      );
      await expectLater(adapter.endpoint(), throwsA(isA<StateError>()));
      await expectLater(
        adapter.receiveAuthorizedProof(
          '11111111-1111-4111-8111-111111111111',
          invalid,
        ),
        throwsA(isA<StateError>()),
      );
      expect(adapter.lastAuthorizedProof, isNull);
      expect(bridge.lastArgs, isNull);
    }
  });

  test('I10: receiveProof refuses without localPilotConsent even with factory', () async {
    final bridge = _FakeBridge();
    final adapter = ConditionedAndroidFidAdapter(
      enabledByFlag: true,
      isAndroid: true,
      bridge: bridge,
      localPilotConsent: false,
      proofArgsFactory: _proofArgs,
    );
    expect(
      () => adapter.receiveProof(
        '11111111-1111-4111-8111-111111111111',
        'cLocalFixtureFidToken1',
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('localPilotConsent'),
        ),
      ),
    );
    expect(adapter.lastAuthorizedProof, isNull);
    expect(bridge.lastArgs, isNull);
  });

  test('I10: receiveProof requires proofArgsFactory; with consent+factory signs via bridge', () async {
    final bridge = _FakeBridge();
    final missing = ConditionedAndroidFidAdapter(
      enabledByFlag: true,
      isAndroid: true,
      bridge: bridge,
      localPilotConsent: true,
    );
    expect(
      () => missing.receiveProof(
        '11111111-1111-4111-8111-111111111111',
        'cLocalFixtureFidToken1',
      ),
      throwsA(isA<StateError>()),
    );

    final adapter = ConditionedAndroidFidAdapter(
      enabledByFlag: true,
      isAndroid: true,
      bridge: bridge,
      localPilotConsent: true,
      proofArgsFactory: _proofArgs,
    );
    final nonce = await adapter.receiveProof(
      '11111111-1111-4111-8111-111111111111',
      'cLocalFixtureFidToken1',
    );
    expect(nonce, matches(RegExp(r'^[0-9a-f]{64}$')));
    final bundle = adapter.lastAuthorizedProof!;
    expect(bundle.nonce, nonce);
    expect(bundle.signatureHex, 'ab' * 64);
    expect(bundle.challengeId, '11111111-1111-4111-8111-111111111111');
    expect(bundle.installationId, '66666666-6666-4666-8666-666666666666');
    expect(bundle.sessionId, '22222222-2222-4222-8222-222222222222');
    expect(bundle.endpoint, 'cLocalFixtureFidToken1');
    expect(adapter.lastSignatureHex, bundle.signatureHex);
    expect(bridge.lastArgs?['challengeId'], bundle.challengeId);
    expect(bridge.lastArgs?['nonce'], nonce);
    expect(bridge.lastArgs?['installationId'], bundle.installationId);
    expect(bridge.lastArgs?['sessionId'], bundle.sessionId);
  });

  test('I10: proof binding is immutable and not rebindable via lastSignatureHex', () async {
    final bridge = _FakeBridge();
    final adapter = ConditionedAndroidFidAdapter(
      enabledByFlag: true,
      isAndroid: true,
      bridge: bridge,
      localPilotConsent: true,
      proofArgsFactory: _proofArgs,
    );
    final first = await adapter.receiveAuthorizedProof(
      '11111111-1111-4111-8111-111111111111',
      'cLocalFixtureFidToken1',
    );
    expect(identical(adapter.lastAuthorizedProof, first), isTrue);
    expect(adapter.lastSignatureHex, first.signatureHex);

    final second = await adapter.receiveAuthorizedProof(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      'cLocalFixtureFidToken1',
    );
    expect(identical(adapter.lastAuthorizedProof, second), isTrue);
    expect(identical(first, second), isFalse);
    expect(first.challengeId, '11111111-1111-4111-8111-111111111111');
    expect(second.challengeId, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
    expect(second.nonce, isNot(first.nonce));
    // Prior bundle remains self-consistent; signature is not a free-floating mutable field.
    expect(first.signatureHex, 'ab' * 64);
    expect(first.toBindingMap()['challengeId'], first.challengeId);
    expect(first.toBindingMap()['signatureHex'], first.signatureHex);
  });

  test('I10: compile-time default flag is off; resolve has no proof factory', () {
    expect(kSctF4ConditionedAndroid, isFalse);
    final resolved = resolveSimulatedPushAdapter(
      web: false,
      target: TargetPlatform.android,
      conditionedFlag: true,
    ) as ConditionedAndroidFidAdapter;
    expect(resolved.proofArgsFactory, isNull);
    expect(resolved.localPilotConsent, isFalse);
  });
}
