import 'operational_id_pages.dart';

export 'operational_id_pages.dart' show OperationalPageDiag;

/// Preserve all historical states and relation columns. The source view is
/// security_invoker; no privileged fallback or invented links are permitted.
/// This multi-request read is reconciled by CDC, not an MVCC snapshot.
Future<List<Map<String, dynamic>>> readOperationalAllocationHistory({
  required String? eventId,
  String? vehicleId,
  String? dayId,
  required bool activeOnly,
  required void Function() checkScope,
  required Future<List<Map<String, dynamic>>> Function(String? cursor, int limit) readPage,
  void Function(OperationalPageDiag diag)? onPage,
}) async {
  if ((vehicleId == null) != (dayId == null) ||
      (eventId == null && vehicleId == null)) {
    throw ArgumentError('Contexto de alocação incompleto.');
  }
  String? observedEvent = eventId;
  // Allocation history at 1205+ rows under nestloop/RLS pays ~3s/API page at
  // the default 200 size (~7 RTTs ≈ 20s). Use the homologated API cap (1000)
  // so the same fixture fits the fixed 20s budget in ~2 pages. Empty page
  // still terminates; total rows unchanged.
  final rows = await readOperationalIdPages(
    checkScope: checkScope,
    pageSize: 1000,
    onPage: onPage,
    accepts: (row) {
      final event = row['event_id'];
      if (event is! String || event.isEmpty ||
          (observedEvent != null && event != observedEvent) ||
          (vehicleId != null && row['vehicle_id'] != vehicleId) ||
          (dayId != null && row['event_day_id'] != dayId) ||
          row['vehicle_id'] is! String ||
          (row['vehicle_id'] as String).isEmpty ||
          row['event_day_id'] is! String ||
          (row['event_day_id'] as String).isEmpty ||
          row['event_passenger_id'] is! String ||
          (row['event_passenger_id'] as String).isEmpty ||
          row['position'] is! int || (row['position'] as int) <= 0 ||
          !const ['ACTIVE','RELOCATED','DESISTED','CANCELLED'].contains(row['status']) ||
          (activeOnly && row['status'] != 'ACTIVE')) {
        return false;
      }
      observedEvent = event;
      return true;
    },
    readPage: readPage,
  );
  if (vehicleId != null) {
    rows.sort((a,b) {
      final order = (a['position'] as int).compareTo(b['position'] as int);
      return order != 0 ? order : (a['id'] as String).compareTo(b['id'] as String);
    });
  }
  checkScope();
  return rows;
}
