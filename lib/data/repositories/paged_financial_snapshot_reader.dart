import 'dart:async';
import 'dart:convert';

import '../operational_read_context.dart';
import 'financial_snapshot_page_verifier.dart';
import 'supabase_passage_graph_reader.dart';

/// The transport is explicitly injected. No CI RPC name, endpoint or
/// credential is embedded in application code. Null/denial is never fallback.
typedef FinancialSnapshotLoader = Future<TransactionalFinancialRead> Function(
    OperationalReadScope scope, String eventId, {String? passageId});
typedef FinancialSnapshotOpen = Future<dynamic> Function(
    OperationalReadScope scope, String eventId, String? passageId);
typedef FinancialSnapshotPage = Future<dynamic> Function(
    OperationalReadScope scope, String eventId, String snapshotId, int after);
typedef FinancialSnapshotClose = Future<dynamic> Function(
    OperationalReadScope scope, String eventId, String snapshotId);

/// One adapter per provider container; the server permits one outstanding
/// snapshot per session. Serialize requests, including different events and
/// targeted reads, without retaining decoded data between requests.
class PagedFinancialSnapshotReader {
  PagedFinancialSnapshotReader({
    required this.open, required this.readPage, required this.close,
  });

  final FinancialSnapshotOpen open;
  final FinancialSnapshotPage readPage;
  final FinancialSnapshotClose close;
  Future<void> _tail = Future<void>.value();
  int _pending = 0;

  Future<TransactionalFinancialRead> load(OperationalReadScope scope,
      String eventId, {String? passageId}) async {
    scope.check();
    // Bound waiting work as well as its duration. Not a passenger limit.
    if (_pending >= 8) {
      throw StateError('Fila de leitura financeira ocupada.');
    }
    _pending++;
    final clock = Stopwatch()..start();
    final previous = _tail;
    final release = Completer<void>();
    _tail = previous.then((_) => release.future);
    final lease = OperationalReadLease(scope, eventId: eventId, financial: true);
    try {
      lease.check();
      await previous.timeout(const Duration(seconds: 20));
      lease.check();
      final remaining = const Duration(seconds: 20) - clock.elapsed;
      if (remaining <= Duration.zero) {
        throw TimeoutException('Tempo de espera financeira excedido.');
      }
      return await readVerifiedFinancialPages(
        environmentId: scope.environmentId, eventId: eventId,
        passageId: passageId, budget: remaining,
        checkScope: lease.check,
        validateAuthority: () => scope.requireFinance(eventId),
        open: () => open(scope, eventId, passageId),
        readPage: (id, after) => readPage(scope, eventId, id, after),
        close: (id) => close(scope, eventId, id),
      );
    } finally {
      lease.dispose();
      _pending--;
      release.complete();
    }
  }
}

/// Bounded read, shared decoder, and confirmed close before publication.
/// Each request rechecks the local authority; the server enforces live
/// authorization and the generation on every page and on close.
/// A timed-out open may have committed remotely; the server TTL/maintenance
/// must remove any orphan. Never retry or fall back to a different source.
Future<TransactionalFinancialRead> readVerifiedFinancialPages({
  required String environmentId,
  required String eventId,
  String? passageId,
  required void Function() checkScope,
  required Future<void> Function() validateAuthority,
  required Future<dynamic> Function() open,
  required Future<dynamic> Function(String, int) readPage,
  required Future<dynamic> Function(String) close,
  Duration budget = const Duration(seconds: 20),
}) async {
  final clock = Stopwatch()..start();
  String? sid;
  var closeAttempted = false;
  Future<T> bounded<T>(Future<T> Function() run) async {
    checkScope();
    final remaining = budget - clock.elapsed;
    if (remaining <= Duration.zero) {
      throw TimeoutException('Tempo de leitura financeira excedido.');
    }
    final value = await run().timeout(remaining);
    checkScope();
    if (clock.elapsed >= budget) {
      throw TimeoutException('Tempo de leitura financeira excedido.');
    }
    return value;
  }
  const kinds = ['event','passages','links','payments','allocations',
    'passengers','passenger_days','totals'];
  try {
    await bounded(validateAuthority);
    final raw = await bounded(open);
    if (raw is! Map<String, dynamic>) {
      throw StateError('Snapshot financeiro indisponível.');
    }
    final verifier = FinancialSnapshotPageVerifier(raw,
        environmentId: environmentId, eventId: eventId, passageId: passageId);
    sid = verifier.snapshotId;
    final id = verifier.snapshotId;
    final declared = Map<String, dynamic>.of(raw['counts'] as Map<String, dynamic>);
    final observed = {for (final kind in kinds) kind: 0};
    final data = <String, dynamic>{
      for (final kind in kinds) if (kind != 'event') kind: <Map<String, dynamic>>[],
    };
    final identities = <String>{};
    var cursor = 0;
    var wireBytes = 0;
    while (!verifier.finished) {
      final response = await bounded(() => readPage(id, cursor));
      if (response is! Map<String, dynamic>) {
        throw StateError('Snapshot financeiro indisponível.');
      }
      final rows = verifier.accept(response);
      wireBytes += utf8.encode(response['payload'] as String).length;
      // The server limits body bytes to 32 MiB. The wire budget includes
      // JSON envelope overhead and is not a commercial entitlement.
      if (wireBytes > 64 * 1024 * 1024) {
        throw const FormatException('Limite de transporte financeiro excedido.');
      }
      for (final entry in rows) {
        final row = entry as Map;
        final kind = row['kind'] as String;
        if (!identities.add('$kind:${row['row_id']}')) {
          throw const FormatException('Identidade financeira duplicada.');
        }
        observed[kind] = observed[kind]! + 1;
        if (observed[kind]! > (declared[kind] as int)) {
          throw const FormatException('Contagem financeira divergente.');
        }
        final body = Map<String, dynamic>.from(row['body'] as Map);
        if (kind == 'event') {
          data[kind] = body;
        } else {
          (data[kind] as List<Map<String, dynamic>>).add(body);
        }
        cursor++;
      }
      checkScope();
    }
    if (cursor != verifier.rowCount ||
        kinds.any((k) => declared[k] != observed[k])) {
      throw const FormatException('Snapshot financeiro incompleto.');
    }
    final result = await bounded(() => decodeTransactionalFinancialSnapshot(
      data, environmentId: environmentId, eventId: eventId,
      passageId: passageId, checkScope: checkScope,
    ));
    // A revoke/regrant during decoding makes the old close return false.
    // Do not publish even a fully verified graph unless close is confirmed.
    await bounded(validateAuthority);
    closeAttempted = true;
    if (await bounded(() => close(id)) != true) {
      throw StateError('Encerramento financeiro não confirmado.');
    }
    await bounded(validateAuthority);
    return result;
  } finally {
    final id = sid;
    if (id != null && !closeAttempted) {
      // Best effort within the SAME deadline and scope. A lost or revoked
      // session cannot perform cleanup with a new session's credentials.
      try {
        await bounded(() => close(id));
      } catch (_) {
        // Server-side expiry/maintenance handles unconfirmed closure.
      }
    }
  }
}
