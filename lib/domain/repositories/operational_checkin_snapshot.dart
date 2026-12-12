import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/allocation_seat_occupancy.dart';
import '../../data/operational_read_context.dart';
import '../models.dart';

/// An indexed, read-only projection of the four authorized operational feeds.
/// This is not a transactional database snapshot: independent CDC feeds may
/// temporarily disagree. Never reconstruct or drop historical allocations.
class OperationalCheckInSnapshot {
  OperationalCheckInSnapshot({
    required this.eventId,
    this.event,
    required List<Vehicle> vehicles,
    required List<Passenger> passengers,
    required List<Allocation> allocations,
    required List<CheckInRecord> records,
  }) : vehicles = List.unmodifiable(vehicles),
       passengers = List.unmodifiable(passengers),
       allocations = List.unmodifiable(allocations),
       records = List.unmodifiable(records) {
    if (event != null && event!.id != eventId) {
      throw const FormatException('Contexto do evento inconsistente.');
    }
    for (final v in vehicles) {
      if (v.eventId != eventId || _vehicles.containsKey(v.id)) {
        throw const FormatException('Veículos operacionais inconsistentes.');
      }
      _vehicles[v.id] = v;
    }
    for (final p in passengers) {
      if (p.eventId != eventId || _passengers.containsKey(p.id)) {
        throw const FormatException('Passageiros operacionais inconsistentes.');
      }
      _passengers[p.id] = p;
    }
    final ids = <String>{};
    for (final a in allocations) {
      if (!ids.add(a.id)) {
        throw const FormatException('Alocações operacionais duplicadas.');
      }
      (_byVehicleDay[(a.vehicleId, a.dayId)] ??= []).add(a);
    }
    for (final record in records) {
      final key = (record.allocationId, record.direction);
      if ((record.direction != 'OUTBOUND' && record.direction != 'RETURN') ||
          _segments.containsKey(key)) {
        throw const FormatException('Registros de embarque inconsistentes.');
      }
      _segments[key] = record.segmentStatus;
    }
  }

  final String eventId;
  final TransportEvent? event;
  final List<Vehicle> vehicles;
  final List<Passenger> passengers;
  final List<Allocation> allocations;
  final List<CheckInRecord> records;
  final _vehicles = <String, Vehicle>{};
  final _passengers = <String, Passenger>{};
  final _byVehicleDay = <(String, String), List<Allocation>>{};
  final _segments = <(String, String), CheckInSegmentStatus>{};

  Vehicle? vehicleById(String id) => _vehicles[id];
  Passenger? passengerById(String id) => _passengers[id];

  List<Allocation> allocationsForVehicleDay(String vehicleId, String dayId) =>
      List.unmodifiable(_byVehicleDay[(vehicleId, dayId)] ?? const <Allocation>[]);

  CheckInSegmentStatus segmentStatus(String allocationId, String direction) =>
      _segments[(allocationId, direction)] ?? CheckInSegmentStatus.pending;

  SeatOccupancyCount occupancy(String vehicleId, String dayId) =>
      countContextualSeatOccupancy(
        event: event,
        activeAllocations: _byVehicleDay[(vehicleId, dayId)] ?? const <Allocation>[],
        resolvePassenger: passengerById,
      );

  /// R5.3 candidate. Only the matching event may classify an exempt Colo.
  SeatOccupancyCount contextualOccupancy(String vehicleId, String dayId,
      {required TransportEvent? event}) =>
      countContextualSeatOccupancy(
        activeAllocations: _byVehicleDay[(vehicleId, dayId)] ?? const <Allocation>[],
        resolvePassenger: passengerById,
        event: event?.id == eventId ? event : null,
      );
}

/// Do not mix previous values with a loading/error feed. In particular, a
/// revoked feed must not leave an apparently usable combined workspace.
AsyncValue<OperationalCheckInSnapshot> combineOperationalCheckIn({
  required String eventId,
  AsyncValue<TransportEvent?>? event,
  required AsyncValue<List<Vehicle>> vehicles,
  required AsyncValue<List<Passenger>> passengers,
  required AsyncValue<List<Allocation>> allocations,
  required AsyncValue<List<CheckInRecord>> records,
}) {
  final sources = <AsyncValue<dynamic>>[
    if (event != null) event, vehicles, passengers, allocations, records,
  ].map(withoutObsoleteOperationalData).toList();
  for (final source in sources) {
    if (source.hasError) {
      return AsyncError<OperationalCheckInSnapshot>(
        source.error!, source.stackTrace!,
      );
    }
  }
  if (sources.any((source) => source.isLoading || !source.hasValue)) {
    return const AsyncLoading<OperationalCheckInSnapshot>();
  }
  try {
    if (event != null && event.requireValue?.id != eventId) {
      throw const FormatException('Contexto do evento indisponível.');
    }
    return AsyncData(OperationalCheckInSnapshot(
      eventId: eventId, event: event?.requireValue, vehicles: vehicles.requireValue,
      passengers: passengers.requireValue, allocations: allocations.requireValue,
      records: records.requireValue,
    ));
  } catch (error, stack) {
    return AsyncError<OperationalCheckInSnapshot>(error, stack);
  }
}
