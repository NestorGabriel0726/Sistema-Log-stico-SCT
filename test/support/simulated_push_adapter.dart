import 'dart:async';

import 'package:transport_logistics/domain/repositories/notification_devices_repository.dart';
import 'package:transport_logistics/features/notifications/push_client_controller.dart';

/// Test-only simulated endpoint; never imported from lib/.
class TestPushAdapter implements SimulatedPushAdapter {
  TestPushAdapter({required this.proof, this.platform = NotificationDevicePlatform.android});
  final Future<String> Function(String, String) proof;
  @override
  final NotificationDevicePlatform? platform;
  @override
  bool available = true;
  PushPermission decision = PushPermission.granted;
  String token = 'r36e-synthetic-endpoint-one';
  int requests = 0, checks = 0, endpoints = 0, proofs = 0;
  final rotationSignals = StreamController<void>.broadcast(sync: true);
  final wakeSignals = StreamController<void>.broadcast(sync: true);
  @override
  Future<PushPermission> permission({required bool request}) async {
    if (request) { requests++; } else { checks++; }
    return decision;
  }
  @override
  Future<String> endpoint() async { endpoints++; return token; }
  @override
  Future<String> receiveProof(String challengeId, String endpoint) {
    proofs++;
    return proof(challengeId, endpoint);
  }
  @override
  Stream<void> get rotations => rotationSignals.stream;
  @override
  Stream<void> get wakeups => wakeSignals.stream;
  Future<void> close() async { await rotationSignals.close(); await wakeSignals.close(); }
}
