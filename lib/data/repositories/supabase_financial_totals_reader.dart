import 'dart:async';

import '../operational_read_context.dart';
import 'financial_realtime_dependencies.dart';

/// Read the existing security-invoker projection without truncating its root
/// rows. The caller must still reconcile the result with passage details.
Future<List<RemotePassageTotals>> loadSupabaseFinancialTotals(
    OperationalReadScope scope, String eventId) async {
  await scope.requireFinance(eventId);
  final result = await readFinancialTotalsPages(
    eventId: eventId,
    checkScope: scope.check,
    readPage: (cursor, limit) async {
      var query = scope.client.from('passage_financial_summary')
          .select('passage_id,event_id,total_expected_cents,total_paid_cents')
          .eq('event_id', eventId).neq('passage_status', 'CANCELLED');
      if (cursor != null) query = query.gt('passage_id', cursor);
      return await query.order('passage_id', ascending: true).limit(limit);
    },
  );
  await scope.requireFinance(eventId);
  scope.check();
  return result;
}

Future<List<RemotePassageTotals>> readFinancialTotalsPages({
  required String eventId,
  required void Function() checkScope,
  required Future<List<Map<String, dynamic>>> Function(String?, int) readPage,
}) async {
  const pageSize = 200;
  const budget = Duration(seconds: 20);
  final clock = Stopwatch()..start();
  final uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
  final result = <RemotePassageTotals>[];
  String? cursor;
  while (true) {
    checkScope();
    final remaining = budget - clock.elapsed;
    if (remaining <= Duration.zero) {
      throw TimeoutException('Tempo de leitura financeira excedido.');
    }
    final rows = await readPage(cursor, pageSize).timeout(remaining);
    checkScope();
    if (rows.length > pageSize) {
      throw const FormatException('Página financeira inválida.');
    }
    if (rows.isEmpty) return List.unmodifiable(result);
    for (final row in rows) {
      final total = RemotePassageTotals.fromRow(row, eventId);
      final id = total.passageId;
      if (!uuid.hasMatch(id) || (cursor != null && id.compareTo(cursor) <= 0)) {
        throw const FormatException('Cursor financeiro inválido.');
      }
      result.add(total);
      cursor = id;
    }
  }
}
