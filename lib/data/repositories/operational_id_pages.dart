import 'dart:async';

/// Sanitized per-page telemetry for operational UUID paging. Never carries
/// row payloads or full cursors — only counts and budget remaining.
class OperationalPageDiag {
  const OperationalPageDiag({
    required this.pageIndex,
    required this.rows,
    required this.hasCursor,
    required this.pageElapsedMs,
    required this.remainingMs,
  });

  final int pageIndex;
  final int rows;
  final bool hasCursor;
  final int pageElapsedMs;
  final int remainingMs;
}

/// Collect a scoped relation in immutable UUID order. An empty page, not a
/// short page, terminates the scan. Never expose a partially collected list.
/// CDC reconciliation remains necessary: this is not an MVCC snapshot.
///
/// [pageSize] defaults to 200. Callers may raise it up to the authenticated
/// API cap (1000) to cut round-trips under the fixed 20s budget without
/// changing total row volume or the empty-page termination rule.
Future<List<Map<String, dynamic>>> readOperationalIdPages({
  required void Function() checkScope,
  required bool Function(Map<String, dynamic>) accepts,
  required Future<List<Map<String, dynamic>>> Function(String? cursor, int limit) readPage,
  int pageSize = 200,
  void Function(OperationalPageDiag diag)? onPage,
}) async {
  if (pageSize < 1 || pageSize > 1000) {
    throw ArgumentError.value(pageSize, 'pageSize', 'Must be 1..1000.');
  }
  const budget = Duration(seconds: 20);
  final clock = Stopwatch()..start();
  final uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
  final result = <Map<String, dynamic>>[];
  String? cursor;
  var pageIndex = 0;
  while (true) {
    checkScope();
    final remaining = budget - clock.elapsed;
    if (remaining <= Duration.zero) {
      throw TimeoutException('Tempo de leitura operacional excedido.');
    }
    final pageClock = Stopwatch()..start();
    final page = await readPage(cursor, pageSize).timeout(remaining);
    pageClock.stop();
    checkScope();
    pageIndex++;
    onPage?.call(OperationalPageDiag(
      pageIndex: pageIndex,
      rows: page.length,
      hasCursor: cursor != null,
      pageElapsedMs: pageClock.elapsedMilliseconds,
      remainingMs: (budget - clock.elapsed).inMilliseconds,
    ));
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
