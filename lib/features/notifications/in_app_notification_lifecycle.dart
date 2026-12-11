import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/notification_providers.dart';

/// Beta in-app-only: reconcile notification snapshots on lifecycle resume
/// without constructing or watching [pushClientControllerProvider].
class InAppNotificationLifecycleBoundary extends ConsumerStatefulWidget {
  const InAppNotificationLifecycleBoundary({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<InAppNotificationLifecycleBoundary> createState() =>
      _InAppNotificationLifecycleBoundaryState();
}

class _InAppNotificationLifecycleBoundaryState
    extends ConsumerState<InAppNotificationLifecycleBoundary>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final repo = ref.read(notificationsRepositoryProvider);
    if (repo == null || !repo.isCurrent) return;
    repo.requestReconciliation();
  }

  @override
  Widget build(BuildContext context) {
    // Keep the in-app repository lease alive independently of Push DI.
    ref.watch(notificationsRepositoryProvider);
    return widget.child;
  }
}
