import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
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

  test('R44 fixed-origin barrier rejects changed lease even if both scopes are live', () {
    final client = SupabaseClient('http://127.0.0.1:54321', 'synthetic-anon-key');
    addTearDown(client.dispose);
    final owner = Object();
    OperationalReadScope scope(String user, String env, String session, int generation,
        {OperationalAuthorityEpoch? epoch}) => OperationalReadScope(
      client: client, environmentId: env, userId: user, stamp: (user, session),
      generation: generation, owner: owner, isCurrent: () => true,
      authority: epoch ?? OperationalAuthorityEpoch('$user:$env:$session:$generation'));
    final first = scope('a','env-a','sess-a',1);
    const value = AsyncData(7);
    expect(operationalScopedBarrierReady(value, origin: first, current: first), isTrue);
    for (final changed in [
      scope('b','env-a','sess-a',1,epoch:first.authority),
      scope('a','env-b','sess-a',1,epoch:first.authority),
      scope('a','env-a','sess-b',1,epoch:first.authority),
      scope('a','env-a','sess-a',2,epoch:first.authority),
      scope('a','env-a','sess-a',1),
    ]) {
      expect(operationalScopedBarrierReady(value, origin: first, current: changed), isFalse);
    }
    expect(operationalScopedBarrierReady(value, origin: first, current: null), isFalse);
    expect(operationalScopedBarrierReady(value, origin: first, current: first,
        matchesExpected: (v) => v == 8), isFalse);
    expect(operationalScopedBarrierReady(
        AsyncLoading<int>().copyWithPrevious(value), origin: first, current: first), isFalse);
    expect(operationalScopedBarrierReady(
        AsyncError<int>(StateError('x'), StackTrace.empty).copyWithPrevious(value),
        origin: first, current: first), isFalse);
    first.authority!.invalidate();
    expect(operationalScopedBarrierReady(value, origin: first, current: first), isFalse);
    final returned = scope('a','env-a','sess-a',3);
    expect(operationalScopedBarrierReady(value, origin: first, current: returned), isFalse);
    expect(operationalScopedBarrierReady(value, origin: returned, current: returned), isTrue);
  });

  test('R4 barrier correlates data to living scope account/session/env/generation', () async {
    final client = SupabaseClient('https://example.supabase.co', 'public-anon-key');
    addTearDown(client.dispose);
    final ownerA = Object();
    final ownerB = Object();
    final epochA = OperationalAuthorityEpoch('fp-a');
    final epochB = OperationalAuthorityEpoch('fp-b');
    var generation = 1;
    var env = 'env-a';
    var user = 'user-a';
    var liveStamp = stamp;
    OperationalReadScope scopeA() {
      final g = generation;
      final e = env;
      final u = user;
      final s = liveStamp;
      return OperationalReadScope(
        client: client,
        environmentId: e,
        userId: u,
        stamp: s,
        generation: g,
        owner: ownerA,
        authority: epochA,
        isCurrent: () =>
            generation == g && env == e && user == u && liveStamp == s && epochA.isCurrent,
      );
    }

    final a1 = scopeA();
    expect(
      operationalAsyncBarrierReady(
        const AsyncData(7),
        scope: a1,
        expectedUserId: 'user-a',
        expectedEnvironmentId: 'env-a',
        expectedStamp: stamp,
        expectedGeneration: 1,
        expectedOwner: ownerA,
        matchesExpected: (v) => v == 7,
      ),
      isTrue,
    );

    // Loading / error with previous value rejected.
    expect(
      operationalAsyncBarrierReady(
        AsyncLoading<int>().copyWithPrevious(const AsyncData(7)),
        scope: a1,
        expectedGeneration: 1,
      ),
      isFalse,
    );
    expect(
      operationalAsyncBarrierReady(
        AsyncError<int>(StateError('x'), StackTrace.empty)
            .copyWithPrevious(const AsyncData(7)),
        scope: a1,
        expectedGeneration: 1,
      ),
      isFalse,
    );

    // Foreign environment / account / session / generation / owner rejected.
    expect(
      operationalAsyncBarrierReady(
        const AsyncData(7),
        scope: a1,
        expectedEnvironmentId: 'env-b',
      ),
      isFalse,
    );
    expect(
      operationalAsyncBarrierReady(
        const AsyncData(7),
        scope: a1,
        expectedUserId: 'user-b',
      ),
      isFalse,
    );
    expect(
      operationalAsyncBarrierReady(
        const AsyncData(7),
        scope: a1,
        expectedStamp: ('user-a', 'other-session'),
      ),
      isFalse,
    );
    expect(
      operationalAsyncBarrierReady(
        const AsyncData(7),
        scope: a1,
        expectedGeneration: 99,
      ),
      isFalse,
    );
    expect(
      operationalAsyncBarrierReady(
        const AsyncData(7),
        scope: a1,
        expectedOwner: ownerB,
      ),
      isFalse,
    );

    // Revoked authority / obsolete generation (A→B→A new generation).
    epochA.invalidate();
    expect(
      operationalAsyncBarrierReady(
        const AsyncData(7),
        scope: a1,
        expectedGeneration: 1,
      ),
      isFalse,
    );
    generation = 2;
    env = 'env-b';
    user = 'user-b';
    liveStamp = ('user-b', 'sess-b');
    final b = OperationalReadScope(
      client: client,
      environmentId: env,
      userId: user,
      stamp: liveStamp,
      generation: generation,
      owner: ownerB,
      authority: epochB,
      isCurrent: () =>
          generation == 2 && env == 'env-b' && user == 'user-b' && epochB.isCurrent,
    );
    expect(
      operationalAsyncBarrierReady(
        const AsyncData(11),
        scope: b,
        expectedUserId: 'user-b',
        expectedEnvironmentId: 'env-b',
        expectedStamp: liveStamp,
        expectedGeneration: 2,
        expectedOwner: ownerB,
        matchesExpected: (v) => v == 11,
      ),
      isTrue,
    );
    // Return to A with generation 3 — generation 1 scope stays rejected.
    generation = 3;
    env = 'env-a';
    user = 'user-a';
    liveStamp = ('user-a', 'sess-a2');
    final epochA2 = OperationalAuthorityEpoch('fp-a2');
    final a3 = OperationalReadScope(
      client: client,
      environmentId: env,
      userId: user,
      stamp: liveStamp,
      generation: 3,
      owner: ownerA,
      authority: epochA2,
      isCurrent: () => generation == 3 && epochA2.isCurrent,
    );
    expect(
      operationalAsyncBarrierReady(
        const AsyncData(7),
        scope: a1,
        expectedGeneration: 1,
      ),
      isFalse,
    );
    expect(
      operationalAsyncBarrierReady(
        const AsyncData(13),
        scope: a3,
        expectedUserId: 'user-a',
        expectedEnvironmentId: 'env-a',
        expectedStamp: liveStamp,
        expectedGeneration: 3,
        expectedOwner: ownerA,
        matchesExpected: (v) => v == 13,
      ),
      isTrue,
    );
    // Lease disposal rejects further reads from that epoch.
    final lease = OperationalReadLease(a3)..dispose();
    var called = false;
    await expectLater(lease.read(() async {
      called = true;
      return 1;
    }), throwsStateError);
    expect(called, isFalse);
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
