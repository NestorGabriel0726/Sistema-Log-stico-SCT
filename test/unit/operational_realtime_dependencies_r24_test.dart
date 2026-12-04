import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/repositories/operational_realtime_dependencies.dart';
import 'package:transport_logistics/data/repositories/supabase_realtime.dart';
import 'package:transport_logistics/data/operational_read_context.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';

Future<void> flush() => Future<void>.delayed(Duration.zero);

void main() {
  test('R2.4 plans use only published operational tables and no financial payload', () {
    for (final plan in OperationalRealtimeDependencies.plans.values) {
      expect(plan.toSet().length, plan.length);
      expect(SupabaseRealtimeHub.publishedTables.containsAll(plan), isTrue);
      expect(plan, isNot(contains('payments')));
      expect(plan, isNot(contains('passages')));
      expect(plan, isNot(contains('notifications')));
    }
    for (final dependencies in OperationalRealtimeDependencies.readOnlyDependencies.values) {
      expect(dependencies.any(SupabaseRealtimeHub.publishedTables.contains), isFalse);
    }
    expect(SupabaseRealtimeHub.channelOptions.private, isTrue);
    expect(SupabaseRealtimeHub.channelOptions.replicationReady, isTrue);
  });

  test('R2.4 event day, stop and passenger relationship invalidations are explicit', () {
    final plans = OperationalRealtimeDependencies.plans;
    expect(plans['days'], containsAll(['events','event_days']));
    expect(plans['vehicles'], containsAll(['vehicles','vehicle_stops','event_days']));
    expect(plans['passengers'], containsAll(['event_passengers','event_days']));
    expect(plans['allocations'], containsAll(['passenger_allocations','event_passengers']));
    expect(plans['checkIns'], containsAll(['check_ins','event_days','passenger_allocations']));
  });

  test('R2.4 dependencies use only valid event filters', () {
    for (final table in ['event_days','event_passengers','vehicles']) {
      expect(SupabaseRealtimeHub.eventFilter(table,'a')?.column, 'event_id');
    }
    expect(SupabaseRealtimeHub.eventFilter('events','a')?.column, 'id');
    for (final table in ['vehicle_stops','passenger_allocations','check_ins']) {
      expect(SupabaseRealtimeHub.eventFilter(table,'a'), isNull);
    }
  });

  test('R2.4 deduplicates identical snapshots but recovers identical data after errors', () async {
    final source = StreamController<int>();
    final received = <Object>[];
    final sub = distinctOperationalSnapshots(source.stream, (n) => '$n')
        .listen(received.add, onError: (Object _) => received.add('error'));
    source.add(1);
    source.add(1);
    source.addError(StateError('read failure'));
    source.add(1);
    source.add(2);
    source.add(2);
    await flush();
    expect(received, [1,'error',1,2]);
    await sub.cancel();
    await source.close();
  });

  test('R2.4 independent projection fingerprints do not suppress another scope', () async {
    final first = distinctOperationalSnapshots(Stream.fromIterable([7,7]), (n) => '$n');
    final second = distinctOperationalSnapshots(Stream.fromIterable([7,7]), (n) => '$n');
    expect(await first.toList(), [7]);
    expect(await second.toList(), [7]);
  });

  test('R2.4 FutureProvider bridge receives updates, fails closed and recovers', () async {
    final input = StreamController<int>();
    final live = StreamProvider<int>((ref) =>
        distinctOperationalSnapshots(input.stream,(n) => '$n'));
    final bridge = FutureProvider<int>((ref) =>
        operationalSnapshotValue(ref.watch(live), () => ref.watch(live.future)));
    final container = ProviderContainer();
    final keep = container.listen(bridge, (_, __) {});
    try {
      final first = container.read(bridge.future);
      input.add(1);
      expect(await first, 1);
      input.add(2);
      await flush();
      await container.pump();
      expect(await container.read(bridge.future), 2);
      input.addError(StateError('read failed'));
      await flush();
      await container.pump();
      final failed = withoutObsoleteOperationalData(container.read(bridge));
      expect(failed.hasError, isTrue);
      expect(failed.hasValue, isFalse);
      input.add(2);
      await flush();
      await container.pump();
      expect(await container.read(bridge.future), 2);
    } finally {
      keep.close();
      container.dispose();
      await input.close();
    }
  });
}
