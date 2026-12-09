import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/data/operational_read_context.dart';
import 'package:transport_logistics/data/repositories/supabase_realtime.dart';

Future<void> flush() => Future<void>.delayed(Duration.zero);
Future<void> until(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('Recovery did not converge');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _Channel {
  late void Function(RealtimeSubscribeStatus) status;
  late void Function() change;
}

class _Harness {
  final channels = <_Channel>[];
  final registered = <_Channel>{};
  var current = true;
  var signals = 0;
  var unavailable = 0;
  var removalAllowed = true;
  late final slot = RecoveringPrivateChannel<_Channel>(
    isCurrent: () => current,
    create: () {
      final channel = _Channel();
      channels.add(channel);
      registered.add(channel);
      return channel;
    },
    subscribe: (channel, status, change) {
      channel.status = status;
      channel.change = change;
    },
    remove: (channel) async {
      if (!removalAllowed) return false;
      registered.remove(channel);
      return true;
    },
    onSignal: () => signals++,
    onUnavailable: () => unavailable++,
    retryDelay: (_) => const Duration(milliseconds: 20),
  );
}

void main() {
  test('R2.3 SDK rejoin cancels scheduled replacement and triggers reconciliation', () async {
    final h = _Harness();
    addTearDown(h.slot.dispose);
    h.slot.start();
    final first = h.channels.single;
    first.change();
    expect(h.signals, 0);
    first.status(RealtimeSubscribeStatus.subscribed);
    expect(h.signals, 1);
    first.status(RealtimeSubscribeStatus.channelError);
    first.status(RealtimeSubscribeStatus.timedOut);
    first.change();
    expect(h.unavailable, 1);
    expect(h.signals, 1);
    first.status(RealtimeSubscribeStatus.subscribed);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(h.channels, hasLength(1));
    expect(h.signals, 2);
    first.change();
    expect(h.signals, 3);
  });

  test('R2.3 permanent close recreates only the owned channel and ignores old callbacks', () async {
    final h = _Harness();
    addTearDown(h.slot.dispose);
    h.slot.start();
    final first = h.channels.single;
    first.status(RealtimeSubscribeStatus.subscribed);
    first.status(RealtimeSubscribeStatus.closed);
    await until(() => h.channels.length == 2);
    expect(h.registered, hasLength(1));
    first.status(RealtimeSubscribeStatus.subscribed);
    first.change();
    expect(h.signals, 1);
    h.channels.last.status(RealtimeSubscribeStatus.subscribed);
    expect(h.signals, 2);
  });

  test('R2.3 failed removal never duplicates an owned subscription', () async {
    final h = _Harness();
    addTearDown(h.slot.dispose);
    h.slot.start();
    h.removalAllowed = false;
    h.channels.single.status(RealtimeSubscribeStatus.closed);
    await Future<void>.delayed(const Duration(milliseconds: 90));
    expect(h.channels, hasLength(1));
    expect(h.registered, hasLength(1));
    h.removalAllowed = true;
    await until(() => h.channels.length == 2);
    expect(h.registered, hasLength(1));
  });

  test('R2.3 cancellation and session invalidation prevent retries', () async {
    final h = _Harness();
    h.slot.start();
    h.channels.single.status(RealtimeSubscribeStatus.timedOut);
    h.current = false;
    await h.slot.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(h.channels, hasLength(1));
    expect(h.registered, isEmpty);
    h.channels.single.status(RealtimeSubscribeStatus.subscribed);
    expect(h.signals, 0);
  });

  test('R2.3 retry delay is bounded and resets only after subscribed', () {
    expect(RecoveringPrivateChannel.defaultRetryDelay(0), const Duration(seconds: 5));
    expect(RecoveringPrivateChannel.defaultRetryDelay(2), const Duration(seconds: 20));
    expect(RecoveringPrivateChannel.defaultRetryDelay(999), const Duration(seconds: 60));
  });

  test('R2.3 transport loss retires in-flight snapshot and reconciles without CDC', () async {
    final signals = StreamController<void>();
    final requests = <Completer<int>>[];
    final values = <int>[];
    final sub = watchRemoteSnapshots<int>(
      signals: () => signals.stream,
      interval: const Duration(days: 1),
      load: () {
        final request = Completer<int>();
        requests.add(request);
        return request.future;
      },
    ).listen(values.add);
    try {
      await flush();
      signals.addError(StateError('synthetic transport loss'));
      await flush();
      requests.first.complete(1);
      await until(() => requests.length == 2);
      expect(values, isEmpty);
      requests.last.complete(2);
      await flush();
      expect(values, [2]);
    } finally {
      await sub.cancel();
      await signals.close();
    }
  });

  test('R2.3 timed-out read recovers and discards its late result', () async {
    final old = Completer<int>();
    var calls = 0;
    final values = <int>[];
    final errors = <Object>[];
    final sub = watchRemoteSnapshots<int>(
      interval: const Duration(milliseconds: 40),
      readTimeout: const Duration(milliseconds: 20),
      load: () => ++calls == 1 ? old.future : Future.value(2),
    ).listen(values.add, onError: (Object e) => errors.add(e));
    try {
      await until(() => values.contains(2));
      expect(errors, contains(isA<TimeoutException>()));
      old.complete(1);
      await flush();
      expect(values, isNot(contains(1)));
    } finally {
      await sub.cancel();
    }
  });

  test('R2.3 scoped stream recovers initial validation and nonterminal read error', () async {
    final upstream = StreamController<int>();
    final stops = <void Function()>{};
    var validations = 0;
    var opens = 0;
    final values = <int>[];
    final errors = <Object>[];
    final sub = watchRecoveringScopedStream<int>(
      open: () { opens++; return upstream.stream; },
      validate: () async {
        if (++validations == 1) throw StateError('offline');
      },
      isCurrent: () => true,
      registerStop: stops.add, unregisterStop: stops.remove,
      retryInterval: const Duration(milliseconds: 20),
    ).listen(values.add, onError: (Object e) => errors.add(e));
    try {
      await until(() => opens == 1);
      expect(errors, hasLength(1));
      upstream.add(1);
      await until(() => values.contains(1));
      upstream.addError(StateError('lost REST'));
      upstream.add(2);
      await until(() => values.contains(2));
      expect(errors, hasLength(2));
      expect(opens, 1);
    } finally {
      await sub.cancel();
      await upstream.close();
      expect(stops, isEmpty);
    }
  });

  test('R2.3 obsolete environment cannot reopen a failed scoped stream', () async {
    var current = true;
    var opens = 0;
    var attempts = 0;
    final stops = <void Function()>{};
    final sub = watchRecoveringScopedStream<int>(
      open: () { opens++; return Stream.value(1); },
      validate: () async { attempts++; throw StateError('offline'); },
      isCurrent: () => current,
      registerStop: stops.add, unregisterStop: stops.remove,
      retryInterval: const Duration(milliseconds: 20),
    ).listen((_) => fail('Obsolete data'), onError: (Object _) {});
    try {
      await until(() => attempts == 1);
      current = false;
      for (final stop in List.of(stops)) { stop(); }
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(attempts, 1);
      expect(opens, 0);
      expect(stops, isEmpty);
    } finally {
      await sub.cancel();
    }
  });

  test('R4.2B-4 opted-in CDC retires an in-flight graph and coalesces refresh', () async {
    final signals = StreamController<void>();
    final requests = <Completer<int>>[];
    final values = <int>[];
    final errors = <Object>[];
    final sub = watchRemoteSnapshots<int>(
      signals: () => signals.stream,
      interval: const Duration(days: 1),
      discardOnSignal: true,
      load: () {
        final request = Completer<int>();
        requests.add(request);
        return request.future;
      },
    ).listen(values.add, onError: (Object e) => errors.add(e));
    try {
      await until(() => requests.length == 1);
      signals.add(null);
      signals.add(null);
      await flush();
      requests.first.complete(1);
      await until(() => requests.length == 2);
      expect(values, isEmpty);
      expect(errors, isEmpty);
      requests.last.complete(2);
      await until(() => values.isNotEmpty);
      expect(values, [2]);
    } finally {
      await sub.cancel();
      await signals.close();
    }
  });
}
