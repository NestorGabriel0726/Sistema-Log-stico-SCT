import 'dart:async';

/// R2.4: dependency plans for operational projections, not authorization.
/// Only already-published operational tables may trigger a private channel.
/// Unpublished joins and DELETEs are reconciled by authenticated SELECT.
/// Financial/receipt synchronization is deliberately not part of this plan.
abstract final class OperationalRealtimeDependencies {
  static const catalog = ['events', 'event_days'];
  static const detail = ['events'];
  static const days = ['events', 'event_days'];
  static const vehicles = ['vehicles', 'vehicle_stops', 'event_days'];
  static const passengers = ['event_passengers', 'event_days'];
  static const allocations = ['passenger_allocations', 'event_passengers'];
  static const checkIns = ['check_ins', 'event_days', 'passenger_allocations'];

  static const plans = <String, List<String>>{
    'catalog': catalog,
    'detail': detail,
    'days': days,
    'vehicles': vehicles,
    'passengers': passengers,
    'allocations': allocations,
    'checkIns': checkIns,
  };

  static const readOnlyDependencies = <String, List<String>>{
    'vehicles': ['vehicle_day_schedules'],
    'passengers': ['passenger_days', 'passage_passengers'],
    'allocations': ['passenger_days', 'operational_allocation_history'],
    'checkIns': ['operational_checkin_records'],
  };
}


/// Skip unchanged reads without swallowing recovery after an error.
/// Each invocation owns its fingerprint; no cross-user/global cache.
Stream<T> distinctOperationalSnapshots<T>(
  Stream<T> source, String Function(T) fingerprint,
) {
  String? previous;
  return source.transform(StreamTransformer<T,T>.fromHandlers(
    handleData: (value, sink) {
      final next = fingerprint(value);
      if (previous != next) {
        previous = next;
        sink.add(value);
      }
    },
    handleError: (error, stack, sink) {
      previous = null;
      sink.addError(error, stack);
    },
  ));
}
