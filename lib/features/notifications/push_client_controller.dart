import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../domain/repositories/device_proof_repository.dart';
import '../../domain/repositories/notification_devices_repository.dart';
import 'web_simulated_wakeup_stub.dart' if (dart.library.js_interop) 'web_simulated_wakeup_web.dart';

enum PushPermission { unavailable, denied, granted }
enum PushClientState { disabled, denied, registering, simulated, unavailable, revocationPending }

/// No native provider or OS notification display in E. A proof must arrive
/// from an injected simulated endpoint; the client cannot invent its nonce.
abstract interface class SimulatedPushAdapter {
  NotificationDevicePlatform? get platform;
  bool get available;
  Future<PushPermission> permission({required bool request});
  Future<String> endpoint();
  Future<String> receiveProof(String challengeId, String endpoint);
  Stream<void> get rotations;
  Stream<void> get wakeups;
}

class DisabledPushAdapter implements SimulatedPushAdapter {
  const DisabledPushAdapter(this.platform);
  @override
  final NotificationDevicePlatform? platform;
  @override
  bool get available => false;
  @override
  Future<PushPermission> permission({required bool request}) async => PushPermission.unavailable;
  @override
  Future<String> endpoint() async => throw StateError('Adaptador indisponível.');
  @override
  Future<String> receiveProof(String challengeId, String endpoint) async =>
      throw StateError('Adaptador indisponível.');
  @override
  Stream<void> get rotations => const Stream<void>.empty();
  @override
  Stream<void> get wakeups => const Stream<void>.empty();
}

NotificationDevicePlatform? pushPlatform({required bool web, required TargetPlatform target}) {
  if (web) return NotificationDevicePlatform.web;
  return switch (target) {
    TargetPlatform.android => NotificationDevicePlatform.android,
    TargetPlatform.iOS => NotificationDevicePlatform.ios,
    TargetPlatform.windows => NotificationDevicePlatform.windows,
    TargetPlatform.macOS => NotificationDevicePlatform.macos,
    _ => null,
  };
}

/// One controller per immutable operational lease. No endpoint/nonce is
/// persisted or shown. Every await is followed by a scope and local epoch fence.
class PushClientController extends ChangeNotifier {
  /// Test-only construction probe. Beta must keep this at zero when reading
  /// [pushClientControllerProvider] under [BetaInAppOnly.pushSuspended].
  @visibleForTesting
  static int debugConstructionCount = 0;

  PushClientController({
    required this.repository, required this.adapter,
    required void Function() checkScope,
    required Future<void> Function() retireOffline,
    required void Function() reconcile,
    bool foreground = true,
  }) : _checkScope = checkScope, _retireOffline = retireOffline,
       _reconcile = reconcile, _foreground = foreground {
    debugConstructionCount++;
  }

  final DeviceProofRepository repository;
  final SimulatedPushAdapter adapter;
  final void Function() _checkScope, _reconcile;
  final Future<void> Function() _retireOffline;
  PushClientState _state = PushClientState.disabled;
  PushClientState get state => isCurrent ? _state : PushClientState.unavailable;
  bool get canEnable => isCurrent && adapter.available && adapter.platform != null &&
      _foreground && !_busy && !_retiredLocally && !_enabled;
  bool get busy => _busy;
  bool get enabled => isCurrent && _enabled;
  bool get isCurrent {
    if (_disposed) return false;
    try { _checkScope(); return true; } catch (_) { return false; }
  }

  bool _disposed = false, _busy = false, _enabled = false, _retiredLocally = false;
  bool _foreground, _pendingRotation = false, _pendingWake = false;
  int _epoch = 0;
  Future<void>? _operation;
  Completer<void>? _cancelAdapter;
  StreamSubscription<void>? _rotations, _wakeups;
  NotificationDeviceContext? _context;
  final Stopwatch _wakeClock = Stopwatch()..start();
  int? _lastWake;

  void _check(int epoch) {
    if (!isCurrent || epoch != _epoch || _retiredLocally) {
      throw StateError('Contexto de notificações encerrado.');
    }
  }
  void _publish(PushClientState state) {
    if (!isCurrent) return;
    _state = state;
    notifyListeners();
  }
  void _notify() { if (isCurrent) notifyListeners(); }
  void _stopSignals() {
    unawaited(_rotations?.cancel());
    unawaited(_wakeups?.cancel());
    _rotations = null;
    _wakeups = null;
    _pendingRotation = false;
    _pendingWake = false;
  }
  NotificationDeviceContext _revision(NotificationDeviceContext context, int revision) =>
      NotificationDeviceContext(deviceId: context.deviceId, generation: context.generation,
        revision: revision, active: false);

  /// The only opt-in entry point; never called on launch/resume.
  Future<void> enable() {
    if (!canEnable) return Future<void>.value();
    return _run((epoch) async {
      final permission = await _adapterCall(adapter.permission(request: true), const Duration(minutes: 1));
      _check(epoch);
      if (permission != PushPermission.granted) {
        _publish(permission == PushPermission.denied ? PushClientState.denied : PushClientState.unavailable);
        return;
      }
      _publish(PushClientState.registering);
      final status = await repository.status();
      _check(epoch);
      if (status['closed'] != false || status['generation'] is! int || status['revision'] is! int) {
        throw StateError('Contexto inválido.');
      }
      var context = await repository.select(generation: status['generation'] as int, revision: status['revision'] as int);
      _check(epoch);
      _context = context;
      context = _revision(context, await repository.consent(context, true));
      _check(epoch);
      _context = context;
      await _prove(context, epoch);
      _check(epoch);
      _enabled = true;
      _listen(epoch);
      _publish(PushClientState.simulated);
    });
  }

  Future<T> _adapterCall<T>(Future<T> future, Duration timeout) {
    final cancellation = _cancelAdapter;
    if (cancellation == null) return future.timeout(timeout);
    return Future.any<T>([future, cancellation.future.then<T>((_) => throw StateError('Operação cancelada.'))]).timeout(timeout);
  }

  Future<void> _prove(NotificationDeviceContext context, int epoch) async {
    final endpoint = await _adapterCall(adapter.endpoint(), const Duration(seconds: 15));
    _check(epoch);
    if (endpoint.length < 16 || endpoint.length > 4096 || RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(endpoint)) {
      throw StateError('Endpoint inválido.');
    }
    final challenge = await repository.begin(generation: context.generation, revision: context.revision,
      platform: adapter.platform!, token: endpoint);
    _check(epoch);
    if (!RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$').hasMatch(challenge)) {
      throw StateError('Desafio inválido.');
    }
    final nonce = await _adapterCall(adapter.receiveProof(challenge, endpoint), const Duration(minutes: 5));
    _check(epoch);
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(nonce)) throw StateError('Prova inválida.');
    final revision = await repository.complete(generation: context.generation,
      revision: context.revision, challengeId: challenge, nonce: nonce);
    _check(epoch);
    _context = _revision(context, revision);
  }

  void _listen(int epoch) {
    _stopSignals();
    _rotations = adapter.rotations.listen((_) {
      if (!isCurrent || epoch != _epoch || !_enabled) return;
      if (!_foreground || _busy) { _pendingRotation = true; return; }
      unawaited(rotate());
    }, onError: (Object _, StackTrace __) { if (isCurrent && epoch == _epoch) unawaited(disable()); });
    _wakeups = adapter.wakeups.listen((_) {
      if (!isCurrent || epoch != _epoch || !_enabled) return;
      if (!_foreground || _busy) { _pendingWake = true; return; }
      _wake();
    }, onError: (Object _, StackTrace __) { if (isCurrent && epoch == _epoch) unawaited(disable()); });
  }

  void _wake({bool force = false}) {
    if (!isCurrent || !_foreground) return;
    final now = _wakeClock.elapsedMilliseconds;
    if (!force && _lastWake != null && now - _lastWake! < 1000) return;
    _lastWake = now;
    try { _reconcile(); } catch (_) { /* no local fallback */ }
  }

  void _retireObsoleteContext() {
    _context = null;
    _enabled = false;
    _retiredLocally = true;
    _stopSignals();
    _publish(PushClientState.unavailable);
  }

  Future<void> rotate() {
    if (!enabled || !_foreground || _busy) return Future<void>.value();
    return _run((epoch) async {
      final permission = await _adapterCall(adapter.permission(request: false), const Duration(seconds: 15));
      _check(epoch);
      if (permission != PushPermission.granted) throw StateError('Permissão revogada.');
      final context = _context!;
      final status = await repository.status();
      _check(epoch);
      if (status['secure'] != true || status['closed'] != false ||
          status['congregation_id'] != repository.environmentId ||
          status['generation'] != context.generation || status['revision'] != context.revision) {
        // Another tab may already own the newer revision. A stale refresh
        // must not automatically revoke that proof.
        _retireObsoleteContext();
        return;
      }
      _publish(PushClientState.registering);
      // Existing consent remains bound to this exact revision. The old
      // proof is replaced only after the new proof completes on the server.
      await _prove(context, epoch);
      _check(epoch);
      _publish(PushClientState.simulated);
    });
  }

  Future<void> _run(Future<void> Function(int) action) {
    final epoch = _epoch;
    _busy = true;
    _cancelAdapter = Completer<void>();
    final operation = _execute(epoch, action);
    _operation = operation;
    _notify();
    return operation;
  }
  Future<void> _execute(int epoch, Future<void> Function(int) action) async {
    try {
      _check(epoch);
      await action(epoch);
      _check(epoch);
    } catch (_) {
      if (isCurrent && epoch == _epoch && !_retiredLocally) {
        _enabled = false;
        _stopSignals();
        // A failed operation may have committed consent before a lost reply.
        // Clear the captured generation, or retire the exact session offline.
        await _revoke(epoch);
      }
    } finally {
      if (epoch == _epoch && !_disposed) {
        _busy = false;
        _operation = null;
        _cancelAdapter = null;
        _notify();
        if (_foreground && _enabled && _pendingRotation) {
          _pendingRotation = false;
          unawaited(rotate());
        } else if (_foreground && _enabled && _pendingWake) {
          _pendingWake = false;
          _wake();
        }
      }
    }
  }

  /// Immediate local opt-out, followed by serialized server revocation.
  /// An in-flight result can no longer publish or start another RPC.
  Future<void> disable() async {
    if (!isCurrent || _retiredLocally || (_busy && !_enabled && _state == PushClientState.revocationPending)) return;
    final epoch = ++_epoch;
    final cancellation = _cancelAdapter;
    if (cancellation != null && !cancellation.isCompleted) cancellation.complete();
    _enabled = false;
    _stopSignals();
    _busy = true;
    _publish(PushClientState.revocationPending);
    final pending = _operation;
    try {
      if (pending != null) await pending.timeout(const Duration(seconds: 5));
    } catch (_) {
      // A lost RPC response can still commit. Retire the exact session
      // locally and reconcile remotely rather than issue a competing RPC.
      if (isCurrent && epoch == _epoch) {
        await _recordOfflineRetirement(epoch);
        _busy = false;
        _operation = null;
        _cancelAdapter = null;
        _notify();
      }
      return;
    }
    if (!isCurrent || epoch != _epoch) return;
    await _revoke(epoch);
    if (isCurrent && epoch == _epoch) {
      _busy = false;
      _operation = null;
      _cancelAdapter = null;
      _notify();
    }
  }

  Future<void> _recordOfflineRetirement(int epoch) async {
    if (!isCurrent || epoch != _epoch) return;
    _retiredLocally = true;
    try { await _retireOffline(); } catch (_) { /* local retirement remains closed */ }
    if (isCurrent && epoch == _epoch) _publish(PushClientState.revocationPending);
  }

  Future<void> _revoke(int epoch) async {
    try {
      _check(epoch);
      final status = await repository.status();
      _check(epoch);
      if (status['closed'] is! bool || status['secure'] is! bool ||
          status['generation'] is! int || status['revision'] is! int) {
        throw StateError('Revogação inválida.');
      }
      if (status['closed'] == false && status['secure'] == true &&
          status['congregation_id'] == repository.environmentId) {
        final generation = status['generation'];
        final revision = status['revision'];
        if (generation is! int || revision is! int) throw StateError('Revogação inválida.');
        if (_context != null && generation != _context!.generation) {
          // A newer generation may belong to another tab. Never revoke it
          // or retire the whole session on behalf of this stale controller.
          _retireObsoleteContext();
          return;
        }
        final cleared = await repository.clear(generation: generation, revision: revision);
        _check(epoch);
        if (!cleared) {
          // The atomic departure fence lost to a new generation/closure.
          // Do not close the newer session context as a fallback.
          _retireObsoleteContext();
          return;
        }
      }
      _context = null;
      _publish(PushClientState.disabled);
    } catch (_) {
      if (!isCurrent || epoch != _epoch) return;
      await _recordOfflineRetirement(epoch);
    }
  }

  /// Background hints contain no data and never perform registration or
  /// navigation. Resume rechecks permission, then requests R3.3 reconciliation.
  Future<void> lifecycle({required bool foreground}) async {
    if (!isCurrent) return;
    _foreground = foreground;
    _notify();
    if (!foreground) return;
    if (!enabled) { _wake(force: true); return; }
    if (_busy) { _pendingWake = true; return; }
    final epoch = _epoch;
    try {
      final permission = await adapter.permission(request: false);
      _check(epoch);
      if (permission != PushPermission.granted) { await disable(); return; }
      _pendingWake = false;
      _wake(force: true);
      if (_pendingRotation) { _pendingRotation = false; await rotate(); }
    } catch (_) {
      if (isCurrent && epoch == _epoch) await disable();
    }
  }

  /// Explicit loopback-only service-worker wake-up. Production adapter is
  /// unavailable, so no normal build can reach this path.
  Future<void> simulateWebWakeup() async {
    if (!enabled || !_foreground || adapter.platform != NotificationDevicePlatform.web) return;
    final epoch = _epoch;
    try {
      final received = await requestSimulatedWebWakeup();
      _check(epoch);
      if (!received || !_enabled) return;
      if (!_foreground || _busy) { _pendingWake = true; return; }
      _wake();
    } catch (_) { /* no payload, navigation or fallback */ }
  }

  @override
  void dispose() {
    final cancellation = _cancelAdapter;
    if (cancellation != null && !cancellation.isCompleted) cancellation.complete();
    _disposed = true;
    _epoch++;
    _enabled = false;
    _stopSignals();
    super.dispose();
  }
}
