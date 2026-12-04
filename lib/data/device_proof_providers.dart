import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../domain/repositories/device_proof_repository.dart';
import 'operational_read_context.dart';

final deviceProofRepositoryProvider = Provider.autoDispose<DeviceProofRepository?>((ref) {
  final scope = ref.watch(operationalReadScopeProvider);
  if (scope == null) return null;
  final repo = DeviceProofRepository(environmentId: scope.environmentId,
    checkScope: scope.check,
    rpc: (name, params) async => await scope.client.rpc(name, params: params));
  ref.onDispose(repo.retire);
  return repo;
});
