import 'dart:async';

import '../../domain/models.dart';
import '../operational_read_context.dart';
import 'supabase_mappers.dart';
import 'financial_realtime_dependencies.dart';
import 'supabase_financial_totals_reader.dart';

/// Candidate for R4.2-B. Not yet selected by the production repository.
/// All reads use the caller's authenticated client and existing RLS.
enum PassageGraphPart { passages, links, payments, allocations }

typedef PassageGraphPage = Future<List<Map<String, dynamic>>> Function(
    PassageGraphPart part, List<String> parents, String? cursor, int limit);

Future<List<PassageGroup>> loadSupabasePassageGraph(
    OperationalReadScope scope, String eventId) async {
  await scope.requireFinance(eventId);
  final groups = await readPassageGraph(
    eventId: eventId,
    checkScope: scope.check,
    readPage: supabasePassageGraphPage(scope, eventId),
  );
  final totals = await loadSupabaseFinancialTotals(scope, eventId);
  requirePassageGraphPaidParity(groups, totals);
  await scope.requireFinance(eventId);
  scope.check();
  return groups;
}

/// Shared authenticated page source; the graph orchestrator checks scope
/// on either side of every request. No privileged transport or writes.
PassageGraphPage supabasePassageGraphPage(
    OperationalReadScope scope, String eventId) =>
    (part, parents, cursor, limit) async {
      scope.check();
      final client = scope.client;
      var query = switch (part) {
        PassageGraphPart.passages => client.from('passages').select()
            .eq('event_id', eventId).neq('status', 'CANCELLED'),
        PassageGraphPart.links => client.from('passage_passengers')
            .select('id,passage_id,event_passenger_id').inFilter('passage_id', parents),
        PassageGraphPart.payments => client.from('payments')
            .select('id,passage_id,amount_cents,payment_method,notes,payment_date,'
                'payer_person_id,payer_name_snapshot,allocations_known,status,'
                'voided_at,void_reason,created_at').inFilter('passage_id', parents),
        PassageGraphPart.allocations => client.from('payment_allocations')
            .select('id,payment_id,amount_cents,passenger_name_snapshot,'
                'event_date_snapshot,passenger_days(event_passenger_id,event_day_id)')
            .inFilter('payment_id', parents),
      };
      if (cursor != null) query = query.gt('id', cursor);
      final rows = await query.order('id', ascending: true).limit(limit);
      scope.check();
      return rows;
    };

/// Reject observable disagreement with the authoritative totals. Equal paid
/// totals alone are NOT a transaction snapshot or a proof of unchanged
/// allocation metadata. The candidate remains unwired until stronger fences.
void requirePassageGraphPaidParity(
    List<PassageGroup> groups, List<RemotePassageTotals> totals) {
  final byId = {for (final group in groups) group.id: group.paidCents};
  final seen = <String>{};
  if (byId.length != groups.length || totals.length != groups.length) {
    throw const FormatException('Resumo financeiro e passagens divergentes.');
  }
  for (final total in totals) {
    if (!seen.add(total.passageId) ||
        byId[total.passageId] != total.paidCents) {
      throw const FormatException('Resumo financeiro e passagens divergentes.');
    }
  }
}

/// Fetch each to-many relation as root pages. Parent batches bound URL size,
/// and a single budget bounds the complete graph, not each individual query.
/// No partial graph is returned. Concurrent writes still require the existing
/// authoritative reconciliation; this is not a transaction snapshot.
Future<List<PassageGroup>> readPassageGraph({
  required String eventId,
  required void Function() checkScope,
  required PassageGraphPage readPage,
}) async {
  const limit = 200;
  const parentBatch = 100;
  const budget = Duration(seconds: 20);
  final clock = Stopwatch()..start();
  final uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');

  Future<List<Map<String, dynamic>>> scan(
      PassageGraphPart part, List<String> parents, String? parentKey) async {
    final result = <Map<String, dynamic>>[];
    final seen = <String>{};
    final batches = parentKey == null
        ? <List<String>>[<String>[]]
        : [
            for (var i = 0; i < parents.length; i += parentBatch)
              parents.skip(i).take(parentBatch).toList(growable: false),
          ];
    for (final batch in batches) {
      final allowed = batch.toSet();
      String? cursor;
      while (true) {
        checkScope();
        final remaining = budget - clock.elapsed;
        if (remaining <= Duration.zero) {
          throw TimeoutException('Tempo de leitura das passagens excedido.');
        }
        final rows = await readPage(part, batch, cursor, limit).timeout(remaining);
        checkScope();
        if (rows.length > limit) {
          throw const FormatException('Página de passagens inválida.');
        }
        if (rows.isEmpty) break;
        for (final row in rows) {
          final id = row['id'];
          if (id is! String || !uuid.hasMatch(id) ||
              (cursor != null && id.compareTo(cursor) <= 0) ||
              !seen.add(id) ||
              (parentKey == null &&
                  (row['event_id'] != eventId || row['status'] is! String ||
                      row['status'] == 'CANCELLED')) ||
              (parentKey != null && !allowed.contains(row[parentKey]))) {
            throw const FormatException('Relação financeira fora do contexto ou cursor inválido.');
          }
          result.add(Map<String, dynamic>.of(row));
          cursor = id;
        }
      }
    }
    return result;
  }

  final roots = await scan(PassageGraphPart.passages, [], null);
  final rootIds = roots.map((r) => r['id'] as String).toList();
  final links = await scan(PassageGraphPart.links, rootIds, 'passage_id');
  final payments = await scan(PassageGraphPart.payments, rootIds, 'passage_id');
  final paymentIds = payments.map((r) => r['id'] as String).toList();
  final allocations = await scan(PassageGraphPart.allocations, paymentIds, 'payment_id');

  Map<String, List<Map<String, dynamic>>> groupBy(
      List<Map<String, dynamic>> rows, String key) {
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final row in rows) {
      (grouped[row[key] as String] ??= []).add(row);
    }
    return grouped;
  }

  final linkGroups = groupBy(links, 'passage_id');
  final paymentGroups = groupBy(payments, 'passage_id');
  final allocationGroups = groupBy(allocations, 'payment_id');
  final passengers = <String>{};
  for (final link in links) {
    final id = link['event_passenger_id'];
    if (id is! String || !uuid.hasMatch(id) || !passengers.add(id)) {
      throw const FormatException('Vínculo de passageiro inválido ou duplicado.');
    }
  }
  for (final payment in payments) {
    final children = allocationGroups[payment['id']] ?? [];
    final destinations = <String>{};
    for (final allocation in children) {
      final day = allocation['passenger_days'];
      if (day is! Map ||
          !destinations.add('${day['event_passenger_id']}|${day['event_day_id']}')) {
        throw const FormatException('Destinação financeira duplicada ou inválida.');
      }
    }
    payment['payment_allocations'] = children;
  }
  final result = <PassageGroup>[];
  for (final root in roots) {
    final records = paymentGroups[root['id']] ?? [];
    // Stable chronological order; ID breaks equal creation-time ties.
    records.sort((a, b) {
      final left = DateTime.tryParse(a['created_at'] as String? ?? '');
      final right = DateTime.tryParse(b['created_at'] as String? ?? '');
      if (left == null || right == null) {
        throw const FormatException('Data de criação financeira inválida.');
      }
      final cmp = left.compareTo(right);
      return cmp != 0 ? cmp : (a['id'] as String).compareTo(b['id'] as String);
    });
    result.add(passageFromRow({
      ...root,
      'passage_passengers': linkGroups[root['id']] ?? <Map<String, dynamic>>[],
      'payments': records,
    }));
  }
  checkScope();
  return List.unmodifiable(result);
}
