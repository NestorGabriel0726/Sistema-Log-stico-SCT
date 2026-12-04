import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../domain/repositories/notification_devices_repository.dart';
import 'operational_read_context.dart';

/// No automatic registration; remote identity and authority are required.
final notificationDevicesRepositoryProvider = Provider.autoDispose<NotificationDevicesRepository?>((ref) {
  final scope = ref.watch(operationalReadScopeProvider);
  if (scope == null) return null;
  final repo = NotificationDevicesRepository(
    environmentId: scope.environmentId,
    checkScope: scope.check,
    rpc: (name, params) async => await scope.client.rpc(name, params: params),
  );
  ref.onDispose(repo.dispose);
  return repo;
});
