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
import 'package:transport_logistics/domain/authorization/sct_permission.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:transport_logistics/features/event/tabs/vehicle_sheet.dart';
import 'package:transport_logistics/features/event/widgets/vehicle_departure_schedule_section.dart';

class _FixedHydrationNotifier extends AuthorizationHydrationNotifier {
  _FixedHydrationNotifier(this._fixedSnapshot);

  final AuthorizationSnapshot _fixedSnapshot;

  @override
  AuthorizationSnapshot build() => _fixedSnapshot;
}

({LocalAppStore store, String eventId, Vehicle vehicle1, Vehicle vehicle2})
_buildFixture({UserRole? localRole, String? assignedVehicleId}) {
  final store = LocalAppStore(applyOperationalSeed: false);
  store.signIn(name: 'Setup Coord', role: UserRole.coordinator);

  final created = store.createEvent(
    theme: 'Assembleia Sheet',
    kind: EventKind.circuitAssembly,
    start: DateTime(2026, 12, 12),
    end: DateTime(2026, 12, 12),
    dailyFareCents: 3000,
  );
  expect(created.ok, isTrue);
  final eventId = created.message;

  expect(
    store
        .addVehicle(
          eventId: eventId,
          name: 'Ônibus A',
          type: VehicleType.bus,
          physicalCapacity: 46,
          localCapacity: 40,
        )
        .ok,
    isTrue,
  );
  expect(
    store
        .addVehicle(
          eventId: eventId,
          name: 'Ônibus B',
          type: VehicleType.bus,
          physicalCapacity: 46,
          localCapacity: 40,
        )
        .ok,
    isTrue,
  );
  final vehicles = store.vehiclesForEvent(eventId);

  if (localRole == null) {
    store.signOut();
  } else {
    store.signIn(
      name: 'Usuário Local',
      role: localRole,
      assignedVehicleId: assignedVehicleId,
    );
  }

  return (
    store: store,
    eventId: eventId,
    vehicle1: vehicles[0],
    vehicle2: vehicles[1],
  );
}

Future<void> _openVehicleSheet(
  WidgetTester tester, {
  required LocalAppStore store,
  required String eventId,
  required AuthMode authMode,
  required BackendMode backendMode,
  Vehicle? existing,
  AuthorizationSnapshot? remoteSnapshot,
}) async {
  await tester.binding.setSurfaceSize(const Size(600, 1000));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        localStoreProvider.overrideWith((ref) => store),
        authModeProvider.overrideWith((ref) => authMode),
        backendModeProvider.overrideWith((ref) => backendMode),
        if (backendMode == BackendMode.supabase) ...[
          eventDaysProvider(eventId).overrideWith((ref) async => [
            EventDay(id:'remote-day',eventId:eventId,date:DateTime(2026,12,12),label:'Dia remoto'),
          ]),
          eventVehiclesProvider(eventId).overrideWith((ref) => Stream.value([
            if (existing != null) Vehicle(id:existing.id,eventId:eventId,name:existing.name,
              physicalCapacity:existing.physicalCapacity,localCapacity:existing.localCapacity,
              remoteDepartureSchedules:[VehicleDaySchedule(vehicleId:existing.id,dayId:'remote-day',departureMinutes:360)]),
          ])),
        ],
        if (remoteSnapshot != null)
          authorizationHydrationProvider.overrideWith(
            () => _FixedHydrationNotifier(remoteSnapshot),
          ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => FilledButton(
              onPressed: () =>
                  showVehicleSheet(context, ref, eventId, existing: existing),
              child: const Text('Abrir ficha'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Abrir ficha'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('VehicleSheet — acesso efetivo remoto (Supabase)', () {
    testWidgets(
      'Coordenador remoto autorizado com store.user == null edita veículo com horários vindos do remoto',
      (tester) async {
        final fx = _buildFixture(localRole: null);
        expect(fx.store.user, isNull);

        await _openVehicleSheet(
          tester,
          store: fx.store,
          eventId: fx.eventId,
          existing: fx.vehicle1,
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
                fx.vehicle1.id: fx.eventId,
                fx.vehicle2.id: fx.eventId,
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

        expect(find.text('Editar veículo'), findsOneWidget);
        expect(find.text('Salvar veículo'), findsOneWidget);
        expect(find.byType(VehicleDepartureScheduleSection), findsOneWidget);
        expect(tester.widget<VehicleDepartureScheduleSection>(find.byType(VehicleDepartureScheduleSection)).canEdit,isTrue);
        expect(find.text('06:00'), findsOneWidget);
        expect(find.text('Dia remoto'), findsOneWidget);
      },
    );

    testWidgets(
      'Usuário remoto sem permissão de gerenciamento de veículos tem ficha bloqueada',
      (tester) async {
        final fx = _buildFixture(localRole: null);

        await _openVehicleSheet(
          tester,
          store: fx.store,
          eventId: fx.eventId,
          existing: fx.vehicle1,
          authMode: AuthMode.supabase,
          backendMode: BackendMode.supabase,
          remoteSnapshot: AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'helper-1',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {fx.eventId: 'cong-1'},
              assignments: [
                AccessAssignment(
                  id: 'a-helper',
                  congregationId: 'cong-1',
                  userId: 'helper-1',
                  role: EventAccessRole.coordinatorHelper,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: [fx.eventId],
                  permissions: const {SctPermission.createVehicles: false},
                ),
              ],
            ),
          ),
        );

        expect(find.text('Acesso não autorizado'), findsOneWidget);
        expect(find.text('Salvar veículo'), findsNothing);
        expect(find.byType(VehicleDepartureScheduleSection), findsNothing);
      },
    );

    testWidgets(
      'Usuário remoto sem acesso ao veículo (Capitão de outro veículo) tem edição bloqueada',
      (tester) async {
        final fx = _buildFixture(localRole: null);

        await _openVehicleSheet(
          tester,
          store: fx.store,
          eventId: fx.eventId,
          existing: fx.vehicle2,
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
                fx.vehicle1.id: fx.eventId,
                fx.vehicle2.id: fx.eventId,
              },
              assignments: [
                AccessAssignment(
                  id: 'a-cap',
                  congregationId: 'cong-1',
                  userId: 'cap-1',
                  role: EventAccessRole.busCaptain,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: [fx.eventId],
                  authorizedVehicleIds: [fx.vehicle1.id],
                ),
              ],
            ),
          ),
        );

        expect(find.text('Acesso não autorizado'), findsOneWidget);
        expect(find.text('Salvar veículo'), findsNothing);
        expect(find.byType(VehicleDepartureScheduleSection), findsNothing);
      },
    );

    testWidgets(
      'Papel sintético incompatível em store.user não interfere na autorização remota',
      (tester) async {
        // Caso 1: store.user é Coordenador, mas usuário remoto não tem acesso ao evento.
        final fxDenied = _buildFixture(localRole: UserRole.coordinator);
        await _openVehicleSheet(
          tester,
          store: fxDenied.store,
          eventId: fxDenied.eventId,
          existing: fxDenied.vehicle1,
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
        expect(find.text('Salvar veículo'), findsNothing);

        // Caso 2: store.user é captainHelper sintético, mas usuário remoto é Ajudante
        // do Coordenador com permissão granular createVehicles.
        final fxAllowed = _buildFixture(localRole: UserRole.captainHelper);
        await _openVehicleSheet(
          tester,
          store: fxAllowed.store,
          eventId: fxAllowed.eventId,
          existing: fxAllowed.vehicle1,
          authMode: AuthMode.supabase,
          backendMode: BackendMode.supabase,
          remoteSnapshot: AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'helper-veh',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {fxAllowed.eventId: 'cong-1'},
              assignments: [
                AccessAssignment(
                  id: 'a-helper-veh',
                  congregationId: 'cong-1',
                  userId: 'helper-veh',
                  role: EventAccessRole.coordinatorHelper,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: [fxAllowed.eventId],
                  permissions: const {SctPermission.createVehicles: true},
                ),
              ],
            ),
          ),
        );

        expect(find.text('Editar veículo'), findsOneWidget);
        expect(find.text('Salvar veículo'), findsOneWidget);
        expect(find.byType(VehicleDepartureScheduleSection), findsOneWidget);
        expect(tester.widget<VehicleDepartureScheduleSection>(find.byType(VehicleDepartureScheduleSection)).canEdit,isFalse);
      },
    );

    testWidgets('Autorização em carregamento bloqueia ações protegidas', (
      tester,
    ) async {
      final fx = _buildFixture(localRole: UserRole.coordinator);

      await _openVehicleSheet(
        tester,
        store: fx.store,
        eventId: fx.eventId,
        existing: fx.vehicle1,
        authMode: AuthMode.supabase,
        backendMode: BackendMode.supabase,
        remoteSnapshot: const AuthorizationSnapshot(
          loadState: AuthorizationLoadState.loading,
        ),
      );

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('Salvar veículo'), findsNothing);
      expect(find.byType(VehicleDepartureScheduleSection), findsNothing);
    });

    testWidgets('Autorização em erro bloqueia ações protegidas', (
      tester,
    ) async {
      final fx = _buildFixture(localRole: UserRole.coordinator);

      await _openVehicleSheet(
        tester,
        store: fx.store,
        eventId: fx.eventId,
        existing: fx.vehicle1,
        authMode: AuthMode.supabase,
        backendMode: BackendMode.supabase,
        remoteSnapshot: const AuthorizationSnapshot(
          loadState: AuthorizationLoadState.error,
          errorMessage: 'Erro ao carregar autorização remota.',
        ),
      );

      expect(find.text('Autorização indisponível'), findsOneWidget);
      expect(find.text('Erro ao carregar autorização remota.'), findsOneWidget);
      expect(find.text('Salvar veículo'), findsNothing);
      expect(find.byType(VehicleDepartureScheduleSection), findsNothing);
    });
  });

  group('VehicleSheet — preservação do modo local', () {
    testWidgets(
      'Coordenador local mantém edição do veículo e horários editáveis',
      (tester) async {
        final fx = _buildFixture(localRole: UserRole.coordinator);

        await _openVehicleSheet(
          tester,
          store: fx.store,
          eventId: fx.eventId,
          existing: fx.vehicle1,
          authMode: AuthMode.local,
          backendMode: BackendMode.local,
        );

        expect(find.text('Editar veículo'), findsOneWidget);
        expect(find.text('Salvar veículo'), findsOneWidget);
        final schedule = tester.widget<VehicleDepartureScheduleSection>(
          find.byType(VehicleDepartureScheduleSection),
        );
        expect(schedule.canEdit, isTrue);
      },
    );

    testWidgets('Capitão local continua sem permissão para editar veículo', (
      tester,
    ) async {
      final fx = _buildFixture(localRole: UserRole.coordinator);
      fx.store.signIn(
        name: 'Capitão Local',
        role: UserRole.captain,
        assignedVehicleId: fx.vehicle1.id,
      );

      await _openVehicleSheet(
        tester,
        store: fx.store,
        eventId: fx.eventId,
        existing: fx.vehicle1,
        authMode: AuthMode.local,
        backendMode: BackendMode.local,
      );

      expect(find.text('Acesso não autorizado'), findsOneWidget);
      expect(find.text('Salvar veículo'), findsNothing);
      expect(find.byType(VehicleDepartureScheduleSection), findsNothing);
    });
  });
}
