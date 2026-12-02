import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/authorization/authorization.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const resolver = PermissionResolver();
  final guard = OperationGuard(resolver: resolver);
  final vehicleAuth = VehicleCheckAuthorization(resolver: resolver);

  const cong = 'cong-f';
  const eventA = 'event-a';
  const bus01 = 'bus-01';
  const bus02 = 'bus-02';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  AuthorizationContext remoteCtx({
    required String userId,
    List<AccessAssignment> assignments = const [],
    bool admin = false,
    Map<String, String>? eventMap,
    Map<String, String>? vehicleMap,
  }) => AuthorizationContext(
    userId: userId,
    congregationId: cong,
    isEnvironmentAdmin: admin,
    isCongregationMember: true,
    membershipActive: true,
    assignments: assignments,
    eventCongregationIds: eventMap ?? {eventA: cong, SeedData.eventId: cong},
    vehicleEventIds:
        vehicleMap ??
        {
          bus01: eventA,
          bus02: eventA,
          for (final v in SeedData.vehicles) v.id: SeedData.eventId,
        },
  );

  AccessAssignment helperFlags({
    required Map<SctPermission, bool> flags,
    AssignmentScopeKind scope = AssignmentScopeKind.allEvents,
  }) => AccessAssignment(
    id: 'helper-1',
    congregationId: cong,
    userId: 'u-helper',
    role: EventAccessRole.coordinatorHelper,
    scopeKind: scope,
    eventIds: scope == AssignmentScopeKind.allEvents
        ? const []
        : const [eventA],
    permissions: flags,
  );

  AccessAssignment captain({required List<String> vehicles}) =>
      AccessAssignment(
        id: 'cap-1',
        congregationId: cong,
        userId: 'u-cap',
        role: EventAccessRole.busCaptain,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: const [eventA],
        authorizedVehicleIds: vehicles,
      );

  AccessAssignment captainHelper({
    required List<String> vehicles,
    bool checkIn = false,
    bool checkOut = false,
  }) => AccessAssignment(
    id: 'ch-1',
    congregationId: cong,
    userId: 'u-ch',
    role: EventAccessRole.captainHelper,
    scopeKind: AssignmentScopeKind.specificEvent,
    eventIds: const [eventA],
    authorizedVehicleIds: vehicles,
    checkInAuthorized: checkIn,
    checkOutAuthorized: checkOut,
  );

  void attach(
    LocalAppStore store,
    AuthorizationContext Function() readContext,
  ) {
    store.attachOperationalAuthorization(
      OperationalAuthorizationBridge(
        enabled: true,
        readContext: readContext,
        guard: guard,
        vehicleCheck: vehicleAuth,
      ),
    );
  }

  group('Ajudante do Coordenador — dez permissões + leitura financeira', () {
    test('cada flag operacional é exigida individualmente', () {
      final c = remoteCtx(
        userId: 'u-helper',
        assignments: [helperFlags(flags: const {})],
      );
      for (final p in coordinatorHelperOperationalPermissions) {
        expect(resolver.can(c, p, eventId: eventA), isFalse, reason: p.sqlCode);
      }
      expect(
        resolver.can(c, SctPermission.viewPassages, eventId: eventA),
        isTrue,
      );
      expect(
        resolver.can(c, SctPermission.viewFinancialData, eventId: eventA),
        isTrue,
      );
      expect(
        resolver.can(c, SctPermission.viewReceipts, eventId: eventA),
        isTrue,
      );
    });

    test('OperationGuard bloqueia mutação sem flag', () {
      final c = remoteCtx(
        userId: 'u-helper',
        assignments: [
          helperFlags(flags: {SctPermission.registerPassages: true}),
        ],
      );
      expect(
        guard
            .require(
              SctPermission.registerPassages,
              eventId: eventA,
              context: c,
            )
            .allowed,
        isTrue,
      );
      for (final p in [
        SctPermission.editPassages,
        SctPermission.deletePassages,
        SctPermission.createVehicles,
        SctPermission.allocatePassengers,
        SctPermission.exportLists,
        SctPermission.designateCaptain,
        SctPermission.designateHelper,
        SctPermission.performCheckIn,
        SctPermission.performCheckOut,
      ]) {
        expect(
          guard.require(p, eventId: eventA, context: c).allowed,
          isFalse,
          reason: p.sqlCode,
        );
      }
    });

    test('leitura financeira não concede escrita de pagamento no store', () {
      final store = LocalAppStore()
        ..signIn(name: 'Coord', role: UserRole.coordinator);
      attach(
        store,
        () => remoteCtx(
          userId: 'u-helper',
          assignments: [helperFlags(flags: const {})],
        ),
      );
      final passageId = SeedData.passages.first.id;
      final denied = store.addPayment(
        passageId: passageId,
        extraCents: 100,
        method: PaymentMethod.pix,
      );
      expect(denied.ok, isFalse);
    });
  });

  group('LocalAppStore — mutações protegidas (Auth remoto)', () {
    test('flags granulares no ponto de mutação', () {
      final store = LocalAppStore()
        ..signIn(name: 'Coord', role: UserRole.coordinator);
      var flags = <SctPermission, bool>{
        SctPermission.createVehicles: true,
        SctPermission.editPassages: false,
        SctPermission.deletePassages: false,
        SctPermission.allocatePassengers: false,
      };
      attach(
        store,
        () => remoteCtx(
          userId: 'u-helper',
          assignments: [helperFlags(flags: flags)],
        ),
      );

      expect(
        store
            .addVehicle(
              eventId: SeedData.eventId,
              name: 'Temp F',
              type: VehicleType.bus,
              physicalCapacity: 10,
              localCapacity: 10,
            )
            .ok,
        isTrue,
      );

      final passage = SeedData.passages.first;
      expect(
        store
            .updatePassage(
              passageId: passage.id,
              eventId: SeedData.eventId,
              buyerName: passage.buyerName,
              method: passage.paymentMethod,
              passengers: store
                  .passengersForEvent(SeedData.eventId)
                  .where((p) => passage.passengerIds.contains(p.id))
                  .map(
                    (p) => PassengerDraft(
                      id: p.id,
                      name: p.name,
                      documentType: p.documentType,
                      documentNumber: p.documentNumber,
                      dayIds: p.dayIds,
                      category: p.category,
                      birthDate: p.birthDate,
                      responsibleName: p.responsibleName,
                      responsiblePassengerId: p.responsiblePassengerId,
                    ),
                  )
                  .toList(),
            )
            .ok,
        isFalse,
      );

      expect(store.deletePassage(passageId: passage.id).result.ok, isFalse);

      final passengerId = SeedData.passengers.first.id;
      final vehicleId = SeedData.vehicles.first.id;
      expect(
        store
            .allocate(
              passengerId: passengerId,
              vehicleId: vehicleId,
              dayId: SeedData.days.first.id,
            )
            .ok,
        isFalse,
      );

      flags = {SctPermission.createVehicles: false};
      expect(
        store
            .addVehicle(
              eventId: SeedData.eventId,
              name: 'Negado',
              type: VehicleType.bus,
              physicalCapacity: 10,
              localCapacity: 10,
            )
            .ok,
        isFalse,
      );
    });

    test('fail-closed: contexto vazio nega mutação', () {
      final store = LocalAppStore()
        ..signIn(name: 'Coord', role: UserRole.coordinator);
      attach(store, () => const AuthorizationContext());
      expect(
        store
            .addVehicle(
              eventId: SeedData.eventId,
              name: 'X',
              type: VehicleType.bus,
              physicalCapacity: 10,
              localCapacity: 10,
            )
            .ok,
        isFalse,
      );
    });

    test('modo demo local permanece sem bridge', () {
      final store = LocalAppStore()
        ..signIn(name: 'Coord', role: UserRole.coordinator);
      expect(
        store
            .addVehicle(
              eventId: SeedData.eventId,
              name: 'Demo Bus',
              type: VehicleType.bus,
              physicalCapacity: 12,
              localCapacity: 12,
            )
            .ok,
        isTrue,
      );
    });

    test('designar capitão exige permissão no ponto de mutação', () {
      final store = LocalAppStore()
        ..signIn(name: 'Coord', role: UserRole.coordinator);
      attach(
        store,
        () => remoteCtx(
          userId: 'u-helper',
          assignments: [
            helperFlags(flags: {SctPermission.allocatePassengers: true}),
          ],
        ),
      );
      expect(
        store
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: SeedData.vehicles.first.id,
              captainPassengerId: SeedData.passengers.first.id,
            )
            .ok,
        isFalse,
      );

      attach(
        store,
        () => remoteCtx(
          userId: 'u-helper',
          assignments: [
            helperFlags(flags: {SctPermission.designateCaptain: true}),
          ],
        ),
      );
      expect(
        store
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: SeedData.vehicles.first.id,
              captainPassengerId: SeedData.passengers.first.id,
            )
            .ok,
        isTrue,
      );
    });
  });

  group('Quatro combinações ida/volta × check-in/out', () {
    test('matriz completa para ajudante do capitão', () {
      final onlyIn = remoteCtx(
        userId: 'u-ch',
        assignments: [
          captainHelper(vehicles: [bus01], checkIn: true),
        ],
      );
      final onlyOut = remoteCtx(
        userId: 'u-ch',
        assignments: [
          captainHelper(vehicles: [bus01], checkOut: true),
        ],
      );

      for (final dir in ['OUTBOUND', 'RETURN']) {
        expect(
          vehicleAuth
              .authorize(
                context: onlyIn,
                eventId: eventA,
                vehicleId: bus01,
                direction: dir,
                operation: TripCheckOperation.checkIn,
              )
              .allowed,
          isTrue,
        );
        expect(
          vehicleAuth
              .authorize(
                context: onlyIn,
                eventId: eventA,
                vehicleId: bus01,
                direction: dir,
                operation: TripCheckOperation.checkOut,
              )
              .allowed,
          isFalse,
        );
        expect(
          vehicleAuth
              .authorize(
                context: onlyOut,
                eventId: eventA,
                vehicleId: bus01,
                direction: dir,
                operation: TripCheckOperation.checkOut,
              )
              .allowed,
          isTrue,
        );
        expect(
          vehicleAuth
              .authorize(
                context: onlyOut,
                eventId: eventA,
                vehicleId: bus01,
                direction: dir,
                operation: TripCheckOperation.checkIn,
              )
              .allowed,
          isFalse,
        );
      }
    });

    test('store: setCheckInOutcome exige checkIn; revert exige checkOut', () {
      final store = LocalAppStore()
        ..signIn(name: 'Coord', role: UserRole.coordinator);
      final allocation = SeedData.allocations.first;
      var checkIn = true;
      var checkOut = false;
      attach(
        store,
        () => remoteCtx(
          userId: 'u-ch',
          assignments: [
            AccessAssignment(
              id: 'ch',
              congregationId: cong,
              userId: 'u-ch',
              role: EventAccessRole.captainHelper,
              scopeKind: AssignmentScopeKind.allEvents,
              authorizedVehicleIds: [allocation.vehicleId],
              checkInAuthorized: checkIn,
              checkOutAuthorized: checkOut,
            ),
          ],
        ),
      );

      expect(
        store
            .setCheckInOutcome(
              allocationId: allocation.id,
              direction: 'OUTBOUND',
              outcome: CheckInOutcome.attended,
              confirmEarly: true,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .setCheckInOutcome(
              allocationId: allocation.id,
              direction: 'RETURN',
              outcome: CheckInOutcome.attended,
              confirmEarly: true,
            )
            .ok,
        isTrue,
      );

      expect(store.revertCheckIn(allocation.id, 'OUTBOUND').ok, isFalse);
      checkOut = true;
      expect(store.revertCheckIn(allocation.id, 'OUTBOUND').ok, isTrue);
      expect(store.revertCheckIn(allocation.id, 'RETURN').ok, isTrue);
    });
  });

  group('Precedência — união sem globalizar frota', () {
    test('capitão em bus01 + ajudante em bus02 não libera bus cruzado', () {
      final c = remoteCtx(
        userId: 'multi',
        assignments: [
          AccessAssignment(
            id: 'a1',
            congregationId: cong,
            userId: 'multi',
            role: EventAccessRole.busCaptain,
            scopeKind: AssignmentScopeKind.specificEvent,
            eventIds: const [eventA],
            authorizedVehicleIds: const [bus01],
          ),
          AccessAssignment(
            id: 'a2',
            congregationId: cong,
            userId: 'multi',
            role: EventAccessRole.captainHelper,
            scopeKind: AssignmentScopeKind.specificEvent,
            eventIds: const [eventA],
            authorizedVehicleIds: const [bus02],
            checkInAuthorized: true,
          ),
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
              vehicleId: bus02,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isTrue,
      );
      expect(
        resolver.can(
          c,
          SctPermission.performCheckIn,
          eventId: eventA,
          vehicleId: 'bus-ghost',
        ),
        isFalse,
      );
    });

    test('helper + capitão: leitura financeira permanece do helper', () {
      final c = remoteCtx(
        userId: 'multi',
        assignments: [
          AccessAssignment(
            id: 'helper-1',
            congregationId: cong,
            userId: 'multi',
            role: EventAccessRole.coordinatorHelper,
            scopeKind: AssignmentScopeKind.allEvents,
            permissions: const {},
          ),
          AccessAssignment(
            id: 'cap-1',
            congregationId: cong,
            userId: 'multi',
            role: EventAccessRole.busCaptain,
            scopeKind: AssignmentScopeKind.specificEvent,
            eventIds: const [eventA],
            authorizedVehicleIds: const [bus01],
          ),
        ],
      );
      expect(
        resolver.can(c, SctPermission.viewFinancialData, eventId: eventA),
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
        isTrue,
      );
    });
  });

  group('Exportação', () {
    test('helper só exporta com flag; capitão exporta do evento', () {
      final noExport = remoteCtx(
        userId: 'u-helper',
        assignments: [helperFlags(flags: const {})],
      );
      final withExport = remoteCtx(
        userId: 'u-helper',
        assignments: [
          helperFlags(flags: {SctPermission.exportLists: true}),
        ],
      );
      final cap = remoteCtx(
        userId: 'u-cap',
        assignments: [
          captain(vehicles: [bus01]),
        ],
      );

      expect(
        PassengerListExportService.canExport(
          null,
          authorizationContext: noExport,
          eventId: eventA,
        ),
        isFalse,
      );
      expect(
        PassengerListExportService.canExport(
          null,
          authorizationContext: withExport,
          eventId: eventA,
        ),
        isTrue,
      );
      expect(
        PassengerListExportService.canExport(
          null,
          authorizationContext: cap,
          eventId: eventA,
        ),
        isTrue,
      );
    });
  });

  group('event_staff legado não autoriza modo autenticado', () {
    test('assignVehicleStaff operacional não libera check remoto', () {
      final store = LocalAppStore()
        ..signIn(name: 'Coord', role: UserRole.coordinator);
      store.assignVehicleStaff(
        eventId: SeedData.eventId,
        vehicleId: SeedData.vehicles.first.id,
        captainPassengerId: SeedData.passengers.first.id,
      );
      final empty = remoteCtx(userId: 'auth-x', assignments: const []);
      expect(
        vehicleAuth
            .authorize(
              context: empty,
              eventId: eventA,
              vehicleId: bus01,
              direction: 'OUTBOUND',
              operation: TripCheckOperation.checkIn,
            )
            .allowed,
        isFalse,
      );
      expect(AssignmentConflictPolicy.resolutionRule, contains('union'));
    });
  });
}
