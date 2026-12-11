import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/operational_read_context.dart';
import 'package:transport_logistics/app/app.dart';
import 'package:transport_logistics/core/config/beta_in_app_only.dart';
import 'package:transport_logistics/data/notification_providers.dart';
import 'package:transport_logistics/data/push_client_providers.dart';
import 'package:transport_logistics/domain/repositories/notifications_repository.dart';
import 'package:transport_logistics/features/notifications/in_app_notification_lifecycle.dart';
import 'package:transport_logistics/features/notifications/push_client_controller.dart';
import 'package:transport_logistics/features/notifications/push_preferences.dart';

/// Blocks synthetic SDK traffic immediately — no TCP wait to a dead localhost.
class _FailFastHttpClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    return Future.error(
      StateError('synthetic transport blocked: ${request.method} ${request.url}'),
      StackTrace.current,
    );
  }
}

/// Ban dart:io sockets at the override layer (defense beyond package:http).
class _FailFastHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context)
      ..connectionTimeout = const Duration(milliseconds: 50)
      ..idleTimeout = const Duration(milliseconds: 50)
      ..connectionFactory = (Uri url, String? proxyHost, int? proxyPort) {
        throw StateError('synthetic dart:io socket blocked: $url');
      };
    return client;
  }
}

class _Alive {
  _Alive(this.value);
  bool value;
}

/// Fake that exercises the real [NotificationsRepository.check]/[isCurrent]
/// path via [checkScope] invalidation (not a parallel boolean-only stub).
class _FakeRepo extends NotificationsRepository {
  _FakeRepo._({
    required this.accountId,
    required this.envId,
    required this.sessionStamp,
    required this.generation,
    required _Alive alive,
  })  : _alive = alive,
        super(
          userId: accountId,
          environmentId: envId,
          checkScope: () {
            if (!alive.value) {
              throw StateError('Contexto de notificações revogado.');
            }
          },
          readPage: (_, __) async => const [],
          markOne: (_) async => false,
          markThrough: (_) async => 0,
          changes: () => const Stream.empty(),
        );

  factory _FakeRepo({
    required String accountId,
    required String environmentId,
    required Object sessionStamp,
    required int generation,
    bool current = true,
  }) {
    return _FakeRepo._(
      accountId: accountId,
      envId: environmentId,
      sessionStamp: sessionStamp,
      generation: generation,
      alive: _Alive(current),
    );
  }

  int reconciles = 0;
  final _Alive _alive;
  final String accountId;
  final String envId;
  final Object sessionStamp;
  final int generation;

  set current(bool value) => _alive.value = value;

  /// Real repository invalidation: checkScope throws → isCurrent false.
  void revokeAuthority() => current = false;

  @override
  void requestReconciliation() {
    // Real path: check()/isCurrent gate, then wake.
    super.requestReconciliation();
    reconciles++;
  }
}

final _repoSlot = StateProvider<_FakeRepo?>((_) => null);

/// Operational widget that intentionally watches Push — probe must detect it.
class _PushWatchingOperationalLeaf extends ConsumerWidget {
  const _PushWatchingOperationalLeaf();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(pushClientControllerProvider);
    return const SizedBox(width: 1, height: 1);
  }
}

void main() {
  setUp(() {
    PushClientController.debugConstructionCount = 0;
    PushClientAccessProbe.reset();
  });

  test('Beta suspends Push controller construction', () {
    expect(BetaInAppOnly.pushSuspended, isTrue);
  });

  test('pushClientControllerProvider returns null without constructing controller', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    PushClientAccessProbe.noteDeliberateTestRead();
    expect(container.read(pushClientControllerProvider), isNull);
    expect(PushClientController.debugConstructionCount, 0);
    expect(PushClientAccessProbe.providerReads, 1);
    expect(PushClientAccessProbe.suspendedShortCircuits, 1);
    expect(PushClientAccessProbe.deliberateTestReads, 1);
    expect(PushClientAccessProbe.adapterResolves, 0);
  });

  testWidgets('TransportApp tree has zero new Push provider access under Beta',
      (tester) async {
    expect(BetaInAppOnly.pushSuspended, isTrue);
    PushClientAccessProbe.reset();
    final beforeReads = PushClientAccessProbe.providerReads;
    final beforeShort = PushClientAccessProbe.suspendedShortCircuits;
    final beforeAdapters = PushClientAccessProbe.adapterResolves;
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    await tester.pumpWidget(const ProviderScope(child: TransportApp()));
    await tester.pumpAndSettle();
    expect(find.byType(InAppNotificationLifecycleBoundary), findsOneWidget);
    expect(find.byType(PushLifecycleBoundary), findsNothing);
    expect(PushClientController.debugConstructionCount, 0);
    expect(PushClientAccessProbe.providerReads, beforeReads);
    expect(PushClientAccessProbe.suspendedShortCircuits, beforeShort);
    expect(PushClientAccessProbe.adapterResolves, beforeAdapters);
  });

  testWidgets('intentional Push dependency on operational tree is detected',
      (tester) async {
    PushClientAccessProbe.reset();
    await tester.pumpWidget(
      const ProviderScope(
        child: InAppNotificationLifecycleBoundary(
          child: _PushWatchingOperationalLeaf(),
        ),
      ),
    );
    await tester.pump();
    expect(PushClientAccessProbe.providerReads, greaterThan(0));
    expect(PushClientAccessProbe.suspendedShortCircuits, greaterThan(0));
    expect(PushClientController.debugConstructionCount, 0);
    expect(PushClientAccessProbe.adapterResolves, 0);
  });

  testWidgets('in-app lifecycle reconciles on resumed without Push construction',
      (tester) async {
    final repo = _FakeRepo(
      accountId: 'acct-a',
      environmentId: 'env-a',
      sessionStamp: ('acct-a', 'sess-a'),
      generation: 1,
    );
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notificationsRepositoryProvider.overrideWith((_) => repo),
        ],
        child: Consumer(
          builder: (context, ref, _) {
            container = ProviderScope.containerOf(context);
            return const InAppNotificationLifecycleBoundary(
              child: SizedBox(width: 1, height: 1),
            );
          },
        ),
      ),
    );
    PushClientAccessProbe.noteDeliberateTestRead();
    expect(container.read(pushClientControllerProvider), isNull);
    expect(PushClientController.debugConstructionCount, 0);
    expect(repo.reconciles, 0);
    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(repo.reconciles, 0);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(repo.reconciles, 1);
    expect(PushClientController.debugConstructionCount, 0);
  });

  testWidgets('no reconcile when repository missing or authority invalid', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notificationsRepositoryProvider.overrideWith((_) => null),
        ],
        child: const InAppNotificationLifecycleBoundary(
          child: SizedBox(width: 1, height: 1),
        ),
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    final stale = _FakeRepo(
      accountId: 'acct-stale',
      environmentId: 'env-stale',
      sessionStamp: ('acct-stale', 'sess-stale'),
      generation: 1,
      current: false,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notificationsRepositoryProvider.overrideWith((_) => stale),
        ],
        child: const InAppNotificationLifecycleBoundary(
          child: SizedBox(width: 1, height: 1),
        ),
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(stale.reconciles, 0);
  });

  testWidgets('A→B→A with distinct account/session/env/generation on same tree',
      (tester) async {
    final repoA = _FakeRepo(
      accountId: 'acct-a',
      environmentId: 'env-a',
      sessionStamp: ('acct-a', 'sess-1'),
      generation: 1,
    );
    final repoB = _FakeRepo(
      accountId: 'acct-b',
      environmentId: 'env-b',
      sessionStamp: ('acct-b', 'sess-2'),
      generation: 2,
    );
    final repoA2 = _FakeRepo(
      accountId: 'acct-a',
      environmentId: 'env-a',
      sessionStamp: ('acct-a', 'sess-3'),
      generation: 3,
    );
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          _repoSlot.overrideWith((ref) => repoA),
          notificationsRepositoryProvider.overrideWith(
            (ref) => ref.watch(_repoSlot),
          ),
        ],
        child: Consumer(
          builder: (context, ref, _) {
            container = ProviderScope.containerOf(context);
            // Keep the in-app lease alive; invalidate when identity slot changes.
            ref.watch(_repoSlot);
            return const InAppNotificationLifecycleBoundary(
              child: SizedBox(width: 1, height: 1),
            );
          },
        ),
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(repoA.reconciles, 1);
    expect(repoB.reconciles, 0);
    // Revoke A authority via real checkScope invalidation.
    repoA.revokeAuthority();
    expect(repoA.isCurrent, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(repoA.reconciles, 1);
    // Switch identity: different account/session/env/generation.
    container.read(_repoSlot.notifier).state = repoB;
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(repoB.reconciles, 1);
    expect(repoA.reconciles, 1);
    expect(identical(container.read(notificationsRepositoryProvider), repoB), isTrue);
    // Return to A with a new session/generation — obsolete A unused.
    container.read(_repoSlot.notifier).state = repoA2;
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(repoA2.reconciles, 1);
    expect(repoA.reconciles, 1);
    expect(repoB.reconciles, 1);
    expect(repoA.accountId, isNot(repoB.accountId));
    expect(repoA.envId, isNot(repoB.envId));
    expect(repoA.sessionStamp, isNot(repoA2.sessionStamp));
    expect(repoA.generation, lessThan(repoA2.generation));
    expect(repoA2.accountId, repoA.accountId);
    expect(repoA2.envId, repoA.envId);
    expect(PushClientController.debugConstructionCount, 0);
    expect(PushClientAccessProbe.adapterResolves, 0);
  });

  testWidgets('real notification provider retires scope leases on one mounted boundary',
      (tester) async {
    // Only upstream identity selection is a fixture. Repository factory,
    // provider invalidation, disposal, epoch and lifecycle are production code.
    // Keep SDK async work outside the widget binding's fake clock.
    // Awaiting a real SDK shutdown (or a fake-clock timeout) in the widget
    // zone can deadlock because no pump advances that clock while awaiting it.
    const phaseLog = bool.fromEnvironment('SCT_PHASE_LOG');
    void phase(String label) {
      if (phaseLog) {
        // ignore: avoid_print
        print('PHASE $label ${DateTime.now().toIso8601String()}');
      }
    }
    var transportHits = 0;
    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _FailFastHttpOverrides();
    addTearDown(() => HttpOverrides.global = previousOverrides);
    final httpClient = _FailFastHttpClient();
    phase('before_client_ctor');
    final createdClient = await tester.runAsync(() async => SupabaseClient(
      'http://127.0.0.1:54321',
      'synthetic-anon-key',
      httpClient: httpClient,
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      postgrestOptions: const PostgrestClientOptions(
        retryEnabled: false,
        requestTimeout: Duration(milliseconds: 200),
      ),
      realtimeClientOptions: RealtimeClientOptions(
        timeout: const Duration(milliseconds: 200),
        connectionCloseTimeout: const Duration(milliseconds: 200),
        disconnectOnEmptyChannelsAfter: Duration.zero,
        transport: (url, _) {
          transportHits++;
          throw StateError('synthetic realtime blocked: $url');
        },
      ),
    ));
    phase('after_client_ctor transportHits=$transportHits');
    expect(createdClient, isNotNull, reason: 'synthetic SDK must initialize');
    final client = createdClient!;
    var unmounted = false;
    try {
      final owner = Object();
      final slot = StateProvider<OperationalReadScope?>((_) => null);
      OperationalReadScope makeScope(String user, String env, String session, int generation) =>
          OperationalReadScope(
            client: client, environmentId: env, userId: user,
            stamp: (user, session), generation: generation, owner: owner,
            authority: OperationalAuthorityEpoch('$user:$env:$session:$generation'),
            isCurrent: () => true,
          );
      late ProviderContainer container;
      phase('before_pumpWidget');
      await tester.pumpWidget(ProviderScope(
        overrides: [operationalReadScopeProvider.overrideWith((ref) => ref.watch(slot))],
        child: Consumer(builder: (context, ref, _) {
          container = ProviderScope.containerOf(context);
          return const InAppNotificationLifecycleBoundary(child: SizedBox.shrink());
        }),
      ));
      phase('after_pumpWidget');
      final boundary = find.byType(InAppNotificationLifecycleBoundary);
      final mounted = tester.state(boundary);
      Future<NotificationsRepository> select(OperationalReadScope scope) async {
        phase('select_begin ${scope.userId}/${scope.environmentId}/g${scope.generation}');
        container.read(slot.notifier).state = scope;
        await tester.pump();
        expect(tester.state(boundary), same(mounted));
        final repo = container.read(notificationsRepositoryProvider)!;
        expect(repo.userId, scope.userId);
        expect(repo.environmentId, scope.environmentId);
        expect(repo.isCurrent, isTrue);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump(Duration.zero);
        phase('select_end ${scope.userId}/${scope.environmentId}/g${scope.generation}');
        return repo;
      }
      final a = makeScope('a', 'env-a', 'session-a', 1);
      final repoA = await select(a);
      phase('after_first_select');
      a.authority!.invalidate();
      expect(repoA.isCurrent, isFalse);
      phase('after_invalidate');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(Duration.zero);
      expect(tester.takeException(), isNull);
      final otherEnv = await select(makeScope('a', 'env-b', 'session-a', 2));
      expect(otherEnv, isNot(same(repoA)));
      expect(repoA.isCurrent, isFalse);
      final otherAccount = await select(makeScope('b', 'env-b', 'session-b', 3));
      expect(otherEnv.isCurrent, isFalse);
      final returned = await select(makeScope('a', 'env-a', 'session-a2', 4));
      expect(otherAccount.isCurrent, isFalse);
      expect(repoA.isCurrent, isFalse);
      expect(returned, isNot(same(repoA)));
      expect(PushClientAccessProbe.providerReads, 0);
      expect(PushClientAccessProbe.adapterResolves, 0);
      expect(PushClientController.debugConstructionCount, 0);
      phase('before_unmount');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
      unmounted = true;
      expect(returned.isCurrent, isFalse);
      phase('after_unmount');
    } finally {
      try {
        if (!unmounted) {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(Duration.zero);
        }
      } finally {
        phase('before_dispose transportHits=$transportHits');
        final disposed = await tester.runAsync(() async {
          try {
            client.auth.stopAutoRefresh();
            // Keep the existing two-second teardown bound, but never swallow
            // a timeout: successful completion must mean the SDK disposed.
            await client.dispose().timeout(const Duration(seconds: 2));
            return true;
          } finally {
            httpClient.close();
          }
        });
        phase('after_dispose disposed=$disposed transportHits=$transportHits');
        expect(disposed, isTrue, reason: 'SDK disposal must complete');
      }
    }
  });

  testWidgets('observer removed after dispose; obsolete repo not reused', (tester) async {
    final first = _FakeRepo(
      accountId: 'acct-1',
      environmentId: 'env-1',
      sessionStamp: ('acct-1', 'sess-1'),
      generation: 1,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notificationsRepositoryProvider.overrideWith((_) => first),
        ],
        child: const InAppNotificationLifecycleBoundary(
          child: SizedBox(width: 1, height: 1),
        ),
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(first.reconciles, 0);
    final second = _FakeRepo(
      accountId: 'acct-2',
      environmentId: 'env-2',
      sessionStamp: ('acct-2', 'sess-2'),
      generation: 2,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notificationsRepositoryProvider.overrideWith((_) => second),
        ],
        child: const InAppNotificationLifecycleBoundary(
          child: SizedBox(width: 1, height: 1),
        ),
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(second.reconciles, 1);
    expect(first.reconciles, 0);
  });

  testWidgets('Push preferences stay hidden under Beta suspension', (tester) async {
    expect(BetaInAppOnly.pushSuspended, isTrue);
    await tester.pumpWidget(
      const ProviderScope(child: Directionality(
        textDirection: TextDirection.ltr,
        child: PushPreferencesButton(),
      )),
    );
    expect(find.byKey(const Key('push-preferences')), findsNothing);
    expect(PushClientController.debugConstructionCount, 0);
  });
}
