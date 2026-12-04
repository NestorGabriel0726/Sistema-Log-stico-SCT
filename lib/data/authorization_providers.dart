import 'dart:async';
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../domain/repositories/repositories_provider.dart';

import '../core/config/auth_mode.dart';
import '../core/config/backend_mode.dart';
import '../core/config/supabase_client.dart';
import '../domain/authorization/authorization_hydration.dart';
import '../domain/authorization/authorization_models.dart';
import '../domain/authorization/operation_guard.dart';
import '../domain/authorization/operational_authorization_bridge.dart';
import '../domain/authorization/permission_resolver.dart';
import '../domain/authorization/sct_permission.dart';
import '../domain/authorization/vehicle_check_authorization.dart';
import '../domain/models.dart';
import '../domain/repositories/access_assignments_repository.dart';
import 'identity_providers.dart';
import 'providers.dart';
import 'repositories/memory_access_assignments_repository.dart';
import 'repositories/supabase_access_assignments_repository.dart';
import 'repositories/unavailable_access_assignments_repository.dart';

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

/// Atribuições: Supabase Auth quando disponível; indisponível fail-closed se
/// AuthMode.supabase estiver ativo sem cliente; memória apenas no modo local.
final accessAssignmentsRepositoryProvider =
    Provider<AccessAssignmentsRepository>((ref) {
      if (ref.watch(authModeProvider) == AuthMode.supabase) {
        final client = ref.watch(supabaseClientProvider);
        if (client == null) {
          return const UnavailableAccessAssignmentsRepository();
        }
        return SupabaseAccessAssignmentsRepository(client);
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
  var _lifecycle = 0;
  Timer? _refreshTimer;
  int? _inFlight;
  Timer? _requestDeadline;

  void _invalidateRequests() {
    _generation++;
    _lifecycle++;
    _inFlight = null;
    _requestDeadline?.cancel();
    _requestDeadline = null;
    _refreshTimer?.cancel();
    _refreshTimer = null;
  }

  @override
  AuthorizationSnapshot build() {
    _invalidateRequests();
    ref.onDispose(_invalidateRequests);
    final identity = ref.watch(identitySessionControllerProvider);
    final session = identity.session;
    final account = session.account;
    final env = identity.environment;

    if (ref.watch(authModeProvider) != AuthMode.supabase) {
      return const AuthorizationSnapshot(loadState: AuthorizationLoadState.idle);
    }
    if (session.restoring) {
      return const AuthorizationSnapshot(loadState: AuthorizationLoadState.loading);
    }
    if (account == null || env == null || !env.isActive) {
      return const AuthorizationSnapshot(loadState: AuthorizationLoadState.idle);
    }

    // Only live remote sessions need periodic ACL reconciliation.
    if (ref.watch(supabaseClientProvider) != null) {
      _refreshTimer = Timer.periodic(const Duration(seconds: 20), (_) {
        if (_inFlight != null || state.isLoading) return;
        unawaited(_refresh(quiet: true));
      });
    }
    final generation = _generation;
    Future.microtask(() {
      if (generation == _generation) return refresh();
    });
    return const AuthorizationSnapshot(loadState: AuthorizationLoadState.loading);
  }

  /// Recarrega do backend. Em falha → estado error (fail-closed, sem cache antigo).
  Future<void> refresh() => _refresh(quiet: false);

  /// A healthy background confirmation must not destroy active forms.
  Future<void> reconcile() => _inFlight != null ? Future<void>.value() : _refresh(quiet: true);

  Future<void> _refresh({required bool quiet}) async {
    final identity = ref.read(identitySessionControllerProvider);
    final session = identity.session;
    final account = session.account;
    var env = identity.environment;
    final gen = ++_generation;
    if (ref.read(authModeProvider) != AuthMode.supabase ||
        session.restoring ||
        account == null ||
        env == null ||
        !env.isActive) {
      _inFlight = null;
      state = const AuthorizationSnapshot(loadState: AuthorizationLoadState.idle);
      return;
    }

    _requestDeadline?.cancel();
    _inFlight = gen;
    // Bound the whole hydration, not each individual RPC. A quiet refresh
    // cannot keep an old grant alive across a chain of stalled requests.
    final deadline = Timer(const Duration(seconds: 10), () {
      if (_inFlight != gen || _generation != gen) return;
      _generation++;
      _inFlight = null;
      state = const AuthorizationSnapshot(loadState: AuthorizationLoadState.error,
        errorMessage: 'Não foi possível confirmar as permissões.');
    });
    _requestDeadline = deadline;
    // An obsolete response must not publish state, perform subsequent reads,
    // or release the lock belonging to a newer request.
    bool isCurrent() {
      if (gen != _generation) return false;
      final current = ref.read(identitySessionControllerProvider);
      return gen == _generation &&
          identical(current, identity) &&
          identical(current.session, session);
    }

    if (!quiet || !state.isReady) {
      state = const AuthorizationSnapshot(loadState: AuthorizationLoadState.loading);
    }

    try {
      final repo = ref.read(accessAssignmentsRepositoryProvider);
      if (repo is SupabaseAccessAssignmentsRepository) {
        final auth = ref.read(authRepositoryProvider);
        final memberships = await auth.listMyEnvironments().timeout(
          const Duration(seconds: 10),
        );
        if (!isCurrent()) return;
        final environmentId = env.environmentId;
        final current = memberships.where(
          (m) => m.environmentId == environmentId && m.isActive,
        ).firstOrNull;
        if (current == null) {
          throw StateError('Vínculo com o ambiente não confirmado.');
        }
        env = current;
      }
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
      ).timeout(const Duration(seconds: 10));
      if (!isCurrent()) return;
      final events = await repo.listEventSummaries(env.environmentId).timeout(
        const Duration(seconds: 10),
      );
      if (!isCurrent()) return;
      final vehicles = await repo.listVehicleSummaries(
        congregationId: env.environmentId,
      ).timeout(const Duration(seconds: 10));
      if (!isCurrent()) return;

      // The remote RPCs are scoped for active members, including non-admins.
      // A failure here may mean membership was revoked during hydration;
      // never publish a ready snapshot built from earlier successful reads.
      final members = await repo.listMembers(env.environmentId).timeout(
        const Duration(seconds: 10),
      );
      if (!isCurrent()) return;
      final managed = await repo.listForEnvironment(env.environmentId).timeout(
        const Duration(seconds: 10),
      );
      if (!isCurrent()) return;

      // Supabase listForUser is derived from listForEnvironment. Use the
      // latest successful response for effective permissions as well as the
      // panel, so a revocation between the two queries cannot restore a grant.
      final resolvedEnvironmentId = env.environmentId;
      final effectiveAssignments = repo is SupabaseAccessAssignmentsRepository
          ? managed.where((a) =>
              a.userId == account.id &&
              a.congregationId == resolvedEnvironmentId &&
              a.isActive).toList(growable: false)
          : myAssignments;

      if (repo is SupabaseAccessAssignmentsRepository) {
        final latest = await ref.read(authRepositoryProvider).listMyEnvironments()
            .timeout(const Duration(seconds: 10));
        if (!isCurrent()) return;
        final confirmed = latest.where((m) =>
            m.environmentId == resolvedEnvironmentId && m.isActive).firstOrNull;
        if (confirmed == null || confirmed.role != env.role) {
          throw StateError('Vínculo ou perfil alterado durante a confirmação.');
        }
      }
      final eventCong = {for (final e in events) e.id: e.congregationId};
      final vehicleEvents = {for (final v in vehicles) v.id: v.eventId};

      final ctx = AuthorizationContext(
        userId: account.id,
        congregationId: env.environmentId,
        isEnvironmentAdmin: env.isAdmin,
        isCongregationMember: true,
        membershipActive: env.isActive,
        assignments: effectiveAssignments,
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
      if (!isCurrent()) return;
      state = AuthorizationSnapshot(
        loadState: AuthorizationLoadState.error,
        errorMessage: e.toString(),
      );
    } finally {
      deadline.cancel();
      if (_inFlight == gen) {
        _inFlight = null;
        _requestDeadline = null;
      }
    }
  }

  /// Invalida e recarrega após mutações do painel.
  Future<StoreResult> runMutating(Future<StoreResult> Function() op) async {
    final lifecycle = _lifecycle;
    final session = ref.read(identitySessionControllerProvider).session;
    final result = await op();
    if (lifecycle == _lifecycle &&
        identical(ref.read(identitySessionControllerProvider).session, session)) {
      await _refresh(quiet: true);
    }
    return result;
  }

  void clear() {
    _invalidateRequests();
    state = const AuthorizationSnapshot(loadState: AuthorizationLoadState.idle);
  }
}

/// Stable authority identity; timestamps, names, and other users' grants
/// do not retire a current operational session. Revocation, role, explicit
/// scope, vehicle grants and check flags do. Never encode this in logs.
String? operationalAuthorityFingerprint(AuthorizationSnapshot snapshot) {
  final ctx = snapshot.effectiveContext;
  if (!snapshot.isReady || !ctx.hasValidSession || ctx.congregationId == null) {
    return null;
  }
  final grants = ctx.assignments.where((a) => a.isActive &&
      a.userId == ctx.userId && a.congregationId == ctx.congregationId).map((a) {
    final events = a.eventIds.toSet().toList()..sort();
    final vehicles = a.authorizedVehicleIds.toSet().toList()..sort();
    final permissions = a.permissions.entries.where((e) => e.value)
        .map((e) => e.key.name).toList()..sort();
    return jsonEncode([a.id, a.role.name, a.scopeKind.name,
      for (final e in events) [e, ctx.eventCongregationIds[e]],
      for (final v in vehicles) [v, ctx.vehicleEventIds[v]],
      permissions, a.checkInAuthorized, a.checkOutAuthorized]);
  }).toList()..sort();
  return jsonEncode([ctx.userId, ctx.congregationId, ctx.isEnvironmentAdmin, grants]);
}

final operationalAuthorityProvider = Provider<String?>((ref) =>
    ref.watch(authorizationHydrationProvider.select(operationalAuthorityFingerprint)));

/// Shared lifetime across equivalent SDK token refreshes. An A/B/A
/// permission transition always creates a new lifetime, not a reused key.
class OperationalAuthorityEpoch {
  OperationalAuthorityEpoch(this.fingerprint);
  final String fingerprint;
  bool _active = true;
  bool get isCurrent => _active;
  void invalidate() => _active = false;
}

final operationalAuthorityEpochProvider = Provider<OperationalAuthorityEpoch?>((ref) {
  final fingerprint = ref.watch(operationalAuthorityProvider);
  if (fingerprint == null) return null;
  final epoch = OperationalAuthorityEpoch(fingerprint);
  ref.listen(authorizationHydrationProvider, (_, next) {
    if (operationalAuthorityFingerprint(next) != fingerprint) {
      epoch.invalidate();
      ref.invalidateSelf();
    }
  });
  ref.onDispose(epoch.invalidate);
  return epoch;
});

/// Contexto efetivo fail-closed (vazio se loading/error).
final authorizationContextProvider = Provider<AuthorizationContext>((ref) {
  return ref.watch(authorizationHydrationProvider).effectiveContext;
});

/// Visão fail-closed de autorização para criação de eventos no ambiente atual.
///
/// No modo remoto (`BackendMode.supabase`), exige autenticação remota ativa,
/// hidratação concluída (`AuthorizationLoadState.ready`) e perfil de
/// Administrador ativo no ambiente, conforme a RPC `create_transport_event`.
class EventCreationAccess {
  const EventCreationAccess({
    required this.loadState,
    required this.isRemote,
    required this.canCreateEvent,
    this.errorMessage,
  });

  final AuthorizationLoadState loadState;
  final bool isRemote;
  final bool canCreateEvent;
  final String? errorMessage;

  bool get isLoading => loadState == AuthorizationLoadState.loading;
  bool get hasError => loadState == AuthorizationLoadState.error;
  bool get isReady => loadState == AuthorizationLoadState.ready;
  bool get isUnavailable => !isReady;
}

/// Fonte única e fail-closed de autorização para criação de eventos.
final eventCreationAccessProvider = Provider<EventCreationAccess>((ref) {
  final authMode = ref.watch(authModeProvider);
  final backendMode = ref.watch(backendModeProvider);

  if (backendMode == BackendMode.supabase) {
    if (authMode != AuthMode.supabase) {
      return const EventCreationAccess(
        loadState: AuthorizationLoadState.error,
        isRemote: true,
        canCreateEvent: false,
        errorMessage:
            'O modo remoto Supabase exige autenticação remota ativa para '
            'validar permissões de criação de eventos.',
      );
    }

    final snapshot = ref.watch(authorizationHydrationProvider);
    final ctx = snapshot.effectiveContext;
    if (snapshot.loadState != AuthorizationLoadState.ready ||
        ctx.userId == null ||
        ctx.userId!.isEmpty) {
      return EventCreationAccess(
        loadState: snapshot.loadState,
        isRemote: true,
        canCreateEvent: false,
        errorMessage: snapshot.errorMessage,
      );
    }

    final canCreate =
        ctx.hasValidSession &&
        !ctx.isLocalDemo &&
        ctx.isCongregationMember &&
        ctx.membershipActive &&
        ctx.isEnvironmentAdmin &&
        (ctx.congregationId?.trim().isNotEmpty ?? false);

    return EventCreationAccess(
      loadState: AuthorizationLoadState.ready,
      isRemote: true,
      canCreateEvent: canCreate,
    );
  }

  final user = ref.watch(localStoreProvider).user;
  if (user == null) {
    return const EventCreationAccess(
      loadState: AuthorizationLoadState.idle,
      isRemote: false,
      canCreateEvent: false,
    );
  }

  return EventCreationAccess(
    loadState: AuthorizationLoadState.ready,
    isRemote: false,
    canCreateEvent: user.canManageEvent,
  );
});

/// Visão fail-closed de acesso efetivo do usuário atual a um evento específico.
///
/// Derivada exclusivamente do [PermissionResolver] e, no modo remoto, do
/// [authorizationHydrationProvider] + [EffectiveAccessView], sem consultar
/// `LocalAppStore.user` nem duplicar regras de permissão.
class EventEffectiveAccess {
  const EventEffectiveAccess({
    required this.eventId,
    required this.loadState,
    required this.isRemote,
    required this.context,
    required this.resolver,
    this.view,
    this.errorMessage,
    this.roles = const [],
    this.authorizedVehicleIds = const [],
    this.hasVehicleScopeRestriction = false,
  });

  final String eventId;
  final AuthorizationLoadState loadState;
  final bool isRemote;
  final AuthorizationContext context;
  final PermissionResolver resolver;
  final EffectiveAccessView? view;
  final String? errorMessage;
  final List<EventAccessRole> roles;
  final List<String> authorizedVehicleIds;
  final bool hasVehicleScopeRestriction;

  bool get isLoading => loadState == AuthorizationLoadState.loading;
  bool get hasError => loadState == AuthorizationLoadState.error;
  bool get isReady => loadState == AuthorizationLoadState.ready;
  bool get isUnavailable => !isReady;

  bool can(SctPermission permission, {String? vehicleId}) {
    if (!isReady) return false;
    return resolver.can(
      context,
      permission,
      eventId: eventId,
      vehicleId: vehicleId,
    );
  }

  bool get canManageEvent => can(SctPermission.manageEvent);
  bool get canManageEventStaff => can(SctPermission.manageEventStaff);
  bool get canManageVehicles => can(SctPermission.createVehicles);
  bool get canCreateVehicles => can(SctPermission.createVehicles);
  bool get canViewVehicles =>
      can(SctPermission.viewPassengerLists) ||
      canCreateVehicles ||
      canManageEvent;
  bool get canAllocatePassengers => can(SctPermission.allocatePassengers);
  bool get canDesignateCaptain => can(SctPermission.designateCaptain);
  bool get canDesignateHelper => can(SctPermission.designateHelper);
  bool get canDesignateStaff => canDesignateCaptain || canDesignateHelper;
  bool get canViewFinancialData => can(SctPermission.viewFinancialData);

  /// Remote financial writes are not a delegated operational permission.
  bool get canManagePayments =>
      isRemote && canViewFinancialData &&
      (context.isEnvironmentAdmin ||
          context.assignmentsForEvent(eventId).any(
            (a) => a.isActive && a.role == EventAccessRole.coordinator,
          ));
  bool get canViewReceipts => can(SctPermission.viewReceipts);
  bool get canViewPassages => can(SctPermission.viewPassages);
  bool get canRegisterPassages => can(SctPermission.registerPassages);
  bool get canEditPassages => can(SctPermission.editPassages);
  bool get canDeletePassages => can(SctPermission.deletePassages);
  bool get canExportLists => can(SctPermission.exportLists);

  bool get hasEventAccess =>
      isReady &&
      (canViewVehicles ||
          canManageEvent ||
          canManageEventStaff ||
          canAllocatePassengers ||
          canDesignateStaff ||
          canViewPassages ||
          canDeletePassages ||
          canViewFinancialData);

  bool get isEnvironmentAdmin =>
      isReady &&
      !context.isLocalDemo &&
      context.isEnvironmentAdmin &&
      hasEventAccess;

  bool canAccessVehicle(String vehicleId) {
    final id = vehicleId.trim();
    if (!hasEventAccess || id.isEmpty) return false;
    if (!hasVehicleScopeRestriction) return true;
    return authorizedVehicleIds.contains(id);
  }

  /// Lists are event-wide, whereas vehicle workspace operations remain scoped.
  /// Preserve the legacy local/demo gate; remote reads require a known vehicle
  /// in this event and the event-level list permission.
  bool canViewVehicleList(String vehicleId) {
    if (!isRemote) return canAccessVehicle(vehicleId);
    return hasEventAccess &&
        can(SctPermission.viewPassengerLists) &&
        context.vehicleBelongsToEvent(vehicleId, eventId);
  }

  bool canExportVehicleList(String vehicleId) =>
      canExportLists && canViewVehicleList(vehicleId);

  /// Raw passage records contain financial data in the remote database.
  /// The operational lists use a separate non-financial projection.
  bool get canReadPassageRecords =>
      canViewPassages && (!isRemote || canViewFinancialData);

  /// Autorização específica para registrar desistência operacional em [vehicleId].
  ///
  /// Independente de [canAllocatePassengers]: bloqueia em loading/erro e respeita
  /// o escopo efetivo de veículo para Capitão e Ajudante de Capitão.
  bool canMarkPassengerDesisted(String vehicleId) {
    final id = vehicleId.trim();
    if (!isReady || id.isEmpty) return false;
    return resolver.canMarkPassengerDesisted(
      context,
      eventId: eventId,
      vehicleId: id,
    );
  }
}

/// Fonte única e fail-closed de acesso efetivo por `eventId` para a UI.
final eventEffectiveAccessProvider =
    Provider.family<EventEffectiveAccess, String>((ref, eventId) {
      final resolver = ref.watch(permissionResolverProvider);
      final authMode = ref.watch(authModeProvider);
      final backendMode = ref.watch(backendModeProvider);

      if (authMode == AuthMode.supabase) {
        final snapshot = ref.watch(authorizationHydrationProvider);
        final ctx = snapshot.effectiveContext;
        if (snapshot.loadState != AuthorizationLoadState.ready ||
            ctx.userId == null ||
            ctx.userId!.isEmpty) {
          return EventEffectiveAccess(
            eventId: eventId,
            loadState: snapshot.loadState,
            isRemote: true,
            context: const AuthorizationContext(),
            resolver: resolver,
            errorMessage: snapshot.errorMessage,
          );
        }

        final view = EffectiveAccessView.fromContext(
          context: ctx,
          eventId: eventId,
          userId: ctx.userId!,
          resolver: resolver,
        );
        final scopedVehicles = view.authorizedVehicleIds
            .where((id) => ctx.vehicleBelongsToEvent(id, eventId))
            .toList(growable: false);
        final hasBroadEventRole =
            ctx.isEnvironmentAdmin ||
            view.roles.contains(EventAccessRole.coordinator) ||
            view.roles.contains(EventAccessRole.coordinatorHelper);
        final restrictedToVehicles =
            !hasBroadEventRole && view.roles.isNotEmpty;

        return EventEffectiveAccess(
          eventId: eventId,
          loadState: AuthorizationLoadState.ready,
          isRemote: true,
          context: ctx,
          resolver: resolver,
          view: view,
          roles: List.unmodifiable(view.roles),
          authorizedVehicleIds: List.unmodifiable(scopedVehicles),
          hasVehicleScopeRestriction: restrictedToVehicles,
        );
      }

      if (backendMode == BackendMode.supabase) {
        return EventEffectiveAccess(
          eventId: eventId,
          loadState: AuthorizationLoadState.error,
          isRemote: true,
          context: const AuthorizationContext(),
          resolver: resolver,
          errorMessage:
              'O modo remoto Supabase exige autenticação remota ativa para '
              'resolver permissões do evento.',
        );
      }

      final user = ref.watch(localStoreProvider).user;
      if (user == null) {
        return EventEffectiveAccess(
          eventId: eventId,
          loadState: AuthorizationLoadState.idle,
          isRemote: false,
          context: const AuthorizationContext(),
          resolver: resolver,
        );
      }

      final assignedVehicle = user.assignedVehicleId?.trim() ?? '';
      final localCtx = AuthorizationContext(
        isLocalDemo: true,
        localDemoRole: user.role.name,
        localDemoAssignedVehicleId: assignedVehicle.isEmpty
            ? null
            : assignedVehicle,
      );
      final isVehicleScoped =
          user.role == UserRole.captain || user.role == UserRole.captainHelper;

      return EventEffectiveAccess(
        eventId: eventId,
        loadState: AuthorizationLoadState.ready,
        isRemote: false,
        context: localCtx,
        resolver: resolver,
        authorizedVehicleIds: assignedVehicle.isEmpty
            ? const []
            : List.unmodifiable([assignedVehicle]),
        hasVehicleScopeRestriction: isVehicleScoped,
      );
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
