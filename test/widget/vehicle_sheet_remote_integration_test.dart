import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/auth_mode.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/allocations_repository.dart';
import 'package:transport_logistics/domain/repositories/passengers_repository.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:transport_logistics/domain/repositories/vehicles_repository.dart';
import 'package:transport_logistics/features/event/tabs/vehicle_sheet.dart';

class _FixedHydrationNotifier extends AuthorizationHydrationNotifier {
  _FixedHydrationNotifier(this._fixedSnapshot);

  final AuthorizationSnapshot _fixedSnapshot;

  @override
  AuthorizationSnapshot build() => _fixedSnapshot;
}

class _RecordingVehiclesRepository implements VehiclesRepository {
  _RecordingVehiclesRepository({
    this.onAdd,
    this.onUpdate,
    List<Vehicle> initialVehicles = const [],
  }) : _vehicles = List<Vehicle>.from(initialVehicles);

  final Future<StoreResult> Function({
    required String eventId,
    required String name,
    required VehicleType type,
    required int physicalCapacity,
    required int localCapacity,
    required List<VehicleStop> stops,
  })?
  onAdd;

  final Future<StoreResult> Function(
    Vehicle vehicle,
    Map<String, String>? reassignStops,
  )?
  onUpdate;

  final List<Vehicle> _vehicles;
  int addCalls = 0;
  int updateCalls = 0;
  int watchCalls = 0;
  Map<String, String>? lastReassignStops;
  Vehicle? lastUpdatedVehicle;

  @override
  Future<List<Vehicle>> listVehicles(String eventId) async => _vehicles;

  @override
  Future<Vehicle?> getVehicle(String id) async {
    for (final v in _vehicles) {
      if (v.id == id) return v;
    }
    return null;
  }

  @override
  Future<StoreResult> addVehicle({
    required String eventId,
    required String name,
    required VehicleType type,
    required int physicalCapacity,
    required int localCapacity,
    List<VehicleStop> stops = const [],
  }) async {
    addCalls++;
    if (onAdd != null) {
      return onAdd!(
        eventId: eventId,
        name: name,
        type: type,
        physicalCapacity: physicalCapacity,
        localCapacity: localCapacity,
        stops: stops,
      );
    }
    return const StoreResult.ok('99999999-9999-4999-8999-999999999999');
  }

  @override
  Future<StoreResult> updateVehicle(
    Vehicle vehicle, {
    Map<String, String>? reassignStops,
  }) async {
    updateCalls++;
    lastUpdatedVehicle = vehicle;
    lastReassignStops = reassignStops == null ? null : Map.of(reassignStops);
    if (onUpdate != null) {
      return onUpdate!(vehicle, reassignStops);
    }
    return StoreResult.ok(vehicle.id);
  }

  @override
  Future<StoreResult> assignVehicleStaff({
    required String eventId,
    required String vehicleId,
    String? captainPassengerId,
    String? captainPersonId,
    String? captainUserId,
    String? helperPassengerId,
    String? helperPersonId,
    String? helperUserId,
  }) async => const StoreResult.ok();

  @override
  Stream<List<Vehicle>> watchVehicles(String eventId) async* {
    watchCalls++;
    yield List<Vehicle>.from(_vehicles);
  }
}

class _RecordingAllocationsRepository implements AllocationsRepository {
  _RecordingAllocationsRepository(this.allocations);

  final List<Allocation> allocations;
  int watchCalls = 0;
  int listCalls = 0;

  @override
  Future<List<Allocation>> listForEvent(
    String eventId, {
    bool activeOnly = true,
  }) async {
    listCalls++;
    return activeOnly
        ? allocations.where((a) => a.isActive).toList()
        : List<Allocation>.from(allocations);
  }

  @override
  Future<List<Allocation>> listForVehicleDay(
    String vehicleId,
    String dayId,
  ) async => allocations
      .where((a) => a.vehicleId == vehicleId && a.dayId == dayId)
      .toList();

  @override
  Future<StoreResult> allocate({
    required String passengerId,
    required String vehicleId,
    required String dayId,
    String? stopId,
  }) async => const StoreResult.ok();

  @override
  Future<StoreResult> relocate({
    required String allocationId,
    required String targetVehicleId,
    String? targetStopId,
    bool confirmed = false,
  }) async => const StoreResult.ok();

  @override
  Future<StoreResult> relocateGroup({
    required List<String> allocationIds,
    required String targetVehicleId,
    String? targetStopId,
    bool confirmed = false,
  }) async => const StoreResult.ok();

  @override
  Future<StoreResult> markDesisted({
    required String allocationId,
    PassengerDraft? substitute,
    String? substituteStopId,
    bool confirmRelocate = false,
    bool confirmGroup = false,
  }) async => const StoreResult.ok();

  @override
  Future<StoreResult> markDesistedGroup({
    required List<String> allocationIds,
    bool confirmed = false,
  }) async => const StoreResult.ok();

  @override
  Future<StoreResult> updateAllocationStop({
    required String allocationId,
    required String? stopId,
  }) async => const StoreResult.ok();

  @override
  Stream<List<Allocation>> watchForEvent(String eventId) async* {
    watchCalls++;
    yield List<Allocation>.from(allocations);
  }
}

class _RecordingPassengersRepository implements PassengersRepository {
  int watchCalls = 0;

  @override
  Future<List<Passenger>> listPassengers(String eventId) async => const [];

  @override
  Future<Passenger?> getPassenger(String id) async => null;

  @override
  Future<StoreResult> updatePassengerDays({
    required String passengerId,
    required List<String> dayIds,
  }) async => const StoreResult.ok();

  @override
  Stream<List<Passenger>> watchPassengers(String eventId) async* {
    watchCalls++;
    yield const [];
  }
}

AuthorizationSnapshot _coordinatorSnapshot({
  required String eventId,
  List<String> vehicleIds = const [],
}) {
  return AuthorizationSnapshot(
    loadState: AuthorizationLoadState.ready,
    context: AuthorizationContext(
      userId: 'coord-1',
      congregationId: 'cong-1',
      isCongregationMember: true,
      membershipActive: true,
      eventCongregationIds: {eventId: 'cong-1'},
      vehicleEventIds: {for (final id in vehicleIds) id: eventId},
      assignments: [
        AccessAssignment(
          id: 'a-coord',
          congregationId: 'cong-1',
          userId: 'coord-1',
          role: EventAccessRole.coordinator,
          scopeKind: AssignmentScopeKind.specificEvent,
          eventIds: [eventId],
        ),
      ],
    ),
  );
}

Future<void> _pumpRemoteHost(
  WidgetTester tester, {
  required String eventId,
  required _RecordingVehiclesRepository vehiclesRepo,
  required _RecordingAllocationsRepository allocationsRepo,
  required _RecordingPassengersRepository passengersRepo,
  Vehicle? existing,
  AuthorizationSnapshot? snapshot,
}) async {
  await tester.binding.setSurfaceSize(const Size(600, 1000));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        // Garante ausência de fallback local em modo Supabase: qualquer
        // leitura acidental de localStoreProvider falha o teste na hora.
        localStoreProvider.overrideWith(
          (ref) => throw StateError(
            'localStoreProvider não deve ser consultado no modo Supabase.',
          ),
        ),
        authModeProvider.overrideWith((ref) => AuthMode.supabase),
        backendModeProvider.overrideWith((ref) => BackendMode.supabase),
        authorizationHydrationProvider.overrideWith(
          () => _FixedHydrationNotifier(
            snapshot ??
                _coordinatorSnapshot(
                  eventId: eventId,
                  vehicleIds: existing == null ? const [] : [existing.id],
                ),
          ),
        ),
        vehiclesRepositoryProvider.overrideWithValue(vehiclesRepo),
        allocationsRepositoryProvider.overrideWithValue(allocationsRepo),
        passengersRepositoryProvider.overrideWithValue(passengersRepo),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) {
              // Observa os 3 providers no host para comprovar invalidação seletiva.
              ref.watch(eventVehiclesProvider(eventId));
              ref.watch(eventAllocationsProvider(eventId));
              ref.watch(eventPassengersProvider(eventId));
              return FilledButton(
                onPressed: () =>
                    showVehicleSheet(context, ref, eventId, existing: existing),
                child: const Text('Abrir ficha'),
              );
            },
          ),
        ),
      ),
    ),
  );

  await tester.pump();
  await tester.tap(find.text('Abrir ficha'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const eventId = '11111111-1111-4111-8111-111111111111';
  const vehicleId = '22222222-2222-4222-8222-222222222222';
  const stop1Id = '33333333-3333-4333-8333-333333333331';
  const stop2Id = '33333333-3333-4333-8333-333333333332';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('VehicleSheet — integração remota (D.2B)', () {
    testWidgets(
      'criação remota fecha somente após sucesso confirmado e invalida apenas providers necessários',
      (tester) async {
        final completer = Completer<StoreResult>();
        final vehiclesRepo = _RecordingVehiclesRepository(
          onAdd:
              ({
                required eventId,
                required name,
                required type,
                required physicalCapacity,
                required localCapacity,
                required stops,
              }) => completer.future,
        );
        final allocationsRepo = _RecordingAllocationsRepository(const []);
        final passengersRepo = _RecordingPassengersRepository();

        await _pumpRemoteHost(
          tester,
          eventId: eventId,
          vehiclesRepo: vehiclesRepo,
          allocationsRepo: allocationsRepo,
          passengersRepo: passengersRepo,
        );

        final initialVehicleWatch = vehiclesRepo.watchCalls;
        final initialAllocWatch = allocationsRepo.watchCalls;
        final initialPassengerWatch = passengersRepo.watchCalls;

        await tester.enterText(
          find.widgetWithText(TextField, 'Nome do veículo'),
          'Ônibus Remoto 1',
        );
        await tester.tap(find.text('Salvar veículo'));
        await tester.pump();

        // Enquanto salva: proteção contra duplo envio, botão desabilitado e sheet aberto
        expect(vehiclesRepo.addCalls, 1);
        expect(find.text('Salvando...'), findsOneWidget);
        expect(find.text('Novo veículo'), findsOneWidget);

        // Tentar tocar novamente durante salvamento não dispara nova requisição
        await tester.tap(find.text('Salvando...'), warnIfMissed: false);
        await tester.pump();
        expect(vehiclesRepo.addCalls, 1);

        // Conclui com sucesso confirmado
        completer.complete(
          const StoreResult.ok('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
        );
        await tester.pumpAndSettle();

        // Modal fechado e providers corretos invalidados (sem invalidar passageiros)
        expect(find.text('Novo veículo'), findsNothing);
        expect(vehiclesRepo.watchCalls, greaterThan(initialVehicleWatch));
        expect(allocationsRepo.watchCalls, greaterThan(initialAllocWatch));
        expect(passengersRepo.watchCalls, initialPassengerWatch);
      },
    );

    testWidgets(
      'mantém formulário aberto, preserva dados e exibe erro quando RPC falha',
      (tester) async {
        final vehiclesRepo = _RecordingVehiclesRepository(
          onUpdate: (_, _) async => const StoreResult.error(
            'A capacidade informada não pode ser menor que a ocupação atual do veículo.',
            errorCode: 'CAPACITY_LESS_THAN_OCCUPANCY',
          ),
        );
        final allocationsRepo = _RecordingAllocationsRepository(const []);
        final passengersRepo = _RecordingPassengersRepository();
        const existing = Vehicle(
          id: vehicleId,
          eventId: eventId,
          name: 'Ônibus 1',
          type: VehicleType.bus,
          physicalCapacity: 46,
          localCapacity: 40,
        );

        await _pumpRemoteHost(
          tester,
          eventId: eventId,
          existing: existing,
          vehiclesRepo: vehiclesRepo,
          allocationsRepo: allocationsRepo,
          passengersRepo: passengersRepo,
        );

        final initialVehicleWatch = vehiclesRepo.watchCalls;

        await tester.enterText(
          find.widgetWithText(TextField, 'Nome do veículo'),
          'Ônibus 1 Editado',
        );
        await tester.enterText(
          find.widgetWithText(TextField, 'Limite local'),
          '5',
        );

        await tester.tap(find.text('Salvar veículo'));
        await tester.pumpAndSettle();

        // Sheet continua aberto, dados preservados e erro visível
        expect(find.text('Editar veículo'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('vehicle_sheet_error_banner')),
          findsOneWidget,
        );
        expect(
          find.textContaining('menor que a ocupação atual'),
          findsOneWidget,
        );
        expect(find.text('Ônibus 1 Editado'), findsOneWidget);
        expect(find.text('5'), findsOneWidget);
        // Não invalidou providers em caso de erro
        expect(vehiclesRepo.watchCalls, initialVehicleWatch);
      },
    );

    testWidgets(
      'valida parada usando alocações remotas sem consultar localStoreProvider e bloqueia remoção de parada única com passageiros',
      (tester) async {
        const existing = Vehicle(
          id: vehicleId,
          eventId: eventId,
          name: 'Ônibus 1',
          type: VehicleType.bus,
          physicalCapacity: 46,
          localCapacity: 40,
          stops: [VehicleStop(id: stop1Id, name: 'Praça Central', sequence: 1)],
        );
        final vehiclesRepo = _RecordingVehiclesRepository(
          initialVehicles: const [existing],
        );
        final allocationsRepo = _RecordingAllocationsRepository(const [
          Allocation(
            id: 'alloc-1',
            passengerId: 'p-1',
            vehicleId: vehicleId,
            dayId: 'd-1',
            position: 1,
            stopId: stop1Id,
            status: AllocationStatus.active,
          ),
        ]);
        final passengersRepo = _RecordingPassengersRepository();

        await _pumpRemoteHost(
          tester,
          eventId: eventId,
          existing: existing,
          vehiclesRepo: vehiclesRepo,
          allocationsRepo: allocationsRepo,
          passengersRepo: passengersRepo,
        );

        await tester.tap(find.byTooltip('Remover parada'));
        await tester.pumpAndSettle();

        // Bloqueio por passageiros ativos sem outra parada salva
        expect(find.text('Parada com passageiros'), findsOneWidget);
        await tester.tap(find.text('Entendido'));
        await tester.pumpAndSettle();

        // Parada permanece na lista
        expect(find.text('Praça Central'), findsOneWidget);
      },
    );

    testWidgets(
      'bloqueia remoção de parada com histórico protegido em modo Supabase',
      (tester) async {
        const existing = Vehicle(
          id: vehicleId,
          eventId: eventId,
          name: 'Ônibus 1',
          type: VehicleType.bus,
          physicalCapacity: 46,
          localCapacity: 40,
          stops: [
            VehicleStop(id: stop1Id, name: 'Parada Histórica', sequence: 1),
            VehicleStop(id: stop2Id, name: 'Parada Nova', sequence: 2),
          ],
        );
        final vehiclesRepo = _RecordingVehiclesRepository(
          initialVehicles: const [existing],
        );
        final allocationsRepo = _RecordingAllocationsRepository(const [
          Allocation(
            id: 'alloc-hist',
            passengerId: 'p-hist',
            vehicleId: vehicleId,
            dayId: 'd-1',
            position: 1,
            stopId: stop1Id,
            status: AllocationStatus.desisted,
          ),
        ]);
        final passengersRepo = _RecordingPassengersRepository();

        await _pumpRemoteHost(
          tester,
          eventId: eventId,
          existing: existing,
          vehiclesRepo: vehiclesRepo,
          allocationsRepo: allocationsRepo,
          passengersRepo: passengersRepo,
        );

        await tester.tap(find.byTooltip('Remover parada').first);
        await tester.pumpAndSettle();

        expect(find.text('Parada com histórico protegido'), findsOneWidget);
        await tester.tap(find.text('Entendido'));
        await tester.pumpAndSettle();
        expect(find.text('Parada Histórica'), findsOneWidget);
      },
    );

    testWidgets(
      'edição remota envia reassignStops quando passageiro ativo é transferido para outra parada salva',
      (tester) async {
        const existing = Vehicle(
          id: vehicleId,
          eventId: eventId,
          name: 'Ônibus 1',
          type: VehicleType.bus,
          physicalCapacity: 46,
          localCapacity: 40,
          stops: [
            VehicleStop(id: stop1Id, name: 'Praça A', sequence: 1),
            VehicleStop(id: stop2Id, name: 'Praça B', sequence: 2),
          ],
        );
        final vehiclesRepo = _RecordingVehiclesRepository(
          initialVehicles: const [existing],
        );
        final allocationsRepo = _RecordingAllocationsRepository(const [
          Allocation(
            id: 'alloc-1',
            passengerId: 'p-1',
            vehicleId: vehicleId,
            dayId: 'd-1',
            position: 1,
            stopId: stop1Id,
            status: AllocationStatus.active,
          ),
        ]);
        final passengersRepo = _RecordingPassengersRepository();

        await _pumpRemoteHost(
          tester,
          eventId: eventId,
          existing: existing,
          vehiclesRepo: vehiclesRepo,
          allocationsRepo: allocationsRepo,
          passengersRepo: passengersRepo,
        );

        await tester.tap(find.byTooltip('Remover parada').first);
        await tester.pumpAndSettle();

        expect(find.text('Reatribuir passageiros da parada'), findsOneWidget);
        await tester.tap(find.text('Confirmar e remover'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Salvar veículo'));
        await tester.pumpAndSettle();

        expect(vehiclesRepo.updateCalls, 1);
        expect(vehiclesRepo.lastReassignStops, const {stop1Id: stop2Id});
        expect(vehiclesRepo.lastUpdatedVehicle?.stops.map((s) => s.id), [
          stop2Id,
        ]);
        expect(find.text('Editar veículo'), findsNothing);
      },
    );
  });

  group('VehicleSheet — preservação do modo local', () {
    testWidgets(
      'modo local continua criando e salvando veículo diretamente no LocalAppStore',
      (tester) async {
        final store = LocalAppStore(applyOperationalSeed: false);
        store.signIn(name: 'Coord Local', role: UserRole.coordinator);
        final evRes = store.createEvent(
          theme: 'Assembleia Local',
          kind: EventKind.circuitAssembly,
          start: DateTime(2026, 12, 12),
          end: DateTime(2026, 12, 12),
          dailyFareCents: 3000,
        );
        expect(evRes.ok, isTrue);
        final localEventId = evRes.message;

        await tester.binding.setSurfaceSize(const Size(600, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localStoreProvider.overrideWith((ref) => store),
              authModeProvider.overrideWith((ref) => AuthMode.local),
              backendModeProvider.overrideWith((ref) => BackendMode.local),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => FilledButton(
                    onPressed: () =>
                        showVehicleSheet(context, ref, localEventId),
                    child: const Text('Abrir local'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Abrir local'));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextField, 'Nome do veículo'),
          'Van Local 1',
        );
        await tester.tap(find.text('Salvar veículo'));
        await tester.pumpAndSettle();

        expect(find.text('Novo veículo'), findsNothing);
        final vehicles = store.vehiclesForEvent(localEventId);
        expect(vehicles, hasLength(1));
        expect(vehicles.single.name, 'Van Local 1');
      },
    );
  });
}
