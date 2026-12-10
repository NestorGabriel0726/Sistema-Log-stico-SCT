import 'dart:async';

import 'operational_id_pages.dart';

typedef VehicleRootPage = Future<List<Map<String, dynamic>>> Function(
    String? nameCursor, String? idCursor, int limit);
typedef VehicleChildPage = Future<List<Map<String, dynamic>>> Function(
    List<String> parents, String? cursor, int limit);
typedef VehicleSchedulePage = Future<List<Map<String, dynamic>>> Function(
    List<String> parents, String? vehicleCursor, String? dayCursor, int limit);

final _uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');

/// Collect roots and both to-many relations independently. A shared budget
/// bounds the whole graph; no partial graph escapes on error. This is not
/// a multi-request MVCC snapshot; the existing CDC reconciliation still applies.
Future<List<Map<String, dynamic>>> readOperationalVehicleGraph({
  required String eventId,
  required bool activeOnly,
  required void Function() checkScope,
  required VehicleRootPage readRoots,
  required VehicleChildPage readStops,
  required VehicleSchedulePage readSchedules,
}) async {
  const pageSize = 200;
  const batchSize = 100;
  const budget = Duration(seconds: 20);
  final clock = Stopwatch()..start();
  Future<T> bounded<T>(Future<T> Function() load) async {
    checkScope();
    final remaining = budget - clock.elapsed;
    if (remaining <= Duration.zero) {
      throw TimeoutException('Tempo de leitura dos veículos excedido.');
    }
    final result = await load().timeout(remaining);
    checkScope();
    return result;
  }

  // Preserve the server's collation, not Dart's Unicode code-unit ordering.
  // Validate unique identities and same-name tie advancement, but do not
  // compare different names locally: the database owns that order.
  final roots = <Map<String, dynamic>>[];
  final seenRoots = <String>{};
  String? nameCursor;
  String? idCursor;
  while (true) {
    final page = await bounded(() => readRoots(nameCursor, idCursor, pageSize));
    if (page.length > pageSize) {
      throw const FormatException('Página de veículos inválida.');
    }
    if (page.isEmpty) break;
    for (final row in page) {
      final id = row['id'];
      final name = row['name'];
      if (id is! String || !_uuid.hasMatch(id) || name is! String ||
          row['event_id'] != eventId || row['status'] is! String ||
          (activeOnly && row['status'] == 'INACTIVE') ||
          !seenRoots.add(id) ||
          (name == nameCursor && idCursor != null &&
              id.compareTo(idCursor!) <= 0)) {
        throw const FormatException('Veículo remoto fora do contexto ou cursor inválido.');
      }
      roots.add(row);
      nameCursor = name;
      idCursor = id;
    }
  }
  final result = <Map<String, dynamic>>[
    for (final row in roots)
      {...row, 'vehicle_stops': <Map<String, dynamic>>[],
        'vehicle_day_schedules': <Map<String, dynamic>>[]},
  ];
  final byId = {for (final row in result) row['id'] as String: row};
  final ids = byId.keys.toList();
  final seenStops = <String>{};
  for (var offset = 0; offset < ids.length; offset += batchSize) {
    final end = offset + batchSize < ids.length ? offset + batchSize : ids.length;
    final batch = ids.sublist(offset, end);
    final parents = batch.toSet();
    final stops = await readOperationalIdPages(
      checkScope: checkScope,
      accepts: (row) => parents.contains(row['vehicle_id']) &&
          row['sequence'] is int && row['name'] is String &&
          seenStops.add(row['id'] as String),
      readPage: (cursor, limit) => bounded(() => readStops(batch, cursor, limit)),
    );
    for (final row in stops) {
      (byId[row['vehicle_id']]!['vehicle_stops'] as List<Map<String, dynamic>>).add(row);
    }
    String? vehicleCursor;
    String? dayCursor;
    while (true) {
      final page = await bounded(
          () => readSchedules(batch, vehicleCursor, dayCursor, pageSize));
      if (page.length > pageSize) {
        throw const FormatException('Página de horários inválida.');
      }
      if (page.isEmpty) break;
      for (final row in page) {
        final vehicle = row['vehicle_id'];
        final day = row['event_day_id'];
        final minutes = row['departure_minutes'];
        if (vehicle is! String || !parents.contains(vehicle) ||
            day is! String || !_uuid.hasMatch(day) ||
            minutes is! int || minutes < 0 || minutes > 1439 ||
            (vehicleCursor != null &&
                (vehicle.compareTo(vehicleCursor) < 0 ||
                    (vehicle == vehicleCursor && day.compareTo(dayCursor!) <= 0)))) {
          throw const FormatException('Horário remoto fora do contexto ou cursor inválido.');
        }
        (byId[vehicle]!['vehicle_day_schedules'] as List<Map<String, dynamic>>).add(row);
        vehicleCursor = vehicle;
        dayCursor = day;
      }
    }
  }
  for (final row in result) {
    (row['vehicle_stops'] as List<Map<String, dynamic>>).sort((a, b) {
      final order = (a['sequence'] as int).compareTo(b['sequence'] as int);
      return order != 0 ? order : (a['id'] as String).compareTo(b['id'] as String);
    });
  }
  checkScope();
  return result;
}
