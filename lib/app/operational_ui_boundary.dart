import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/config/backend_mode.dart';
import '../core/config/supabase_client.dart';
import '../data/operational_read_context.dart';

/// An in-memory UI lifetime, independent of authorization. A new scope
/// replaces the entire Navigator (including imperative routes and overlays).
class OperationalUiEpoch {
  OperationalUiEpoch(this.scope, {required this.enforced});
  final OperationalReadScope? scope;
  final bool enforced;
  bool _active = true;

  bool get isCurrent => _active &&
      (!enforced || (scope != null && scope!.isCurrent() && scope!.authority?.isCurrent != false));

  void invalidate() => _active = false;
}

final operationalUiEpochProvider = Provider<OperationalUiEpoch>((ref) {
  final enforced = ref.watch(backendModeProvider) == BackendMode.supabase &&
      ref.watch(supabaseClientProvider) != null;
  final scope = enforced ? ref.watch(operationalReadScopeProvider) : null;
  final epoch = OperationalUiEpoch(scope, enforced: enforced);
  ref.onDispose(epoch.invalidate);
  return epoch;
});

class OperationalUiBoundary extends InheritedWidget {
  const OperationalUiBoundary({
    super.key, required this.epoch, required super.child,
  });
  final OperationalUiEpoch epoch;

  static bool isCurrent(BuildContext context) {
    if (!context.mounted) return false;
    // The old element retains its own epoch until unmount. This closes the
    // interval between a session change and the next Flutter frame.
    try {
      return context.getInheritedWidgetOfExactType<OperationalUiBoundary>()
          ?.epoch.isCurrent ?? true;
    } catch (_) {
      return false;
    }
  }

  @override
  bool updateShouldNotify(OperationalUiBoundary oldWidget) =>
      !identical(oldWidget.epoch, epoch);
}
