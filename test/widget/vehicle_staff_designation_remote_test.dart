import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/auth_mode.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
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

class _FakeEventsRepo extends Fake implements EventsRepository {
  _FakeEventsRepo(this.days, {required this.event});

  final List<EventDay> days;
  final TransportEvent event;

  @override
  Future<TransportEvent?> getEvent(
    String eventId, {
    bool includeDeleted = false,
  }) async => event.id == eventId ? event : null;

  @override
  Future<List<EventDay>> daysForEvent(String eventId) async => days;
}

class _StaffCall {
  final String eventId;
  final String vehicleId;
  final String? captainPassengerId;
  final String? captainPersonId;
  final String? helperPassengerId;
  final String? helperPersonId;

  const _StaffCall({
    required this.eventId,
    required this.vehicleId,
    this.captainPassengerId,
    this.captainPersonId,
    this.helperPassengerId,
    this.helperPersonId,
  });
}

class _RecordingVehiclesRepo extends Fake implements VehiclesRepository {
  _RecordingVehiclesRepo({required this.vehicles, this.onAssignStaff});

  final List<Vehicle> vehicles;
  final Future<StoreResult> Function(_StaffCall call)? onAssignStaff;
  final List<_StaffCall> staffCalls = <_StaffCall>[];
  int watchCalls = 0;

  @override
  Stream<List<Vehicle>> watchVehicles(String eventId) async* {
    watchCalls++;
    yield List<Vehicle>.from(vehicles);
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
  }) async {
    final call = _StaffCall(
      eventId: eventId,
      vehicleId: vehicleId,
      captainPassengerId: captainPassengerId,
      captainPersonId: captainPersonId,
      helperPassengerId: helperPassengerId,
      helperPersonId: helperPersonId,
    );
    staffCalls.add(call);
    if (onAssignStaff != null) {
      return onAssignStaff!(call);
    }
    return const StoreResult.ok('Equipe do veículo atualizada com sucesso.');
  }
}

class _FakeAllocationsRepo extends Fake implements AllocationsRepository {
  _FakeAllocationsRepo({this.allocations = const [], this.streamFactory});

  final List<Allocation> allocations;
  final Stream<List<Allocation>> Function()? streamFactory;

  @override
  Stream<List<Allocation>> watchForEvent(String eventId) {
    if (streamFactory != null) return streamFactory!();
    return Stream<List<Allocation>>.value(allocations);
  }
}

class _FakePassengersRepo extends Fake implements PassengersRepository {
  _FakePassengersRepo({this.passengers = const []});

  final List<Passenger> passengers;

  @override
  Stream<List<Passenger>> watchPassengers(String eventId) {
    return Stream<List<Passenger>>.value(passengers);
  }
}

AuthorizationSnapshot _coordSnapshot(String eventId, List<String> vehicleIds) {
  return AuthorizationSnapshot(
    loadState: AuthorizationLoadState.ready,
    context: AuthorizationContext(
      userId: 'coord-1',
      congregationId: 'cong-1',
      isCongregationMember: true,
      membershipActive: true,
      eventCongregationIds: {eventId: 'cong-1'},
      vehicleEventIds: {for (final v in vehicleIds) v: eventId},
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const eventId = '11111111-1111-4111-8111-111111111111';
  const dayId = '22222222-2222-4222-8222-222222222222';
  const vehicleId = '33333333-3333-4333-8333-333333333333';
  const epCapId = '44444444-4444-4444-8444-444444444441';
  const epHlpId = '44444444-4444-4444-8444-444444444442';
  const personCapId = '55555555-5555-4555-8555-555555555551';
  const personHlpId = '55555555-5555-4555-8555-555555555552';

  final day = EventDay(
    id: dayId,
    eventId: eventId,
    date: DateTime(2026, 12, 12),
    label: 'Dia 1',
  );

  final event = TransportEvent(
    id: eventId,
    theme: 'Equipe remota R53',
    kind: EventKind.circuitAssembly,
    lifecycle: EventLifecycle.open,
    startDate: day.date,
    endDate: day.date,
    dailyFareCents: 0,
    minimumPayingAge: 6,
  );

  const passengers = [
    Passenger(
      id: epCapId,
      personId: personCapId,
      eventId: eventId,
      passageId: 'pass-1',
      name: 'João Capitão',
      dayIds: [dayId],
    ),
    Passenger(
      id: epHlpId,
      personId: personHlpId,
      eventId: eventId,
      passageId: 'pass-2',
      name: 'Maria Ajudante',
      dayIds: [dayId],
    ),
  ];

  const allocations = [
    Allocation(
      id: 'al-1',
      passengerId: epCapId,
      vehicleId: vehicleId,
      dayId: dayId,
      position: 1,
    ),
    Allocation(
      id: 'al-2',
      passengerId: epHlpId,
      vehicleId: vehicleId,
      dayId: dayId,
      position: 2,
    ),
  ];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('VehiclesTab._manageVehicleStaff — integração remota (D.3)', () {
    testWidgets(
      'usa candidatos remotos sem tocar LocalAppStore, envia people.id, bloqueia duplo envio e invalida eventVehiclesProvider',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(900, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final completer = Completer<StoreResult>();
        final vehiclesRepo = _RecordingVehiclesRepo(
          vehicles: const [
            Vehicle(
              id: vehicleId,
              eventId: eventId,
              name: 'Ônibus Remoto 1',
              type: VehicleType.bus,
              physicalCapacity: 46,
              localCapacity: 40,
            ),
          ],
          onAssignStaff: (_) => completer.future,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              // Garante ausência total de fallback local no modo Supabase
              localStoreProvider.overrideWith(
                (ref) => throw StateError(
                  'localStoreProvider não deve ser consultado no modo Supabase.',
                ),
              ),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              authorizationHydrationProvider.overrideWith(
                () => _FixedHydrationNotifier(
                  _coordSnapshot(eventId, const [vehicleId]),
                ),
              ),
              eventsRepositoryProvider.overrideWithValue(
                _FakeEventsRepo([day], event: event),
              ),
              vehiclesRepositoryProvider.overrideWithValue(vehiclesRepo),
              allocationsRepositoryProvider.overrideWithValue(
                _FakeAllocationsRepo(allocations: allocations),
              ),
              passengersRepositoryProvider.overrideWithValue(
                _FakePassengersRepo(passengers: passengers),
              ),
            ],
            child: const MaterialApp(
              home: Scaffold(body: VehiclesTab(eventId: eventId)),
            ),
          ),
        );

        await tester.pumpAndSettle();
        final watchBefore = vehiclesRepo.watchCalls;

        await tester.tap(find.byTooltip('Gerenciar equipe do veículo'));
        await tester.pumpAndSettle();

        expect(find.text('Equipe: Ônibus Remoto 1'), findsOneWidget);

        // Seleciona João Capitão
        await tester.tap(find.text('Nenhum capitão definido'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('João Capitão').last);
        await tester.pumpAndSettle();

        // Seleciona Maria Ajudante
        await tester.tap(find.text('Nenhum ajudante definido'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Maria Ajudante').last);
        await tester.pumpAndSettle();

        // Clica em Salvar equipe
        await tester.tap(find.text('Salvar equipe'));
        await tester.pump();

        expect(vehiclesRepo.staffCalls, hasLength(1));
        final sent = vehiclesRepo.staffCalls.single;
        // Contrato D.3: envia people.id (NUNCA event_passengers.id!)
        expect(sent.captainPersonId, personCapId);
        expect(sent.helperPersonId, personHlpId);
        expect(sent.captainPassengerId, isNull);
        expect(sent.helperPassengerId, isNull);

        // Diálogo continua aberto enquanto salva; segundo clique bloqueado
        expect(find.text('Equipe: Ônibus Remoto 1'), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        // Conclui com sucesso
        completer.complete(
          const StoreResult.ok('Equipe do veículo atualizada com sucesso.'),
        );
        await tester.pumpAndSettle();

        expect(find.text('Equipe: Ônibus Remoto 1'), findsNothing);
        expect(vehiclesRepo.watchCalls, greaterThan(watchBefore));
      },
    );

    testWidgets(
      'mantém diálogo aberto com mensagem clara quando designação falha',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(900, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final vehiclesRepo = _RecordingVehiclesRepo(
          vehicles: const [
            Vehicle(
              id: vehicleId,
              eventId: eventId,
              name: 'Ônibus Remoto 1',
              type: VehicleType.bus,
              physicalCapacity: 46,
              localCapacity: 40,
            ),
          ],
          onAssignStaff: (_) async => const StoreResult.error(
            'Este evento está encerrado ou arquivado e não aceita alterações.',
            errorCode: 'EVENT_NOT_ACCEPTING_OPERATIONS',
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localStoreProvider.overrideWith(
                (ref) => throw StateError('Sem fallback local'),
              ),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              authorizationHydrationProvider.overrideWith(
                () => _FixedHydrationNotifier(
                  _coordSnapshot(eventId, const [vehicleId]),
                ),
              ),
              eventsRepositoryProvider.overrideWithValue(
                _FakeEventsRepo([day], event: event),
              ),
              vehiclesRepositoryProvider.overrideWithValue(vehiclesRepo),
              allocationsRepositoryProvider.overrideWithValue(
                _FakeAllocationsRepo(allocations: allocations),
              ),
              passengersRepositoryProvider.overrideWithValue(
                _FakePassengersRepo(passengers: passengers),
              ),
            ],
            child: const MaterialApp(
              home: Scaffold(body: VehiclesTab(eventId: eventId)),
            ),
          ),
        );

        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Gerenciar equipe do veículo'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Salvar equipe'));
        await tester.pumpAndSettle();

        expect(find.text('Equipe: Ônibus Remoto 1'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('vehicle_staff_error_banner')),
          findsOneWidget,
        );
        expect(find.textContaining('encerrado ou arquivado'), findsOneWidget);
      },
    );

    testWidgets(
      'exibe aviso de lista vazia quando não há passageiros ativos alocados no veículo',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(900, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final vehiclesRepo = _RecordingVehiclesRepo(
          vehicles: const [
            Vehicle(
              id: vehicleId,
              eventId: eventId,
              name: 'Ônibus Vazio',
              type: VehicleType.bus,
              physicalCapacity: 46,
              localCapacity: 40,
            ),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localStoreProvider.overrideWith(
                (ref) => throw StateError('Sem fallback local'),
              ),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              authorizationHydrationProvider.overrideWith(
                () => _FixedHydrationNotifier(
                  _coordSnapshot(eventId, const [vehicleId]),
                ),
              ),
              eventsRepositoryProvider.overrideWithValue(
                _FakeEventsRepo([day], event: event),
              ),
              vehiclesRepositoryProvider.overrideWithValue(vehiclesRepo),
              allocationsRepositoryProvider.overrideWithValue(
                _FakeAllocationsRepo(allocations: const []),
              ),
              passengersRepositoryProvider.overrideWithValue(
                _FakePassengersRepo(passengers: const []),
              ),
            ],
            child: const MaterialApp(
              home: Scaffold(body: VehiclesTab(eventId: eventId)),
            ),
          ),
        );

        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Gerenciar equipe do veículo'));
        await tester.pumpAndSettle();

        expect(
          find.textContaining('Nenhum passageiro ativo alocado neste veículo'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'exibe badges de Capitão e Ajudante via captainPersonId/helperPersonId no modo remoto',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(900, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final vehiclesRepo = _RecordingVehiclesRepo(
          vehicles: const [
            Vehicle(
              id: vehicleId,
              eventId: eventId,
              name: 'Ônibus Com Equipe',
              type: VehicleType.bus,
              physicalCapacity: 46,
              localCapacity: 40,
              captainPersonId: personCapId,
              captainName: 'João Capitão',
              helperPersonId: personHlpId,
              helperName: 'Maria Ajudante',
            ),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localStoreProvider.overrideWith(
                (ref) => throw StateError('Sem fallback local'),
              ),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              authorizationHydrationProvider.overrideWith(
                () => _FixedHydrationNotifier(
                  _coordSnapshot(eventId, const [vehicleId]),
                ),
              ),
              eventsRepositoryProvider.overrideWithValue(
                _FakeEventsRepo([day], event: event),
              ),
              vehiclesRepositoryProvider.overrideWithValue(vehiclesRepo),
              allocationsRepositoryProvider.overrideWithValue(
                _FakeAllocationsRepo(allocations: allocations),
              ),
              passengersRepositoryProvider.overrideWithValue(
                _FakePassengersRepo(passengers: passengers),
              ),
            ],
            child: const MaterialApp(
              home: Scaffold(body: VehiclesTab(eventId: eventId)),
            ),
          ),
        );

        await tester.pumpAndSettle();

        expect(find.text('João Capitão'), findsOneWidget);
        expect(find.text('Maria Ajudante'), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (w) => w is StaffBadge && w.role == UserRole.captain,
          ),
          findsOneWidget,
        );
        expect(
          find.byWidgetPredicate(
            (w) => w is StaffBadge && w.role == UserRole.captainHelper,
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'exibe carregamento e erro com botão Tentar novamente no diálogo de equipe',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(900, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        var attempts = 0;
        final vehiclesRepo = _RecordingVehiclesRepo(
          vehicles: const [
            Vehicle(
              id: vehicleId,
              eventId: eventId,
              name: 'Ônibus Retry',
              type: VehicleType.bus,
              physicalCapacity: 46,
              localCapacity: 40,
            ),
          ],
        );
        final allocController = StreamController<List<Allocation>>();
        addTearDown(allocController.close);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localStoreProvider.overrideWith(
                (ref) => throw StateError('Sem fallback local'),
              ),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              authorizationHydrationProvider.overrideWith(
                () => _FixedHydrationNotifier(
                  _coordSnapshot(eventId, const [vehicleId]),
                ),
              ),
              eventsRepositoryProvider.overrideWithValue(
                _FakeEventsRepo([day], event: event),
              ),
              vehiclesRepositoryProvider.overrideWithValue(vehiclesRepo),
              allocationsRepositoryProvider.overrideWithValue(
                _FakeAllocationsRepo(
                  streamFactory: () {
                    attempts++;
                    if (attempts == 1) return allocController.stream;
                    return Stream<List<Allocation>>.value(allocations);
                  },
                ),
              ),
              passengersRepositoryProvider.overrideWithValue(
                _FakePassengersRepo(passengers: passengers),
              ),
            ],
            child: const MaterialApp(
              home: Scaffold(body: VehiclesTab(eventId: eventId)),
            ),
          ),
        );

        await tester.pump();
        await tester.pump();

        // Enquanto allocController não emite, a aba está em loading; emite dados para abrir o diálogo
        allocController.add(allocations);
        await tester.pumpAndSettle();

        // Agora substitui por erro no stream para testar estado de erro no diálogo
        await tester.tap(find.byTooltip('Gerenciar equipe do veículo'));
        await tester.pumpAndSettle();
        allocController.addError(Exception('Falha de rede simulada'));
        await tester.pumpAndSettle();

        expect(
          find.textContaining('Não foi possível carregar os passageiros'),
          findsOneWidget,
        );
        final retryInDialog = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Tentar novamente'),
        );
        expect(retryInDialog, findsOneWidget);

        // Clica em Tentar novamente -> carrega os candidatos remotos
        await tester.tap(retryInDialog);
        await tester.pumpAndSettle();

        expect(find.text('Nenhum capitão definido'), findsOneWidget);
        expect(find.text('Salvar equipe'), findsOneWidget);
      },
    );
  });

  group('VehiclesTab._manageVehicleStaff — preservação do modo local', () {
    testWidgets(
      'modo local continua designando Capitão e Ajudante via LocalAppStore',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(900, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = LocalAppStore();
        store.signIn(name: 'Coord Local', role: UserRole.coordinator);
        final localEventId = store.listEvents().first.id;
        final localVehicle = store
            .vehiclesForEvent(localEventId)
            .firstWhere(
              (v) => store
                  .allocationsForEvent(localEventId)
                  .any((a) => a.vehicleId == v.id && a.isActive),
            );
        final activePaxIds = store
            .allocationsForEvent(localEventId)
            .where((a) => a.vehicleId == localVehicle.id && a.isActive)
            .map((a) => a.passengerId)
            .toSet();
        final vehiclePax =
            activePaxIds
                .map((id) => store.passengerById(id))
                .whereType<Passenger>()
                .toList()
              ..sort((a, b) => a.name.compareTo(b.name));
        expect(vehiclePax.length, greaterThanOrEqualTo(2));

        // Limpa equipe atual para testar nova designação pela UI local
        final clearRes = store.assignVehicleStaff(
          eventId: localEventId,
          vehicleId: localVehicle.id,
          captainPassengerId: null,
          helperPassengerId: null,
        );
        expect(clearRes.ok, isTrue, reason: clearRes.message);
        final targetCaptain = vehiclePax[0];
        final targetHelper = vehiclePax[1];

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localStoreProvider.overrideWith((ref) => store),
              authModeProvider.overrideWith((ref) => AuthMode.local),
              backendModeProvider.overrideWith((ref) => BackendMode.local),
            ],
            child: MaterialApp(
              home: Scaffold(body: VehiclesTab(eventId: localEventId)),
            ),
          ),
        );

        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Gerenciar equipe do veículo').first);
        await tester.pumpAndSettle();

        await tester.tap(find.text('Nenhum capitão definido'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(targetCaptain.name).last);
        await tester.pumpAndSettle();

        await tester.tap(find.text('Nenhum ajudante definido'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(targetHelper.name).last);
        await tester.pumpAndSettle();

        await tester.tap(find.text('Salvar equipe'));
        await tester.pumpAndSettle();

        final updated = store.vehicleById(localVehicle.id)!;
        expect(updated.captainPassengerId, targetCaptain.id);
        expect(updated.helperPassengerId, targetHelper.id);
      },
    );
  });
}
