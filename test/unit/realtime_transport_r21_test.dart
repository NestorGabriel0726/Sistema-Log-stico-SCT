import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/data/repositories/supabase_realtime.dart';

void main() {
  test('R2.1 client publication allowlist excludes unpublished sensitive tables', () {
    expect(SupabaseRealtimeHub.publishedTables, {
      'events', 'event_days', 'vehicles', 'vehicle_stops', 'event_passengers',
      'passenger_allocations', 'check_ins', 'passages', 'payments', 'notifications',
    });
    for (final table in [
      'payment_receipts', 'payment_allocations', 'passage_passengers',
      'passenger_days', 'people', 'audit_logs', 'access_assignments',
      'congregation_members', 'notification_devices',
    ]) {
      expect(SupabaseRealtimeHub.publishedTables.contains(table), isFalse);
    }
  });

  test('R2.1 event filters target existing base-table columns only', () {
    const id = 'event-1';
    for (final table in [
      'event_days', 'vehicles', 'event_passengers', 'passages', 'notifications',
    ]) {
      final filter = SupabaseRealtimeHub.eventFilter(table, id)!;
      expect(filter.column, 'event_id', reason: table);
      expect(filter.type, PostgresChangeFilterType.eq);
      expect(filter.value, id);
    }
    expect(SupabaseRealtimeHub.eventFilter('events', id)!.column, 'id');
    for (final table in ['payments', 'vehicle_stops', 'passenger_allocations', 'check_ins', 'people']) {
      expect(SupabaseRealtimeHub.eventFilter(table, id), isNull, reason: table);
    }
    expect(SupabaseRealtimeHub.eventFilter('vehicles', null), isNull);
  });
}
