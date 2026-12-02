import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/config/auth_mode.dart';
import '../core/config/supabase_client.dart';
import '../domain/authorization/authorization_hydration.dart';
import '../domain/authorization/authorization_models.dart';
import '../domain/authorization/operation_guard.dart';
import '../domain/authorization/operational_authorization_bridge.dart';
import '../domain/authorization/permission_resolver.dart';
import '../domain/authorization/vehicle_check_authorization.dart';
import '../domain/models.dart';
import '../domain/repositories/access_assignments_repository.dart';
import 'identity_providers.dart';
import 'providers.dart';
import 'repositories/memory_access_assignments_repository.dart';
import 'repositories/supabase_access_assignments_repository.dart';

final permissionResolverProvider = Provider<PermissionResolver>(
  (_) => const PermissionResolver(),
);

final authorizationServiceProvider = Provider<AuthorizationService>(
  (ref) =>
      AuthorizationService(resolver: ref.watch(permissionResolverProvider)),
);

final operationGuardProvider = Provider<OperationGuard>(
  (ref) => OperationGuard(resolver: ref.watch(permissionResolverProvider)),
);

final vehicleCheckAuthorizationProvider = Provider<VehicleCheckAuthorization>(
  (ref) => VehicleCheckAuthorization(
    resolver: ref.watch(permissionResolverProvider),
    guard: ref.watch(operationGuardProvider),
  ),
);

/// Atribuições: Supabase Auth quando disponível; memória para testes/local.
final accessAssignmentsRepositoryProvider =
    Provider<AccessAssignmentsRepository>((ref) {
      if (ref.watch(authModeProvider) == AuthMode.supabase) {
        final client = ref.watch(supabaseClientProvider);
        if (client != null) {
          return SupabaseAccessAssignmentsRepository(client);
        }
      }
      return MemoryAccessAssignmentsRepository();
    });

/// Snapshot hidratado — fonte de verdade em runtime para autorização remota.
final authorizationHydrationProvider =
    NotifierProvider<AuthorizationHydrationNotifier, AuthorizationSnapshot>(
      AuthorizationHydrationNotifier.new,
    );

class AuthorizationHydrationNotifier extends Notifier<AuthorizationSnapshot> {
  var _generation = 0;

  @override
  AuthorizationSnapshot build() {
    final identity = ref.watch(identitySessionControllerProvider);
    final session = identity.session;
    final account = session.account;
    final env = identity.environment;

    if (ref.watch(authModeProvider) != AuthMode.supabase) {
      return const AuthorizationSnapshot(
        loadState: AuthorizationLoadState.idle,
      );
    }

    if (session.restoring) {
      return const AuthorizationSnapshot(
        loadState: AuthorizationLoadState.loading,
      );
    }

    if (account == null || env == null || !env.isActive) {
      return const AuthorizationSnapshot(
        loadState: AuthorizationLoadState.idle,
      );
    }

    // Agenda hidratação assíncrona sem bloquear build.
    Future.microtask(() => refresh());
    return AuthorizationSnapshot(
      loadState: AuthorizationLoadState.loading,
      context: AuthorizationContext(
        userId: account.id,
        congregationId: env.environmentId,
        isEnvironmentAdmin: env.isAdmin,
        isCongregationMember: true,
        membershipActive: env.isActive,
      ),
    );
  }

  /// Recarrega do backend. Em falha → estado error (fail-closed, sem cache antigo).
  Future<void> refresh() async {
    final identity = ref.read(identitySessionControllerProvider);
    final account = identity.account;
    final env = identity.environment;
    if (account == null || env == null || !env.isActive) {
      state = const AuthorizationSnapshot(
        loadState: AuthorizationLoadState.idle,
      );
      return;
    }

    final gen = ++_generation;
    state = state.copyWith(
      loadState: AuthorizationLoadState.loading,
      clearError: true,
      context: AuthorizationContext(
        userId: account.id,
        congregationId: env.environmentId,
        isEnvironmentAdmin: env.isAdmin,
        isCongregationMember: true,
        membershipActive: env.isActive,
      ),
    );

    try {
      final repo = ref.read(accessAssignmentsRepositoryProvider);
      if (repo is MemoryAccessAssignmentsRepository) {
        repo.setActor(
          userId: account.id,
          isAdmin: env.isAdmin,
          coordinatorEventIds: const {},
        );
      }

      final myAssignments = await repo.listForUser(
        congregationId: env.environmentId,
        userId: account.id,
      );
      final events = await repo.listEventSummaries(env.environmentId);
      final vehicles = await repo.listVehicleSummaries(
        congregationId: env.environmentId,
      );

      List<EnvironmentMemberSummary> members = const [];
      List<AccessAssignment> managed = myAssignments;
      if (env.isAdmin) {
        members = await repo.listMembers(env.environmentId);
        managed = await repo.listForEnvironment(env.environmentId);
      } else {
        // Coordenador: tenta listar membros/atribuições gerenciáveis.
        try {
          members = await repo.listMembers(env.environmentId);
          managed = await repo.listForEnvironment(env.environmentId);
        } catch (_) {
          members = const [];
          managed = myAssignments;
        }
      }

      if (gen != _generation) return;

      final eventCong = {for (final e in events) e.id: e.congregationId};
      final vehicleEvents = {for (final v in vehicles) v.id: v.eventId};

      final ctx = AuthorizationContext(
        userId: account.id,
        congregationId: env.environmentId,
        isEnvironmentAdmin: env.isAdmin,
        isCongregationMember: true,
        membershipActive: env.isActive,
        assignments: myAssignments,
        eventCongregationIds: eventCong,
        vehicleEventIds: vehicleEvents,
      );

      state = AuthorizationSnapshot(
        loadState: AuthorizationLoadState.ready,
        context: ctx,
        members: members,
        assignments: managed,
        events: events,
        vehicles: vehicles,
        loadedAt: DateTime.now(),
      );
    } catch (e) {
      if (gen != _generation) return;
      // Fail-closed: não preserva autorizações antigas.
      state = AuthorizationSnapshot(
        loadState: AuthorizationLoadState.error,
        context: const AuthorizationContext(),
        errorMessage: e.toString(),
      );
    }
  }

  /// Invalida e recarrega após mutações do painel.
  Future<StoreResult> runMutating(Future<StoreResult> Function() op) async {
    final result = await op();
    await refresh();
    return result;
  }

  void clear() {
    _generation++;
    state = const AuthorizationSnapshot(loadState: AuthorizationLoadState.idle);
  }
}

/// Contexto efetivo fail-closed (vazio se loading/error).
final authorizationContextProvider = Provider<AuthorizationContext>((ref) {
  return ref.watch(authorizationHydrationProvider).effectiveContext;
});

/// Etapa F: anexa o bridge de autorização ao [LocalAppStore] em AuthMode.supabase.
///
/// Observe este provider a partir da árvore de widgets (ex.: [TransportApp])
/// para manter a ponte sincronizada com hidratação/logout.
final operationalAuthorizationBindingProvider = Provider<void>((ref) {
  final store = ref.watch(localStoreProvider);
  final authMode = ref.watch(authModeProvider);
  final guard = ref.watch(operationGuardProvider);
  final vehicleCheck = ref.watch(vehicleCheckAuthorizationProvider);

  if (authMode != AuthMode.supabase) {
    store.attachOperationalAuthorization(null);
    ref.onDispose(() => store.attachOperationalAuthorization(null));
    return;
  }

  store.attachOperationalAuthorization(
    OperationalAuthorizationBridge(
      enabled: true,
      readContext: () => ref.read(authorizationContextProvider),
      guard: guard,
      vehicleCheck: vehicleCheck,
    ),
  );
  ref.onDispose(() => store.attachOperationalAuthorization(null));
});
