import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/repositories/memory_access_assignments_repository.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/authorization/authorization.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const resolver = PermissionResolver();
  const cong = 'cong-1';
  const eventA = 'event-a';
  const eventB = 'event-b';
  const eventFuture = 'event-future';
  const otherCongEvent = 'event-other-cong';
  const vehicle1 = 'veh-1';
  const vehicle2 = 'veh-2';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  AuthorizationContext adminCtx() => AuthorizationContext(
    userId: 'admin-1',
    congregationId: cong,
    isEnvironmentAdmin: true,
    isCongregationMember: true,
    membershipActive: true,
    eventCongregationIds: {
      eventA: cong,
      eventB: cong,
      eventFuture: cong,
      otherCongEvent: 'cong-other',
    },
  );

  AuthorizationContext memberCtx({
    required String userId,
    List<AccessAssignment> assignments = const [],
  }) => AuthorizationContext(
    userId: userId,
    congregationId: cong,
    isEnvironmentAdmin: false,
    isCongregationMember: true,
    membershipActive: true,
    assignments: assignments,
    eventCongregationIds: {
      eventA: cong,
      eventB: cong,
      eventFuture: cong,
      otherCongEvent: 'cong-other',
    },
    vehicleEventIds: {vehicle1: eventA, vehicle2: eventA},
  );

  AccessAssignment assignment({
    required String id,
    required String userId,
    required EventAccessRole role,
    required AssignmentScopeKind scope,
    List<String> eventIds = const [],
    Map<SctPermission, bool> permissions = const {},
    List<String> vehicles = const [],
    bool checkIn = false,
    bool checkOut = false,
  }) => AccessAssignment(
    id: id,
    congregationId: cong,
    userId: userId,
    role: role,
    scopeKind: scope,
    eventIds: eventIds,
    permissions: permissions,
    authorizedVehicleIds: vehicles,
    checkInAuthorized: checkIn,
    checkOutAuthorized: checkOut,
  );

  group('Administrador', () {
    test('acessa todos os eventos do próprio ambiente sem event_staff', () {
      final ctx = adminCtx();
      expect(ctx.assignments, isEmpty);
      for (final eventId in [eventA, eventB, eventFuture]) {
        expect(
          resolver.can(ctx, SctPermission.manageEvent, eventId: eventId),
          isTrue,
        );
        expect(
          resolver.can(ctx, SctPermission.viewFinancialData, eventId: eventId),
          isTrue,
        );
        expect(
          resolver.can(ctx, SctPermission.deletePassages, eventId: eventId),
          isTrue,
        );
      }
    });

    test('não acessa outro ambiente', () {
      final ctx = adminCtx();
      expect(
        resolver.can(ctx, SctPermission.viewPassages, eventId: otherCongEvent),
        isFalse,
      );
    });

    test('pode nomear Coordenador', () {
      expect(
        resolver.canAssignRole(
          adminCtx(),
          eventId: eventA,
          targetRole: EventAccessRole.coordinator,
        ),
        isTrue,
      );
    });
  });

  group('Coordenador', () {
    late AuthorizationContext ctx;

    setUp(() {
      ctx = memberCtx(
        userId: 'coord-1',
        assignments: [
          assignment(
            id: 'a1',
            userId: 'coord-1',
            role: EventAccessRole.coordinator,
            scope: AssignmentScopeKind.selectedEvents,
            eventIds: [eventA],
          ),
        ],
      );
    });

    test('possui permissões operacionais no evento atribuído', () {
      for (final p in SctPermission.values) {
        expect(resolver.can(ctx, p, eventId: eventA), isTrue, reason: p.name);
      }
    });

    test('não acessa eventos fora do escopo', () {
      expect(
        resolver.can(ctx, SctPermission.viewPassages, eventId: eventB),
        isFalse,
      );
    });

    test('não promove a Administrador/Coordenador via delegação comum', () {
      expect(
        resolver.canAssignRole(
          ctx,
          eventId: eventA,
          targetRole: EventAccessRole.coordinator,
        ),
        isFalse,
      );
      expect(
        resolver.canAssignRole(
          ctx,
          eventId: eventA,
          targetRole: EventAccessRole.coordinatorHelper,
        ),
        isTrue,
      );
    });

    test('não delega em evento que não coordena', () {
      expect(
        resolver.canAssignRole(
          ctx,
          eventId: eventB,
          targetRole: EventAccessRole.busCaptain,
        ),
        isFalse,
      );
    });
  });

  group('Ajudante do Coordenador — 10 permissões + leitura financeira', () {
    AuthorizationContext helper({Map<SctPermission, bool> flags = const {}}) {
      return memberCtx(
        userId: 'helper-1',
        assignments: [
          assignment(
            id: 'h1',
            userId: 'helper-1',
            role: EventAccessRole.coordinatorHelper,
            scope: AssignmentScopeKind.specificEvent,
            eventIds: [eventA],
            permissions: flags,
          ),
        ],
      );
    }

    test('com todas as ops desabilitadas ainda lê passagens e financeiro', () {
      final ctx = helper();
      expect(
        resolver.can(ctx, SctPermission.viewPassages, eventId: eventA),
        isTrue,
      );
      expect(
        resolver.can(ctx, SctPermission.viewFinancialData, eventId: eventA),
        isTrue,
      );
      expect(
        resolver.can(ctx, SctPermission.viewReceipts, eventId: eventA),
        isTrue,
      );
      expect(
        resolver.can(ctx, SctPermission.viewPassengerLists, eventId: eventA),
        isTrue,
      );
      for (final p in coordinatorHelperOperationalPermissions) {
        expect(resolver.can(ctx, p, eventId: eventA), isFalse, reason: p.name);
      }
    });

    test('cada permissão operacional é independente', () {
      for (final p in coordinatorHelperOperationalPermissions) {
        final only = helper(flags: {p: true});
        expect(resolver.can(only, p, eventId: eventA), isTrue);
        for (final other in coordinatorHelperOperationalPermissions) {
          if (other == p) continue;
          expect(
            resolver.can(only, other, eventId: eventA),
            isFalse,
            reason: '${p.name} não deve conceder ${other.name}',
          );
        }
      }
    });

    test('leitura financeira não concede alteração de pagamentos', () {
      final ctx = helper();
      expect(
        resolver.can(ctx, SctPermission.viewFinancialData, eventId: eventA),
        isTrue,
      );
      // Não há SctPermission.managePayments — alteração financeira não listada
      // nas 10 ops; manageEvent/Staff negados.
      expect(
        resolver.can(ctx, SctPermission.manageEvent, eventId: eventA),
        isFalse,
      );
      expect(
        resolver.can(ctx, SctPermission.manageEventStaff, eventId: eventA),
        isFalse,
      );
    });
  });

  group('Capitão e Ajudante do Capitão', () {
    test(
      'Capitão vê/exporta listas; check-in sem veículo autorizado é negado',
      () {
        final ctx = memberCtx(
          userId: 'cap-1',
          assignments: [
            assignment(
              id: 'c1',
              userId: 'cap-1',
              role: EventAccessRole.busCaptain,
              scope: AssignmentScopeKind.specificEvent,
              eventIds: [eventA],
              vehicles: [vehicle1],
            ),
          ],
        );
        expect(
          resolver.can(ctx, SctPermission.viewPassengerLists, eventId: eventA),
          isTrue,
        );
        expect(
          resolver.can(ctx, SctPermission.exportLists, eventId: eventA),
          isTrue,
        );
        expect(
          resolver.can(ctx, SctPermission.performCheckIn, eventId: eventA),
          isFalse,
        );
        expect(
          resolver.can(
            ctx,
            SctPermission.performCheckIn,
            eventId: eventA,
            vehicleId: vehicle2,
          ),
          isFalse,
        );
        expect(
          resolver.can(
            ctx,
            SctPermission.performCheckIn,
            eventId: eventA,
            vehicleId: vehicle1,
          ),
          isTrue,
        );
        expect(
          resolver.can(ctx, SctPermission.viewPassages, eventId: eventB),
          isFalse,
        );
      },
    );

    test(
      'Ajudante do Capitão: check-in default off; flag sem veículo não libera',
      () {
        final off = memberCtx(
          userId: 'ch-1',
          assignments: [
            assignment(
              id: 'ch',
              userId: 'ch-1',
              role: EventAccessRole.captainHelper,
              scope: AssignmentScopeKind.specificEvent,
              eventIds: [eventA],
              vehicles: [vehicle1],
            ),
          ],
        );
        expect(
          resolver.can(off, SctPermission.exportLists, eventId: eventA),
          isTrue,
        );
        expect(
          resolver.can(
            off,
            SctPermission.performCheckIn,
            eventId: eventA,
            vehicleId: vehicle1,
          ),
          isFalse,
        );

        final flagged = memberCtx(
          userId: 'ch-1',
          assignments: [
            assignment(
              id: 'ch',
              userId: 'ch-1',
              role: EventAccessRole.captainHelper,
              scope: AssignmentScopeKind.specificEvent,
              eventIds: [eventA],
              vehicles: const [],
              checkIn: true,
            ),
          ],
        );
        expect(
          resolver.can(
            flagged,
            SctPermission.performCheckIn,
            eventId: eventA,
            vehicleId: vehicle1,
          ),
          isFalse,
        );
      },
    );
  });

  group('Escopo', () {
    test('ALL_EVENTS cobre eventos atuais e futuros do ambiente', () {
      final ctx = memberCtx(
        userId: 'u-all',
        assignments: [
          assignment(
            id: 'all',
            userId: 'u-all',
            role: EventAccessRole.coordinator,
            scope: AssignmentScopeKind.allEvents,
          ),
        ],
      );
      expect(
        resolver.can(ctx, SctPermission.manageEvent, eventId: eventA),
        isTrue,
      );
      expect(
        resolver.can(ctx, SctPermission.manageEvent, eventId: eventFuture),
        isTrue,
      );
      expect(
        resolver.can(ctx, SctPermission.manageEvent, eventId: otherCongEvent),
        isFalse,
      );
    });

    test('SELECTED_EVENTS e SPECIFIC_EVENT respeitam a lista', () {
      final selected = memberCtx(
        userId: 'u-sel',
        assignments: [
          assignment(
            id: 'sel',
            userId: 'u-sel',
            role: EventAccessRole.coordinatorHelper,
            scope: AssignmentScopeKind.selectedEvents,
            eventIds: [eventA, eventB],
          ),
        ],
      );
      expect(
        resolver.can(selected, SctPermission.viewPassages, eventId: eventA),
        isTrue,
      );
      expect(
        resolver.can(
          selected,
          SctPermission.viewPassages,
          eventId: eventFuture,
        ),
        isFalse,
      );

      final specific = memberCtx(
        userId: 'u-sp',
        assignments: [
          assignment(
            id: 'sp',
            userId: 'u-sp',
            role: EventAccessRole.busCaptain,
            scope: AssignmentScopeKind.specificEvent,
            eventIds: [eventB],
          ),
        ],
      );
      expect(
        resolver.can(specific, SctPermission.exportLists, eventId: eventB),
        isTrue,
      );
      expect(
        resolver.can(specific, SctPermission.exportLists, eventId: eventA),
        isFalse,
      );
    });

    test('manipular eventId do cliente não amplia acesso', () {
      final ctx = memberCtx(
        userId: 'u1',
        assignments: [
          assignment(
            id: 'x',
            userId: 'u1',
            role: EventAccessRole.coordinator,
            scope: AssignmentScopeKind.specificEvent,
            eventIds: [eventA],
          ),
        ],
      );
      expect(
        resolver.can(ctx, SctPermission.manageEvent, eventId: eventB),
        isFalse,
      );
      expect(
        resolver.can(ctx, SctPermission.manageEvent, eventId: ''),
        isFalse,
      );
    });
  });

  group('Fail-closed e segurança de delegação', () {
    test('sem sessão válida nega', () {
      expect(
        resolver.can(
          const AuthorizationContext(),
          SctPermission.viewPassages,
          eventId: eventA,
        ),
        isFalse,
      );
    });

    test('não altera a própria atribuição', () {
      final ctx = adminCtx();
      expect(
        resolver.canModifyAssignmentOf(
          ctx,
          targetUserId: 'admin-1',
          eventId: eventA,
        ),
        isFalse,
      );
    });

    test('MemoryAccessAssignmentsRepository impede auto-atribuição', () async {
      final repo = MemoryAccessAssignmentsRepository(
        actorUserId: 'u1',
        actorIsAdmin: true,
      );
      final denied = await repo.assign(
        congregationId: cong,
        userId: 'u1',
        role: EventAccessRole.coordinator,
        scopeKind: AssignmentScopeKind.allEvents,
      );
      expect(denied.ok, isFalse);
      expect(denied.message, 'CANNOT_ASSIGN_SELF');
    });

    test('coordenador não cria ALL_EVENTS nem outro coordenador', () async {
      final repo = MemoryAccessAssignmentsRepository(
        actorUserId: 'coord',
        actorIsAdmin: false,
        actorCoordinatorEventIds: {eventA},
      );
      expect(
        (await repo.assign(
          congregationId: cong,
          userId: 'other',
          role: EventAccessRole.coordinator,
          scopeKind: AssignmentScopeKind.specificEvent,
          eventIds: [eventA],
        )).ok,
        isFalse,
      );
      expect(
        (await repo.assign(
          congregationId: cong,
          userId: 'other',
          role: EventAccessRole.coordinatorHelper,
          scopeKind: AssignmentScopeKind.allEvents,
        )).ok,
        isFalse,
      );
      expect(
        (await repo.assign(
          congregationId: cong,
          userId: 'other',
          role: EventAccessRole.coordinatorHelper,
          scopeKind: AssignmentScopeKind.specificEvent,
          eventIds: [eventA],
          permissions: {SctPermission.registerPassages: true},
        )).ok,
        isTrue,
      );
    });
  });

  group('Separação operacional no LocalAppStore', () {
    test(
      'designar passageiro não cria autorização; atribuir conta não muda veículo',
      () {
        final store = LocalAppStore()
          ..signIn(name: 'Coord', role: UserRole.coordinator);

        expect(
          store
              .assignVehicleStaff(
                eventId: SeedData.eventId,
                vehicleId: 'bus-1',
                captainPassengerId: 'p1',
              )
              .ok,
          isTrue,
        );
        expect(
          store
              .getEventTeam(SeedData.eventId)
              .any((m) => m.personId == 'p1' || m.role == UserRole.captain),
          isFalse,
        );

        expect(
          store
              .assignEventAccessStaff(
                eventId: SeedData.eventId,
                userId: 'auth-user-9',
                fullName: 'Conta',
                role: UserRole.captain,
                assignedVehicleId: 'bus-1',
              )
              .ok,
          isTrue,
        );
        expect(store.vehicleById('bus-1')!.captainPassengerId, 'p1');
        expect(
          store.vehicleById('bus-1')!.captainPassengerId,
          isNot(equals('auth-user-9')),
        );
      },
    );
  });

  group('OperationGuard', () {
    test('com contexto autenticado usa resolver', () {
      final guard = OperationGuard();
      final helper = memberCtx(
        userId: 'h',
        assignments: [
          assignment(
            id: '1',
            userId: 'h',
            role: EventAccessRole.coordinatorHelper,
            scope: AssignmentScopeKind.specificEvent,
            eventIds: [eventA],
          ),
        ],
      );
      expect(
        guard
            .require(
              SctPermission.registerPassages,
              eventId: eventA,
              context: helper,
            )
            .allowed,
        isFalse,
      );
      expect(
        guard
            .require(
              SctPermission.viewFinancialData,
              eventId: eventA,
              context: helper,
            )
            .allowed,
        isTrue,
      );
    });
  });
}
