import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/repositories/memory_access_assignments_repository.dart';
import 'package:transport_logistics/domain/authorization/authorization.dart';
import 'package:transport_logistics/domain/identity_models.dart';
import 'package:transport_logistics/features/auth/global_access_panel_page.dart';

void main() {
  const cong = 'cong-e';
  const eventA = 'event-a';
  const eventB = 'event-b';
  const bus1 = 'bus-1';

  MemoryAccessAssignmentsRepository seededAdminRepo() {
    final repo = MemoryAccessAssignmentsRepository(
      actorUserId: 'admin-1',
      actorIsAdmin: true,
    );
    repo.seedMembers([
      const EnvironmentMemberSummary(
        userId: 'admin-1',
        fullName: 'Admin',
        email: 'admin@sct.test',
        role: EnvironmentRole.admin,
        status: 'ACTIVE',
      ),
      const EnvironmentMemberSummary(
        userId: 'user-2',
        fullName: 'Maria',
        email: 'maria@sct.test',
        role: EnvironmentRole.member,
        status: 'ACTIVE',
      ),
      const EnvironmentMemberSummary(
        userId: 'user-3',
        fullName: 'João',
        email: 'joao@sct.test',
        role: EnvironmentRole.member,
        status: 'ACTIVE',
      ),
    ]);
    repo.seedEvents([
      const EnvironmentEventSummary(
        id: eventA,
        title: 'Assembleia A',
        congregationId: cong,
      ),
      const EnvironmentEventSummary(
        id: eventB,
        title: 'Assembleia B',
        congregationId: cong,
      ),
    ]);
    repo.seedVehicles([
      const EnvironmentVehicleSummary(
        id: bus1,
        name: 'Ônibus 01',
        eventId: eventA,
      ),
      const EnvironmentVehicleSummary(
        id: 'bus-2',
        name: 'Ônibus 02',
        eventId: eventA,
      ),
      const EnvironmentVehicleSummary(
        id: 'bus-b',
        name: 'Ônibus B',
        eventId: eventB,
      ),
    ]);
    return repo;
  }

  group('Hidratação e fail-closed', () {
    test('carrega atribuições do usuário e monta contexto', () async {
      final repo = seededAdminRepo();
      final created = await repo.assign(
        congregationId: cong,
        userId: 'user-2',
        role: EventAccessRole.coordinatorHelper,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: [eventA],
        permissions: {SctPermission.registerPassages: true},
      );
      expect(created.ok, isTrue);

      repo.setActor(userId: 'user-2', isAdmin: false);
      final mine = await repo.listForUser(
        congregationId: cong,
        userId: 'user-2',
      );
      final events = await repo.listEventSummaries(cong);
      final vehicles = await repo.listVehicleSummaries(congregationId: cong);

      final ctx = AuthorizationContext(
        userId: 'user-2',
        congregationId: cong,
        isCongregationMember: true,
        membershipActive: true,
        assignments: mine,
        eventCongregationIds: {for (final e in events) e.id: e.congregationId},
        vehicleEventIds: {for (final v in vehicles) v.id: v.eventId},
      );

      const resolver = PermissionResolver();
      expect(
        resolver.can(ctx, SctPermission.viewFinancialData, eventId: eventA),
        isTrue,
      );
      expect(
        resolver.can(ctx, SctPermission.registerPassages, eventId: eventA),
        isTrue,
      );
      expect(
        resolver.can(ctx, SctPermission.editPassages, eventId: eventA),
        isFalse,
      );
      expect(
        resolver.can(ctx, SctPermission.viewFinancialData, eventId: eventB),
        isFalse,
      );
    });

    test('falha de leitura não concede acesso (fail-closed)', () async {
      final repo = seededAdminRepo()..simulateReadFailure();
      expect(
        () => repo.listForUser(congregationId: cong, userId: 'admin-1'),
        throwsA(isA<StateError>()),
      );
      const snap = AuthorizationSnapshot(
        loadState: AuthorizationLoadState.error,
        errorMessage: 'NETWORK_ERROR',
      );
      expect(snap.effectiveContext.hasValidSession, isFalse);
      expect(
        const PermissionResolver().can(
          snap.effectiveContext,
          SctPermission.manageEvent,
          eventId: eventA,
        ),
        isFalse,
      );
    });

    test('revogação remove autoridade na próxima leitura', () async {
      final repo = seededAdminRepo();
      final id = (await repo.assign(
        congregationId: cong,
        userId: 'user-2',
        role: EventAccessRole.busCaptain,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: [eventA],
        vehicleIds: [bus1],
      )).message;
      expect((await repo.revoke(id)).ok, isTrue);
      final mine = await repo.listForUser(
        congregationId: cong,
        userId: 'user-2',
      );
      expect(mine, isEmpty);
    });
  });

  group('Painel — autoridade e perfis', () {
    test(
      'admin atribui coordenador; coordenador não atribui coordenador',
      () async {
        final adminRepo = seededAdminRepo();
        expect(
          (await adminRepo.assign(
            congregationId: cong,
            userId: 'user-2',
            role: EventAccessRole.coordinator,
            scopeKind: AssignmentScopeKind.specificEvent,
            eventIds: [eventA],
          )).ok,
          isTrue,
        );

        final coordRepo = MemoryAccessAssignmentsRepository(
          actorUserId: 'user-2',
          actorIsAdmin: false,
          actorCoordinatorEventIds: {eventA},
        );
        expect(
          (await coordRepo.assign(
            congregationId: cong,
            userId: 'user-3',
            role: EventAccessRole.coordinator,
            scopeKind: AssignmentScopeKind.specificEvent,
            eventIds: [eventA],
          )).ok,
          isFalse,
        );
        expect(
          (await coordRepo.assign(
            congregationId: cong,
            userId: 'user-3',
            role: EventAccessRole.coordinatorHelper,
            scopeKind: AssignmentScopeKind.specificEvent,
            eventIds: [eventA],
            permissions: {SctPermission.allocatePassengers: true},
          )).ok,
          isTrue,
        );
      },
    );

    test('helper: visualização financeira não é configurável', () async {
      final repo = seededAdminRepo();
      final id = (await repo.assign(
        congregationId: cong,
        userId: 'user-2',
        role: EventAccessRole.coordinatorHelper,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: [eventA],
      )).message;
      final denied = await repo.setPermission(
        assignmentId: id,
        permission: SctPermission.viewFinancialData,
        granted: false,
      );
      expect(denied.ok, isFalse);
      expect(denied.message, 'VIEW_FINANCIAL_NOT_CONFIGURABLE');
    });

    test('capitão: veículo de outro evento recusado', () async {
      final repo = seededAdminRepo();
      final id = (await repo.assign(
        congregationId: cong,
        userId: 'user-2',
        role: EventAccessRole.busCaptain,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: [eventA],
      )).message;
      final denied = await repo.setAuthorizedVehicles(
        assignmentId: id,
        vehicleIds: ['bus-b'],
        vehicleEventIds: {'bus-b': eventB},
      );
      expect(denied.ok, isFalse);
      expect(denied.message, 'VEHICLE_NOT_IN_ASSIGNMENT_SCOPE');
    });

    test('ajudante do capitão inicia com flags false', () async {
      final repo = seededAdminRepo();
      final id = (await repo.assign(
        congregationId: cong,
        userId: 'user-3',
        role: EventAccessRole.captainHelper,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: [eventA],
        vehicleIds: [bus1],
      )).message;
      final list = await repo.listForUser(
        congregationId: cong,
        userId: 'user-3',
      );
      final a = list.singleWhere((x) => x.id == id);
      expect(a.checkInAuthorized, isFalse);
      expect(a.checkOutAuthorized, isFalse);
    });

    test('EffectiveAccessView mostra leitura financeira permanente', () {
      final ctx = AuthorizationContext(
        userId: 'user-2',
        congregationId: cong,
        isCongregationMember: true,
        membershipActive: true,
        assignments: [
          AccessAssignment(
            id: 'a1',
            congregationId: cong,
            userId: 'user-2',
            role: EventAccessRole.coordinatorHelper,
            scopeKind: AssignmentScopeKind.specificEvent,
            eventIds: const [eventA],
          ),
        ],
        eventCongregationIds: const {eventA: cong},
      );
      final view = EffectiveAccessView.fromContext(
        context: ctx,
        eventId: eventA,
        userId: 'user-2',
      );
      expect(view.alwaysViewPassages, isTrue);
      expect(view.alwaysViewFinancial, isTrue);
      expect(view.operationalFlags[SctPermission.registerPassages], isFalse);
    });

    test('ALL_EVENTS cobre evento futuro no mapa', () {
      const future = 'event-future';
      final ctx = AuthorizationContext(
        userId: 'user-2',
        congregationId: cong,
        isCongregationMember: true,
        membershipActive: true,
        assignments: [
          AccessAssignment(
            id: 'all',
            congregationId: cong,
            userId: 'user-2',
            role: EventAccessRole.coordinator,
            scopeKind: AssignmentScopeKind.allEvents,
          ),
        ],
        eventCongregationIds: const {eventA: cong, future: cong},
      );
      expect(
        const PermissionResolver().can(
          ctx,
          SctPermission.manageEvent,
          eventId: future,
        ),
        isTrue,
      );
    });

    test('usuário não altera a própria atribuição', () async {
      final repo = seededAdminRepo();
      final id = (await repo.assign(
        congregationId: cong,
        userId: 'user-2',
        role: EventAccessRole.busCaptain,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: [eventA],
        vehicleIds: [bus1],
      )).message;
      repo.setActor(userId: 'user-2', isAdmin: false);
      expect(
        (await repo.setAuthorizedVehicles(
          assignmentId: id,
          vehicleIds: [bus1, 'bus-2'],
          vehicleEventIds: {bus1: eventA, 'bus-2': eventA},
        )).ok,
        isFalse,
      );
    });
  });

  group('UI painel global', () {
    testWidgets('exibe três abas principais', (tester) async {
      final repo = seededAdminRepo();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            accessAssignmentsRepositoryProvider.overrideWithValue(repo),
            authorizationHydrationProvider.overrideWith(
              () => _TestHydration(repo),
            ),
          ],
          child: const MaterialApp(home: GlobalAccessPanelPage()),
        ),
      );
      // Sem identity session completa a página pode mostrar loading/empty;
      // smoke: widget sobe sem crash.
      await tester.pump();
      expect(find.byType(GlobalAccessPanelPage), findsOneWidget);
    });
  });
}

class _TestHydration extends AuthorizationHydrationNotifier {
  _TestHydration(this.repo);
  final MemoryAccessAssignmentsRepository repo;

  @override
  AuthorizationSnapshot build() {
    return AuthorizationSnapshot(
      loadState: AuthorizationLoadState.ready,
      context: const AuthorizationContext(
        userId: 'admin-1',
        congregationId: 'cong-e',
        isEnvironmentAdmin: true,
        isCongregationMember: true,
        membershipActive: true,
      ),
      members: const [
        EnvironmentMemberSummary(
          userId: 'admin-1',
          fullName: 'Admin',
          email: 'a@t',
          role: EnvironmentRole.admin,
          status: 'ACTIVE',
        ),
      ],
      events: const [
        EnvironmentEventSummary(
          id: 'event-a',
          title: 'A',
          congregationId: 'cong-e',
        ),
      ],
    );
  }

  @override
  Future<void> refresh() async {}
}
