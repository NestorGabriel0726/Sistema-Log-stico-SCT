import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/app/app.dart';
import 'package:transport_logistics/core/config/beta_in_app_only.dart';
import 'package:transport_logistics/data/notification_providers.dart';
import 'package:transport_logistics/data/push_client_providers.dart';
import 'package:transport_logistics/domain/repositories/notifications_repository.dart';
import 'package:transport_logistics/features/notifications/in_app_notification_lifecycle.dart';
import 'package:transport_logistics/features/notifications/push_client_controller.dart';
import 'package:transport_logistics/features/notifications/push_preferences.dart';

class _FakeRepo extends NotificationsRepository {
  _FakeRepo({this.current = true, this.label = 'A'})
      : super(
          userId: 'u',
          environmentId: 'e-$label',
          checkScope: () {},
          readPage: (_, __) async => const [],
          markOne: (_) async => false,
          markThrough: (_) async => 0,
          changes: () => const Stream.empty(),
        );

  int reconciles = 0;
  bool current;
  final String label;

  @override
  bool get isCurrent => current;

  @override
  void requestReconciliation() {
    reconciles++;
  }
}

final _repoSlot = StateProvider<_FakeRepo?>((_) => null);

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
    expect(PushClientAccessProbe.providerReads, greaterThan(0));
    expect(PushClientAccessProbe.suspendedShortCircuits, greaterThan(0));
    expect(PushClientAccessProbe.deliberateTestReads, 1);
    // Positive sensitivity: deliberate read is counted; adapter path unused.
    expect(PushClientAccessProbe.adapterResolves, 0);
  });

  testWidgets('TransportApp tree uses InAppNotificationLifecycleBoundary under Beta',
      (tester) async {
    expect(BetaInAppOnly.pushSuspended, isTrue);
    final beforeReads = PushClientAccessProbe.providerReads;
    final beforeConstruct = PushClientController.debugConstructionCount;
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    await tester.pumpWidget(const ProviderScope(child: TransportApp()));
    await tester.pumpAndSettle();
    expect(find.byType(InAppNotificationLifecycleBoundary), findsOneWidget);
    expect(find.byType(PushLifecycleBoundary), findsNothing);
    expect(PushClientController.debugConstructionCount, beforeConstruct);
    // Operational tree must not construct Push; any probe reads stay short-circuited.
    expect(PushClientAccessProbe.adapterResolves, 0);
    expect(PushClientController.debugConstructionCount, 0);
    expect(PushClientAccessProbe.providerReads, greaterThanOrEqualTo(beforeReads));
  });

  testWidgets('in-app lifecycle reconciles on resumed without Push construction',
      (tester) async {
    final repo = _FakeRepo();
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
    final stale = _FakeRepo(current: false);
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

  testWidgets('A→B→A authority transitions on the same active tree', (tester) async {
    final repoA = _FakeRepo(label: 'A');
    final repoB = _FakeRepo(label: 'B');
    final repoA2 = _FakeRepo(label: 'A2');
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
            return const InAppNotificationLifecycleBoundary(
              child: SizedBox(width: 1, height: 1),
            );
          },
        ),
      ),
    );
    // A: resume reconciles current env.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(repoA.reconciles, 1);
    expect(repoB.reconciles, 0);
    // Revocation: obsolete A no longer reconciles.
    repoA.current = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(repoA.reconciles, 1);
    // Switch to B on the same tree (no unmount of boundary).
    container.read(_repoSlot.notifier).state = repoB;
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(repoB.reconciles, 1);
    expect(repoA.reconciles, 1);
    // Return to a fresh A generation — obsolete A remains unused.
    container.read(_repoSlot.notifier).state = repoA2;
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(repoA2.reconciles, 1);
    expect(repoA.reconciles, 1);
    expect(repoB.reconciles, 1);
    expect(PushClientController.debugConstructionCount, 0);
    expect(PushClientAccessProbe.adapterResolves, 0);
  });

  testWidgets('observer removed after dispose; obsolete repo not reused', (tester) async {
    final first = _FakeRepo();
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
    final second = _FakeRepo();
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
