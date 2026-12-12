import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/auth_mode.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/utils/passage_financial_calculator.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/sct_permission.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/allocations_repository.dart';
import 'package:transport_logistics/domain/repositories/events_repository.dart';
import 'package:transport_logistics/domain/repositories/passages_repository.dart';
import 'package:transport_logistics/domain/repositories/passengers_repository.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:transport_logistics/features/event/tabs/passengers_tab.dart';

class _FixedHydrationNotifier extends AuthorizationHydrationNotifier {
  _FixedHydrationNotifier(this._fixedSnapshot);

  final AuthorizationSnapshot _fixedSnapshot;

  @override
  AuthorizationSnapshot build() => _fixedSnapshot;
}

class _FakeEventsRepo implements EventsRepository {
  _FakeEventsRepo({this.event, this.completer});

  final TransportEvent? event;
  final Completer<TransportEvent?>? completer;

  @override
  Future<TransportEvent?> getEvent(String id, {bool includeDeleted = false}) {
    if (completer != null) return completer!.future;
    return Future.value(event?.id == id ? event : null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePassengersRepo implements PassengersRepository {
  _FakePassengersRepo({
    this.passengers = const [],
    this.error,
    this.controller,
  });

  final List<Passenger> passengers;
  final Object? error;
  final StreamController<List<Passenger>>? controller;
  int watchCalls = 0;

  @override
  Stream<List<Passenger>> watchPassengers(String eventId) {
    watchCalls++;
    if (controller != null) return controller!.stream;
    if (error != null) return Stream.error(error!);
    return Stream.value(passengers);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePassagesRepo implements PassagesRepository {
  _FakePassagesRepo({this.passages = const []});

  final List<PassageGroup> passages;
  int watchCalls = 0;

  @override
  Stream<List<PassageGroup>> watchPassages(String eventId) {
    watchCalls++;
    return Stream.value(passages);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAllocationsRepo implements AllocationsRepository {
  _FakeAllocationsRepo({this.allocations = const []});

  final List<Allocation> allocations;
  int watchCalls = 0;

  @override
  Stream<List<Allocation>> watchForEvent(String eventId) {
    watchCalls++;
    return Stream.value(allocations);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

({
  TransportEvent event,
  List<Passenger> passengers,
  List<PassageGroup> passages,
  List<Allocation> allocations,
})
_remoteFixture() {
  final event = TransportEvent(
    id: 'ev-rem',
    theme: 'Assembleia Remota',
    kind: EventKind.circuitAssembly,
    lifecycle: EventLifecycle.open,
    startDate: DateTime(2026, 12, 12),
    endDate: DateTime(2026, 12, 13),
    dailyFareCents: 3000,
    minimumPayingAge: 5,
  );

  // Adulto (2 dias = R$ 60,00) + Menor (1 dia = R$ 30,00) + Colo 3 anos (isento = R$ 0,00)
  // Passagem compartilhada g-1: esperado = 9000, pago = 4500 -> Parcial.
  final pAdult = const Passenger(
    id: 'p-adult',
    eventId: 'ev-rem',
    passageId: 'g-1',
    name: 'Ana Remota',
    documentType: 'RG',
    documentNumber: '123456',
    category: PassengerCategory.adult,
    dayIds: ['d1', 'd2'],
  );
  final pMinor = Passenger(
    id: 'p-minor',
    eventId: 'ev-rem',
    passageId: 'g-1',
    name: 'Lucas Menor',
    documentType: 'RG',
    documentNumber: '654321',
    birthDate: DateTime(2015, 5, 10),
    category: PassengerCategory.minor,
    responsibleName: 'Ana Remota',
    dayIds: const ['d1'],
  );
  final pColo = Passenger(
    id: 'p-colo',
    eventId: 'ev-rem',
    passageId: 'g-1',
    name: 'Bebê Colo',
    documentType: 'Certidão',
    documentNumber: '999',
    birthDate: DateTime(2023, 6, 1), // 3 anos na data inicial -> isento
    category: PassengerCategory.colo,
    responsiblePassengerId: 'p-adult',
    dayIds: const ['d1', 'd2'],
  );
  // Passageiro em outro veículo (v-2), passagem quitada.
  final pOther = const Passenger(
    id: 'p-other',
    eventId: 'ev-rem',
    passageId: 'g-2',
    name: 'Bruno Outro Ônibus',
    documentType: 'RG',
    documentNumber: '777',
    category: PassengerCategory.adult,
    dayIds: ['d1'],
  );

  final g1 = PassageGroup(
    id: 'g-1',
    eventId: 'ev-rem',
    buyerName: 'Compradora Ana',
    passengerIds: const ['p-adult', 'p-minor', 'p-colo'],
    paidCents: 4500,
    paymentMethod: PaymentMethod.pix,
    createdAt: DateTime(2026, 11, 20),
    paymentRecords: [
      PaymentRecord(amountCents: 4500, method: PaymentMethod.pix),
    ],
  );
  final g2 = PassageGroup(
    id: 'g-2',
    eventId: 'ev-rem',
    buyerName: 'Comprador Bruno',
    passengerIds: const ['p-other'],
    paidCents: 3000,
    paymentMethod: PaymentMethod.cash,
    createdAt: DateTime(2026, 11, 21),
    paymentRecords: [
      PaymentRecord(amountCents: 3000, method: PaymentMethod.cash),
    ],
  );

  final allocations = <Allocation>[
    const Allocation(
      id: 'al-1',
      passengerId: 'p-adult',
      vehicleId: 'v-1',
      dayId: 'd1',
      position: 1,
      status: AllocationStatus.desisted, // desistência não reduz valor esperado
    ),
    const Allocation(
      id: 'al-2',
      passengerId: 'p-minor',
      vehicleId: 'v-1',
      dayId: 'd1',
      position: 2,
    ),
    const Allocation(
      id: 'al-3',
      passengerId: 'p-other',
      vehicleId: 'v-2',
      dayId: 'd1',
      position: 1,
    ),
  ];

  return (
    event: event,
    passengers: [pAdult, pMinor, pColo, pOther],
    passages: [g1, g2],
    allocations: allocations,
  );
}

Future<void> _pumpRemoteTab(
  WidgetTester tester, {
  required String eventId,
  required AuthorizationSnapshot snapshot,
  required EventsRepository eventsRepo,
  required PassengersRepository passengersRepo,
  required PassagesRepository passagesRepo,
  required AllocationsRepository allocationsRepo,
  LocalAppStore? localStore,
  bool settle = true,
}) async {
  await tester.binding.setSurfaceSize(const Size(1280, 1200));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final store = localStore ?? LocalAppStore(applyOperationalSeed: false);
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        authModeProvider.overrideWith((ref) => AuthMode.supabase),
        backendModeProvider.overrideWith((ref) => BackendMode.supabase),
        localStoreProvider.overrideWith((ref) => store),
        authorizationHydrationProvider.overrideWith(
          () => _FixedHydrationNotifier(snapshot),
        ),
        eventsRepositoryProvider.overrideWithValue(eventsRepo),
        passengersRepositoryProvider.overrideWithValue(passengersRepo),
        passagesRepositoryProvider.overrideWithValue(passagesRepo),
        allocationsRepositoryProvider.overrideWithValue(allocationsRepo),
      ],
      child: MaterialApp(
        home: Scaffold(body: PassengersTab(eventId: eventId)),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('PassageFinancialCalculator — preservação das regras financeiras', () {
    test(
      'preserva int em centavos, isenção de COLO por idade, MENOR pagante, desistência e pagamento compartilhado',
      () {
        final fx = _remoteFixture();
        final byId = {for (final p in fx.passengers) p.id: p};

        // Adulto 2 dias * 3000 = 6000
        expect(
          PassageFinancialCalculator.expectedCentsForPassenger(
            byId['p-adult']!,
            fx.event,
          ),
          6000,
        );
        // Menor 1 dia * 3000 = 3000 (pagante e ocupa assento)
        expect(byId['p-minor']!.occupiesSeatForEvent(fx.event), isTrue);
        expect(
          PassageFinancialCalculator.expectedCentsForPassenger(
            byId['p-minor']!,
            fx.event,
          ),
          3000,
        );
        // Colo 3 anos na data inicial (< 5): não ocupa assento e isento (0)
        expect(byId['p-colo']!.occupiesSeatForEvent(fx.event), isFalse);
        expect(
          PassageFinancialCalculator.expectedCentsForPassenger(
            byId['p-colo']!,
            fx.event,
          ),
          0,
        );
        // Colo com 5+ anos na data inicial paga normalmente
        final coloPagante = byId['p-colo']!.copyWith(
          birthDate: DateTime(2020, 1, 1),
        );
        expect(coloPagante.occupiesSeatForEvent(fx.event), isTrue);
        expect(
          PassageFinancialCalculator.expectedCentsForPassenger(
            coloPagante,
            fx.event,
          ),
          6000,
        );

        // Passagem compartilhada g-1: 6000 + 3000 + 0 = 9000 (sem duplicar, sem reduzir por desistência)
        expect(
          PassageFinancialCalculator.expectedCentsForPassage(
            passage: fx.passages[0],
            event: fx.event,
            passengerById: (id) => byId[id],
          ),
          9000,
        );
        expect(
          PassageFinancialCalculator.financialStatus(
            passage: fx.passages[0],
            event: fx.event,
            passengerById: (id) => byId[id],
          ),
          FinancialStatus.partial,
        );
        // Passagem quitada g-2: 3000 pago de 3000 esperado
        expect(
          PassageFinancialCalculator.financialStatus(
            passage: fx.passages[1],
            event: fx.event,
            passengerById: (id) => byId[id],
          ),
          FinancialStatus.paid,
        );
      },
    );
  });

  group('PassengersTab — modo local preservado', () {
    testWidgets(
      'Coordenador local mantém listagem, filtros e dados financeiros',
      (tester) async {
        final store = LocalAppStore();
        store.signIn(name: 'Carlos', role: UserRole.coordinator);

        await tester.binding.setSurfaceSize(const Size(1280, 1200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [localStoreProvider.overrideWith((ref) => store)],
            child: const MaterialApp(
              home: Scaffold(body: PassengersTab(eventId: SeedData.eventId)),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final total = store.passengersForEvent(SeedData.eventId).length;
        expect(find.text('Todos ($total)'), findsOneWidget);
        expect(find.textContaining('Pend. pagamento ('), findsOneWidget);
        expect(find.textContaining('Passagem:'), findsWidgets);
      },
    );

    testWidgets(
      'Capitão local vê apenas passageiros do seu veículo sem dados ou filtro financeiro',
      (tester) async {
        final store = LocalAppStore();
        final vehicles = store.vehiclesForEvent(SeedData.eventId);
        final v1 = vehicles.first.id;
        store.signIn(
          name: 'Capitão Local',
          role: UserRole.captain,
          assignedVehicleId: v1,
        );

        await tester.binding.setSurfaceSize(const Size(1280, 1200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [localStoreProvider.overrideWith((ref) => store)],
            child: const MaterialApp(
              home: Scaffold(body: PassengersTab(eventId: SeedData.eventId)),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Pend. pagamento'), findsNothing);
        expect(find.textContaining('Passagem:'), findsNothing);
        expect(find.textContaining('R\$'), findsNothing);
      },
    );
  });

  group('PassengersTab — modo Supabase (leitura remota com fakes)', () {
    testWidgets(
      'Administrador e Coordenador remotos leem passageiros e dados financeiros sem store.user',
      (tester) async {
        final fx = _remoteFixture();
        final eventsRepo = _FakeEventsRepo(event: fx.event);
        final passengersRepo = _FakePassengersRepo(passengers: fx.passengers);
        final passagesRepo = _FakePassagesRepo(passages: fx.passages);
        final allocationsRepo = _FakeAllocationsRepo(
          allocations: fx.allocations,
        );

        // Coordenador remoto (store.user == null)
        await _pumpRemoteTab(
          tester,
          eventId: fx.event.id,
          eventsRepo: eventsRepo,
          passengersRepo: passengersRepo,
          passagesRepo: passagesRepo,
          allocationsRepo: allocationsRepo,
          snapshot: const AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'coord-1',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {'ev-rem': 'cong-1'},
              assignments: [
                AccessAssignment(
                  id: 'a-coord',
                  congregationId: 'cong-1',
                  userId: 'coord-1',
                  role: EventAccessRole.coordinator,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: ['ev-rem'],
                ),
              ],
            ),
          ),
        );

        expect(find.text('Todos (4)'), findsOneWidget);
        expect(find.text('Pend. pagamento (3)'), findsOneWidget);
        expect(find.text('Ana Remota'), findsOneWidget);
        expect(find.text('Lucas Menor'), findsOneWidget);
        expect(find.text('Bebê Colo'), findsOneWidget);
        expect(find.text('Bruno Outro Ônibus'), findsOneWidget);
        expect(
          find.textContaining('Passagem: Compradora Ana'),
          findsNWidgets(3),
        );
        expect(find.textContaining('Sem cobrança'), findsOneWidget);
        expect(
          find.textContaining(FinancialStatus.partial.label),
          findsNWidgets(3),
        );
        expect(find.textContaining(FinancialStatus.paid.label), findsOneWidget);
        expect(passagesRepo.watchCalls, 1);
        expect(allocationsRepo.watchCalls, 0);

        // Administrador remoto também possui leitura financeira completa
        final passagesRepoAdmin = _FakePassagesRepo(passages: fx.passages);
        await _pumpRemoteTab(
          tester,
          eventId: fx.event.id,
          eventsRepo: eventsRepo,
          passengersRepo: passengersRepo,
          passagesRepo: passagesRepoAdmin,
          allocationsRepo: allocationsRepo,
          snapshot: const AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'admin-1',
              congregationId: 'cong-1',
              isEnvironmentAdmin: true,
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {'ev-rem': 'cong-1'},
            ),
          ),
        );

        expect(find.text('Todos (4)'), findsOneWidget);
        expect(find.text('Pend. pagamento (3)'), findsOneWidget);
        expect(passagesRepoAdmin.watchCalls, 1);
      },
    );

    testWidgets(
      'Ajudante do Coordenador preserva leitura financeira completa mesmo sem permissões de escrita',
      (tester) async {
        final fx = _remoteFixture();
        final passagesRepo = _FakePassagesRepo(passages: fx.passages);
        final allocationsRepo = _FakeAllocationsRepo(
          allocations: fx.allocations,
        );

        await _pumpRemoteTab(
          tester,
          eventId: fx.event.id,
          eventsRepo: _FakeEventsRepo(event: fx.event),
          passengersRepo: _FakePassengersRepo(passengers: fx.passengers),
          passagesRepo: passagesRepo,
          allocationsRepo: allocationsRepo,
          snapshot: const AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'helper-1',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {'ev-rem': 'cong-1'},
              assignments: [
                AccessAssignment(
                  id: 'a-helper',
                  congregationId: 'cong-1',
                  userId: 'helper-1',
                  role: EventAccessRole.coordinatorHelper,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: ['ev-rem'],
                  permissions: {
                    SctPermission.registerPassages: false,
                    SctPermission.editPassages: false,
                    SctPermission.allocatePassengers: false,
                  },
                ),
              ],
            ),
          ),
        );

        expect(find.text('Todos (4)'), findsOneWidget);
        expect(find.text('Pend. pagamento (3)'), findsOneWidget);
        expect(
          find.textContaining('Passagem: Compradora Ana'),
          findsNWidgets(3),
        );
        expect(
          find.textContaining(FinancialStatus.partial.label),
          findsNWidgets(3),
        );
        expect(passagesRepo.watchCalls, 1);
        expect(allocationsRepo.watchCalls, 0);
      },
    );

    testWidgets(
      'Capitão remoto fica restrito aos veículos autorizados, sem consultar passagens nem exibir dados financeiros',
      (tester) async {
        final fx = _remoteFixture();
        final passagesRepo = _FakePassagesRepo(passages: fx.passages);
        final allocationsRepo = _FakeAllocationsRepo(
          allocations: fx.allocations,
        );

        // Mesmo com store.user local sendo Coordenador, não deve influenciar!
        final store = LocalAppStore();
        store.signIn(name: 'Coord Local', role: UserRole.coordinator);

        await _pumpRemoteTab(
          tester,
          eventId: fx.event.id,
          localStore: store,
          eventsRepo: _FakeEventsRepo(event: fx.event),
          passengersRepo: _FakePassengersRepo(passengers: fx.passengers),
          passagesRepo: passagesRepo,
          allocationsRepo: allocationsRepo,
          snapshot: const AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'cap-1',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {'ev-rem': 'cong-1'},
              vehicleEventIds: {'v-1': 'ev-rem', 'v-2': 'ev-rem'},
              assignments: [
                AccessAssignment(
                  id: 'a-cap',
                  congregationId: 'cong-1',
                  userId: 'cap-1',
                  role: EventAccessRole.busCaptain,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: ['ev-rem'],
                  authorizedVehicleIds: ['v-1'],
                ),
              ],
            ),
          ),
        );

        // Apenas passageiros alocados em v-1 (Ana e Lucas).
        expect(find.text('Todos (2)'), findsOneWidget);
        expect(find.text('Ana Remota'), findsOneWidget);
        expect(find.text('Lucas Menor'), findsOneWidget);
        expect(find.text('Bruno Outro Ônibus'), findsNothing);

        // Zero consultas financeiras e nenhum indicador/filtro financeiro.
        expect(passagesRepo.watchCalls, 0);
        expect(allocationsRepo.watchCalls, 1);
        expect(find.textContaining('Pend. pagamento'), findsNothing);
        expect(find.textContaining('Passagem:'), findsNothing);
        expect(
          find.textContaining(FinancialStatus.partial.label),
          findsNothing,
        );
        expect(find.textContaining(FinancialStatus.unpaid.label), findsNothing);
        expect(
          find.textContaining(FinancialStatus.notApplicable.label),
          findsNothing,
        );
        expect(find.textContaining(FinancialStatus.paid.label), findsNothing);
        expect(find.textContaining('R\$'), findsNothing);
        expect(find.textContaining('Sem cobrança'), findsNothing);
      },
    );

    testWidgets(
      'Ajudante do Capitão remoto não dispara consulta financeira e respeita escopo de veículo',
      (tester) async {
        final fx = _remoteFixture();
        final passagesRepo = _FakePassagesRepo(passages: fx.passages);
        final allocationsRepo = _FakeAllocationsRepo(
          allocations: fx.allocations,
        );

        await _pumpRemoteTab(
          tester,
          eventId: fx.event.id,
          eventsRepo: _FakeEventsRepo(event: fx.event),
          passengersRepo: _FakePassengersRepo(passengers: fx.passengers),
          passagesRepo: passagesRepo,
          allocationsRepo: allocationsRepo,
          snapshot: const AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'cap-helper-1',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {'ev-rem': 'cong-1'},
              vehicleEventIds: {'v-1': 'ev-rem', 'v-2': 'ev-rem'},
              assignments: [
                AccessAssignment(
                  id: 'a-cap-helper',
                  congregationId: 'cong-1',
                  userId: 'cap-helper-1',
                  role: EventAccessRole.captainHelper,
                  scopeKind: AssignmentScopeKind.specificEvent,
                  eventIds: ['ev-rem'],
                  authorizedVehicleIds: ['v-2'],
                  checkInAuthorized: true,
                ),
              ],
            ),
          ),
        );

        expect(find.text('Todos (1)'), findsOneWidget);
        expect(find.text('Bruno Outro Ônibus'), findsOneWidget);
        expect(find.text('Ana Remota'), findsNothing);
        expect(passagesRepo.watchCalls, 0);
        expect(allocationsRepo.watchCalls, 1);
        expect(find.textContaining('Pend. pagamento'), findsNothing);
        expect(find.textContaining(FinancialStatus.paid.label), findsNothing);
        expect(find.textContaining('R\$'), findsNothing);
      },
    );

    testWidgets(
      'Carregamento e erro dos providers remotos e evento inexistente são tratados sem fallback local',
      (tester) async {
        final fx = _remoteFixture();
        final store =
            LocalAppStore(); // contém dados locais que NÃO podem vazar

        const adminReady = AuthorizationSnapshot(
          loadState: AuthorizationLoadState.ready,
          context: AuthorizationContext(
            userId: 'admin-1',
            congregationId: 'cong-1',
            isEnvironmentAdmin: true,
            isCongregationMember: true,
            membershipActive: true,
            eventCongregationIds: {'ev-rem': 'cong-1'},
          ),
        );

        // 1) Carregamento pendente
        final pendingEvent = Completer<TransportEvent?>();
        final pendingPax = StreamController<List<Passenger>>();
        addTearDown(pendingPax.close);

        await _pumpRemoteTab(
          tester,
          eventId: 'ev-rem',
          localStore: store,
          eventsRepo: _FakeEventsRepo(completer: pendingEvent),
          passengersRepo: _FakePassengersRepo(controller: pendingPax),
          passagesRepo: _FakePassagesRepo(passages: fx.passages),
          allocationsRepo: _FakeAllocationsRepo(),
          snapshot: adminReady,
          settle: false,
        );
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.text('Carregando passageiros...'), findsOneWidget);

        // 2) Erro no repositório de passageiros
        await _pumpRemoteTab(
          tester,
          eventId: 'ev-rem',
          localStore: store,
          eventsRepo: _FakeEventsRepo(event: fx.event),
          passengersRepo: _FakePassengersRepo(
            error: StateError('Falha remota de passageiros'),
          ),
          passagesRepo: _FakePassagesRepo(passages: fx.passages),
          allocationsRepo: _FakeAllocationsRepo(),
          snapshot: adminReady,
        );
        expect(
          find.text('Não foi possível carregar os passageiros'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Falha remota de passageiros'),
          findsOneWidget,
        );

        // 3) Evento inexistente no repositório remoto
        await _pumpRemoteTab(
          tester,
          eventId: 'ev-rem',
          localStore: store,
          eventsRepo: _FakeEventsRepo(event: null),
          passengersRepo: _FakePassengersRepo(passengers: const []),
          passagesRepo: _FakePassagesRepo(passages: const []),
          allocationsRepo: _FakeAllocationsRepo(),
          snapshot: adminReady,
        );
        expect(find.text('Evento não encontrado'), findsOneWidget);

        // 4) Usuário sem acesso ao evento não dispara leituras operacionais
        final paxRepoNoAccess = _FakePassengersRepo(passengers: fx.passengers);
        final passRepoNoAccess = _FakePassagesRepo(passages: fx.passages);
        await _pumpRemoteTab(
          tester,
          eventId: 'ev-rem',
          localStore: store,
          eventsRepo: _FakeEventsRepo(event: fx.event),
          passengersRepo: paxRepoNoAccess,
          passagesRepo: passRepoNoAccess,
          allocationsRepo: _FakeAllocationsRepo(),
          snapshot: const AuthorizationSnapshot(
            loadState: AuthorizationLoadState.ready,
            context: AuthorizationContext(
              userId: 'sem-acesso',
              congregationId: 'cong-1',
              isCongregationMember: true,
              membershipActive: true,
              eventCongregationIds: {'ev-rem': 'cong-1'},
              assignments: [],
            ),
          ),
        );
        expect(find.text('Acesso não autorizado'), findsOneWidget);
        expect(paxRepoNoAccess.watchCalls, 0);
        expect(passRepoNoAccess.watchCalls, 0);
      },
    );
  });
}
