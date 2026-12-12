import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/auth_mode.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/config/supabase_client.dart';
import 'package:transport_logistics/core/widgets/ui_bits.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/allocations_repository.dart';
import 'package:transport_logistics/domain/repositories/events_repository.dart';
import 'package:transport_logistics/domain/repositories/passengers_repository.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:transport_logistics/domain/repositories/vehicles_repository.dart';
import 'package:transport_logistics/features/event/tabs/vehicles_tab.dart';

class _FixedHydrationNotifier extends AuthorizationHydrationNotifier {
  _FixedHydrationNotifier(this._fixedSnapshot);

  final AuthorizationSnapshot _fixedSnapshot;

  @override
  AuthorizationSnapshot build() => _fixedSnapshot;
}

class _FakeEventsRepo implements EventsRepository {
  _FakeEventsRepo({this.days = const []});

  final List<EventDay> days;
  int daysCalls = 0;

  @override
  Future<TransportEvent?> getEvent(String eventId, {bool includeDeleted = false}) async {
    final matching = days.where((d) => d.eventId == eventId).toList();
    if (matching.isEmpty) return null;
    return TransportEvent(id: eventId, theme: 'Remote vehicle', kind: EventKind.circuitAssembly,
      lifecycle: EventLifecycle.open, startDate: matching.first.date, endDate: matching.last.date,
      dailyFareCents: 0, minimumPayingAge: 6);
  }

  @override
  Future<List<EventDay>> daysForEvent(String eventId) {
    daysCalls++;
    return Future.value(days);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeVehiclesRepo implements VehiclesRepository {
  _FakeVehiclesRepo({this.vehicles = const [], this.error, this.controller});

  final List<Vehicle> vehicles;
  final Object? error;
  final StreamController<List<Vehicle>>? controller;
  int watchCalls = 0;

  @override
  Stream<List<Vehicle>> watchVehicles(String eventId) {
    watchCalls++;
    if (controller != null) return controller!.stream;
    if (error != null) return Stream.error(error!);
    return Stream.value(vehicles);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAllocationsRepo implements AllocationsRepository {
  _FakeAllocationsRepo({this.allocations = const []});

  final List<Allocation> allocations;
  int watchCalls = 0;
  final calls = <String>[];
  List<String>? groupIds;
  String? chosenPassenger, chosenVehicle, chosenDay, chosenStop;
  PassengerDraft? chosenDraft;
  String? outgoingAllocation;

  @override
  Future<StoreResult> markDesisted({
    required String allocationId, PassengerDraft? substitute, String? substituteStopId,
    bool confirmRelocate=false, bool confirmGroup=false,
  }) async {
    calls.add('substitution');
    chosenDraft=substitute; outgoingAllocation=allocationId; chosenStop=substituteStopId;
    return const StoreResult.ok();
  }

  @override
  Future<StoreResult> allocate({required String passengerId,required String vehicleId,required String dayId,String? stopId}) async {
    calls.add('allocate');
    chosenPassenger=passengerId; chosenVehicle=vehicleId; chosenDay=dayId; chosenStop=stopId;
    return const StoreResult.ok();
  }

  @override
  Future<StoreResult> relocateGroup({required List<String> allocationIds,required String targetVehicleId,String? targetStopId,bool confirmed=false}) async {
    expect(confirmed,isTrue);
    calls.add('relocateGroup'); groupIds=allocationIds; chosenVehicle=targetVehicleId; chosenStop=targetStopId;
    return const StoreResult.ok();
  }

  @override
  Future<StoreResult> markDesistedGroup({required List<String> allocationIds,bool confirmed=false}) async {
    expect(confirmed,isTrue);
    calls.add('desistGroup'); groupIds=allocationIds;
    return const StoreResult.ok();
  }

  @override
  Future<StoreResult> updateAllocationStop({required String allocationId,required String? stopId}) async {
    calls.add('stop'); chosenStop=stopId;
    expect(allocationId,'alloc-rem-1');
    return const StoreResult.ok();
  }

  @override
  Stream<List<Allocation>> watchForEvent(String eventId) {
    watchCalls++;
    return Stream.value(allocations);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePassengersRepo implements PassengersRepository {
  _FakePassengersRepo({this.passengers = const []});

  final List<Passenger> passengers;
  int watchCalls = 0;

  @override
  Stream<List<Passenger>> watchPassengers(String eventId) {
    watchCalls++;
    return Stream.value(passengers);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

({
  String eventId,
  List<EventDay> days,
  List<Vehicle> vehicles,
  List<Passenger> passengers,
  List<Allocation> allocations,
})
_remoteFixture() {
  const eventId = 'ev-rem-veh';
  final days = [
    EventDay(
      id: 'day-rem-1',
      eventId: eventId,
      date: DateTime(2026, 12, 12),
      label: 'Sáb 12/12',
    ),
    EventDay(
      id: 'day-rem-2',
      eventId: eventId,
      date: DateTime(2026, 12, 13),
      label: 'Dom 13/12',
    ),
  ];

  final vehicles = [
    Vehicle(
      id: 'veh-rem-1',
      eventId: eventId,
      name: 'Ônibus Remoto 01',
      type: VehicleType.bus,
      physicalCapacity: 44,
      localCapacity: 40,
      stops: [
        VehicleStop(
          id: 'stop-rem-1',
          name: 'Praça Central',
          reference: 'Em frente ao banco',
          sequence: 1,
        ),
        VehicleStop(id: 'stop-rem-2', name: 'Terminal Sul', sequence: 2),
      ],
      captainPassengerId: 'pax-rem-1',
      captainName: 'Ana Remota',
    ),
    Vehicle(
      id: 'veh-rem-2',
      eventId: eventId,
      name: 'Van Remota 02',
      type: VehicleType.car,
      physicalCapacity: 15,
      localCapacity: 12,
      stops: [VehicleStop(id: 'stop-rem-3', name: 'Salão Norte', sequence: 1)],
    ),
  ];

  final passengers = [
    Passenger(
      id: 'pax-rem-1',
      eventId: eventId,
      passageId: 'pass-rem-1',
      name: 'Ana Remota',
      category: PassengerCategory.adult,
      dayIds: const ['day-rem-1', 'day-rem-2'],
    ),
    Passenger(
      id: 'pax-rem-2',
      eventId: eventId,
      passageId: 'pass-rem-1',
      name: 'Bebê Remoto',
      category: PassengerCategory.colo,
      birthDate: DateTime(2024, 12, 12),
      responsiblePassengerId: 'pax-rem-1',
      dayIds: const ['day-rem-1'],
    ),
    Passenger(
      id: 'pax-rem-3',
      eventId: eventId,
      passageId: 'pass-rem-2',
      name: 'Carlos Remoto',
      category: PassengerCategory.adult,
      dayIds: const ['day-rem-1', 'day-rem-2'],
    ),
    Passenger(
      id: 'pax-rem-4',
      eventId: eventId,
      passageId: 'pass-rem-3',
      name: 'Daniela Remota',
      category: PassengerCategory.adult,
      dayIds: const ['day-rem-2'],
    ),
  ];

  final allocations = [
    Allocation(
      id: 'alloc-rem-1',
      passengerId: 'pax-rem-1',
      vehicleId: 'veh-rem-1',
      dayId: 'day-rem-1',
      position: 1,
      stopId: 'stop-rem-1',
    ),
    Allocation(
      id: 'alloc-rem-2',
      passengerId: 'pax-rem-2',
      vehicleId: 'veh-rem-1',
      dayId: 'day-rem-1',
      position: 2,
      stopId: 'stop-rem-1',
    ),
    Allocation(
      id: 'alloc-rem-3',
      passengerId: 'pax-rem-3',
      vehicleId: 'veh-rem-2',
      dayId: 'day-rem-1',
      position: 1,
      stopId: 'stop-rem-3',
    ),
    Allocation(
      id: 'alloc-rem-4',
      passengerId: 'pax-rem-4',
      vehicleId: 'veh-rem-1',
      dayId: 'day-rem-2',
      position: 1,
      stopId: 'stop-rem-2',
    ),
  ];

  return (
    eventId: eventId,
    days: days,
    vehicles: vehicles,
    passengers: passengers,
    allocations: allocations,
  );
}

AuthorizationSnapshot _coordinatorSnapshot(
  String eventId, {
  List<String> vehicleIds = const ['veh-rem-1', 'veh-rem-2'],
}) {
  return AuthorizationSnapshot(
    loadState: AuthorizationLoadState.ready,
    context: AuthorizationContext(
      userId: 'coord-rem-1',
      congregationId: 'cong-1',
      isCongregationMember: true,
      membershipActive: true,
      eventCongregationIds: {eventId: 'cong-1'},
      vehicleEventIds: {for (final id in vehicleIds) id: eventId},
      assignments: [
        AccessAssignment(
          id: 'assign-coord',
          congregationId: 'cong-1',
          userId: 'coord-rem-1',
          role: EventAccessRole.coordinator,
          scopeKind: AssignmentScopeKind.specificEvent,
          eventIds: [eventId],
        ),
      ],
    ),
  );
}

AuthorizationSnapshot _vehicleScopedSnapshot(
  String eventId, {
  required EventAccessRole role,
  required List<String> authorizedVehicleIds,
}) {
  return AuthorizationSnapshot(
    loadState: AuthorizationLoadState.ready,
    context: AuthorizationContext(
      userId: 'scoped-user-1',
      congregationId: 'cong-1',
      isCongregationMember: true,
      membershipActive: true,
      eventCongregationIds: {eventId: 'cong-1'},
      vehicleEventIds: const {
        'veh-rem-1': 'ev-rem-veh',
        'veh-rem-2': 'ev-rem-veh',
      },
      assignments: [
        AccessAssignment(
          id: 'assign-scoped',
          congregationId: 'cong-1',
          userId: 'scoped-user-1',
          role: role,
          scopeKind: AssignmentScopeKind.specificEvent,
          eventIds: [eventId],
          authorizedVehicleIds: authorizedVehicleIds,
        ),
      ],
    ),
  );
}

LocalAppStore _populatedDecoyLocalStore(String eventId) {
  final store = LocalAppStore(applyOperationalSeed: false);
  store.signIn(name: 'Decoy Coord', role: UserRole.coordinator);
  final created = store.createEvent(
    theme: 'Evento Local Decoy',
    kind: EventKind.circuitAssembly,
    start: DateTime(2026, 12, 12),
    end: DateTime(2026, 12, 12),
    dailyFareCents: 2500,
  );
  expect(created.ok, isTrue);
  final decoyEventId = created.message;
  expect(
    store
        .addVehicle(
          eventId: decoyEventId,
          name: 'Ônibus Local Fantasma',
          type: VehicleType.bus,
          physicalCapacity: 50,
          localCapacity: 50,
        )
        .ok,
    isTrue,
  );
  return store;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('VehiclesTab — leitura remota (Fase D.1)', () {
    testWidgets(
      '1 e 2. Lista veículos, dias, alocações e passageiros remotos sem ler LocalAppStore',
      (tester) async {
        final fx = _remoteFixture();
        final decoyStore = _populatedDecoyLocalStore(fx.eventId);
        final eventsRepo = _FakeEventsRepo(days: fx.days);
        final vehiclesRepo = _FakeVehiclesRepo(vehicles: fx.vehicles);
        final allocationsRepo = _FakeAllocationsRepo(
          allocations: fx.allocations,
        );
        final passengersRepo = _FakePassengersRepo(passengers: fx.passengers);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localStoreProvider.overrideWith((ref) => decoyStore),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              eventsRepositoryProvider.overrideWithValue(eventsRepo),
              vehiclesRepositoryProvider.overrideWithValue(vehiclesRepo),
              allocationsRepositoryProvider.overrideWithValue(allocationsRepo),
              passengersRepositoryProvider.overrideWithValue(passengersRepo),
              authorizationHydrationProvider.overrideWith(
                () => _FixedHydrationNotifier(_coordinatorSnapshot(fx.eventId)),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(body: VehiclesTab(eventId: fx.eventId)),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(eventsRepo.daysCalls, 1);
        expect(vehiclesRepo.watchCalls, 1);
        expect(allocationsRepo.watchCalls, 1);
        expect(passengersRepo.watchCalls, 1);

        // Veículos remotos exibidos; nenhum dado do LocalAppStore decoy.
        expect(find.text('Ônibus Remoto 01'), findsOneWidget);
        expect(find.text('Van Remota 02'), findsOneWidget);
        expect(find.text('Ônibus Local Fantasma'), findsNothing);

        // Dias remotos exibidos.
        expect(find.text('Sáb 12/12'), findsOneWidget);
        expect(find.text('Dom 13/12'), findsOneWidget);

        // Alocações e passageiros do dia 1 (incluindo COLO e responsável).
        expect(find.text('Ana Remota'), findsOneWidget);
        expect(find.text('Bebê Remoto'), findsOneWidget);
        expect(find.text('Carlos Remoto'), findsOneWidget);
        expect(find.text('Daniela Remota'), findsNothing);
        expect(find.textContaining('Resp: Ana Remota'), findsOneWidget);
        expect(find.textContaining('Parada: Praça Central'), findsNWidgets(2));

        // Barra de capacidade reflete vagas (1 adulto) e pessoas (2, sendo 1 colo).
        final bar = tester.widget<CapacityBar>(find.byType(CapacityBar).first);
        expect(bar.label, 'Pessoas 2 · Colo 1 · livres 39');
        expect(bar.trailing, '1/40 vagas');

        // Troca de dia para Dom 13/12 atualiza alocações remotas exibidas.
        await tester.tap(find.text('Dom 13/12'));
        await tester.pumpAndSettle();
        expect(find.text('Daniela Remota'), findsOneWidget);
        expect(find.text('Ana Remota'), findsNothing);
        expect(find.textContaining('Parada: Terminal Sul'), findsOneWidget);
      },
    );

    testWidgets(
      '3. Diálogo de pontos de parada exibe passageiros remotos por parada filtrados pelo dia',
      (tester) async {
        final fx = _remoteFixture();
        final decoyStore = _populatedDecoyLocalStore(fx.eventId);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localStoreProvider.overrideWith((ref) => decoyStore),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              eventsRepositoryProvider.overrideWithValue(
                _FakeEventsRepo(days: fx.days),
              ),
              vehiclesRepositoryProvider.overrideWithValue(
                _FakeVehiclesRepo(vehicles: fx.vehicles),
              ),
              allocationsRepositoryProvider.overrideWithValue(
                _FakeAllocationsRepo(allocations: fx.allocations),
              ),
              passengersRepositoryProvider.overrideWithValue(
                _FakePassengersRepo(passengers: fx.passengers),
              ),
              authorizationHydrationProvider.overrideWith(
                () => _FixedHydrationNotifier(_coordinatorSnapshot(fx.eventId)),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(body: VehiclesTab(eventId: fx.eventId)),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Ver passageiros por parada').first);
        await tester.pumpAndSettle();

        expect(
          find.text('Ônibus Remoto 01 — Pontos de Parada'),
          findsOneWidget,
        );
        expect(find.text('Praça Central'), findsOneWidget);
        expect(find.text('Em frente ao banco'), findsOneWidget);
        expect(find.text('2 passageiro(s)'), findsOneWidget);
        expect(find.text('0 passageiro(s)'), findsOneWidget);
        expect(find.widgetWithText(Chip, 'Ana Remota'), findsOneWidget);
        expect(find.widgetWithText(Chip, 'Bebê Remoto'), findsOneWidget);
        expect(find.widgetWithText(Chip, 'Daniela Remota'), findsNothing);
      },
    );

    testWidgets(
      '4. Ajudante consulta toda a frota mas não recebe ações sem autorização operacional',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final fx = _remoteFixture();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              eventsRepositoryProvider.overrideWithValue(
                _FakeEventsRepo(days: fx.days),
              ),
              vehiclesRepositoryProvider.overrideWithValue(
                _FakeVehiclesRepo(vehicles: fx.vehicles),
              ),
              allocationsRepositoryProvider.overrideWithValue(
                _FakeAllocationsRepo(allocations: fx.allocations),
              ),
              passengersRepositoryProvider.overrideWithValue(
                _FakePassengersRepo(passengers: fx.passengers),
              ),
              authorizationHydrationProvider.overrideWith(
                () => _FixedHydrationNotifier(
                  _vehicleScopedSnapshot(
                    fx.eventId,
                    role: EventAccessRole.captainHelper,
                    authorizedVehicleIds: const ['veh-rem-2'],
                  ),
                ),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(body: VehiclesTab(eventId: fx.eventId)),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Van Remota 02'), findsOneWidget);
        expect(find.text('Carlos Remoto'), findsOneWidget);
        expect(find.text('Ônibus Remoto 01'), findsOneWidget);
        expect(find.text('Ana Remota'), findsOneWidget);
        expect(find.byTooltip('Exportar lista'), findsNWidgets(2));
        expect(find.byTooltip('Ações'), findsNothing);
        expect(find.text('Alocar passageiro'), findsNothing);
      },
    );

    testWidgets(
      '5. Estado de carregamento é exibido explicitamente enquanto providers remotos não resolvem',
      (tester) async {
        final fx = _remoteFixture();
        final vehiclesCtrl = StreamController<List<Vehicle>>();
        addTearDown(vehiclesCtrl.close);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              eventsRepositoryProvider.overrideWithValue(
                _FakeEventsRepo(days: fx.days),
              ),
              vehiclesRepositoryProvider.overrideWithValue(
                _FakeVehiclesRepo(controller: vehiclesCtrl),
              ),
              allocationsRepositoryProvider.overrideWithValue(
                _FakeAllocationsRepo(allocations: fx.allocations),
              ),
              passengersRepositoryProvider.overrideWithValue(
                _FakePassengersRepo(passengers: fx.passengers),
              ),
              authorizationHydrationProvider.overrideWith(
                () => _FixedHydrationNotifier(_coordinatorSnapshot(fx.eventId)),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(body: VehiclesTab(eventId: fx.eventId)),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.text('Carregando veículos...'), findsOneWidget);
        expect(find.text('Ônibus Remoto 01'), findsNothing);
      },
    );

    testWidgets(
      '5 e 6. Erro remoto exibe falha explícita sem fallback para LocalAppStore e permite tentar novamente',
      (tester) async {
        final fx = _remoteFixture();
        final decoyStore = _populatedDecoyLocalStore(fx.eventId);
        final vehiclesRepo = _FakeVehiclesRepo(
          error: StateError('Conexão indisponível para veículos'),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localStoreProvider.overrideWith((ref) => decoyStore),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              eventsRepositoryProvider.overrideWithValue(
                _FakeEventsRepo(days: fx.days),
              ),
              vehiclesRepositoryProvider.overrideWithValue(vehiclesRepo),
              allocationsRepositoryProvider.overrideWithValue(
                _FakeAllocationsRepo(allocations: fx.allocations),
              ),
              passengersRepositoryProvider.overrideWithValue(
                _FakePassengersRepo(passengers: fx.passengers),
              ),
              authorizationHydrationProvider.overrideWith(
                () => _FixedHydrationNotifier(_coordinatorSnapshot(fx.eventId)),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(body: VehiclesTab(eventId: fx.eventId)),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Não foi possível carregar os veículos'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Conexão indisponível para veículos'),
          findsOneWidget,
        );
        expect(find.text('Ônibus Local Fantasma'), findsNothing);

        await tester.tap(find.text('Tentar novamente'));
        await tester.pumpAndSettle();
        expect(vehiclesRepo.watchCalls, greaterThanOrEqualTo(2));
      },
    );

    testWidgets(
      '6. Modo Supabase sem cliente falha explicitamente sem exibir veículos do LocalAppStore',
      (tester) async {
        final store = LocalAppStore(applyOperationalSeed: false);
        store.signIn(name: 'Coord Local', role: UserRole.coordinator);
        final created = store.createEvent(
          theme: 'Evento Local Real',
          kind: EventKind.circuitAssembly,
          start: DateTime(2026, 12, 12),
          end: DateTime(2026, 12, 12),
          dailyFareCents: 3000,
        );
        final eventId = created.message;
        expect(
          store
              .addVehicle(
                eventId: eventId,
                name: 'Ônibus Somente Local',
                type: VehicleType.bus,
                physicalCapacity: 40,
                localCapacity: 40,
              )
              .ok,
          isTrue,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localStoreProvider.overrideWith((ref) => store),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              supabaseClientProvider.overrideWith((ref) => null),
              authorizationHydrationProvider.overrideWith(
                () => _FixedHydrationNotifier(_coordinatorSnapshot(eventId)),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(body: VehiclesTab(eventId: eventId)),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Não foi possível carregar os veículos'),
          findsOneWidget,
        );
        expect(find.text('Ônibus Somente Local'), findsNothing);
      },
    );

    testWidgets('remote allocate, group move, stop and group desist never read local store',(tester) async {
      await tester.binding.setSurfaceSize(const Size(1280,1800));
      addTearDown(()=>tester.binding.setSurfaceSize(null));
      final fx=_remoteFixture();
      final repo=_FakeAllocationsRepo(allocations:fx.allocations);
      await tester.pumpWidget(ProviderScope(overrides:[
        localStoreProvider.overrideWith((ref)=>throw StateError('local store must not be read')),
        authModeProvider.overrideWith((ref)=>AuthMode.supabase),
        backendModeProvider.overrideWith((ref)=>BackendMode.supabase),
        eventsRepositoryProvider.overrideWithValue(_FakeEventsRepo(days:fx.days)),
        vehiclesRepositoryProvider.overrideWithValue(_FakeVehiclesRepo(vehicles:fx.vehicles)),
        allocationsRepositoryProvider.overrideWithValue(repo),
        passengersRepositoryProvider.overrideWithValue(_FakePassengersRepo(passengers:fx.passengers)),
        authorizationHydrationProvider.overrideWith(()=>_FixedHydrationNotifier(_coordinatorSnapshot(fx.eventId))),
      ],child:MaterialApp(home:Scaffold(body:VehiclesTab(eventId:fx.eventId)))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dom 13/12'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Alocar passageiro').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ana Remota'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Praça Central'));
      await tester.pumpAndSettle();
      expect(repo.calls,['allocate']);
      expect(repo.chosenPassenger,'pax-rem-1');
      expect(repo.chosenDay,'day-rem-2');
      expect(repo.chosenStop,'stop-rem-1');
      await tester.tap(find.text('Sáb 12/12'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Ações').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Realocar para outro veículo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Van Remota 02').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Salão Norte'));
      await tester.pumpAndSettle();
      expect(repo.calls,['allocate']);
      expect(find.textContaining('Ana Remota, Bebê Remoto'),findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton,'Confirmar'));
      await tester.pumpAndSettle();
      expect(repo.calls,['allocate','relocateGroup']);
      expect(repo.groupIds,containsAll(['alloc-rem-1','alloc-rem-2']));
      expect(repo.chosenVehicle,'veh-rem-2');
      await tester.tap(find.byTooltip('Ações').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Editar ponto de parada'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Terminal Sul'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton,'Confirmar'));
      await tester.pumpAndSettle();
      expect(repo.calls.last,'stop');
      expect(repo.chosenStop,'stop-rem-2');
      await tester.tap(find.byTooltip('Ações').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Registrar desistência'));
      await tester.pumpAndSettle();
      expect(find.text('Com substituto'),findsNothing);
      await tester.tap(find.text('Confirmar desistência'));
      await tester.pumpAndSettle();
      expect(repo.calls,['allocate','relocateGroup','stop','desistGroup']);
      expect(repo.groupIds,containsAll(['alloc-rem-1','alloc-rem-2']));
    });

    testWidgets('remote substitution offers same vehicle and new registration without local store',(tester) async {
      await tester.binding.setSurfaceSize(const Size(1280,1800));
      addTearDown(()=>tester.binding.setSurfaceSize(null));
      final fx=_remoteFixture();
      final repo=_FakeAllocationsRepo(allocations:[
        ...fx.allocations,
        const Allocation(id:'alloc-rem-5',passengerId:'pax-rem-1',vehicleId:'veh-rem-1',
          dayId:'day-rem-2',position:2,stopId:'stop-rem-1'),
      ]);
      await tester.pumpWidget(ProviderScope(overrides:[
        localStoreProvider.overrideWith((ref)=>throw StateError('local store must not be read')),
        authModeProvider.overrideWith((ref)=>AuthMode.supabase),
        backendModeProvider.overrideWith((ref)=>BackendMode.supabase),
        eventsRepositoryProvider.overrideWithValue(_FakeEventsRepo(days:fx.days)),
        vehiclesRepositoryProvider.overrideWithValue(_FakeVehiclesRepo(vehicles:fx.vehicles)),
        allocationsRepositoryProvider.overrideWithValue(repo),
        passengersRepositoryProvider.overrideWithValue(_FakePassengersRepo(passengers:fx.passengers)),
        authorizationHydrationProvider.overrideWith(()=>_FixedHydrationNotifier(_coordinatorSnapshot(fx.eventId))),
      ],child:MaterialApp(home:Scaffold(body:VehiclesTab(eventId:fx.eventId)))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dom 13/12'));
      await tester.pumpAndSettle();

      Future<void> openSubstitution() async {
        await tester.tap(find.byTooltip('Ações').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Registrar desistência'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Com substituto'));
        await tester.pumpAndSettle();
      }

      await openSubstitution();
      expect(find.text('Cadastrar novo substituto'),findsOneWidget);
      expect(find.textContaining('Já neste veículo'),findsOneWidget);
      await tester.tap(find.text('Ana Remota').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Manter ponto atual'));
      await tester.pumpAndSettle();
      expect(repo.calls,isEmpty);
      await tester.tap(find.widgetWithText(FilledButton,'Confirmar'));
      await tester.pumpAndSettle();
      expect(repo.calls,['substitution']);
      expect(repo.outgoingAllocation,'alloc-rem-4');
      expect(repo.chosenDraft?.id,'pax-rem-1');
      expect(repo.chosenStop,isNull);

      await openSubstitution();
      await tester.tap(find.text('Cadastrar novo substituto'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField,'Nome completo'),'Novo substituto teste');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continuar'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Terminal Sul').last);
      await tester.pumpAndSettle();
      expect(repo.calls,hasLength(1));
      await tester.tap(find.widgetWithText(FilledButton,'Confirmar'));
      await tester.pumpAndSettle();
      expect(repo.calls,['substitution','substitution']);
      expect(repo.chosenDraft?.id,isNull);
      expect(repo.chosenDraft?.name,'Novo substituto teste');
      expect(repo.chosenDraft?.dayIds,['day-rem-2']);
      expect(repo.chosenStop,'stop-rem-2');
    });

    testWidgets(
      '7. Preserva integralmente o comportamento do modo local incluindo paradas',
      (tester) async {
        final store = LocalAppStore(applyOperationalSeed: false);
        store.signIn(name: 'Coord Local', role: UserRole.coordinator);
        final created = store.createEvent(
          theme: 'Evento Local',
          kind: EventKind.circuitAssembly,
          start: DateTime(2026, 12, 12),
          end: DateTime(2026, 12, 12),
          dailyFareCents: 3000,
        );
        final eventId = created.message;
        final dayId = store.daysForEvent(eventId).single.id;
        expect(
          store
              .addVehicle(
                eventId: eventId,
                name: 'Ônibus Local 01',
                type: VehicleType.bus,
                physicalCapacity: 40,
                localCapacity: 40,
                stops: [
                  VehicleStop(id: 'st-loc-1', name: 'Ponto Local', sequence: 1),
                ],
              )
              .ok,
          isTrue,
        );
        final vehicle = store.vehiclesForEvent(eventId).single;
        final stopId = vehicle.stops.single.id;
        final passage = store.createPassage(
          eventId: eventId,
          buyerName: 'Comprador',
          paidCents: 3000,
          method: PaymentMethod.pix,
          confirmBypass: true,
          registrationDate: CivilDate.parse('2026-11-20'),
          paymentDate: CivilDate.parse('2026-11-20'),
          payerNameSnapshot: 'Comprador',
          paymentAllocations: [
            PaymentAllocationSpec(
              passengerDraftIndex: 0,
              dayId: dayId,
              amountCents: 3000,
            ),
          ],
          passengers: [
            PassengerDraft(
              name: 'Passageiro Local',
              category: PassengerCategory.adult,
              dayIds: [dayId],
            ),
          ],
        );
        expect(passage.ok, isTrue);
        final paxId = store.passengersForEvent(eventId).single.id;
        expect(
          store
              .allocate(
                passengerId: paxId,
                vehicleId: vehicle.id,
                dayId: dayId,
                stopId: stopId,
              )
              .ok,
          isTrue,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localStoreProvider.overrideWith((ref) => store),
              authModeProvider.overrideWith((ref) => AuthMode.local),
              backendModeProvider.overrideWith((ref) => BackendMode.local),
            ],
            child: MaterialApp(
              home: Scaffold(body: VehiclesTab(eventId: eventId)),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Ônibus Local 01'), findsOneWidget);
        expect(find.text('Passageiro Local'), findsOneWidget);
        expect(find.textContaining('Parada: Ponto Local'), findsOneWidget);

        await tester.tap(find.byTooltip('Ver passageiros por parada'));
        await tester.pumpAndSettle();
        expect(find.text('Ônibus Local 01 — Pontos de Parada'), findsOneWidget);
        expect(find.widgetWithText(Chip, 'Passageiro Local'), findsOneWidget);
      },
    );
  });
}
