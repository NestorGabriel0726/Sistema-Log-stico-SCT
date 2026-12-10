import 'dart:async';

/// Collect a scoped relation in immutable UUID order. An empty page, not a
/// short page, terminates the scan. Never expose a partially collected list.
/// CDC reconciliation remains necessary: this is not an MVCC snapshot.
Future<List<Map<String, dynamic>>> readOperationalIdPages({
  required void Function() checkScope,
  required bool Function(Map<String, dynamic>) accepts,
  required Future<List<Map<String, dynamic>>> Function(String? cursor, int limit) readPage,
}) async {
  const pageSize = 200;
  const budget = Duration(seconds: 20);
  final clock = Stopwatch()..start();
  final uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
  final result = <Map<String, dynamic>>[];
  String? cursor;
  while (true) {
    checkScope();
    final remaining = budget - clock.elapsed;
    if (remaining <= Duration.zero) {
      throw TimeoutException('Tempo de leitura operacional excedido.');
    }
    final page = await readPage(cursor, pageSize).timeout(remaining);
    checkScope();
    if (page.length > pageSize) {
      throw const FormatException('Página operacional inválida.');
    }
    if (page.isEmpty) return result;
    for (final row in page) {
      final id = row['id'];
      if (id is! String || !uuid.hasMatch(id) ||
          (cursor != null && id.compareTo(cursor) <= 0) ||
          !accepts(row)) {
        throw const FormatException('Página operacional fora do contexto ou cursor inválido.');
      }
      result.add(row);
      cursor = id;
    }
  }
}
