import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/core/config/beta_in_app_only.dart';
import 'package:transport_logistics/data/notification_providers.dart';
import 'package:transport_logistics/data/push_client_providers.dart';
import 'package:transport_logistics/domain/repositories/notifications_repository.dart';
import 'package:transport_logistics/features/notifications/in_app_notification_lifecycle.dart';

class _FakeRepo extends NotificationsRepository {
  _FakeRepo()
      : super(
          userId: 'u',
          environmentId: 'e',
          checkScope: () {},
          readPage: (_, __) async => const [],
          markOne: (_) async => false,
          markThrough: (_) async => 0,
          changes: () => const Stream.empty(),
        );

  int reconciles = 0;

  @override
  bool get isCurrent => true;

  @override
  void requestReconciliation() {
    reconciles++;
  }
}

void main() {
  test('Beta suspends Push controller construction', () {
    expect(BetaInAppOnly.pushSuspended, isTrue);
  });

  testWidgets('in-app lifecycle reconciles without pushClientController', (tester) async {
    final repo = _FakeRepo();
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notificationsRepositoryProvider.overrideWith((_) => repo),
          pushClientControllerProvider.overrideWith((_) => null),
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
    expect(repo.reconciles, 0);
    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(repo.reconciles, 0);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(repo.reconciles, 1);
  });
}
