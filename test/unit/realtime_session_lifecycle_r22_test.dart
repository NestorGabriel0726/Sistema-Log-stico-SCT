import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/repositories/supabase_realtime.dart';

String token(String sessionId, int refresh) =>
    'header.${base64Url.encode(utf8.encode(jsonEncode({
      'session_id': sessionId,
      'iat': refresh,
    })))}.signature';

Future<void> flush() => Future<void>.delayed(Duration.zero);

void main() {
  test('R2.2 same Auth session survives normal JWT rotation', () {
    expect(
      SupabaseRealtimeHub.sessionStampForToken('user-a', token('s1', 1)),
      SupabaseRealtimeHub.sessionStampForToken('user-a', token('s1', 2)),
    );
  });

  test('R2.2 new login of the same account is a different session', () {
    expect(
      SupabaseRealtimeHub.sessionStampForToken('user-a', token('s1', 1)),
      isNot(SupabaseRealtimeHub.sessionStampForToken('user-a', token('s2', 1))),
    );
  });

  test('R2.2 different users never share a session stamp', () {
    expect(
      SupabaseRealtimeHub.sessionStampForToken('user-a', token('s1', 1)),
      isNot(SupabaseRealtimeHub.sessionStampForToken('user-b', token('s1', 1))),
    );
  });

  test('R2.2 unknown token format conservatively invalidates on replacement', () {
    expect(
      SupabaseRealtimeHub.sessionStampForToken('user-a', 'unknown-a'),
      isNot(SupabaseRealtimeHub.sessionStampForToken('user-a', 'unknown-b')),
    );
    expect(SupabaseRealtimeHub.sessionStamp(null), isNull);
  });

  test('R2.2 invalidation discards old in-flight values and ends refreshes', () async {
    final invalidations = StreamController<void>();
    final signals = StreamController<void>();
    final pending = Completer<int>();
    var requests = 0;
    var current = true;
    final values = <int>[];
    final errors = <Object>[];
    final done = Completer<void>();
    final subscription = watchRemoteSnapshots<int>(
      load: () {
        requests++;
        return pending.future;
      },
      signals: () => signals.stream,
      invalidations: invalidations.stream,
      isCurrent: () => current,
      interval: const Duration(days: 1),
    ).listen(values.add, onError: (Object error) => errors.add(error),
        onDone: done.complete);
    try {
      await flush();
      expect(requests, 1);
      current = false;
      invalidations.add(null);
      await done.future.timeout(const Duration(seconds: 2));
      pending.complete(42);
      await flush();
      expect(values, isEmpty);
      expect(errors, hasLength(1));
      expect(errors.single, isA<StateError>());
      expect(requests, 1);
    } finally {
      await subscription.cancel();
      await invalidations.close();
      await signals.close();
    }
  });

  test('R2.2 guard rejects obsolete response even before invalidation arrives', () async {
    final pending = Completer<int>();
    var current = true;
    final stream = watchRemoteSnapshots<int>(
      load: () => pending.future,
      isCurrent: () => current,
      interval: const Duration(days: 1),
    );
    final result = expectLater(stream, emitsInOrder([
      emitsError(isA<StateError>()),
      emitsDone,
    ]));
    await flush();
    current = false;
    pending.complete(99);
    await result;
  });

  test('R2.2 invalidated context cannot begin a new read', () async {
    var requests = 0;
    await expectLater(
      watchRemoteSnapshots<int>(
        load: () async => ++requests,
        isCurrent: () => false,
      ),
      emitsInOrder([emitsError(isA<StateError>()), emitsDone]),
    );
    expect(requests, 0);
  });
}
