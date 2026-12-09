import 'dart:async';
import 'dart:convert';

import '../../domain/models.dart';
import '../operational_read_context.dart';
import 'supabase_mappers.dart';
import 'financial_realtime_dependencies.dart';
import 'supabase_financial_totals_reader.dart';

/// Shared paginated financial reader for event lists and targeted details.
/// All reads use the caller's authenticated client and existing RLS.
enum PassageGraphPart { passages, links, payments, allocations }

typedef PassageGraphPage = Future<List<Map<String, dynamic>>> Function(
    PassageGraphPart part, List<String> parents, String? cursor, int limit);

/// The graph and its authoritative totals from one server snapshot.
/// This candidate accepts an injected transport; it does not select a CI RPC
/// from the application or silently fall back to independent remote pages.
typedef TransactionalFinancialRead = ({
  List<PassageGroup> groups,
  List<RemotePassageTotals> totals,
});

Future<TransactionalFinancialRead> decodeTransactionalFinancialSnapshot(
  Map<String, dynamic> data, {
  required String environmentId,
  required String eventId,
  String? passageId,
  required void Function() checkScope,
}) async {
  checkScope();
  final event = data['event'];
  if (event is! Map || event['id'] != eventId ||
      event['congregation_id'] != environmentId) {
    throw const FormatException('Snapshot financeiro fora do contexto.');
  }

  List<Map<String, dynamic>> rows(String key) {
    final value = data[key];
    if (value is! List) {
      throw const FormatException('Relacao financeira ausente.');
    }
    return value.map((row) {
      if (row is! Map<String, dynamic>) {
        throw const FormatException('Linha financeira invalida.');
      }
      return Map<String, dynamic>.of(row);
    }).toList(growable: false);
  }

  Set<String> ids(List<Map<String, dynamic>> relation) {
    final result = <String>{};
    String? previous;
    for (final row in relation) {
      final id = row['id'];
      if (id is! String || id.isEmpty || !result.add(id) ||
          (previous != null && id.compareTo(previous) <= 0)) {
        throw const FormatException('Ordem ou identidade financeira invalida.');
      }
      previous = id;
    }
    return result;
  }

  final roots = rows('passages');
  final links = rows('links');
  final payments = rows('payments');
  final allocations = rows('allocations');
  final passengers = rows('passengers');
  final days = rows('passenger_days');
  final rootIds = ids(roots);
  ids(links);
  final paymentIds = ids(payments);
  ids(allocations);
  final passengerIds = ids(passengers);
  ids(days);
  final linkedIds = links.map((row) => row['event_passenger_id']).toSet();
  if (linkedIds.length != links.length ||
      linkedIds.length != passengerIds.length ||
      !passengerIds.containsAll(linkedIds) ||
      passengers.any((row) => row['event_id'] != eventId) ||
      days.any((row) => !passengerIds.contains(row['event_passenger_id'])) ||
      (passageId != null && (rootIds.length != 1 || !rootIds.contains(passageId)))) {
    throw const FormatException('Relacoes financeiras incompletas.');
  }

  Map<String, List<Map<String, dynamic>>> index(
      List<Map<String, dynamic>> relation, String key, Set<String> parents) {
    final result = <String, List<Map<String, dynamic>>>{};
    for (final row in relation) {
      final parent = row[key];
      if (parent is! String || !parents.contains(parent)) {
        throw const FormatException('Relacao financeira orfa.');
      }
      (result[parent] ??= []).add(row);
    }
    return result;
  }

  final indexed = {
    PassageGraphPart.links: index(links, 'passage_id', rootIds),
    PassageGraphPart.payments: index(payments, 'passage_id', rootIds),
    PassageGraphPart.allocations: index(allocations, 'payment_id', paymentIds),
  };

  // Index once; each parent batch is sorted only once. Binary search avoids
  // rescanning the entire relation for each in-memory page. No total row cap
  // here: the transport must separately prove completeness and resource bounds.
  PassageGraphPart? cachedPart;
  List<String>? cachedParents;
  var batchRows = <Map<String, dynamic>>[];
  final groups = await readPassageGraph(
    eventId: eventId,
    passageId: passageId,
    checkScope: checkScope,
    readPage: (part, parents, cursor, limit) async {
      if (cachedPart != part || !identical(cachedParents, parents)) {
        cachedPart = part;
        cachedParents = parents;
        batchRows = part == PassageGraphPart.passages ? roots : [
          for (final parent in parents)
            ...?indexed[part]![parent],
        ];
        if (part != PassageGraphPart.passages) {
          batchRows.sort((a, b) =>
              (a['id'] as String).compareTo(b['id'] as String));
        }
      }
      var low = 0;
      var high = batchRows.length;
      if (cursor != null) {
        while (low < high) {
          final mid = low + ((high - low) ~/ 2);
          if ((batchRows[mid]['id'] as String).compareTo(cursor) <= 0) {
            low = mid + 1;
          } else {
            high = mid;
          }
        }
      }
      final end = low + limit < batchRows.length ? low + limit : batchRows.length;
      return batchRows.sublist(low, end);
    },
  );
  final totals = rows('totals')
      .map((row) => RemotePassageTotals.fromRow(row, eventId)).toList();
  requirePassageGraphPaidParity(groups, totals);
  checkScope();
  return (groups: groups, totals: List<RemotePassageTotals>.unmodifiable(totals));
}

/// A fresh authority request before and after decoding. A disposed lease
/// rejects late completion after timeout. Null is denial, not an empty event.
Future<TransactionalFinancialRead> readAuthorizedFinancialSnapshot(
  OperationalReadScope scope, String eventId, {
  String? passageId,
  required Future<Map<String, dynamic>?> Function() load,
}) async {
  final lease = OperationalReadLease(scope, eventId: eventId, financial: true);
  try {
    return await lease.read(() async {
      final data = await load();
      if (data == null) throw StateError('Snapshot financeiro indisponivel.');
      return decodeTransactionalFinancialSnapshot(data,
          environmentId: scope.environmentId, eventId: eventId,
          passageId: passageId, checkScope: lease.check);
    }).timeout(const Duration(seconds: 20));
  } finally {
    lease.dispose();
  }
}

Future<List<PassageGroup>> loadSupabasePassageGraph(
    OperationalReadScope scope, String eventId) async {
  return readVerifiedPassageGraph(
    eventId: eventId,
    checkScope: scope.check,
    validateAuthority: () => scope.requireFinance(eventId),
    readPage: supabasePassageGraphPage(scope, eventId),
    loadTotals: () => loadSupabaseFinancialTotals(scope, eventId),
  );
}

/// Resolve a root only in the selected environment. Missing or RLS-hidden
/// roots and roots in a different selected environment return null.
Future<String?> resolveSupabasePassageEventId(
    OperationalReadScope scope, String passageId) async {
  scope.check();
  final root = await scope.client.from('passages')
      .select('id,event_id,events!inner(congregation_id)')
      .eq('id', passageId)
      .eq('events.congregation_id', scope.environmentId)
      .maybeSingle().timeout(const Duration(seconds: 5));
  scope.check();
  if (root == null) return null;
  final event = root['events'];
  final eventId = root['event_id'];
  if (root['id'] != passageId || eventId is! String ||
      event is! Map || event['congregation_id'] != scope.environmentId) {
    throw const FormatException('Passagem fora do contexto selecionado.');
  }
  return eventId;
}

Future<PassageGroup?> loadSupabasePassageById(
    OperationalReadScope scope, String passageId) async {
  final eventId = await resolveSupabasePassageEventId(scope, passageId);
  if (eventId == null) return null;
  final groups = await readVerifiedPassageGraph(
    eventId: eventId,
    passageId: passageId,
    checkScope: scope.check,
    validateAuthority: () => scope.requireFinance(eventId),
    readPage: supabasePassageGraphPage(scope, eventId, passageId: passageId),
    loadTotals: () async {
      final row = await scope.client.from('passage_financial_summary')
          .select('passage_id,event_id,total_expected_cents,total_paid_cents')
          .eq('event_id', eventId).eq('passage_id', passageId).maybeSingle();
      scope.check();
      if (row == null || row['passage_id'] != passageId) {
        throw const FormatException('Resumo individual indisponível.');
      }
      return [RemotePassageTotals.fromRow(row, eventId)];
    },
  );
  scope.check();
  if (groups.length != 1 || groups.single.id != passageId) {
    throw const FormatException('Passagem alterada durante a leitura.');
  }
  return groups.single;
}

/// Canonicalize JSON objects without depending on their key order. Array
/// order remains significant. Keep this transcript in memory, never in logs.
Object? _canonicalPageValue(Object? value) {
  if (value is Map<String, dynamic>) {
    final keys = value.keys.toList()..sort();
    return {for (final key in keys) key: _canonicalPageValue(value[key])};
  }
  if (value is List) {
    return value.map(_canonicalPageValue).toList(growable: false);
  }
  return value;
}

/// Bounded optimistic verification, not a PostgreSQL transaction snapshot.
/// A second scan must agree with the first on every projected row, cursor
/// and relationship, including changes that leave paid cents unchanged.
/// Both scans, summary and authority checks share one wall-clock budget.
Future<List<PassageGroup>> readVerifiedPassageGraph({
  required String eventId,
  String? passageId,
  required void Function() checkScope,
  required Future<void> Function() validateAuthority,
  required PassageGraphPage readPage,
  required Future<List<RemotePassageTotals>> Function() loadTotals,
}) async {
  const budget = Duration(seconds: 20);
  final clock = Stopwatch()..start();
  final transcript = <String>[];
  var replayIndex = 0;

  Future<T> bounded<T>(Future<T> Function() action) async {
    checkScope();
    final remaining = budget - clock.elapsed;
    if (remaining <= Duration.zero) {
      throw TimeoutException('Tempo de verificação financeira excedido.');
    }
    final result = await action().timeout(remaining);
    checkScope();
    if (clock.elapsed >= budget) {
      throw TimeoutException('Tempo de verificação financeira excedido.');
    }
    return result;
  }

  Future<List<PassageGroup>> scan({required bool replay}) => readPassageGraph(
    eventId: eventId,
    passageId: passageId,
    checkScope: checkScope,
    readPage: (part, parents, cursor, limit) async {
      final rows = await bounded(() => readPage(part, parents, cursor, limit));
      final signature = jsonEncode(_canonicalPageValue([
        part.name, parents, cursor, limit, rows,
      ]));
      if (replay) {
        if (replayIndex >= transcript.length ||
            transcript[replayIndex++] != signature) {
          throw const FormatException('Leitura financeira alterada durante verificação.');
        }
      } else {
        transcript.add(signature);
      }
      return rows;
    },
  );

  await bounded(validateAuthority);
  final first = await scan(replay: false);
  final totals = await bounded(loadTotals);
  requirePassageGraphPaidParity(first, totals);
  await bounded(validateAuthority);
  final second = await scan(replay: true);
  if (replayIndex != transcript.length) {
    throw const FormatException('Leitura financeira alterada durante verificação.');
  }
  requirePassageGraphPaidParity(second, totals);
  // The second scan can have passed a payment before a concurrent reversal.
  // Compare a fresh authoritative summary, not only the pre-replay one.
  final finalTotals = await bounded(loadTotals);
  requirePassageGraphPaidParity(second, finalTotals);
  requireStablePassageTotals(totals, finalTotals);
  await bounded(validateAuthority);
  return second;
}

/// Shared authenticated page source; the graph orchestrator checks scope
/// on either side of every request. No privileged transport or writes.
PassageGraphPage supabasePassageGraphPage(
    OperationalReadScope scope, String eventId, {String? passageId}) =>
    (part, parents, cursor, limit) async {
      scope.check();
      final client = scope.client;
      var query = switch (part) {
        PassageGraphPart.passages => client.from('passages').select()
            .eq('event_id', eventId),
        PassageGraphPart.links => client.from('passage_passengers')
            .select('id,passage_id,event_passenger_id,created_at').inFilter('passage_id', parents),
        PassageGraphPart.payments => client.from('payments')
            .select('id,passage_id,amount_cents,payment_method,notes,payment_date,'
                'payer_person_id,payer_name_snapshot,allocations_known,status,'
                'voided_at,void_reason,created_at,updated_at').inFilter('passage_id', parents),
        PassageGraphPart.allocations => client.from('payment_allocations')
            .select('id,payment_id,amount_cents,passenger_name_snapshot,'
                'event_date_snapshot,created_at,updated_xid,passenger_days(event_passenger_id,event_day_id)')
            .inFilter('payment_id', parents),
      };
      if (part == PassageGraphPart.passages) {
        query = passageId == null
            ? query.neq('status', 'CANCELLED')
            : query.eq('id', passageId);
      }
      if (cursor != null) query = query.gt('id', cursor);
      final rows = await query.order('id', ascending: true).limit(limit);
      scope.check();
      return rows;
    };

/// Reject observable disagreement with the authoritative totals. Equal paid
/// totals alone are NOT a transaction snapshot or a proof of unchanged
/// allocation metadata. The candidate therefore also verifies raw pages.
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

/// The paid parity check alone cannot detect an altered expected fare.
void requireStablePassageTotals(
    List<RemotePassageTotals> before, List<RemotePassageTotals> after) {
  final previous = {for (final total in before) total.passageId: total};
  final seen = <String>{};
  if (previous.length != before.length || before.length != after.length) {
    throw const FormatException('Resumo financeiro alterado durante a leitura.');
  }
  for (final total in after) {
    final old = previous[total.passageId];
    if (!seen.add(total.passageId) || old == null ||
        old.expectedCents != total.expectedCents ||
        old.paidCents != total.paidCents) {
      throw const FormatException('Resumo financeiro alterado durante a leitura.');
    }
  }
}

/// Fetch each to-many relation as root pages. Parent batches bound URL size,
/// and a single budget bounds the complete graph, not each individual query.
/// No partial graph is returned. Concurrent writes still require the existing
/// authoritative reconciliation; this is not a transaction snapshot.
Future<List<PassageGroup>> readPassageGraph({
  required String eventId,
  String? passageId,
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
                      (passageId == null ? row['status'] == 'CANCELLED' : id != passageId))) ||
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
