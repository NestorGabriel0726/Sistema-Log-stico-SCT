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
  final vehicleAuth = VehicleCheckAuthorization(resolver: resolver);
  const cong = 'cong-1';
  const eventA = 'event-a';
  const eventB = 'event-b';
  const otherCongEvent = 'event-other';
  const bus01 = 'bus-01';
  const bus02 = 'bus-02';
  const busOtherEvent = 'bus-other-event';
  const busOtherEnv = 'bus-other-env';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  AuthorizationContext ctx({
    required String userId,
    List<AccessAssignment> assignments = const [],
    bool admin = false,
  }) => AuthorizationContext(
    userId: userId,
    congregationId: cong,
    isEnvironmentAdmin: admin,
    isCongregationMember: true,
    membershipActive: true,
    assignments: assignments,
    eventCongregationIds: {
      eventA: cong,
      eventB: cong,
      otherCongEvent: 'cong-other',
    },
    vehicleEventIds: {
      bus01: eventA,
      bus02: eventA,
      busOtherEvent: eventB,
      busOtherEnv: otherCongEvent,
    },
  );

  AccessAssignment captain({
    required String userId,
    List<String> vehicles = const [],
    AssignmentScopeKind scope = AssignmentScopeKind.specificEvent,
    List<String> eventIds = const [eventA],
    DateTime? revokedAt,
  }) => AccessAssignment(
    id: 'cap-$userId',
    congregationId: cong,
    userId: userId,
    role: EventAccessRole.busCaptain,
    scopeKind: scope,
    eventIds: eventIds,
    authorizedVehicleIds: vehicles,
    revokedAt: revokedAt,
  );

  AccessAssignment helper({
    required String userId,
    List<String> vehicles = const [],
    bool checkIn = false,
    bool checkOut = false,
    DateTime? revokedAt,
  }) => AccessAssignment(
    id: 'help-$userId',
    congregationId: cong,
    userId: userId,
    role: EventAccessRole.captainHelper,
    scopeKind: AssignmentScopeKind.specificEvent,
    eventIds: const [eventA],
    authorizedVehicleIds: vehicles,
    checkInAuthorized: checkIn,
    checkOutAuthorized: checkOut,
    revokedAt: revokedAt,
  );

  group('Capitão — vínculo por veículo', () {
    test('autorizado no ônibus 01 opera ida e volta nele', () {
      final c = ctx(
        userId: 'cap-1',
        assignments: [
          captain(userId: 'cap-1', vehicles: [bus01]),
        ],
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: eventA,
              vehicleId: bus01,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isTrue,
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: eventA,
              vehicleId: bus01,
              direction: 'RETURN',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isTrue,
      );
    });

    test('não opera ônibus 02 nem outro evento', () {
      final c = ctx(
        userId: 'cap-1',
        assignments: [
          captain(userId: 'cap-1', vehicles: [bus01]),
        ],
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: eventA,
              vehicleId: bus02,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isFalse,
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: eventB,
              vehicleId: busOtherEvent,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isFalse,
      );
    });

    test('sem vínculo de veículo não opera nenhum', () {
      final c = ctx(
        userId: 'cap-1',
        assignments: [captain(userId: 'cap-1', vehicles: const [])],
      );
      expect(
        resolver.can(
          c,
          SctPermission.performCheckIn,
          eventId: eventA,
          vehicleId: bus01,
        ),
        isFalse,
      );
      expect(
        resolver.can(c, SctPermission.performCheckIn, eventId: eventA),
        isFalse,
      );
    });

    test('sem sessão válida não opera', () {
      expect(
        vehicleAuth
            .authorize(
              context: const AuthorizationContext(),
              eventId: eventA,
              vehicleId: bus01,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isFalse,
      );
    });

    test('papel BUS_CAPTAIN sozinho não libera todos os veículos', () {
      final c = ctx(
        userId: 'cap-1',
        assignments: [
          captain(userId: 'cap-1', vehicles: [bus01]),
        ],
      );
      expect(
        resolver.can(c, SctPermission.viewPassengerLists, eventId: eventA),
        isTrue,
      );
      expect(
        resolver.can(
          c,
          SctPermission.performCheckIn,
          eventId: eventA,
          vehicleId: bus02,
        ),
        isFalse,
      );
    });
  });

  group('Ajudante do Capitão — flags independentes', () {
    test('inicia com check-in e check-out desabilitados', () {
      final c = ctx(
        userId: 'h1',
        assignments: [
          helper(userId: 'h1', vehicles: [bus02]),
        ],
      );
      expect(
        resolver.can(
          c,
          SctPermission.performCheckIn,
          eventId: eventA,
          vehicleId: bus02,
        ),
        isFalse,
      );
      expect(
        resolver.can(
          c,
          SctPermission.performCheckOut,
          eventId: eventA,
          vehicleId: bus02,
        ),
        isFalse,
      );
    });

    test('check-in habilitado libera ida e volta só no veículo correto', () {
      final c = ctx(
        userId: 'h1',
        assignments: [
          helper(userId: 'h1', vehicles: [bus02], checkIn: true),
        ],
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: eventA,
              vehicleId: bus02,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isTrue,
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: eventA,
              vehicleId: bus02,
              direction: 'RETURN',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isTrue,
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: eventA,
              vehicleId: bus02,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkOut,
            )
            .allowed,
        isFalse,
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: eventA,
              vehicleId: bus01,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isFalse,
      );
    });

    test('check-out habilitado libera ida e volta só no veículo correto', () {
      final c = ctx(
        userId: 'h1',
        assignments: [
          helper(userId: 'h1', vehicles: [bus02], checkOut: true),
        ],
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: eventA,
              vehicleId: bus02,
              direction: 'RETURN',
              operation: TripCheckOperation.checkOut,
            )
            .allowed,
        isTrue,
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: eventA,
              vehicleId: bus02,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkOut,
            )
            .allowed,
        isTrue,
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: eventA,
              vehicleId: bus02,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isFalse,
      );
    });

    test('ambas flags liberam ida e volta só no veículo autorizado', () {
      final c = ctx(
        userId: 'h1',
        assignments: [
          helper(
            userId: 'h1',
            vehicles: [bus02],
            checkIn: true,
            checkOut: true,
          ),
        ],
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: eventA,
              vehicleId: bus02,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isTrue,
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: eventA,
              vehicleId: bus02,
              direction: 'RETURN',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isTrue,
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: eventA,
              vehicleId: bus01,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isFalse,
      );
    });

    test('flag sem vínculo de veículo continua negada', () {
      final c = ctx(
        userId: 'h1',
        assignments: [
          helper(
            userId: 'h1',
            vehicles: const [],
            checkIn: true,
            checkOut: true,
          ),
        ],
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: eventA,
              vehicleId: bus02,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isFalse,
      );
    });
  });

  group('Escopo e manipulação de IDs', () {
    test('veículo de outro ambiente/evento é recusado', () {
      final c = ctx(
        userId: 'cap-1',
        assignments: [
          captain(
            userId: 'cap-1',
            vehicles: [bus01, busOtherEnv],
            eventIds: [eventA],
          ),
        ],
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: eventA,
              vehicleId: busOtherEnv,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isFalse,
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: otherCongEvent,
              vehicleId: busOtherEnv,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isFalse,
      );
    });

    test('vehicleId/eventId manipulados são recusados', () {
      final c = ctx(
        userId: 'cap-1',
        assignments: [
          captain(userId: 'cap-1', vehicles: [bus01]),
        ],
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: eventA,
              vehicleId: 'forged-bus',
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isFalse,
      );
      expect(
        vehicleAuth
            .authorize(
              context: c,
              eventId: 'forged-event',
              vehicleId: bus01,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isFalse,
      );
    });

    test('vínculo revogado bloqueia a próxima operação', () {
      final active = ctx(
        userId: 'cap-1',
        assignments: [
          captain(userId: 'cap-1', vehicles: [bus01]),
        ],
      );
      expect(
        vehicleAuth
            .authorize(
              context: active,
              eventId: eventA,
              vehicleId: bus01,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isTrue,
      );

      final revoked = ctx(
        userId: 'cap-1',
        assignments: [
          captain(
            userId: 'cap-1',
            vehicles: [bus01],
            revokedAt: DateTime.now(),
          ),
        ],
      );
      expect(
        vehicleAuth
            .authorize(
              context: revoked,
              eventId: eventA,
              vehicleId: bus01,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isFalse,
      );
    });
  });

  group('Separação operacional vs autorização de conta', () {
    test('designar Capitão/Ajudante operacional não libera check-in', () {
      final store = LocalAppStore()
        ..signIn(name: 'Coord', role: UserRole.coordinator);
      expect(
        store
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: 'bus-1',
              captainPassengerId: 'p1',
              helperPassengerId: 'p2',
            )
            .ok,
        isTrue,
      );
      expect(store.vehicleById('bus-1')!.captainPassengerId, 'p1');

      // Sessão como capitão sem assignedVehicleId de conta → gate local nega outros.
      store.signIn(name: 'Visitante', role: UserRole.captain);
      final denied = store.performCheckIn('a1', 'OUTBOUND');
      expect(denied.ok, isFalse);

      // Contexto remoto sem access_assignment_vehicles também nega.
      final remote = ctx(userId: 'auth-p1', assignments: const []);
      expect(
        vehicleAuth
            .authorize(
              context: remote,
              eventId: eventA,
              vehicleId: bus01,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isFalse,
      );
    });

    test('autorizar conta não altera designação operacional', () async {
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

      final repo = MemoryAccessAssignmentsRepository(
        actorUserId: 'admin',
        actorIsAdmin: true,
      );
      final assigned = await repo.assign(
        congregationId: cong,
        userId: 'auth-account',
        role: EventAccessRole.busCaptain,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: [SeedData.eventId],
        vehicleIds: ['bus-1'],
      );
      expect(assigned.ok, isTrue);
      expect(store.vehicleById('bus-1')!.captainPassengerId, 'p1');
    });

    test('revogar atribuição não limpa designação operacional', () async {
      final store = LocalAppStore()
        ..signIn(name: 'Coord', role: UserRole.coordinator);
      store.assignVehicleStaff(
        eventId: SeedData.eventId,
        vehicleId: 'bus-1',
        captainPassengerId: 'p1',
      );
      final repo = MemoryAccessAssignmentsRepository(
        actorUserId: 'admin',
        actorIsAdmin: true,
      );
      final id = (await repo.assign(
        congregationId: cong,
        userId: 'auth-account',
        role: EventAccessRole.busCaptain,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: [eventA],
        vehicleIds: [bus01],
      )).message;
      expect((await repo.revoke(id)).ok, isTrue);
      expect(store.vehicleById('bus-1')!.captainPassengerId, 'p1');
    });
  });

  group('Ida e volta independentes', () {
    test('direção e operação são eixos ortogonais', () {
      final c = ctx(
        userId: 'h1',
        assignments: [
          helper(userId: 'h1', vehicles: [bus01], checkIn: true),
        ],
      );
      expect(
        permissionForTripOperation(TripCheckOperation.checkIn),
        SctPermission.performCheckIn,
      );
      expect(
        permissionForTripOperation(TripCheckOperation.checkOut),
        SctPermission.performCheckOut,
      );
      // Check-in autorizado vale na IDA e na VOLTA.
      for (final dir in ['OUTBOUND', 'RETURN']) {
        expect(
          vehicleAuth
              .authorize(
                context: c,
                eventId: eventA,
                vehicleId: bus01,
                direction: dir,
                operation: TripCheckOperation.checkIn,
              )
              .allowed,
          isTrue,
          reason: 'checkIn+$dir',
        );
        expect(
          vehicleAuth
              .authorize(
                context: c,
                eventId: eventA,
                vehicleId: bus01,
                direction: dir,
                operation: TripCheckOperation.checkOut,
              )
              .allowed,
          isFalse,
          reason: 'checkOut+$dir sem flag',
        );
      }
    });

    test('bloqueio de veículo inválido vale nas duas direções e operações', () {
      final c = ctx(
        userId: 'cap-1',
        assignments: [
          captain(userId: 'cap-1', vehicles: [bus01]),
        ],
      );
      for (final dir in ['OUTBOUND', 'RETURN']) {
        for (final op in TripCheckOperation.values) {
          expect(
            vehicleAuth
                .authorize(
                  context: c,
                  eventId: eventA,
                  vehicleId: bus02,
                  direction: dir,
                  operation: op,
                )
                .allowed,
            isFalse,
            reason: '$dir+$op',
          );
        }
      }
    });
  });

  group('Segurança de delegação do vínculo', () {
    test('usuário não altera o próprio veículo autorizado', () async {
      final repo = MemoryAccessAssignmentsRepository(
        actorUserId: 'cap-1',
        actorIsAdmin: false,
        actorCoordinatorEventIds: {eventA},
      );
      // Simula atribuição existente do próprio usuário.
      repo.setActor(userId: 'admin', isAdmin: true);
      final created = await repo.assign(
        congregationId: cong,
        userId: 'cap-1',
        role: EventAccessRole.busCaptain,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: [eventA],
        vehicleIds: [bus01],
      );
      final assignmentId = created.message;

      repo.setActor(userId: 'cap-1', isAdmin: false, coordinatorEventIds: {});
      final denied = await repo.setAuthorizedVehicles(
        assignmentId: assignmentId,
        vehicleIds: [bus01, bus02],
        vehicleEventIds: {bus01: eventA, bus02: eventA},
      );
      expect(denied.ok, isFalse);
      expect(denied.message, 'CANNOT_MODIFY_SELF');
    });

    test('ajudante não habilita as próprias flags', () async {
      final repo = MemoryAccessAssignmentsRepository(
        actorUserId: 'admin',
        actorIsAdmin: true,
      );
      final created = await repo.assign(
        congregationId: cong,
        userId: 'helper-1',
        role: EventAccessRole.captainHelper,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: [eventA],
        vehicleIds: [bus01],
      );
      repo.setActor(userId: 'helper-1', isAdmin: false);
      final denied = await repo.setCaptainHelperCheckFlags(
        assignmentId: created.message,
        checkInAuthorized: true,
        checkOutAuthorized: true,
      );
      expect(denied.ok, isFalse);
      expect(denied.message, 'CANNOT_MODIFY_SELF');
    });

    test('coordenador só gerencia eventos que coordena', () async {
      final repo = MemoryAccessAssignmentsRepository(
        actorUserId: 'coord',
        actorIsAdmin: false,
        actorCoordinatorEventIds: {eventA},
      );
      final ok = await repo.assign(
        congregationId: cong,
        userId: 'cap-x',
        role: EventAccessRole.busCaptain,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: [eventA],
        vehicleIds: [bus01],
      );
      expect(ok.ok, isTrue);

      final denied = await repo.assign(
        congregationId: cong,
        userId: 'cap-y',
        role: EventAccessRole.busCaptain,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: [eventB],
        vehicleIds: [busOtherEvent],
      );
      expect(denied.ok, isFalse);
    });

    test('OperationGuard exige vehicleId para capitão remoto', () {
      final guard = OperationGuard();
      final c = ctx(
        userId: 'cap-1',
        assignments: [
          captain(userId: 'cap-1', vehicles: [bus01]),
        ],
      );
      expect(
        guard
            .requireTripCheck(
              eventId: eventA,
              vehicleId: '',
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
              context: c,
            )
            .allowed,
        isFalse,
      );
      expect(
        guard
            .requireTripCheck(
              eventId: eventA,
              vehicleId: bus01,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
              context: c,
            )
            .allowed,
        isTrue,
      );
    });
  });
}
