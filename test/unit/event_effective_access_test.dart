import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/core/config/auth_mode.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/config/supabase_client.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/repositories/memory_access_assignments_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_access_assignments_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_error_mapper.dart';
import 'package:transport_logistics/data/repositories/unavailable_access_assignments_repository.dart';
import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/sct_permission.dart';
import 'package:transport_logistics/domain/models.dart';

class _FixedHydrationNotifier extends AuthorizationHydrationNotifier {
  _FixedHydrationNotifier(this._fixedSnapshot);

  final AuthorizationSnapshot _fixedSnapshot;

  @override
  AuthorizationSnapshot build() => _fixedSnapshot;
}

ProviderContainer _remoteContainer({
  required AuthorizationSnapshot snapshot,
  LocalAppStore? localStore,
}) {
  final store = localStore ?? LocalAppStore(applyOperationalSeed: false);
  return ProviderContainer(
    overrides: [
      authModeProvider.overrideWith((ref) => AuthMode.supabase),
      backendModeProvider.overrideWith((ref) => BackendMode.supabase),
      localStoreProvider.overrideWith((ref) => store),
      authorizationHydrationProvider.overrideWith(
        () => _FixedHydrationNotifier(snapshot),
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('accessAssignmentsRepositoryProvider', () {
    test('modo local seleciona MemoryAccessAssignmentsRepository', () {
      final container = ProviderContainer(
        overrides: [authModeProvider.overrideWith((ref) => AuthMode.local)],
      );
      addTearDown(container.dispose);

      expect(
        container.read(accessAssignmentsRepositoryProvider),
        isA<MemoryAccessAssignmentsRepository>(),
      );
    });

    test(
      'modo Supabase com cliente seleciona SupabaseAccessAssignmentsRepository',
      () {
        final client = SupabaseClient(
          'https://example.supabase.co',
          'public-anon-key',
        );
        addTearDown(client.dispose);

        final container = ProviderContainer(
          overrides: [
            authModeProvider.overrideWith((ref) => AuthMode.supabase),
            supabaseClientProvider.overrideWith((ref) => client),
          ],
        );
        addTearDown(container.dispose);

        expect(
          container.read(accessAssignmentsRepositoryProvider),
          isA<SupabaseAccessAssignmentsRepository>(),
        );
      },
    );

    test(
      'modo Supabase sem cliente retorna repositório indisponível fail-closed sem fallback em memória',
      () async {
        final container = ProviderContainer(
          overrides: [
            authModeProvider.overrideWith((ref) => AuthMode.supabase),
            supabaseClientProvider.overrideWith((ref) => null),
          ],
        );
        addTearDown(container.dispose);

        final repo = container.read(accessAssignmentsRepositoryProvider);
        expect(repo, isA<UnavailableAccessAssignmentsRepository>());

        await expectLater(
          repo.listForEnvironment('cong-1'),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          repo.listForUser(congregationId: 'cong-1', userId: 'u-1'),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          repo.listMembers('cong-1'),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          repo.listEventSummaries('cong-1'),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          repo.listVehicleSummaries(congregationId: 'cong-1'),
          throwsA(isA<StateError>()),
        );

        final assignResult = await repo.assign(
          congregationId: 'cong-1',
          userId: 'u-1',
          role: EventAccessRole.coordinator,
          scopeKind: AssignmentScopeKind.specificEvent,
          eventIds: const ['ev-1'],
        );
        expect(assignResult.ok, isFalse);
        expect(assignResult.message, isNotEmpty);

        final revokeResult = await repo.revoke('asg-1');
        expect(revokeResult.ok, isFalse);

        final permResult = await repo.setPermission(
          assignmentId: 'asg-1',
          permission: SctPermission.createVehicles,
          granted: true,
        );
        expect(permResult.ok, isFalse);

        final vehResult = await repo.setAuthorizedVehicles(
          assignmentId: 'asg-1',
          vehicleIds: const ['v-1'],
        );
        expect(vehResult.ok, isFalse);

        final flagsResult = await repo.setCaptainHelperCheckFlags(
          assignmentId: 'asg-1',
          checkInAuthorized: true,
          checkOutAuthorized: false,
        );
        expect(flagsResult.ok, isFalse);
      },
    );
  });

  group('eventEffectiveAccessProvider — modo Supabase', () {
    test(
      'durante carregamento nenhuma permissão é concedida (fail-closed)',
      () {
        final store = LocalAppStore();
        store.signIn(name: 'Coordenador Local', role: UserRole.coordinator);

        final container = _remoteContainer(
          localStore: store,
          snapshot: const AuthorizationSnapshot(
            loadState: AuthorizationLoadState.loading,
            context: AuthorizationContext(
              userId: 'admin-1',
              congregationId: 'cong-1',
              isEnvironmentAdmin: true,
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {'ev-1': 'cong-1'},
            ),
          ),
        );
        addTearDown(container.dispose);

        final access = container.read(eventEffectiveAccessProvider('ev-1'));
        expect(access.isRemote, isTrue);
        expect(access.isLoading, isTrue);
        expect(access.hasError, isFalse);
        expect(access.hasEventAccess, isFalse);
        expect(access.canManageEvent, isFalse);
        expect(access.canViewVehicles, isFalse);
        expect(access.canManageVehicles, isFalse);
        expect(access.canAllocatePassengers, isFalse);
        expect(access.canDesignateStaff, isFalse);
        expect(access.authorizedVehicleIds, isEmpty);
      },
    );

    test('em erro nenhuma permissão é concedida (fail-closed)', () {
      final store = LocalAppStore();
      store.signIn(name: 'Coordenador Local', role: UserRole.coordinator);

      final container = _remoteContainer(
        localStore: store,
        snapshot: const AuthorizationSnapshot(
          loadState: AuthorizationLoadState.error,
          errorMessage: 'Falha ao carregar permissões remotas',
        ),
      );
      addTearDown(container.dispose);

      final access = container.read(eventEffectiveAccessProvider('ev-1'));
      expect(access.isRemote, isTrue);
      expect(access.hasError, isTrue);
      expect(access.errorMessage, contains('Falha ao carregar'));
      expect(access.hasEventAccess, isFalse);
      expect(access.canManageEvent, isFalse);
      expect(access.canViewVehicles, isFalse);
      expect(access.canManageVehicles, isFalse);
      expect(access.canAllocatePassengers, isFalse);
      expect(access.canDesignateStaff, isFalse);
    });

    test(
      'Administrador tem acesso efetivo ao evento da congregação sem depender de store.user',
      () {
        final store = LocalAppStore(applyOperationalSeed: false);
        expect(store.user, isNull);

        final container = _remoteContainer(
          localStore: store,
          snapshot: const AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'admin-1',
              congregationId: 'cong-1',
              isEnvironmentAdmin: true,
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {'ev-1': 'cong-1', 'ev-other': 'cong-2'},
            ),
          ),
        );
        addTearDown(container.dispose);

        final access = container.read(eventEffectiveAccessProvider('ev-1'));
        expect(access.isReady, isTrue);
        expect(access.hasEventAccess, isTrue);
        expect(access.isEnvironmentAdmin, isTrue);
        expect(access.canManageEvent, isTrue);
        expect(access.canViewVehicles, isTrue);
        expect(access.canManageVehicles, isTrue);
        expect(access.canAllocatePassengers, isTrue);
        expect(access.canDesignateStaff, isTrue);
        expect(access.hasVehicleScopeRestriction, isFalse);
        expect(access.canAccessVehicle('qualquer-veiculo'), isTrue);

        // Evento de outra congregação permanece negado (isolamento).
        final other = container.read(eventEffectiveAccessProvider('ev-other'));
        expect(other.hasEventAccess, isFalse);
        expect(other.canManageEvent, isFalse);
      },
    );

    test(
      'Coordenador com atribuição ao evento recebe acesso completo no evento',
      () {
        final store = LocalAppStore(applyOperationalSeed: false);
        expect(store.user, isNull);

        final container = _remoteContainer(
          localStore: store,
          snapshot: const AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'coord-1',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {'ev-1': 'cong-1', 'ev-2': 'cong-1'},
              assignments: [
                AccessAssignment(
                  id: 'a-1',
                  congregationId: 'cong-1',
                  userId: 'coord-1',
                  role: EventAccessRole.coordinator,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: ['ev-1'],
                ),
              ],
            ),
          ),
        );
        addTearDown(container.dispose);

        final ev1 = container.read(eventEffectiveAccessProvider('ev-1'));
        expect(ev1.hasEventAccess, isTrue);
        expect(ev1.isEnvironmentAdmin, isFalse);
        expect(ev1.roles, [EventAccessRole.coordinator]);
        expect(ev1.canManageEvent, isTrue);
        expect(ev1.canViewVehicles, isTrue);
        expect(ev1.canManageVehicles, isTrue);
        expect(ev1.canAllocatePassengers, isTrue);
        expect(ev1.canDesignateStaff, isTrue);
        expect(ev1.hasVehicleScopeRestriction, isFalse);
      },
    );

    test('Coordenador sem atribuição ao evento tem acesso negado', () {
      final store = LocalAppStore();
      store.signIn(name: 'Coordenador Local', role: UserRole.coordinator);

      final container = _remoteContainer(
        localStore: store,
        snapshot: const AuthorizationSnapshot(
          loadState: AuthorizationLoadState.ready,
          context: AuthorizationContext(
            userId: 'coord-1',
            congregationId: 'cong-1',
            isCongregationMember: true,
            membershipActive: true,
            eventCongregationIds: {'ev-1': 'cong-1', 'ev-2': 'cong-1'},
            assignments: [
              AccessAssignment(
                id: 'a-1',
                congregationId: 'cong-1',
                userId: 'coord-1',
                role: EventAccessRole.coordinator,
                scopeKind: AssignmentScopeKind.specificEvent,
                eventIds: ['ev-1'],
              ),
            ],
          ),
        ),
      );
      addTearDown(container.dispose);

      final ev2 = container.read(eventEffectiveAccessProvider('ev-2'));
      expect(ev2.isReady, isTrue);
      expect(ev2.hasEventAccess, isFalse);
      expect(ev2.canManageEvent, isFalse);
      expect(ev2.canViewVehicles, isFalse);
      expect(ev2.canManageVehicles, isFalse);
      expect(ev2.canAllocatePassengers, isFalse);
      expect(ev2.canDesignateStaff, isFalse);
    });

    test(
      'Ajudante do Coordenador respeita permissões granulares e leitura financeira',
      () {
        final store = LocalAppStore(applyOperationalSeed: false);
        expect(store.user, isNull);

        final container = _remoteContainer(
          localStore: store,
          snapshot: const AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'helper-1',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {'ev-1': 'cong-1'},
              assignments: [
                AccessAssignment(
                  id: 'a-helper',
                  congregationId: 'cong-1',
                  userId: 'helper-1',
                  role: EventAccessRole.coordinatorHelper,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: ['ev-1'],
                  permissions: {
                    SctPermission.createVehicles: true,
                    SctPermission.allocatePassengers: false,
                    SctPermission.designateCaptain: true,
                    SctPermission.designateHelper: false,
                  },
                ),
              ],
            ),
          ),
        );
        addTearDown(container.dispose);

        final access = container.read(eventEffectiveAccessProvider('ev-1'));
        expect(access.hasEventAccess, isTrue);
        expect(access.canManageEvent, isFalse);
        expect(access.canManageEventStaff, isFalse);
        expect(access.canViewFinancialData, isTrue);
        expect(access.canViewReceipts, isTrue);
        expect(access.canViewPassages, isTrue);
        expect(access.canViewVehicles, isTrue);
        expect(access.canManageVehicles, isTrue);
        expect(access.canAllocatePassengers, isFalse);
        expect(access.canDesignateCaptain, isTrue);
        expect(access.canDesignateHelper, isFalse);
        expect(access.canDesignateStaff, isTrue);
        expect(access.hasVehicleScopeRestriction, isFalse);
      },
    );

    test(
      'Capitão e Ajudante têm escopo restrito aos veículos autorizados do evento',
      () {
        final store = LocalAppStore(applyOperationalSeed: false);
        expect(store.user, isNull);

        final container = _remoteContainer(
          localStore: store,
          snapshot: const AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'cap-1',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {'ev-1': 'cong-1', 'ev-2': 'cong-1'},
              vehicleEventIds: {
                'v-1': 'ev-1',
                'v-2': 'ev-1',
                'v-other-event': 'ev-2',
              },
              assignments: [
                AccessAssignment(
                  id: 'a-cap',
                  congregationId: 'cong-1',
                  userId: 'cap-1',
                  role: EventAccessRole.busCaptain,
                  scopeKind: AssignmentScopeKind.allEvents,
                  authorizedVehicleIds: ['v-1', 'v-other-event'],
                ),
              ],
            ),
          ),
        );
        addTearDown(container.dispose);

        final access = container.read(eventEffectiveAccessProvider('ev-1'));
        expect(access.hasEventAccess, isTrue);
        expect(access.canManageEvent, isFalse);
        expect(access.canManageVehicles, isFalse);
        expect(access.canAllocatePassengers, isFalse);
        expect(access.canDesignateStaff, isFalse);
        expect(access.canViewVehicles, isTrue);
        expect(access.hasVehicleScopeRestriction, isTrue);
        // Somente o veículo pertencente a ev-1 aparece no escopo.
        expect(access.authorizedVehicleIds, ['v-1']);
        expect(access.canAccessVehicle('v-1'), isTrue);
        expect(access.canAccessVehicle('v-2'), isFalse);
        expect(access.canAccessVehicle('v-other-event'), isFalse);
        expect(
          access.can(SctPermission.performCheckIn, vehicleId: 'v-1'),
          isTrue,
        );
        expect(
          access.can(SctPermission.performCheckIn, vehicleId: 'v-2'),
          isFalse,
        );
      },
    );

    test(
      'Ajudante do Capitão respeita escopo de veículo e flags de check-in/check-out',
      () {
        final store = LocalAppStore(applyOperationalSeed: false);
        expect(store.user, isNull);

        final container = _remoteContainer(
          localStore: store,
          snapshot: const AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'cap-helper-1',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {'ev-1': 'cong-1'},
              vehicleEventIds: {'v-1': 'ev-1', 'v-2': 'ev-1'},
              assignments: [
                AccessAssignment(
                  id: 'a-cap-helper',
                  congregationId: 'cong-1',
                  userId: 'cap-helper-1',
                  role: EventAccessRole.captainHelper,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: ['ev-1'],
                  authorizedVehicleIds: ['v-1'],
                  checkInAuthorized: true,
                  checkOutAuthorized: false,
                ),
              ],
            ),
          ),
        );
        addTearDown(container.dispose);

        final access = container.read(eventEffectiveAccessProvider('ev-1'));
        expect(access.hasEventAccess, isTrue);
        expect(access.canManageEvent, isFalse);
        expect(access.canManageVehicles, isFalse);
        expect(access.canAllocatePassengers, isFalse);
        expect(access.canDesignateStaff, isFalse);
        expect(access.hasVehicleScopeRestriction, isTrue);
        expect(access.authorizedVehicleIds, ['v-1']);
        expect(access.canAccessVehicle('v-1'), isTrue);
        expect(access.canAccessVehicle('v-2'), isFalse);
        expect(
          access.can(SctPermission.performCheckIn, vehicleId: 'v-1'),
          isTrue,
        );
        expect(
          access.can(SctPermission.performCheckOut, vehicleId: 'v-1'),
          isFalse,
        );
      },
    );

    test('Usuário sem autorização no evento recebe negação total', () {
      final store = LocalAppStore();
      store.signIn(name: 'Coordenador Local', role: UserRole.coordinator);

      final container = _remoteContainer(
        localStore: store,
        snapshot: const AuthorizationSnapshot(
          loadState: AuthorizationLoadState.ready,
          context: AuthorizationContext(
            userId: 'member-1',
            congregationId: 'cong-1',
            isCongregationMember: true,
            membershipActive: true,
            eventCongregationIds: {'ev-1': 'cong-1'},
            assignments: [],
          ),
        ),
      );
      addTearDown(container.dispose);

      final access = container.read(eventEffectiveAccessProvider('ev-1'));
      expect(access.isReady, isTrue);
      expect(access.hasEventAccess, isFalse);
      expect(access.canManageEvent, isFalse);
      expect(access.canViewVehicles, isFalse);
      expect(access.canManageVehicles, isFalse);
      expect(access.canAllocatePassengers, isFalse);
      expect(access.canDesignateStaff, isFalse);
      expect(access.authorizedVehicleIds, isEmpty);
    });

    test(
      'BackendMode.supabase sem AuthMode.supabase falha de forma fechada sem usar store.user',
      () {
        final store = LocalAppStore();
        store.signIn(name: 'Coordenador Local', role: UserRole.coordinator);

        final container = ProviderContainer(
          overrides: [
            authModeProvider.overrideWith((ref) => AuthMode.local),
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            localStoreProvider.overrideWith((ref) => store),
          ],
        );
        addTearDown(container.dispose);

        final access = container.read(eventEffectiveAccessProvider('ev-1'));
        expect(access.isRemote, isTrue);
        expect(access.hasError, isTrue);
        expect(access.hasEventAccess, isFalse);
        expect(access.canManageEvent, isFalse);
        expect(access.canManageVehicles, isFalse);
      },
    );
  });

  group('eventEffectiveAccessProvider — modo local', () {
    test(
      'preserva comportamento local para Coordenador, Capitão e sem sessão',
      () {
        final store = LocalAppStore();
        final eventId = store.listEvents().first.id;
        final vehicleId = store.vehiclesForEvent(eventId).first.id;

        final container = ProviderContainer(
          overrides: [
            authModeProvider.overrideWith((ref) => AuthMode.local),
            backendModeProvider.overrideWith((ref) => BackendMode.local),
            localStoreProvider.overrideWith((ref) => store),
          ],
        );
        addTearDown(container.dispose);

        // Sem usuário autenticado localmente -> idle, sem permissões.
        store.signOut();
        final loggedOut = container.read(eventEffectiveAccessProvider(eventId));
        expect(loggedOut.isRemote, isFalse);
        expect(loggedOut.hasEventAccess, isFalse);
        expect(loggedOut.canManageEvent, isFalse);

        // Coordenador local -> controle completo.
        store.signIn(name: 'Carlos', role: UserRole.coordinator);
        final coord = container.read(eventEffectiveAccessProvider(eventId));
        expect(coord.isRemote, isFalse);
        expect(coord.isReady, isTrue);
        expect(coord.hasEventAccess, isTrue);
        expect(coord.canManageEvent, isTrue);
        expect(coord.canViewVehicles, isTrue);
        expect(coord.canManageVehicles, isTrue);
        expect(coord.canAllocatePassengers, isTrue);
        expect(coord.canDesignateStaff, isTrue);
        expect(coord.hasVehicleScopeRestriction, isFalse);

        // Capitão local -> restrito ao veículo atribuído, sem gestão.
        store.signIn(
          name: 'Capitão',
          role: UserRole.captain,
          assignedVehicleId: vehicleId,
        );
        final captain = container.read(eventEffectiveAccessProvider(eventId));
        expect(captain.isRemote, isFalse);
        expect(captain.isReady, isTrue);
        expect(captain.hasEventAccess, isTrue);
        expect(captain.canManageEvent, isFalse);
        expect(captain.canManageVehicles, isFalse);
        expect(captain.canAllocatePassengers, isFalse);
        expect(captain.canDesignateStaff, isFalse);
        expect(captain.canViewVehicles, isTrue);
        expect(captain.hasVehicleScopeRestriction, isTrue);
        expect(captain.authorizedVehicleIds, [vehicleId]);
        expect(captain.canAccessVehicle(vehicleId), isTrue);
        expect(captain.canAccessVehicle('outro-veiculo'), isFalse);
        expect(captain.canMarkPassengerDesisted(vehicleId), isTrue);
        expect(captain.canMarkPassengerDesisted('outro-veiculo'), isFalse);
      },
    );
  });

  group('canMarkPassengerDesisted e mapeamento de erros (Fase B.2.5.1)', () {
    const congId = 'cong-b251';
    const eventId = 'ev-b251';
    const otherEventId = 'ev-other';
    const v1 = 'veh-1';
    const v2 = 'veh-2';
    const vOther = 'veh-other';

    test('Admin e Coordenador podem desistir nos veículos do evento', () {
      final adminContainer = _remoteContainer(
        snapshot: AuthorizationSnapshot(
          loadState: AuthorizationLoadState.ready,
          context: const AuthorizationContext(
            userId: 'u-admin',
            congregationId: congId,
            isEnvironmentAdmin: true,
            isCongregationMember: true,
            membershipActive: true,
            eventCongregationIds: {eventId: congId},
            vehicleEventIds: {v1: eventId, v2: eventId, vOther: otherEventId},
          ),
        ),
      );
      addTearDown(adminContainer.dispose);
      final admin = adminContainer.read(eventEffectiveAccessProvider(eventId));
      expect(admin.canMarkPassengerDesisted(v1), isTrue);
      expect(admin.canMarkPassengerDesisted(v2), isTrue);
      expect(admin.canMarkPassengerDesisted(vOther), isFalse);
      expect(admin.view?.canMarkDesistedForVehicle(v1), isTrue);

      final coordContainer = _remoteContainer(
        snapshot: AuthorizationSnapshot(
          loadState: AuthorizationLoadState.ready,
          context: const AuthorizationContext(
            userId: 'u-coord',
            congregationId: congId,
            isCongregationMember: true,
            membershipActive: true,
            eventCongregationIds: {eventId: congId},
            vehicleEventIds: {v1: eventId, v2: eventId, vOther: otherEventId},
            assignments: [
              AccessAssignment(
                id: 'a-coord',
                congregationId: congId,
                userId: 'u-coord',
                role: EventAccessRole.coordinator,
                scopeKind: AssignmentScopeKind.specificEvent,
                eventIds: [eventId],
              ),
            ],
          ),
        ),
      );
      addTearDown(coordContainer.dispose);
      final coord = coordContainer.read(eventEffectiveAccessProvider(eventId));
      expect(coord.canMarkPassengerDesisted(v1), isTrue);
      expect(coord.canMarkPassengerDesisted(v2), isTrue);
      expect(coord.canMarkPassengerDesisted(vOther), isFalse);
      expect(coord.view?.canMarkDesistedForVehicle(v2), isTrue);
    });

    test(
      'Ajudante do Coordenador depende exclusivamente de allocate_passengers',
      () {
        final withAlloc = _remoteContainer(
          snapshot: AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: const AuthorizationContext(
              userId: 'u-helper-alloc',
              congregationId: congId,
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {eventId: congId},
              vehicleEventIds: {v1: eventId, v2: eventId},
              assignments: [
                AccessAssignment(
                  id: 'a-helper-alloc',
                  congregationId: congId,
                  userId: 'u-helper-alloc',
                  role: EventAccessRole.coordinatorHelper,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: [eventId],
                  permissions: {SctPermission.allocatePassengers: true},
                ),
              ],
            ),
          ),
        );
        addTearDown(withAlloc.dispose);
        final allowed = withAlloc.read(eventEffectiveAccessProvider(eventId));
        expect(allowed.canAllocatePassengers, isTrue);
        expect(allowed.canMarkPassengerDesisted(v1), isTrue);
        expect(allowed.canMarkPassengerDesisted(v2), isTrue);

        final withoutAlloc = _remoteContainer(
          snapshot: AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: const AuthorizationContext(
              userId: 'u-helper-checkin',
              congregationId: congId,
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {eventId: congId},
              vehicleEventIds: {v1: eventId, v2: eventId},
              assignments: [
                AccessAssignment(
                  id: 'a-helper-checkin',
                  congregationId: congId,
                  userId: 'u-helper-checkin',
                  role: EventAccessRole.coordinatorHelper,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: [eventId],
                  permissions: {SctPermission.performCheckIn: true},
                ),
              ],
            ),
          ),
        );
        addTearDown(withoutAlloc.dispose);
        final blocked = withoutAlloc.read(
          eventEffectiveAccessProvider(eventId),
        );
        expect(blocked.canAllocatePassengers, isFalse);
        expect(blocked.canMarkPassengerDesisted(v1), isFalse);
        expect(blocked.canMarkPassengerDesisted(v2), isFalse);
      },
    );

    test(
      'Capitão e Ajudante de Capitão ficam restritos ao veículo autorizado e não recebem permissão para alocar',
      () {
        final captainContainer = _remoteContainer(
          snapshot: AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: const AuthorizationContext(
              userId: 'u-cap',
              congregationId: congId,
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {eventId: congId},
              vehicleEventIds: {v1: eventId, v2: eventId, vOther: otherEventId},
              assignments: [
                AccessAssignment(
                  id: 'a-cap',
                  congregationId: congId,
                  userId: 'u-cap',
                  role: EventAccessRole.busCaptain,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: [eventId],
                  authorizedVehicleIds: [v1],
                ),
              ],
            ),
          ),
        );
        addTearDown(captainContainer.dispose);
        final cap = captainContainer.read(
          eventEffectiveAccessProvider(eventId),
        );
        expect(cap.canMarkPassengerDesisted(v1), isTrue);
        expect(cap.canMarkPassengerDesisted(v2), isFalse);
        expect(cap.canMarkPassengerDesisted(vOther), isFalse);
        expect(cap.canAllocatePassengers, isFalse);
        expect(cap.view?.canMarkDesistedForVehicle(v1), isTrue);
        expect(cap.view?.canMarkDesistedForVehicle(v2), isFalse);

        final helperAuthorizedContainer = _remoteContainer(
          snapshot: AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: const AuthorizationContext(
              userId: 'u-cap-helper',
              congregationId: congId,
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {eventId: congId},
              vehicleEventIds: {v1: eventId, v2: eventId},
              assignments: [
                AccessAssignment(
                  id: 'a-cap-helper',
                  congregationId: congId,
                  userId: 'u-cap-helper',
                  role: EventAccessRole.captainHelper,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: [eventId],
                  authorizedVehicleIds: [v1],
                  checkInAuthorized: true,
                ),
              ],
            ),
          ),
        );
        addTearDown(helperAuthorizedContainer.dispose);
        final capHelper = helperAuthorizedContainer.read(
          eventEffectiveAccessProvider(eventId),
        );
        expect(capHelper.canMarkPassengerDesisted(v1), isTrue);
        expect(capHelper.canMarkPassengerDesisted(v2), isFalse);
        expect(capHelper.canAllocatePassengers, isFalse);

        // CAPTAIN_HELPER sem flag operacional falha de forma fechada
        final helperNoFlagsContainer = _remoteContainer(
          snapshot: AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: const AuthorizationContext(
              userId: 'u-cap-helper-off',
              congregationId: congId,
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {eventId: congId},
              vehicleEventIds: {v1: eventId, v2: eventId},
              assignments: [
                AccessAssignment(
                  id: 'a-cap-helper-off',
                  congregationId: congId,
                  userId: 'u-cap-helper-off',
                  role: EventAccessRole.captainHelper,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: [eventId],
                  authorizedVehicleIds: [v1],
                  checkInAuthorized: false,
                  checkOutAuthorized: false,
                ),
              ],
            ),
          ),
        );
        addTearDown(helperNoFlagsContainer.dispose);
        final capHelperOff = helperNoFlagsContainer.read(
          eventEffectiveAccessProvider(eventId),
        );
        expect(capHelperOff.canMarkPassengerDesisted(v1), isFalse);
        expect(capHelperOff.canAllocatePassengers, isFalse);

        // Combinação de atribuições não globaliza frota
        final multiContainer = _remoteContainer(
          snapshot: AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: const AuthorizationContext(
              userId: 'u-multi',
              congregationId: congId,
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {eventId: congId},
              vehicleEventIds: {v1: eventId, v2: eventId},
              assignments: [
                AccessAssignment(
                  id: 'a-ch',
                  congregationId: congId,
                  userId: 'u-multi',
                  role: EventAccessRole.coordinatorHelper,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: [eventId],
                  permissions: {SctPermission.performCheckIn: true},
                ),
                AccessAssignment(
                  id: 'a-bc',
                  congregationId: congId,
                  userId: 'u-multi',
                  role: EventAccessRole.busCaptain,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: [eventId],
                  authorizedVehicleIds: [v1],
                ),
              ],
            ),
          ),
        );
        addTearDown(multiContainer.dispose);
        final multi = multiContainer.read(
          eventEffectiveAccessProvider(eventId),
        );
        expect(multi.canMarkPassengerDesisted(v1), isTrue);
        expect(multi.canMarkPassengerDesisted(v2), isFalse);
        expect(multi.canAllocatePassengers, isFalse);
      },
    );

    test(
      'Usuário sem autorização, loading, erro ou contexto indisponível são bloqueados',
      () {
        final noAccessContainer = _remoteContainer(
          snapshot: AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: const AuthorizationContext(
              userId: 'u-none',
              congregationId: congId,
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {eventId: congId},
              vehicleEventIds: {v1: eventId},
            ),
          ),
        );
        addTearDown(noAccessContainer.dispose);
        final noAccess = noAccessContainer.read(
          eventEffectiveAccessProvider(eventId),
        );
        expect(noAccess.canMarkPassengerDesisted(v1), isFalse);

        final loadingContainer = _remoteContainer(
          snapshot: const AuthorizationSnapshot(
            loadState: AuthorizationLoadState.loading,
          ),
        );
        addTearDown(loadingContainer.dispose);
        expect(
          loadingContainer
              .read(eventEffectiveAccessProvider(eventId))
              .canMarkPassengerDesisted(v1),
          isFalse,
        );

        final errorContainer = _remoteContainer(
          snapshot: const AuthorizationSnapshot(
            loadState: AuthorizationLoadState.error,
            errorMessage: 'Falha de rede',
          ),
        );
        addTearDown(errorContainer.dispose);
        expect(
          errorContainer
              .read(eventEffectiveAccessProvider(eventId))
              .canMarkPassengerDesisted(v1),
          isFalse,
        );
      },
    );

    test('mapSupabaseError mapeia os quatro códigos de erro da B.2.5.1', () {
      final inactive = mapSupabaseError(Exception('PASSENGER_INACTIVE'));
      expect(inactive.ok, isFalse);
      expect(inactive.message, contains('inativo'));

      final mismatch = mapSupabaseError(Exception('ALLOCATION_EVENT_MISMATCH'));
      expect(mismatch.ok, isFalse);
      expect(mismatch.message, contains('evento'));

      final notFound = mapSupabaseError(
        Exception('ALLOCATION_NOT_FOUND_OR_INACTIVE'),
      );
      expect(notFound.ok, isFalse);
      expect(notFound.message, 'Alocação não encontrada ou inativa.');

      final closed = mapSupabaseError(
        Exception('EVENT_NOT_ACCEPTING_OPERATIONS'),
      );
      expect(closed.ok, isFalse);
      expect(
        closed.message,
        'Este evento está encerrado ou arquivado e não aceita alterações.',
      );
    });
  });
}
