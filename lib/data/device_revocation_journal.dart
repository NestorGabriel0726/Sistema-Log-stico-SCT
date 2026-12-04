import 'package:shared_preferences/shared_preferences.dart';

/// Only opaque session UUIDs, never JWTs, device tokens or revocation secrets.
/// A retired session cannot register again on this installation, even if
/// authentication restoration races with an offline logout.
class DeviceRevocationJournal {
  DeviceRevocationJournal({required Future<bool> Function(String) read,
    required Future<void> Function(String) write})
    : _read = read, _write = write;

  static final instance = DeviceRevocationJournal(
    read: (key) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      return prefs.getBool(key) ?? false;
    },
    write: (key) async {
      if (!await (await SharedPreferences.getInstance()).setBool(key, true)) {
        throw StateError('Não foi possível registrar revogação local.');
      }
    },
  );
  final Future<bool> Function(String) _read;
  final Future<void> Function(String) _write;
  final Set<String> _retired = {};

  static String? keyForStamp(Object? stamp) {
    if (stamp is! (String, String)) return null;
    final id = stamp.$2;
    if (!RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$').hasMatch(id)) return null;
    return 'sct_device_retired_${id.toLowerCase()}';
  }

  Future<void> retire(Object? stamp) async {
    final key = keyForStamp(stamp);
    if (key == null) return;
    _retired.add(key);
    try { await _write(key).timeout(const Duration(seconds: 1)); } catch (_) {
      // In-memory retirement remains authoritative until process exit.
    }
  }

  Future<bool> isRetired(Object? stamp, {bool failClosed = true}) async {
    final key = keyForStamp(stamp);
    if (key == null) return failClosed;
    if (_retired.contains(key)) return true;
    try {
      final stored = await _read(key).timeout(const Duration(seconds: 1));
      return stored || _retired.contains(key);
    } catch (_) {
      // Missing/unavailable local storage is not a permission to activate.
      return failClosed;
    }
  }
}
