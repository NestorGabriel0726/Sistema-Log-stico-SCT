import 'dart:async';

/// Keyset scan in server timestamp/UUID order. Only a requested count or an
/// empty page ends the read; short pages can reflect a lower API row cap.
/// No partial data escapes on error. Independent requests are not MVCC.
Future<List<Map<String, dynamic>>> readOperationalChronologicalPages({
  required bool ascending,
  required void Function() checkScope,
  required bool Function(Map<String, dynamic>) accepts,
  required Future<List<Map<String, dynamic>>> Function(
      String? timestamp, String? id, int limit) readPage,
  int? maxRows,
}) async {
  if (maxRows != null && maxRows < 0) {
    throw ArgumentError.value(maxRows, 'maxRows');
  }
  const pageSize = 200;
  const budget = Duration(seconds: 20);
  final clock = Stopwatch()..start();
  final uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
  final rows = <Map<String, dynamic>>[];
  final seen = <String>{};
  String? timestamp;
  String? cursor;
  DateTime? previous;
  while (true) {
    checkScope();
    if (maxRows != null && rows.length == maxRows) return rows;
    final remaining = budget - clock.elapsed;
    if (remaining <= Duration.zero) {
      throw TimeoutException('Tempo de leitura operacional excedido.');
    }
    final limit = maxRows != null && maxRows - rows.length < pageSize
        ? maxRows - rows.length : pageSize;
    final page = await readPage(timestamp, cursor, limit).timeout(remaining);
    checkScope();
    if (page.length > limit) {
      throw const FormatException('Página cronológica inválida.');
    }
    if (page.isEmpty) return rows;
    for (final row in page) {
      final id = row['id'];
      final raw = row['created_at'];
      final at = raw is String ? DateTime.tryParse(raw) : null;
      if (id is! String || !uuid.hasMatch(id) || raw is! String ||
          at == null || !seen.add(id) || !accepts(row)) {
        throw const FormatException('Registro cronológico fora do contexto.');
      }
      if (previous != null) {
        final order = at.compareTo(previous);
        final tie = id.compareTo(cursor!);
        if (ascending ? (order < 0 || (order == 0 && tie <= 0))
            : (order > 0 || (order == 0 && tie >= 0))) {
          throw const FormatException('Cursor cronológico inválido.');
        }
      }
      rows.add(row);
      timestamp = raw;
      cursor = id;
      previous = at;
    }
  }
}
