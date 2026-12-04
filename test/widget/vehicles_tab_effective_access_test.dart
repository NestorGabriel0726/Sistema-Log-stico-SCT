import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/auth_mode.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/repositories/local_allocations_repository.dart';
import 'package:transport_logistics/data/repositories/local_events_repository.dart';
import 'package:transport_logistics/data/repositories/local_passengers_repository.dart';
import 'package:transport_logistics/data/repositories/local_vehicles_repository.dart';
import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/sct_permission.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:transport_logistics/features/event/tabs/vehicles_tab.dart';

class _FixedHydrationNotifier extends AuthorizationHydrationNotifier {
  _FixedHydrationNotifier(this._fixedSnapshot);

  final AuthorizationSnapshot _fixedSnapshot;

  @override
  AuthorizationSnapshot build() => _fixedSnapshot;
}

({LocalAppStore store, String eventId, String vehicle1Id, String vehicle2Id})
_buildFixtureStore({UserRole? localRole, String? assignedVehicleId}) {
  final store = LocalAppStore(applyOperationalSeed: false);
  store.signIn(name: 'Setup Coord', role: UserRole.coordinator);

  final created = store.createEvent(
    theme: 'Assembleia Teste',
    kind: EventKind.circuitAssembly,
    start: DateTime(2026, 12, 12),
    end: DateTime(2026, 12, 12),
    dailyFareCents: 3000,
  );
  expect(created.ok, isTrue);
  final eventId = created.message;
  final dayId = store.daysForEvent(eventId).single.id;

  expect(
    store
        .addVehicle(
          eventId: eventId,
          name: 'Ônibus 01',
          type: VehicleType.bus,
          physicalCapacity: 40,
          localCapacity: 40,
        )
        .ok,
    isTrue,
  );
  expect(
    store
        .addVehicle(
          eventId: eventId,
          name: 'Ônibus 02',
          type: VehicleType.bus,
          physicalCapacity: 40,
          localCapacity: 40,
        )
        .ok,
    isTrue,
  );
  final vehicles = store.vehiclesForEvent(eventId);
  final v1 = vehicles[0].id;
  final v2 = vehicles[1].id;

  final passage = store.createPassage(
    eventId: eventId,
    buyerName: 'João',
    paidCents: 3000,
    method: PaymentMethod.pix,
    confirmBypass: true,
    registrationDate: CivilDate.parse('2026-11-20'),
    paymentDate: CivilDate.parse('2026-11-20'),
    payerNameSnapshot: 'João',
    paymentAllocations: [
      PaymentAllocationSpec(
        passengerDraftIndex: 0,
        dayId: dayId,
        amountCents: 3000,
      ),
    ],
    passengers: [
      PassengerDraft(
        name: 'Maria Silva',
        category: PassengerCategory.adult,
        dayIds: [dayId],
      ),
    ],
  );
  expect(passage.ok, isTrue, reason: passage.message);
  final passengerId = store.passengersForEvent(eventId).single.id;
  expect(
    store.allocate(passengerId: passengerId, vehicleId: v1, dayId: dayId).ok,
    isTrue,
  );

  if (localRole == null) {
    store.signOut();
  } else {
    store.signIn(
      name: 'Usuário Local',
      role: localRole,
      assignedVehicleId: assignedVehicleId,
    );
  }

  return (store: store, eventId: eventId, vehicle1Id: v1, vehicle2Id: v2);
}

Future<void> _pumpVehiclesTab(
  WidgetTester tester, {
  required LocalAppStore store,
  required String eventId,
  required AuthMode authMode,
  required BackendMode backendMode,
  AuthorizationSnapshot? remoteSnapshot,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        localStoreProvider.overrideWith((ref) => store),
        authModeProvider.overrideWith((ref) => authMode),
        backendModeProvider.overrideWith((ref) => backendMode),
        if (backendMode == BackendMode.supabase) ...[
          eventsRepositoryProvider.overrideWithValue(
            LocalEventsRepository(store),
          ),
          vehiclesRepositoryProvider.overrideWithValue(
            LocalVehiclesRepository(store),
          ),
          allocationsRepositoryProvider.overrideWithValue(
            LocalAllocationsRepository(store),
          ),
          passengersRepositoryProvider.overrideWithValue(
            LocalPassengersRepository(store),
          ),
        ],
        if (remoteSnapshot != null)
          authorizationHydrationProvider.overrideWith(
            () => _FixedHydrationNotifier(remoteSnapshot),
          ),
      ],
      child: MaterialApp(
        home: Scaffold(body: VehiclesTab(eventId: eventId)),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('VehiclesTab — acesso efetivo remoto (Supabase)', () {
    testWidgets(
      'Coordenador remoto com store.user == null vê veículos e todas as ações sem crash',
      (tester) async {
        final fx = _buildFixtureStore(localRole: null);
        expect(fx.store.user, isNull);

        await _pumpVehiclesTab(
          tester,
          store: fx.store,
          eventId: fx.eventId,
          authMode: AuthMode.supabase,
          backendMode: BackendMode.supabase,
          remoteSnapshot: AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'coord-1',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {fx.eventId: 'cong-1'},
              vehicleEventIds: {
                fx.vehicle1Id: fx.eventId,
                fx.vehicle2Id: fx.eventId,
              },
              assignments: [
                AccessAssignment(
                  id: 'a-coord',
                  congregationId: 'cong-1',
                  userId: 'coord-1',
                  role: EventAccessRole.coordinator,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: [fx.eventId],
                ),
              ],
            ),
          ),
        );

        expect(find.text('Ônibus 01'), findsOneWidget);
        expect(find.text('Ônibus 02'), findsOneWidget);
        expect(find.byTooltip('Editar veículo'), findsNWidgets(2));
        expect(find.byTooltip('Gerenciar equipe do veículo'), findsNWidgets(2));
        expect(find.text('Alocar passageiro'), findsNWidgets(2));
        expect(find.byTooltip('Ações'), findsOneWidget);
      },
    );

    testWidgets(
      'Usuário sem permissão de gerenciamento não vê ações administrativas ou de edição',
      (tester) async {
        final fx = _buildFixtureStore(localRole: null);

        await _pumpVehiclesTab(
          tester,
          store: fx.store,
          eventId: fx.eventId,
          authMode: AuthMode.supabase,
          backendMode: BackendMode.supabase,
          remoteSnapshot: AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'helper-readonly',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {fx.eventId: 'cong-1'},
              vehicleEventIds: {fx.vehicle1Id: fx.eventId, fx.vehicle2Id: fx.eventId},
              assignments: [
                AccessAssignment(
                  id: 'a-helper',
                  congregationId: 'cong-1',
                  userId: 'helper-readonly',
                  role: EventAccessRole.coordinatorHelper,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: [fx.eventId],
                  permissions: const {
                    SctPermission.createVehicles: false,
                    SctPermission.allocatePassengers: false,
                    SctPermission.designateCaptain: false,
                    SctPermission.designateHelper: false,
                  },
                ),
              ],
            ),
          ),
        );

        expect(find.text('Ônibus 01'), findsOneWidget);
        expect(find.text('Ônibus 02'), findsOneWidget);
        expect(find.byTooltip('Editar veículo'), findsNothing);
        expect(find.byTooltip('Gerenciar equipe do veículo'), findsNothing);
        expect(find.text('Alocar passageiro'), findsNothing);
        expect(find.byTooltip('Ações'), findsNothing);
      },
    );

    testWidgets(
      'Capitão remoto vê e exporta toda a frota sem ações administrativas',
      (tester) async {
        final fx = _buildFixtureStore(localRole: null);

        await _pumpVehiclesTab(
          tester,
          store: fx.store,
          eventId: fx.eventId,
          authMode: AuthMode.supabase,
          backendMode: BackendMode.supabase,
          remoteSnapshot: AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'cap-1',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {fx.eventId: 'cong-1'},
              vehicleEventIds: {
                fx.vehicle1Id: fx.eventId,
                fx.vehicle2Id: fx.eventId,
              },
              assignments: [
                AccessAssignment(
                  id: 'a-cap',
                  congregationId: 'cong-1',
                  userId: 'cap-1',
                  role: EventAccessRole.busCaptain,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: [fx.eventId],
                  authorizedVehicleIds: [fx.vehicle1Id],
                ),
              ],
            ),
          ),
        );

        expect(find.text('Ônibus 01'), findsOneWidget);
        expect(find.text('Ônibus 02'), findsOneWidget);
        expect(find.byTooltip('Exportar lista'), findsNWidgets(2));
        expect(find.byTooltip('Editar veículo'), findsNothing);
        expect(find.byTooltip('Gerenciar equipe do veículo'), findsNothing);
        expect(find.text('Alocar passageiro'), findsNothing);
        expect(find.byTooltip('Ações'), findsOneWidget);

        // No veículo autorizado, o menu oferece exclusivamente desistência
        // (sem realocar, editar parada ou substituição/alocação).
        await tester.tap(find.byTooltip('Ações'));
        await tester.pumpAndSettle();
        expect(find.text('Registrar desistência'), findsOneWidget);
        expect(find.text('Realocar para outro veículo'), findsNothing);
        expect(find.text('Editar ponto de parada'), findsNothing);

        await tester.tap(find.text('Registrar desistência'));
        await tester.pumpAndSettle();
        expect(find.text('Confirmar desistência'), findsOneWidget);
        expect(find.text('Com substituto'), findsNothing);
      },
    );

    testWidgets(
      'Ajudante de Capitão remoto consulta toda a frota e só opera veículo autorizado',
      (tester) async {
        final fx = _buildFixtureStore(localRole: null);

        await _pumpVehiclesTab(
          tester,
          store: fx.store,
          eventId: fx.eventId,
          authMode: AuthMode.supabase,
          backendMode: BackendMode.supabase,
          remoteSnapshot: AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'cap-helper-1',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {fx.eventId: 'cong-1'},
              vehicleEventIds: {
                fx.vehicle1Id: fx.eventId,
                fx.vehicle2Id: fx.eventId,
              },
              assignments: [
                AccessAssignment(
                  id: 'a-cap-helper',
                  congregationId: 'cong-1',
                  userId: 'cap-helper-1',
                  role: EventAccessRole.captainHelper,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: [fx.eventId],
                  authorizedVehicleIds: [fx.vehicle2Id],
                  checkInAuthorized: true,
                ),
              ],
            ),
          ),
        );

        expect(find.text('Ônibus 01'), findsOneWidget);
        expect(find.byTooltip('Exportar lista'), findsNWidgets(2));
        expect(find.text('Ônibus 02'), findsOneWidget);
        expect(find.byTooltip('Editar veículo'), findsNothing);
        expect(find.byTooltip('Gerenciar equipe do veículo'), findsNothing);
        expect(find.text('Alocar passageiro'), findsNothing);
        expect(find.byTooltip('Ações'), findsNothing);
      },
    );

    testWidgets(
      'Ajudante de Capitão autorizado no veículo da alocação vê apenas desistência (sem alocar)',
      (tester) async {
        final fx = _buildFixtureStore(localRole: null);

        await _pumpVehiclesTab(
          tester,
          store: fx.store,
          eventId: fx.eventId,
          authMode: AuthMode.supabase,
          backendMode: BackendMode.supabase,
          remoteSnapshot: AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'cap-helper-v1',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {fx.eventId: 'cong-1'},
              vehicleEventIds: {
                fx.vehicle1Id: fx.eventId,
                fx.vehicle2Id: fx.eventId,
              },
              assignments: [
                AccessAssignment(
                  id: 'a-cap-helper-v1',
                  congregationId: 'cong-1',
                  userId: 'cap-helper-v1',
                  role: EventAccessRole.captainHelper,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: [fx.eventId],
                  authorizedVehicleIds: [fx.vehicle1Id],
                  checkInAuthorized: true,
                ),
              ],
            ),
          ),
        );

        expect(find.text('Ônibus 01'), findsOneWidget);
        expect(find.text('Ônibus 02'), findsOneWidget);
        expect(find.byTooltip('Exportar lista'), findsNWidgets(2));
        expect(find.text('Alocar passageiro'), findsNothing);
        expect(find.byTooltip('Ações'), findsOneWidget);

        await tester.tap(find.byTooltip('Ações'));
        await tester.pumpAndSettle();
        expect(find.text('Registrar desistência'), findsOneWidget);
        expect(find.text('Realocar para outro veículo'), findsNothing);
        expect(find.text('Editar ponto de parada'), findsNothing);
      },
    );

    testWidgets(
      'Ajudante de Capitão sem autorização operacional no veículo não vê ação de desistência',
      (tester) async {
        final fx = _buildFixtureStore(localRole: null);

        await _pumpVehiclesTab(
          tester,
          store: fx.store,
          eventId: fx.eventId,
          authMode: AuthMode.supabase,
          backendMode: BackendMode.supabase,
          remoteSnapshot: AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'cap-helper-off',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {fx.eventId: 'cong-1'},
              vehicleEventIds: {
                fx.vehicle1Id: fx.eventId,
                fx.vehicle2Id: fx.eventId,
              },
              assignments: [
                AccessAssignment(
                  id: 'a-cap-helper-off',
                  congregationId: 'cong-1',
                  userId: 'cap-helper-off',
                  role: EventAccessRole.captainHelper,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: [fx.eventId],
                  authorizedVehicleIds: [fx.vehicle1Id],
                  checkInAuthorized: false,
                  checkOutAuthorized: false,
                ),
              ],
            ),
          ),
        );

        expect(find.text('Ônibus 01'), findsOneWidget);
        expect(find.text('Alocar passageiro'), findsNothing);
        expect(find.byTooltip('Ações'), findsNothing);
      },
    );

    testWidgets(
      'Autorização em loading não exibe ações protegidas nem libera acesso',
      (tester) async {
        final fx = _buildFixtureStore(localRole: UserRole.coordinator);

        await _pumpVehiclesTab(
          tester,
          store: fx.store,
          eventId: fx.eventId,
          authMode: AuthMode.supabase,
          backendMode: BackendMode.supabase,
          remoteSnapshot: const AuthorizationSnapshot(
            loadState: AuthorizationLoadState.loading,
          ),
        );

        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.text('Ônibus 01'), findsNothing);
        expect(find.byTooltip('Editar veículo'), findsNothing);
        expect(find.byTooltip('Gerenciar equipe do veículo'), findsNothing);
        expect(find.text('Alocar passageiro'), findsNothing);
      },
    );

    testWidgets(
      'Autorização em erro bloqueia ações protegidas e exibe indisponibilidade',
      (tester) async {
        final fx = _buildFixtureStore(localRole: UserRole.coordinator);

        await _pumpVehiclesTab(
          tester,
          store: fx.store,
          eventId: fx.eventId,
          authMode: AuthMode.supabase,
          backendMode: BackendMode.supabase,
          remoteSnapshot: const AuthorizationSnapshot(
            loadState: AuthorizationLoadState.error,
            errorMessage: 'Falha ao consultar permissões remotas.',
          ),
        );

        expect(find.text('Autorização indisponível'), findsOneWidget);
        expect(
          find.text('Falha ao consultar permissões remotas.'),
          findsOneWidget,
        );
        expect(find.text('Ônibus 01'), findsNothing);
        expect(find.byTooltip('Editar veículo'), findsNothing);
        expect(find.text('Alocar passageiro'), findsNothing);
      },
    );

    testWidgets(
      'Modo remoto ignora papel sintético incompatível em store.user (nos dois sentidos)',
      (tester) async {
        // Caso 1: store.user é Coordenador, mas usuário remoto não tem acesso ao evento.
        final fxDenied = _buildFixtureStore(localRole: UserRole.coordinator);
        await _pumpVehiclesTab(
          tester,
          store: fxDenied.store,
          eventId: fxDenied.eventId,
          authMode: AuthMode.supabase,
          backendMode: BackendMode.supabase,
          remoteSnapshot: AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'sem-acesso',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {fxDenied.eventId: 'cong-1'},
              assignments: const [],
            ),
          ),
        );

        expect(find.text('Acesso não autorizado'), findsOneWidget);
        expect(find.text('Ônibus 01'), findsNothing);
        expect(find.byTooltip('Editar veículo'), findsNothing);

        // Caso 2: store.user é captainHelper sintético (sem veículo), mas remoto é Coordenador.
        final fxCoord = _buildFixtureStore(localRole: UserRole.captainHelper);
        await _pumpVehiclesTab(
          tester,
          store: fxCoord.store,
          eventId: fxCoord.eventId,
          authMode: AuthMode.supabase,
          backendMode: BackendMode.supabase,
          remoteSnapshot: AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'coord-real',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {fxCoord.eventId: 'cong-1'},
              vehicleEventIds: {fxCoord.vehicle1Id: fxCoord.eventId, fxCoord.vehicle2Id: fxCoord.eventId},
              assignments: [
                AccessAssignment(
                  id: 'a-coord-real',
                  congregationId: 'cong-1',
                  userId: 'coord-real',
                  role: EventAccessRole.coordinator,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: [fxCoord.eventId],
                ),
              ],
            ),
          ),
        );

        expect(find.text('Ônibus 01'), findsOneWidget);
        expect(find.text('Ônibus 02'), findsOneWidget);
        expect(find.byTooltip('Editar veículo'), findsNWidgets(2));
        expect(find.byTooltip('Gerenciar equipe do veículo'), findsNWidgets(2));
        expect(find.text('Alocar passageiro'), findsNWidgets(2));
      },
    );
  });

  group('VehiclesTab — preservação do modo local', () {
    testWidgets('Coordenador local mantém todas as ações e veículos', (
      tester,
    ) async {
      final fx = _buildFixtureStore(localRole: UserRole.coordinator);

      await _pumpVehiclesTab(
        tester,
        store: fx.store,
        eventId: fx.eventId,
        authMode: AuthMode.local,
        backendMode: BackendMode.local,
      );

      expect(find.text('Ônibus 01'), findsOneWidget);
      expect(find.text('Ônibus 02'), findsOneWidget);
      expect(find.byTooltip('Editar veículo'), findsNWidgets(2));
      expect(find.byTooltip('Gerenciar equipe do veículo'), findsNWidgets(2));
      expect(find.text('Alocar passageiro'), findsNWidgets(2));
      expect(find.byTooltip('Ações'), findsOneWidget);
    });

    testWidgets(
      'Capitão local vê apenas seu veículo atribuído e não vê ações administrativas',
      (tester) async {
        final fx = _buildFixtureStore(localRole: UserRole.coordinator);
        fx.store.signIn(
          name: 'Capitão Local',
          role: UserRole.captain,
          assignedVehicleId: fx.vehicle1Id,
        );

        await _pumpVehiclesTab(
          tester,
          store: fx.store,
          eventId: fx.eventId,
          authMode: AuthMode.local,
          backendMode: BackendMode.local,
        );

        expect(find.text('Ônibus 01'), findsOneWidget);
        expect(find.text('Ônibus 02'), findsNothing);
        expect(find.byTooltip('Editar veículo'), findsNothing);
        expect(find.byTooltip('Gerenciar equipe do veículo'), findsNothing);
        expect(find.text('Alocar passageiro'), findsNothing);
        expect(find.byTooltip('Ações'), findsOneWidget);

        await tester.tap(find.byTooltip('Ações'));
        await tester.pumpAndSettle();
        expect(find.text('Registrar desistência'), findsOneWidget);
        expect(find.text('Realocar para outro veículo'), findsNothing);
        expect(find.text('Editar ponto de parada'), findsNothing);
      },
    );
  });
}
