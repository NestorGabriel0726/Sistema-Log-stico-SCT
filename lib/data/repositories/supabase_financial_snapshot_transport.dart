import 'package:supabase_flutter/supabase_flutter.dart';

import '../operational_read_context.dart';
import 'paged_financial_snapshot_reader.dart';
import 'supabase_realtime.dart';

/// Stable migration-backed transport. The caller's SDK session is the only
/// identity used; no service key, disposable RPC, probe or fallback.
PagedFinancialSnapshotReader createSupabaseFinancialSnapshotReader(
    SupabaseClient client) {
  void check(OperationalReadScope scope) {
    scope.check();
    final session = client.auth.currentSession;
    if (!identical(scope.client, client) ||
        session == null ||
        session.user.id != scope.userId ||
        SupabaseRealtimeHub.sessionStamp(session) != scope.stamp) {
      throw StateError('Contexto financeiro alterado.');
    }
  }

  Future<dynamic> invoke(OperationalReadScope scope, String rpc,
      Map<String, dynamic> params) async {
    check(scope);
    final response = await client.rpc(rpc, params: params);
    check(scope);
    return response;
  }

  return PagedFinancialSnapshotReader(
    open: (scope, eventId, passageId) => invoke(
      scope, 'sct_financial_snapshot_open', {
        'p_environment_id': scope.environmentId,
        'p_event_id': eventId,
        'p_passage_id': passageId,
      },
    ),
    readPage: (scope, eventId, snapshotId, after) => invoke(
      scope, 'sct_financial_snapshot_read', {
        'p_snapshot_id': snapshotId,
        'p_environment_id': scope.environmentId,
        'p_event_id': eventId,
        'p_after': after,
      },
    ),
    close: (scope, eventId, snapshotId) => invoke(
      scope, 'sct_financial_snapshot_close', {
        'p_snapshot_id': snapshotId,
        'p_environment_id': scope.environmentId,
        'p_event_id': eventId,
      },
    ),
  );
}
