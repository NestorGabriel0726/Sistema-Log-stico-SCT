import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/config/beta_in_app_only.dart';
import '../features/notifications/conditioned_android_fid_adapter.dart';
import '../features/notifications/push_client_controller.dart';
import 'device_proof_providers.dart';
import 'device_revocation_journal.dart';
import 'notification_providers.dart';
import 'operational_read_context.dart';

/// Explicit dependency injection for tests only. All normal builds remain
/// disabled, including Android/iOS/Web/Windows/macOS. No platform SDK installed.
/// I10: only `SCT_F4_CONDITIONED_ANDROID=true` on Android may select the
/// conditioned shell; default path stays [DisabledPushAdapter].
final simulatedPushAdapterProvider = Provider<SimulatedPushAdapter>((ref) =>
    resolveSimulatedPushAdapter(web: kIsWeb, target: defaultTargetPlatform));

final pushClientControllerProvider = Provider.autoDispose<PushClientController?>((ref) {
  // Beta in-app-only: never construct the Push controller; in-app reconcile
  // continues via [notificationsRepositoryProvider] independently.
  if (BetaInAppOnly.pushSuspended) return null;
  final scope = ref.watch(operationalReadScopeProvider);
  final repository = ref.watch(deviceProofRepositoryProvider);
  if (scope == null || repository == null) return null;
  final adapter = ref.watch(simulatedPushAdapterProvider);
  final notifications = ref.watch(notificationsRepositoryProvider);
  final lifecycle = WidgetsBinding.instance.lifecycleState;
  final controller = PushClientController(repository: repository, adapter: adapter,
    checkScope: scope.check,
    foreground: lifecycle == null || lifecycle == AppLifecycleState.resumed,
    reconcile: () { scope.check(); notifications?.requestReconciliation(); },
    retireOffline: () async {
      scope.check();
      await DeviceRevocationJournal.instance.retire(scope.stamp);
      // The journal blocks registration in this exact session. Best effort
      // remote close uses only the still-current SDK session.
      try {
        scope.check();
        await scope.client.rpc('close_notification_device_session').timeout(const Duration(seconds: 2));
      } catch (_) { /* no cross-session fallback; auth restoration reconciles */ }
    });
  ref.onDispose(controller.dispose);
  return controller;
});
