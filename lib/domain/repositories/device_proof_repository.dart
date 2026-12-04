import 'notification_devices_repository.dart';

/// An explicit, scoped proof lifecycle; no native SDK or network transport.
/// The challenge ID is not proof. Nonce must arrive via the endpoint adapter.
class DeviceProofRepository {
  DeviceProofRepository({required this.environmentId,
    required void Function() checkScope,
    required Future<Object?> Function(String, Map<String,dynamic>) rpc,
  }) : _checkScope = checkScope, _rpc = rpc;
  final String environmentId;
  final void Function() _checkScope;
  final Future<Object?> Function(String, Map<String,dynamic>) _rpc;
  bool _retired = false;
  bool _busy = false;

  void retire() { _retired = true; }
  void _check() {
    if (_retired) throw StateError('Contexto encerrado.');
    _checkScope();
  }
  Future<T> _run<T>(Future<T> Function() fn) async {
    _check();
    if (_busy) throw StateError('Operação em andamento.');
    _busy = true;
    try {
      final value = await fn();
      _check();
      return value;
    } finally { _busy = false; }
  }
  Map<String,dynamic> _params(int generation, int revision) => {
    'p_congregation_id': environmentId, 'p_generation': generation,
    'p_revision': revision,
  };
  Future<Map<String,dynamic>> status() => _run(() async {
    final value = await _rpc('notification_device_context_status', {});
    if (value is! Map) throw StateError('Contexto indisponível.');
    return Map<String,dynamic>.from(value);
  });
  Future<NotificationDeviceContext> select({required int generation, required int revision}) =>
    _run(() async => NotificationDeviceContext.fromResponse(await _rpc(
      'select_secure_notification_device_context', _params(generation, revision))));
  Future<bool> clear({required int generation, required int revision}) => _run(() async {
    final result = await _rpc('clear_secure_notification_device_context', _params(generation, revision));
    if (result is! bool) throw StateError('Revogação inválida.');
    return result;
  });
  Future<int> consent(NotificationDeviceContext context, bool granted) => _run(() async {
    final result = await _rpc('set_notification_device_consent', {
      ..._params(context.generation, context.revision), 'p_granted': granted,
    });
    if (result is! int || result != context.revision + 1) throw StateError('Revisão inválida.');
    return result;
  });
  Future<String> begin({required int generation, required int revision,
    required NotificationDevicePlatform platform, required String token}) => _run(() async {
    final value = await _rpc('begin_notification_device_proof', {
      ..._params(generation, revision), 'p_platform': platform.name.toUpperCase(), 'p_token': token,
    });
    if (value is! String) throw StateError('Desafio inválido.');
    return value;
  });
  Future<int> complete({required int generation, required int revision,
    required String challengeId, required String nonce}) => _run(() async {
    final value = await _rpc('complete_notification_device_proof', {
      ..._params(generation, revision), 'p_challenge_id': challengeId, 'p_nonce': nonce,
    });
    if (value is! int || value != revision + 1) throw StateError('Revisão inválida.');
    return value;
  });
}
