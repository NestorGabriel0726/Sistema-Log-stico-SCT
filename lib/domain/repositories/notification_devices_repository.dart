/// No platform messaging SDK or token collection in R3.5.
enum NotificationDevicePlatform { android, ios, web, windows, macos }

class NotificationDeviceContext {
  const NotificationDeviceContext({
    required this.deviceId, required this.generation, required this.revision,
    required this.active,
  });
  final String deviceId;
  final int generation, revision;
  final bool active;

  factory NotificationDeviceContext.fromResponse(Object? response) {
    if (response is! Map || response['device_id'] is! String ||
        response['generation'] is! int || response['revision'] is! int ||
        response['active'] is! bool) {
      throw StateError('Registro de dispositivo indisponível.');
    }
    return NotificationDeviceContext(
      deviceId: response['device_id'] as String,
      generation: response['generation'] as int,
      revision: response['revision'] as int,
      active: response['active'] as bool,
    );
  }
}

/// Explicit operations only. A future native token adapter can call these
/// methods; no token is stored on disk, logged, or exposed in the result.
class NotificationDevicesRepository {
  NotificationDevicesRepository({
    required this.environmentId,
    required void Function() checkScope,
    required Future<Object?> Function(String, Map<String, dynamic>) rpc,
  }) : _checkScope = checkScope, _rpc = rpc;

  final String environmentId;
  final void Function() _checkScope;
  final Future<Object?> Function(String, Map<String, dynamic>) _rpc;
  bool _disposed = false;
  NotificationDeviceContext? _context;
  bool _busy = false;

  void _check() {
    if (_disposed) throw StateError('Contexto de dispositivo encerrado.');
    _checkScope();
  }

  Future<T> _operation<T>(Future<T> Function() operation) async {
    _check();
    if (_busy) throw StateError('Operação de dispositivo em andamento.');
    _busy = true;
    try {
      final result = await operation();
      _check();
      return result;
    } finally {
      _busy = false;
    }
  }

  Future<NotificationDeviceContext> open() => _operation(() async {
    final value = NotificationDeviceContext.fromResponse(await _rpc(
      'open_notification_device_context', {'p_congregation_id': environmentId},
    ));
    _check();
    _context = value;
    return value;
  });

  Future<NotificationDeviceContext> register({
    required NotificationDeviceContext context,
    required NotificationDevicePlatform platform,
    required String token,
  }) => _operation(() async {
    if (!identical(_context, context)) throw StateError('Contexto de dispositivo obsoleto.');
    if (token.length < 16 || token.length > 4096 ||
        RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(token)) {
      throw ArgumentError('Token de dispositivo inválido.');
    }
    final revision = await _rpc('register_notification_device', {
      'p_congregation_id': environmentId, 'p_generation': context.generation,
      'p_revision': context.revision, 'p_platform': platform.name.toUpperCase(),
      'p_token': token,
    });
    _check();
    if (revision is! int || revision != context.revision + 1) {
      throw StateError('Revisão de dispositivo inválida.');
    }
    return _context = NotificationDeviceContext(deviceId: context.deviceId,
      generation: context.generation, revision: revision, active: true);
  });

  Future<bool> unregister(NotificationDeviceContext context) => _operation(() async {
    if (!identical(_context, context)) throw StateError('Contexto de dispositivo obsoleto.');
    final result = await _rpc('unregister_notification_device', {
      'p_congregation_id': environmentId, 'p_generation': context.generation,
      'p_revision': context.revision,
    });
    _check();
    _context = null;
    if (result is! bool) throw StateError('Resposta de dispositivo inválida.');
    return result;
  });

  void dispose() {
    _disposed = true;
    _context = null;
  }
}
