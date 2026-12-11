import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/data/operational_read_context.dart';
import 'package:transport_logistics/domain/identity_models.dart';

const a = EnvironmentMembership(environmentId: 'a', name: 'A', city: '', state: '', role: EnvironmentRole.member);
const b = EnvironmentMembership(environmentId: 'b', name: 'B', city: '', state: '', role: EnvironmentRole.member);
const user = AuthAccount(id: 'u', fullName: '', email: '');
const stamp = ('u', 'session1');

IdentitySession session({EnvironmentMembership? selected = a, Object? authStamp = stamp,
  AuthAccount? account = user, List<EnvironmentMembership> memberships = const [a,b],
  bool restoring = false}) => IdentitySession(account: account, memberships: memberships,
      selectedEnvironment: selected, authSessionStamp: authStamp, restoring: restoring);

void main() {
  test('R2.2-C/D only explicit active membership is selected', () {
    expect(selectedOperationalEnvironment(session(), stamp, switching: false), 'a');
    expect(selectedOperationalEnvironment(session(selected: b), stamp, switching: false), 'b');
    expect(selectedOperationalEnvironment(session(selected: null), stamp, switching: false), isNull);
    expect(selectedOperationalEnvironment(session(memberships: [b]), stamp, switching: false), isNull);
    expect(selectedOperationalEnvironment(session(), stamp, switching: true), isNull);
    expect(selectedOperationalEnvironment(session(restoring: true), stamp, switching: false), isNull);
  });

  test('R2.2-C/D old account and old session cannot select a scope', () {
    expect(selectedOperationalEnvironment(session(), ('u','session2'), switching: false), isNull);
    expect(selectedOperationalEnvironment(session(), ('other','session1'), switching: false), isNull);
    expect(selectedOperationalEnvironment(session(), null, switching: false), isNull);
    expect(selectedOperationalEnvironment(session(account: null), stamp, switching: false), isNull);
  });

  test('R2.2-C/D no previous AsyncValue data on loading or error', () {
    // Obtain actual Riverpod refresh values, not a hand-built approximation.
    final trigger = StateProvider<int>((_) => 0);
    final pending = Completer<int>();
    final source = FutureProvider<int>((ref) async {
      if (ref.watch(trigger) == 0) return 1;
      return pending.future;
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final sub = container.listen(source, (_, __) {});
    addTearDown(sub.close);
    return () async {
      expect(await container.read(source.future), 1);
      container.read(trigger.notifier).state = 1;
      final loading = withoutObsoleteOperationalData(container.read(source));
      expect(loading.isLoading, isTrue);
      expect(loading.hasValue, isFalse);
      // R4 barrier negative: stale previous value must not pass ready gate.
      expect(loading.hasValue && !loading.isLoading && !loading.hasError, isFalse);
      final failed = expectLater(container.read(source.future), throwsStateError);
      pending.completeError(StateError('blocked'));
      await failed;
      final error = withoutObsoleteOperationalData(container.read(source));
      expect(error.hasError, isTrue);
      expect(error.hasValue, isFalse);
      expect(error.hasValue && !error.isLoading && !error.hasError, isFalse);
    }();
  });

  test('R4 barrier rejects stale AsyncValue under loading and error', () {
    final ready = withoutObsoleteOperationalData(const AsyncData(7));
    expect(ready.hasValue && !ready.isLoading && !ready.hasError, isTrue);
    expect(ready.requireValue, 7);
    final loading = withoutObsoleteOperationalData(
      AsyncLoading<int>().copyWithPrevious(const AsyncData(7)),
    );
    expect(loading.isLoading, isTrue);
    expect(loading.hasValue, isFalse);
    final errored = withoutObsoleteOperationalData(
      AsyncError<int>(StateError('stale'), StackTrace.empty)
          .copyWithPrevious(const AsyncData(7)),
    );
    expect(errored.hasError, isTrue);
    expect(errored.hasValue, isFalse);
  });

  test('R4 shared authority predicate requires ready value and living authority', () {
    var authority = true;
    expect(
      operationalAsyncBarrierReady(
        const AsyncData(7),
        authorityCurrent: () => authority,
        matchesExpected: (v) => v == 7,
      ),
      isTrue,
    );
    expect(
      operationalAsyncBarrierReady(
        const AsyncData(7),
        authorityCurrent: () => false,
      ),
      isFalse,
    );
    authority = true;
    expect(
      operationalAsyncBarrierReady(
        AsyncLoading<int>().copyWithPrevious(const AsyncData(7)),
        authorityCurrent: () => authority,
      ),
      isFalse,
    );
    expect(
      operationalAsyncBarrierReady(
        AsyncError<int>(StateError('x'), StackTrace.empty)
            .copyWithPrevious(const AsyncData(7)),
        authorityCurrent: () => authority,
      ),
      isFalse,
    );
    expect(
      operationalAsyncBarrierReady(
        const AsyncData(7),
        authorityCurrent: () => authority,
        matchesExpected: (v) => v == 99,
      ),
      isFalse,
    );
  });

  test('R2.2-C/D late results rejected after environment generation or disposal', () async {
    final client = SupabaseClient('https://example.supabase.co', 'public-anon-key');
    addTearDown(client.dispose);
    final owner = Object();
    var generation = 1;
    OperationalReadScope scope() {
      final g = generation;
      return OperationalReadScope(client: client, environmentId: 'a', userId: 'u',
          stamp: stamp, generation: g, owner: owner, isCurrent: () => generation == g);
    }
    final first = scope();
    final pending = Completer<int>();
    final started = Completer<void>();
    final lease = OperationalReadLease(first);
    final old = lease.read(() { started.complete(); return pending.future; });
    final rejection = expectLater(old, throwsStateError);
    await started.future;
    generation++;
    expect(scope(), isNot(first)); // returning to A cannot revive generation 1
    pending.complete(7);
    await rejection;
    final disposed = OperationalReadLease(scope())..dispose();
    var called = false;
    await expectLater(disposed.read(() async { called = true; return 1; }), throwsStateError);
    expect(called, isFalse);
  });
}
