import 'operational_id_pages.dart';

/// Read persisted outcomes, not inferred attendance. The database has a
/// unique allocation/direction key; reject mixed or repeated segments.
Future<List<Map<String, dynamic>>> readOperationalCheckInPages({
  required String eventId,
  required void Function() checkScope,
  required Future<List<Map<String, dynamic>>> Function(String? cursor, int limit) readPage,
}) async {
  final segments = <(String, String)>{};
  final uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
  return readOperationalIdPages(
    checkScope: checkScope,
    accepts: (row) {
      final allocation = row['passenger_allocation_id'];
      final direction = row['trip_direction'];
      final at = row['checked_in_at'];
      return row['event_id'] == eventId &&
          allocation is String && uuid.hasMatch(allocation) &&
          direction is String && const ['OUTBOUND','RETURN'].contains(direction) &&
          const ['ATTENDED','ABSENT'].contains(row['outcome']) &&
          at is String && DateTime.tryParse(at) != null &&
          segments.add((allocation,direction));
    },
    readPage: readPage,
  );
}
