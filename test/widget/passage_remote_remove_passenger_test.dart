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
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/permission_resolver.dart';
import 'package:transport_logistics/domain/authorization/sct_permission.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/events_repository.dart';
import 'package:transport_logistics/domain/repositories/passages_repository.dart';
import 'package:transport_logistics/domain/repositories/passengers_repository.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:transport_logistics/features/event/passage_form_page.dart';
import 'package:transport_logistics/features/event/tabs/passages_tab.dart';

const _congId = 'cong-b282b';
const _eventId = 'evt-b282b';
const _passageId = 'psg-b282b';
const _userId = 'usr-b282b';

class _FakeEventsRepository implements EventsRepository {
  final TransportEvent event;
  final List<EventDay> days;

  _FakeEventsRepository({required this.event, required this.days});

  @override
  Future<TransportEvent?> getEvent(String id, {bool includeDeleted = false}) =>
      Future.value(id == event.id ? event : null);

  @override
  Future<List<EventDay>> daysForEvent(String eventId) =>
      Future.value(eventId == event.id ? days : const []);

  @override
  Future<List<TransportEvent>> listEvents({bool includeDeleted = false}) =>
      Future.value([event]);

  @override
  Stream<List<TransportEvent>> watchEvents({bool includeDeleted = false}) =>
      Stream.value([event]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePassengersRepository implements PassengersRepository {
  List<Passenger> passengers;
  int listCalls = 0;

  _FakePassengersRepository({required List<Passenger> passengers})
    : passengers = List<Passenger>.from(passengers);

  @override
  Future<List<Passenger>> listPassengers(String eventId) async {
    listCalls++;
    return List<Passenger>.unmodifiable(
      passengers.where((p) => p.eventId == eventId),
    );
  }

  @override
  Future<Passenger?> getPassenger(String id) async {
    for (final p in passengers) {
      if (p.id == id) return p;
    }
    return null;
  }

  @override
  Stream<List<Passenger>> watchPassengers(String eventId) async* {
    yield await listPassengers(eventId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RemoveCall {
  final String passageId;
  final String passengerId;

  const _RemoveCall({required this.passageId, required this.passengerId});
}

class _FakePassagesRepository implements PassagesRepository {
  PassageGroup passage;
  final _FakePassengersRepository passengersRepo;
  final Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  Function(String passageId, String passengerId)?
  onRemove;

  final List<_RemoveCall> removeCalls = [];
  int deletePassageCalls = 0;
  int listCalls = 0;

  _FakePassagesRepository({
    required this.passage,
    required this.passengersRepo,
    this.onRemove,
  });

  @override
  Future<PassageGroup?> getPassage(String id) async =>
      id == passage.id ? passage : null;

  @override
  Future<List<PassageGroup>> listPassages(String eventId) async {
    listCalls++;
    return eventId == passage.eventId ? [passage] : const [];
  }

  @override
  Stream<List<PassageGroup>> watchPassages(String eventId) async* {
    yield await listPassages(eventId);
  }

  @override
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  removePassengerFromPassage({
    required String passageId,
    required String passengerId,
  }) async {
    removeCalls.add(
      _RemoveCall(passageId: passageId, passengerId: passengerId),
    );
    if (onRemove != null) {
      return onRemove!(passageId, passengerId);
    }
    passage = PassageGroup(
      id: passage.id,
      eventId: passage.eventId,
      buyerName: passage.buyerName,
      passengerIds: passage.passengerIds
          .where((id) => id != passengerId)
          .toList(),
      paidCents: passage.paidCents,
      paymentMethod: passage.paymentMethod,
      receiptNotes: passage.receiptNotes,
      receiptPaths: passage.receiptPaths,
      paymentRecords: passage.paymentRecords,
      createdAt: passage.createdAt,
      registrationDate: passage.registrationDate,
    );
    passengersRepo.passengers = passengersRepo.passengers
        .where((p) => p.id != passengerId)
        .toList();
    return (
      result: const StoreResult.ok('Passageiro removido com sucesso.'),
      orphanReceiptCandidates: const <String>[],
    );
  }

  @override
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  deletePassage({required String passageId}) async {
    deletePassageCalls++;
    return (
      result: const StoreResult.error(
        'A exclusão segura de passagens ainda não está disponível '
        'no modo remoto.',
      ),
      orphanReceiptCandidates: const <String>[],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

TransportEvent _event() => TransportEvent(
  id: _eventId,
  theme: 'Assembleia Remota B282B',
  kind: EventKind.circuitAssembly,
  lifecycle: EventLifecycle.open,
  startDate: DateTime(2026, 10, 10),
  endDate: DateTime(2026, 10, 11),
  dailyFareCents: 5000,
  minimumPayingAge: 6,
);

List<EventDay> _days() => [
  EventDay(
    id: 'day-1',
    eventId: _eventId,
    date: DateTime(2026, 10, 10),
    label: 'Sábado',
  ),
  EventDay(
    id: 'day-2',
    eventId: _eventId,
    date: DateTime(2026, 10, 11),
    label: 'Domingo',
  ),
];

List<Passenger> _initialPassengers() => [
  Passenger(
    id: 'pax-keep',
    eventId: _eventId,
    passageId: _passageId,
    name: 'Carlos Titular',
    documentType: 'CPF',
    documentNumber: '111.222.333-44',
    birthDate: DateTime(1986, 4, 12),
    category: PassengerCategory.adult,
    dayIds: const ['day-1', 'day-2'],
  ),
  Passenger(
    id: 'pax-remove',
    eventId: _eventId,
    passageId: _passageId,
    name: 'Mariana Removivel',
    documentType: 'RG',
    documentNumber: '98.765.432-1',
    birthDate: DateTime(1992, 8, 20),
    category: PassengerCategory.adult,
    dayIds: const ['day-1'],
  ),
];

PassageGroup _initialPassage() => PassageGroup(
  id: _passageId,
  eventId: _eventId,
  buyerName: 'Carlos Titular',
  passengerIds: const ['pax-keep', 'pax-remove'],
  paidCents: 0,
  paymentMethod: PaymentMethod.pix,
  createdAt: DateTime(2026, 10, 1),
);

EventEffectiveAccess _remoteAccess({
  AuthorizationLoadState loadState = AuthorizationLoadState.ready,
  bool isEnvironmentAdmin = false,
  List<AccessAssignment> assignments = const [],
  String? errorMessage,
}) {
  const resolver = PermissionResolver();
  final ctx = loadState == AuthorizationLoadState.ready
      ? AuthorizationContext(
          userId: _userId,
          congregationId: _congId,
          isEnvironmentAdmin: isEnvironmentAdmin,
          isCongregationMember: true,
          membershipActive: true,
          assignments: assignments,
          eventCongregationIds: const {_eventId: _congId},
        )
      : const AuthorizationContext();
  return EventEffectiveAccess(
    eventId: _eventId,
    loadState: loadState,
    isRemote: true,
    context: ctx,
    resolver: resolver,
    errorMessage: errorMessage,
  );
}

AccessAssignment _assignment(
  EventAccessRole role, {
  Map<SctPermission, bool> permissions = const {},
}) => AccessAssignment(
  id: 'assign-${role.name}',
  congregationId: _congId,
  userId: _userId,
  role: role,
  scopeKind: AssignmentScopeKind.specificEvent,
  eventIds: const [_eventId],
  permissions: permissions,
);

Future<ProviderContainer> _pumpRemoteForm(
  WidgetTester tester, {
  required _FakePassagesRepository passagesRepo,
  required _FakePassengersRepository passengersRepo,
  required EventEffectiveAccess access,
  bool wrapInNavStack = false,
}) async {
  await tester.binding.setSurfaceSize(const Size(1280, 2600));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final eventsRepo = _FakeEventsRepository(event: _event(), days: _days());
  final container = ProviderContainer(
    overrides: [
      backendModeProvider.overrideWithValue(BackendMode.supabase),
      authModeProvider.overrideWithValue(AuthMode.supabase),
      eventsRepositoryProvider.overrideWithValue(eventsRepo),
      passagesRepositoryProvider.overrideWithValue(passagesRepo),
      passengersRepositoryProvider.overrideWithValue(passengersRepo),
      eventEffectiveAccessProvider(_eventId).overrideWithValue(access),
    ],
  );
  addTearDown(container.dispose);

  const page = PassageFormPage(eventId: _eventId, passageId: _passageId);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: wrapInNavStack
            ? Builder(
                builder: (ctx) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () {
                        Navigator.of(
                          ctx,
                        ).push(MaterialPageRoute<void>(builder: (_) => page));
                      },
                      child: const Text('Abrir formulário'),
                    ),
                  ),
                ),
              )
            : page,
      ),
    ),
  );

  if (wrapInNavStack) {
    await tester.tap(find.text('Abrir formulário'));
    await tester.pumpAndSettle();
  } else {
    await tester.pumpAndSettle();
  }

  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('PassageFormPage — Remoção remota segura de passageiro (B.2.8.2B)', () {
    testWidgets(
      'usuário autorizado (Coordenador) visualiza ação, confirma e remove com invalidação e recarga de providers',
      (tester) async {
        final passengersRepo = _FakePassengersRepository(
          passengers: _initialPassengers(),
        );
        final passagesRepo = _FakePassagesRepository(
          passage: _initialPassage(),
          passengersRepo: passengersRepo,
        );

        final container = await _pumpRemoteForm(
          tester,
          passagesRepo: passagesRepo,
          passengersRepo: passengersRepo,
          access: _remoteAccess(
            assignments: [_assignment(EventAccessRole.coordinator)],
          ),
        );

        // Escuta providers remotos para comprovar invalidação e recarga após sucesso.
        var passagesBuilds = 0;
        var passengersBuilds = 0;
        final subPsg = container.listen(
          eventPassagesProvider(_eventId),
          (_, _) => passagesBuilds++,
          fireImmediately: true,
        );
        final subPax = container.listen(
          eventPassengersProvider(_eventId),
          (_, _) => passengersBuilds++,
          fireImmediately: true,
        );
        addTearDown(subPsg.close);
        addTearDown(subPax.close);
        await tester.pumpAndSettle();
        final passagesBuildsBefore = passagesBuilds;
        final passengersBuildsBefore = passengersBuilds;

        final removeButtons = find.byTooltip('Remover passageiro');
        expect(removeButtons, findsNWidgets(2));

        // Toca para remover o segundo passageiro (Mariana Removivel).
        await tester.ensureVisible(removeButtons.last);
        await tester.tap(removeButtons.last);
        await tester.pumpAndSettle();

        // Confirmação precede a chamada ao repositório e identifica o passageiro sem valores financeiros.
        expect(find.text('Confirmar remoção do passageiro'), findsOneWidget);
        expect(find.textContaining('Mariana Removivel'), findsWidgets);
        expect(find.textContaining('RG 98.765.432-1'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining('R\$'),
          ),
          findsNothing,
        );
        expect(passagesRepo.removeCalls, isEmpty);

        // Cancelar primeiro não deve chamar o repositório.
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Cancelar'),
          ),
        );
        await tester.pumpAndSettle();
        expect(passagesRepo.removeCalls, isEmpty);

        // Abre novamente e confirma.
        await tester.ensureVisible(removeButtons.last);
        await tester.tap(removeButtons.last);
        await tester.pumpAndSettle();

        await tester.tap(find.text('Confirmar remoção'));
        await tester.pumpAndSettle();

        expect(passagesRepo.removeCalls, hasLength(1));
        expect(passagesRepo.removeCalls.single.passageId, _passageId);
        expect(passagesRepo.removeCalls.single.passengerId, 'pax-remove');

        // Providers foram invalidados e a UI recarregada com apenas o passageiro remanescente.
        expect(passagesBuilds, greaterThan(passagesBuildsBefore));
        expect(passengersBuilds, greaterThan(passengersBuildsBefore));
        expect(find.text('Mariana Removivel'), findsNothing);
        expect(find.text('Carlos Titular'), findsWidgets);
        // Com 1 único passageiro restante, o botão de remoção deixa de aparecer.
        expect(find.byTooltip('Remover passageiro'), findsNothing);
        expect(find.text('Passageiro removido com sucesso.'), findsOneWidget);
      },
    );

    testWidgets(
      'ajudante com editPassages mas sem deletePassages não visualiza ação de remover passageiro',
      (tester) async {
        final passengersRepo = _FakePassengersRepository(
          passengers: _initialPassengers(),
        );
        final passagesRepo = _FakePassagesRepository(
          passage: _initialPassage(),
          passengersRepo: passengersRepo,
        );

        await _pumpRemoteForm(
          tester,
          passagesRepo: passagesRepo,
          passengersRepo: passengersRepo,
          access: _remoteAccess(
            assignments: [
              _assignment(
                EventAccessRole.coordinatorHelper,
                permissions: const {
                  SctPermission.editPassages: true,
                  SctPermission.deletePassages: false,
                },
              ),
            ],
          ),
        );

        expect(find.text('Carlos Titular'), findsWidgets);
        expect(find.text('Mariana Removivel'), findsOneWidget);
        expect(find.byTooltip('Remover passageiro'), findsNothing);
      },
    );

    testWidgets(
      'ajudante com deletePassages visualiza a ação mesmo sem editPassages, com campos de edição bloqueados',
      (tester) async {
        final passengersRepo = _FakePassengersRepository(
          passengers: _initialPassengers(),
        );
        final passagesRepo = _FakePassagesRepository(
          passage: _initialPassage(),
          passengersRepo: passengersRepo,
        );

        await _pumpRemoteForm(
          tester,
          passagesRepo: passagesRepo,
          passengersRepo: passengersRepo,
          access: _remoteAccess(
            assignments: [
              _assignment(
                EventAccessRole.coordinatorHelper,
                permissions: const {
                  SctPermission.editPassages: false,
                  SctPermission.deletePassages: true,
                },
              ),
            ],
          ),
        );

        expect(find.byTooltip('Remover passageiro'), findsNWidgets(2));
        final saveBtn = find.widgetWithText(FilledButton, 'Salvar alterações');
        await tester.scrollUntilVisible(
          saveBtn,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        expect(tester.widget<FilledButton>(saveBtn).onPressed, isNull);
      },
    );

    testWidgets(
      'autorização em loading ou error bloqueia a tela e não exibe ação de remoção',
      (tester) async {
        final passengersRepo = _FakePassengersRepository(
          passengers: _initialPassengers(),
        );
        final passagesRepo = _FakePassagesRepository(
          passage: _initialPassage(),
          passengersRepo: passengersRepo,
        );

        // Loading (não usar pumpAndSettle por causa do spinner).
        final eventsRepo = _FakeEventsRepository(
          event: _event(),
          days: _days(),
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              backendModeProvider.overrideWithValue(BackendMode.supabase),
              authModeProvider.overrideWithValue(AuthMode.supabase),
              eventsRepositoryProvider.overrideWithValue(eventsRepo),
              passagesRepositoryProvider.overrideWithValue(passagesRepo),
              passengersRepositoryProvider.overrideWithValue(passengersRepo),
              eventEffectiveAccessProvider(_eventId).overrideWithValue(
                _remoteAccess(loadState: AuthorizationLoadState.loading),
              ),
            ],
            child: const MaterialApp(
              home: PassageFormPage(eventId: _eventId, passageId: _passageId),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.byTooltip('Remover passageiro'), findsNothing);

        // Error.
        await _pumpRemoteForm(
          tester,
          passagesRepo: passagesRepo,
          passengersRepo: passengersRepo,
          access: _remoteAccess(
            loadState: AuthorizationLoadState.error,
            errorMessage: 'Falha ao carregar permissões.',
          ),
        );
        expect(find.text('Permissões indisponíveis'), findsOneWidget);
        expect(find.byTooltip('Remover passageiro'), findsNothing);
      },
    );

    testWidgets(
      'bloqueia remoção remota quando existem alterações não salvas no formulário e preserva as edições',
      (tester) async {
        final passengersRepo = _FakePassengersRepository(
          passengers: _initialPassengers(),
        );
        final passagesRepo = _FakePassagesRepository(
          passage: _initialPassage(),
          passengersRepo: passengersRepo,
        );

        await _pumpRemoteForm(
          tester,
          passagesRepo: passagesRepo,
          passengersRepo: passengersRepo,
          access: _remoteAccess(
            assignments: [_assignment(EventAccessRole.coordinator)],
          ),
        );

        // Edita o comprador sem salvar.
        final buyerField = find
            .widgetWithText(TextField, 'Carlos Titular')
            .first;
        await tester.enterText(buyerField, 'Carlos Titular Editado');
        await tester.pump();

        final removeBtn = find.byTooltip('Remover passageiro').last;
        await tester.ensureVisible(removeBtn);
        await tester.tap(removeBtn);
        await tester.pumpAndSettle();

        expect(
          find.text('Salve ou cancele as alterações primeiro'),
          findsOneWidget,
        );
        expect(passagesRepo.removeCalls, isEmpty);

        await tester.tap(find.text('Entendi'));
        await tester.pumpAndSettle();

        // Edição não salva foi preservada intacta.
        expect(find.text('Carlos Titular Editado'), findsOneWidget);
      },
    );

    testWidgets(
      'impede duplo envio e navegação durante a submissão remota da remoção',
      (tester) async {
        final completer =
            Completer<
              ({StoreResult result, List<String> orphanReceiptCandidates})
            >();
        final passengersRepo = _FakePassengersRepository(
          passengers: _initialPassengers(),
        );
        final passagesRepo = _FakePassagesRepository(
          passage: _initialPassage(),
          passengersRepo: passengersRepo,
          onRemove: (passageId, passengerId) => completer.future,
        );

        await _pumpRemoteForm(
          tester,
          passagesRepo: passagesRepo,
          passengersRepo: passengersRepo,
          access: _remoteAccess(
            assignments: [_assignment(EventAccessRole.coordinator)],
          ),
          wrapInNavStack: true,
        );

        final removeBtn = find.byTooltip('Remover passageiro').last;
        await tester.ensureVisible(removeBtn);
        await tester.tap(removeBtn);
        await tester.pumpAndSettle();

        await tester.tap(find.text('Confirmar remoção'));
        await tester.pump();

        // Submissão em andamento: 1 chamada apenas, botões desabilitados.
        expect(passagesRepo.removeCalls, hasLength(1));
        for (final btn in tester.widgetList<IconButton>(
          find.ancestor(
            of: find.byTooltip('Remover passageiro'),
            matching: find.byType(IconButton),
          ),
        )) {
          expect(btn.onPressed, isNull);
        }

        // Tentar tocar novamente não dispara segunda chamada.
        await tester.tap(
          find.byTooltip('Remover passageiro').last,
          warnIfMissed: false,
        );
        await tester.pump();
        expect(passagesRepo.removeCalls, hasLength(1));

        // PopScope impede voltar enquanto a remoção está em andamento.
        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(find.byType(PassageFormPage), findsOneWidget);

        // Conclui resposta do servidor.
        passagesRepo.passage = PassageGroup(
          id: passagesRepo.passage.id,
          eventId: passagesRepo.passage.eventId,
          buyerName: passagesRepo.passage.buyerName,
          passengerIds: const ['pax-keep'],
          paidCents: passagesRepo.passage.paidCents,
          paymentMethod: passagesRepo.passage.paymentMethod,
          createdAt: passagesRepo.passage.createdAt,
        );
        passengersRepo.passengers = [passengersRepo.passengers.first];
        completer.complete((
          result: const StoreResult.ok('Passageiro removido com sucesso.'),
          orphanReceiptCandidates: const <String>[],
        ));
        await tester.pumpAndSettle();

        expect(passagesRepo.removeCalls, hasLength(1));
        expect(find.text('Mariana Removivel'), findsNothing);
      },
    );

    testWidgets(
      'erro do servidor exibe mensagem clara e mantém tela e dados do formulário preservados',
      (tester) async {
        final passengersRepo = _FakePassengersRepository(
          passengers: _initialPassengers(),
        );
        final passagesRepo = _FakePassagesRepository(
          passage: _initialPassage(),
          passengersRepo: passengersRepo,
          onRemove: (_, _) async => (
            result: const StoreResult.error(
              'Não é possível remover um passageiro com alocações ou check-ins registrados.',
            ),
            orphanReceiptCandidates: const <String>[],
          ),
        );

        await _pumpRemoteForm(
          tester,
          passagesRepo: passagesRepo,
          passengersRepo: passengersRepo,
          access: _remoteAccess(
            assignments: [_assignment(EventAccessRole.coordinator)],
          ),
        );

        final removeBtn = find.byTooltip('Remover passageiro').last;
        await tester.ensureVisible(removeBtn);
        await tester.tap(removeBtn);
        await tester.pumpAndSettle();

        await tester.tap(find.text('Confirmar remoção'));
        await tester.pumpAndSettle();

        expect(passagesRepo.removeCalls, hasLength(1));
        expect(
          find.text(
            'Não é possível remover um passageiro com alocações ou check-ins registrados.',
          ),
          findsOneWidget,
        );
        // Tela e ambos os passageiros continuam intactos no formulário.
        expect(find.byType(PassageFormPage), findsOneWidget);
        expect(find.text('Carlos Titular'), findsWidgets);
        expect(find.text('Mariana Removivel'), findsOneWidget);
        expect(find.byTooltip('Remover passageiro'), findsNWidgets(2));
      },
    );

    testWidgets(
      'modo local mantém comportamento anterior de remoção de passageiro',
      (tester) async {
        final store = LocalAppStore();
        store.signIn(name: 'Carlos Local', role: UserRole.coordinator);
        final before = store
            .passagesForEvent(SeedData.eventId)
            .map((p) => p.id)
            .toSet();
        final created = store.createPassage(
          eventId: SeedData.eventId,
          buyerName: 'Comprador Local B282B',
          paidCents: 0,
          method: PaymentMethod.pix,
          passengers: const [
            PassengerDraft(
              name: 'Local Um',
              documentType: 'CPF',
              documentNumber: '111',
              category: PassengerCategory.adult,
              dayIds: ['day-1'],
            ),
            PassengerDraft(
              name: 'Local Dois',
              documentType: 'CPF',
              documentNumber: '222',
              category: PassengerCategory.adult,
              dayIds: ['day-1'],
            ),
          ],
        );
        expect(created.ok, isTrue);
        final passageId = store
            .passagesForEvent(SeedData.eventId)
            .firstWhere((p) => !before.contains(p.id))
            .id;

        await tester.binding.setSurfaceSize(const Size(1280, 2600));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              backendModeProvider.overrideWithValue(BackendMode.local),
              localStoreProvider.overrideWith((ref) => store),
            ],
            child: MaterialApp(
              home: PassageFormPage(
                eventId: SeedData.eventId,
                passageId: passageId,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final removeBtn = find.byTooltip('Remover passageiro').last;
        await tester.ensureVisible(removeBtn);
        await tester.tap(removeBtn);
        await tester.pumpAndSettle();

        // Diálogo local detalhado preservado.
        expect(find.text('Confirmar remoção do passageiro'), findsOneWidget);
        expect(
          find.textContaining('Pagamentos exclusivos a remover:'),
          findsOneWidget,
        );

        await tester.tap(find.text('Confirmar remoção'));
        await tester.pumpAndSettle();

        expect(store.passageById(passageId)!.passengerIds, hasLength(1));
        expect(find.text('Local Dois'), findsNothing);
      },
    );

    testWidgets(
      'exclusão integral de passagem continua bloqueada e oculta no modo remoto (PassagesTab)',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final passengersRepo = _FakePassengersRepository(
          passengers: _initialPassengers(),
        );
        final passagesRepo = _FakePassagesRepository(
          passage: _initialPassage(),
          passengersRepo: passengersRepo,
        );
        final eventsRepo = _FakeEventsRepository(
          event: _event(),
          days: _days(),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              backendModeProvider.overrideWithValue(BackendMode.supabase),
              authModeProvider.overrideWithValue(AuthMode.supabase),
              eventsRepositoryProvider.overrideWithValue(eventsRepo),
              passagesRepositoryProvider.overrideWithValue(passagesRepo),
              passengersRepositoryProvider.overrideWithValue(passengersRepo),
              eventEffectiveAccessProvider(_eventId).overrideWithValue(
                _remoteAccess(
                  assignments: [_assignment(EventAccessRole.coordinator)],
                ),
              ),
            ],
            child: const MaterialApp(
              home: Scaffold(body: PassagesTab(eventId: _eventId)),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Carlos Titular'), findsWidgets);
        expect(find.byTooltip('Editar passagem'), findsOneWidget);
        expect(find.byTooltip('Excluir passagem'), findsOneWidget);
        expect(find.text('Registrar pagamento'), findsNothing);
        expect(passagesRepo.deletePassageCalls, 0);
      },
    );
  });
}
