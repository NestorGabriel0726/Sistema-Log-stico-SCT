import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/domain/repositories/device_proof_repository.dart';
import 'package:transport_logistics/domain/repositories/notification_devices_repository.dart';
import 'package:transport_logistics/features/notifications/push_client_controller.dart';
import '../support/simulated_push_adapter.dart';

const challenge = 'e3670000-0000-4000-8000-000000000001';
class PushHarness {
  PushHarness({Future<String> Function(String, String)? proof}) {
    adapter = TestPushAdapter(proof: proof ?? (_, __) async => List.filled(64, 'a').join());
    repo = DeviceProofRepository(environmentId: 'env', checkScope: check,
      rpc: (name, p) async {
        calls.add(name);
        if (offline) throw StateError('offline');
        if (name != 'notification_device_context_status') {
          expect(p['p_congregation_id'], 'env');
          expect(p['p_generation'], generation);
          expect(p['p_revision'], revision);
        }
        switch (name) {
          case 'notification_device_context_status':
            return {'generation': generation, 'revision': revision, 'secure': secure,
              'closed': false, 'congregation_id': environment};
          case 'select_secure_notification_device_context':
            secure = true; environment = 'env'; generation++; revision = 0;
            return {'device_id': 'device', 'generation': generation, 'revision': revision, 'active': false};
          case 'set_notification_device_consent':
            expect(p['p_granted'], true); return ++revision;
          case 'begin_notification_device_proof':
            expect(p['p_token'], adapter.token); return challenge;
          case 'complete_notification_device_proof':
            expect(p['p_challenge_id'], challenge);
            expect((p['p_nonce'] as String).length, 64); return ++revision;
          case 'clear_secure_notification_device_context':
            generation++; revision = 0; environment = null; return true;
        }
        throw StateError('unexpected');
      });
    controller = PushClientController(repository: repo, adapter: adapter, checkScope: check,
      reconcile: () { wakes++; }, retireOffline: () async { retirements++; });
  }
  late final TestPushAdapter adapter;
  late final DeviceProofRepository repo;
  late final PushClientController controller;
  bool active = true, offline = false, secure = false;
  String? environment;
  int generation = 0, revision = 0, wakes = 0, retirements = 0;
  final calls = <String>[];
  void check() { if (!active) throw StateError('retired'); }
  Future<void> close() async { controller.dispose(); repo.retire(); await adapter.close(); }
}
Future<void> flush() async { for (var i=0;i<12;i++) { await Future<void>.delayed(Duration.zero); } }

void main() {
  test('R3.6-E all platforms default disabled, no native fallback', () async {
    for (final target in TargetPlatform.values) {
      final adapter = DisabledPushAdapter(pushPlatform(web: false,target: target));
      expect(adapter.available,false);
      expect(await adapter.permission(request:true),PushPermission.unavailable);
    }
    expect(pushPlatform(web:true,target:TargetPlatform.android),NotificationDevicePlatform.web);
    expect(pushPlatform(web:false,target:TargetPlatform.windows),NotificationDevicePlatform.windows);
    expect(pushPlatform(web:false,target:TargetPlatform.macOS),NotificationDevicePlatform.macos);
    expect(pushPlatform(web:false,target:TargetPlatform.linux),isNull);
  });
  test('R3.6-E explicit denial requests permission but never contacts server', () async {
    final h=PushHarness(); addTearDown(h.close);
    h.adapter.decision=PushPermission.denied;
    await h.controller.lifecycle(foreground:true);
    expect(h.adapter.requests,0); expect(h.calls,isEmpty);
    await h.controller.enable();
    expect(h.controller.state,PushClientState.denied);
    expect(h.adapter.requests,1); expect(h.calls,isEmpty);
  });
  test('R3.6-E consent and exact proof, rotation without new permission prompt', () async {
    final h=PushHarness(); addTearDown(h.close);
    await h.controller.enable();
    expect(h.controller.state,PushClientState.simulated);
    expect(h.revision,2);
    expect(h.calls,['notification_device_context_status','select_secure_notification_device_context',
      'set_notification_device_consent','begin_notification_device_proof','complete_notification_device_proof']);
    h.adapter.token='r36e-synthetic-endpoint-two';
    await h.controller.rotate();
    expect(h.revision,3); expect(h.adapter.requests,1); expect(h.adapter.checks,1);
    await h.controller.disable();
    expect(h.controller.state,PushClientState.disabled);
    expect(h.environment,isNull);
  });
  test('R3.6-E background rotation and wakeup defer until resume', () async {
    final h=PushHarness(); addTearDown(h.close);
    await h.controller.enable();
    await h.controller.lifecycle(foreground:false);
    h.adapter.rotationSignals.add(null); h.adapter.wakeSignals.add(null);
    await flush();
    expect(h.adapter.proofs,1); expect(h.wakes,0);
    await h.controller.lifecycle(foreground:true);
    expect(h.adapter.proofs,2); expect(h.wakes,1);
    h.adapter.wakeSignals.add(null); h.adapter.wakeSignals.add(null);
    expect(h.wakes,1);
  });
  test('R3.6-E permission revoked on resume clears server context', () async {
    final h=PushHarness(); addTearDown(h.close);
    await h.controller.enable();
    await h.controller.lifecycle(foreground:false);
    h.adapter.decision=PushPermission.denied;
    await h.controller.lifecycle(foreground:true);
    expect(h.controller.enabled,false); expect(h.environment,isNull);
    expect(h.controller.state,PushClientState.disabled);
  });
  test('R3.6-E stale challenge after environment/account lease change never completes', () async {
    final pending=Completer<String>();
    final h=PushHarness(proof:(_,__)=>pending.future); addTearDown(h.close);
    final op=h.controller.enable(); await flush();
    expect(h.adapter.proofs,1);
    h.active=false;
    pending.complete(List.filled(64,'a').join());
    await op;
    expect(h.calls, isNot(contains('complete_notification_device_proof')));
    expect(h.controller.enabled,false);
    expect(h.controller.state,PushClientState.unavailable);
    expect(h.retirements,0);
  });
  test('R3.6-E explicit opt-out fences in-flight proof', () async {
    final pending=Completer<String>();
    final h=PushHarness(proof:(_,__)=>pending.future); addTearDown(h.close);
    final op=h.controller.enable(); await flush();
    expect(h.adapter.proofs,1);
    final disable=h.controller.disable();
    // Opt-out must not wait for the unresponsive simulated endpoint.
    await disable.timeout(const Duration(seconds: 1));
    pending.complete(List.filled(64,'a').join());
    await op;
    expect(h.calls,isNot(contains('complete_notification_device_proof')));
    expect(h.environment,isNull); expect(h.controller.enabled,false);
  });
  test('R3.6-E failed offline revoke retires exact session and blocks reenrollment', () async {
    final h=PushHarness(); addTearDown(h.close);
    await h.controller.enable(); h.offline=true;
    await h.controller.disable();
    expect(h.retirements,1);
    expect(h.controller.state,PushClientState.revocationPending);
    expect(h.controller.canEnable,false);
    h.offline=false;
    await h.controller.enable();
    expect(h.adapter.requests,1);
  });
  test('R3.6-E server revision mismatch fails closed without proof replay', () async {
    final h=PushHarness(); addTearDown(h.close);
    await h.controller.enable(); h.revision++;
    await h.controller.rotate();
    expect(h.adapter.proofs,1); expect(h.controller.enabled,false);
    expect(h.calls,isNot(contains('clear_secure_notification_device_context')));
    expect(h.retirements,0);
  });
  test('R3.6-E obsolete generation cannot revoke a newer tab', () async {
    final h=PushHarness(); addTearDown(h.close);
    await h.controller.enable(); h.generation++;
    await h.controller.disable();
    expect(h.controller.state,PushClientState.unavailable);
    expect(h.calls,isNot(contains('clear_secure_notification_device_context')));
    expect(h.retirements,0);
  });
}
