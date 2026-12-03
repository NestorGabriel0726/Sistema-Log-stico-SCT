import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AddPassengerCall {
  final String passageId;
  final PassengerDraft newPassenger;

  const _AddPassengerCall(this.passageId, this.newPassenger);
}

class _FakePassagesRepository implements PassagesRepository {
  PassageGroup? passage;
  final Future<StoreResult> Function(_AddPassengerCall call)? onAddPassenger;

  int listPassagesCalls = 0;
  int getPassageCalls = 0;
  int updateCalls = 0;
  int addPassengerCalls = 0;
  final List<_AddPassengerCall> recordedAdds = [];

  _FakePassagesRepository({required this.passage, this.onAddPassenger});

  @override
  Future<List<PassageGroup>> listPassages(String eventId) async {
    listPassagesCalls++;
    return passage == null ? const [] : [passage!];
  }

  @override
  Stream<List<PassageGroup>> watchPassages(String eventId) async* {
    yield await listPassages(eventId);
  }

  @override
  Future<PassageGroup?> getPassage(String id) async {
    getPassageCalls++;
    return passage?.id == id ? passage : null;
  }

  @override
  Future<StoreResult> updatePassage({
    required String passageId,
    required String eventId,
    required String buyerName,
    required PaymentMethod method,
    required List<PassengerDraft> passengers,
    List<String>? receiptPaths,
  }) async {
    updateCalls++;
    if (passage != null) {
      passage = PassageGroup(
        id: passage!.id,
        eventId: passage!.eventId,
        buyerName: buyerName.trim(),
        passengerIds: passage!.passengerIds,
        paidCents: passage!.paidCents,
        paymentMethod: method,
        receiptNotes: passage!.receiptNotes,
        receiptPaths: passage!.receiptPaths,
        paymentRecords: passage!.paymentRecords,
        createdAt: passage!.createdAt,
        registrationDate: passage!.registrationDate,
      );
    }
    return const StoreResult.ok('Passagem atualizada.');
  }

  @override
  Future<StoreResult> addPassenger({
    required String passageId,
    required PassengerDraft newPassenger,
  }) async {
    addPassengerCalls++;
    final call = _AddPassengerCall(passageId, newPassenger);
    recordedAdds.add(call);
    if (onAddPassenger != null) return onAddPassenger!(call);
    return const StoreResult.ok('Colo incluído.');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePassengersRepository implements PassengersRepository {
  List<Passenger> passengers;
  int listPassengersCalls = 0;

  _FakePassengersRepository({required this.passengers});

  @override
  Future<List<Passenger>> listPassengers(String eventId) async {
    listPassengersCalls++;
    return passengers.where((p) => p.eventId == eventId).toList();
  }

  @override
  Stream<List<Passenger>> watchPassengers(String eventId) async* {
    yield await listPassengers(eventId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CustomPermissionResolver extends PermissionResolver {
  final Set<SctPermission> allowed;

  const _CustomPermissionResolver(this.allowed);

  @override
  bool can(
    AuthorizationContext context,
    SctPermission permission, {
    String? eventId,
    String? vehicleId,
  }) => allowed.contains(permission);
}

EventEffectiveAccess _remoteAccess({
  required String eventId,
  AuthorizationLoadState loadState = AuthorizationLoadState.ready,
  bool isAdmin = false,
  List<AccessAssignment> assignments = const [],
  String? errorMessage,
  PermissionResolver? resolver,
}) {
  final effectiveResolver = resolver ?? const PermissionResolver();
  if (loadState != AuthorizationLoadState.ready) {
    return EventEffectiveAccess(
      eventId: eventId,
      loadState: loadState,
      isRemote: true,
      context: const AuthorizationContext(),
      resolver: effectiveResolver,
      errorMessage: errorMessage,
    );
  }
  final ctx = AuthorizationContext(
    userId: 'user-remote-1',
    congregationId: 'cong-1',
    isEnvironmentAdmin: isAdmin,
    isCongregationMember: true,
    membershipActive: true,
    eventCongregationIds: {eventId: 'cong-1'},
    assignments: assignments,
  );
  return EventEffectiveAccess(
    eventId: eventId,
    loadState: AuthorizationLoadState.ready,
    isRemote: true,
    context: ctx,
    resolver: effectiveResolver,
  );
}

AccessAssignment _eventRoleAssignment(
  String eventId,
  EventAccessRole role, {
  Map<SctPermission, bool> permissions = const {},
}) {
  final isVehicleRole =
      role == EventAccessRole.busCaptain ||
      role == EventAccessRole.captainHelper;
  return AccessAssignment(
    id: 'asg-${role.name}',
    congregationId: 'cong-1',
    userId: 'user-remote-1',
    role: role,
    scopeKind: AssignmentScopeKind.specificEvent,
    eventIds: [eventId],
    permissions: permissions,
    authorizedVehicleIds: isVehicleRole ? const ['veh-1'] : const [],
  );
}

TransportEvent _event({
  String id = 'ev-remote-colo',
  int dailyFareCents = 4500,
  int minimumPayingAge = 5,
}) {
  return TransportEvent(
    id: id,
    theme: 'Congresso Remoto 2026',
    kind: EventKind.circuitAssembly,
    lifecycle: EventLifecycle.open,
    startDate: DateTime(2026, 8, 14),
    endDate: DateTime(2026, 8, 15),
    dailyFareCents: dailyFareCents,
    minimumPayingAge: minimumPayingAge,
  );
}

List<EventDay> _days(String eventId) => [
  EventDay(
    id: 'day-1',
    eventId: eventId,
    date: DateTime(2026, 8, 14),
    label: 'Dia 1 — Sexta',
  ),
  EventDay(
    id: 'day-2',
    eventId: eventId,
    date: DateTime(2026, 8, 15),
    label: 'Dia 2 — Sábado',
  ),
];

PassageGroup _passage(String eventId, List<String> passengerIds) =>
    PassageGroup(
      id: 'pas-remote-1',
      eventId: eventId,
      buyerName: 'Maria Silva',
      passengerIds: passengerIds,
      paidCents: 9000,
      paymentMethod: PaymentMethod.pix,
      createdAt: DateTime(2026, 8, 1),
      paymentRecords: [
        PaymentRecord(
          id: 'pay-1',
          amountCents: 9000,
          method: PaymentMethod.pix,
          payerNameSnapshot: 'Maria Silva',
        ),
      ],
    );

List<Passenger> _initialPassengers(String eventId) => [
  Passenger(
    id: 'p-adult-all',
    eventId: eventId,
    passageId: 'pas-remote-1',
    name: 'Maria Silva',
    documentType: 'CPF',
    documentNumber: '11122233344',
    category: PassengerCategory.adult,
    dayIds: const ['day-1', 'day-2'],
  ),
  Passenger(
    id: 'p-adult-day1',
    eventId: eventId,
    passageId: 'pas-remote-1',
    name: 'João Dia Um',
    documentType: 'CPF',
    documentNumber: '55566677788',
    category: PassengerCategory.adult,
    dayIds: const ['day-1'],
  ),
  Passenger(
    id: 'p-colo-existing',
    eventId: eventId,
    passageId: 'pas-remote-1',
    name: 'Bebê Existente',
    documentType: 'CERTIDAO',
    documentNumber: 'CERT-002',
    birthDate: DateTime(2024, 2, 10),
    category: PassengerCategory.colo,
    responsiblePassengerId: 'p-adult-all',
    responsibleName: 'Maria Silva',
    dayIds: const ['day-1', 'day-2'],
  ),
  // Passageiro de OUTRA passagem no mesmo evento: nunca pode ser opção de responsável
  Passenger(
    id: 'p-other-passage',
    eventId: eventId,
    passageId: 'pas-remote-OUTRA',
    name: 'Carlos Outra Passagem',
    documentType: 'CPF',
    documentNumber: '99988877766',
    category: PassengerCategory.adult,
    dayIds: const ['day-1', 'day-2'],
  ),
];

Future<void> _pumpPage(
  WidgetTester tester, {
  required String eventId,
  String? passageId = 'pas-remote-1',
  required _FakeEventsRepository eventsRepo,
  required _FakePassagesRepository passagesRepo,
  required _FakePassengersRepository passengersRepo,
  required EventEffectiveAccess effectiveAccess,
  bool watchProviders = false,
  bool settle = true,
}) async {
  tester.view.physicalSize = const Size(1280, 1800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final store = LocalAppStore(applyOperationalSeed: false);

  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        backendModeProvider.overrideWith((ref) => BackendMode.supabase),
        localStoreProvider.overrideWith((ref) => store),
        eventsRepositoryProvider.overrideWithValue(eventsRepo),
        passagesRepositoryProvider.overrideWithValue(passagesRepo),
        passengersRepositoryProvider.overrideWithValue(passengersRepo),
        eventEffectiveAccessProvider(
          eventId,
        ).overrideWithValue(effectiveAccess),
      ],
      child: MaterialApp(
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('pt', 'BR')],
        home: watchProviders
            ? Consumer(
                builder: (context, ref, _) {
                  ref.watch(eventPassagesProvider(eventId));
                  ref.watch(eventPassengersProvider(eventId));
                  return PassageFormPage(
                    eventId: eventId,
                    passageId: passageId,
                  );
                },
              )
            : PassageFormPage(eventId: eventId, passageId: passageId),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tapAddColoButton(WidgetTester tester) async {
  final btn = find.byKey(const ValueKey('passage-remote-add-colo-btn'));
  if (btn.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      btn,
      -200,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(btn);
  await tester.tap(btn);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('FASE B.2.7.2B — Ação dedicada Incluir Colo no modo remoto', () {
    testWidgets(
      'aparece para usuário com canEditPassages e permanece oculta em loading, erro e para quem não tem permissão',
      (tester) async {
        final ev = _event();
        final days = _days(ev.id);
        final passengers = _initialPassengers(ev.id);
        final passage = _passage(ev.id, const [
          'p-adult-all',
          'p-adult-day1',
          'p-colo-existing',
        ]);

        // 1) Autorizado (Coordenador)
        await _pumpPage(
          tester,
          eventId: ev.id,
          eventsRepo: _FakeEventsRepository(event: ev, days: days),
          passagesRepo: _FakePassagesRepository(passage: passage),
          passengersRepo: _FakePassengersRepository(passengers: passengers),
          effectiveAccess: _remoteAccess(
            eventId: ev.id,
            assignments: [
              _eventRoleAssignment(ev.id, EventAccessRole.coordinator),
            ],
          ),
        );
        expect(
          find.byKey(const ValueKey('passage-remote-add-colo-btn')),
          findsOneWidget,
        );
        expect(find.text('Incluir Colo'), findsOneWidget);

        // 2) Carregando permissões
        await _pumpPage(
          tester,
          eventId: ev.id,
          eventsRepo: _FakeEventsRepository(event: ev, days: days),
          passagesRepo: _FakePassagesRepository(passage: passage),
          passengersRepo: _FakePassengersRepository(passengers: passengers),
          effectiveAccess: _remoteAccess(
            eventId: ev.id,
            loadState: AuthorizationLoadState.loading,
          ),
          settle: false,
        );
        expect(
          find.byKey(const ValueKey('passage-remote-add-colo-btn')),
          findsNothing,
        );

        // 3) Erro de permissões
        await _pumpPage(
          tester,
          eventId: ev.id,
          eventsRepo: _FakeEventsRepository(event: ev, days: days),
          passagesRepo: _FakePassagesRepository(passage: passage),
          passengersRepo: _FakePassengersRepository(passengers: passengers),
          effectiveAccess: _remoteAccess(
            eventId: ev.id,
            loadState: AuthorizationLoadState.error,
            errorMessage: 'Falha ao carregar permissões.',
          ),
        );
        expect(
          find.byKey(const ValueKey('passage-remote-add-colo-btn')),
          findsNothing,
        );

        // 4) Capitão de veículo (sem canEditPassages e sem canViewFinancialData)
        await _pumpPage(
          tester,
          eventId: ev.id,
          eventsRepo: _FakeEventsRepository(event: ev, days: days),
          passagesRepo: _FakePassagesRepository(passage: passage),
          passengersRepo: _FakePassengersRepository(passengers: passengers),
          effectiveAccess: _remoteAccess(
            eventId: ev.id,
            assignments: [
              _eventRoleAssignment(ev.id, EventAccessRole.busCaptain),
            ],
          ),
        );
        expect(
          find.byKey(const ValueKey('passage-remote-add-colo-btn')),
          findsNothing,
        );
        expect(find.textContaining('R\$'), findsNothing);

        // 5) Ajudante de veículo (sem canEditPassages e sem canViewFinancialData)
        await _pumpPage(
          tester,
          eventId: ev.id,
          eventsRepo: _FakeEventsRepository(event: ev, days: days),
          passagesRepo: _FakePassagesRepository(passage: passage),
          passengersRepo: _FakePassengersRepository(passengers: passengers),
          effectiveAccess: _remoteAccess(
            eventId: ev.id,
            assignments: [
              _eventRoleAssignment(ev.id, EventAccessRole.captainHelper),
            ],
          ),
        );
        expect(
          find.byKey(const ValueKey('passage-remote-add-colo-btn')),
          findsNothing,
        );
        expect(find.textContaining('R\$'), findsNothing);

        // 6) Criação remota continua bloqueada e sem Incluir Colo
        await _pumpPage(
          tester,
          eventId: ev.id,
          passageId: null,
          eventsRepo: _FakeEventsRepository(event: ev, days: days),
          passagesRepo: _FakePassagesRepository(passage: passage),
          passengersRepo: _FakePassengersRepository(passengers: passengers),
          effectiveAccess: _remoteAccess(
            eventId: ev.id,
            assignments: [
              _eventRoleAssignment(ev.id, EventAccessRole.coordinator),
            ],
          ),
        );
        expect(
          find.byKey(const ValueKey('passage-remote-add-colo-btn')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'diálogo restringe categoria a COLO, filtra responsáveis inelegíveis e valida campos obrigatórios',
      (tester) async {
        final ev = _event();
        final days = _days(ev.id);
        final passengers = _initialPassengers(ev.id);
        final passage = _passage(ev.id, const [
          'p-adult-all',
          'p-adult-day1',
          'p-colo-existing',
        ]);
        final passagesRepo = _FakePassagesRepository(passage: passage);

        await _pumpPage(
          tester,
          eventId: ev.id,
          eventsRepo: _FakeEventsRepository(event: ev, days: days),
          passagesRepo: passagesRepo,
          passengersRepo: _FakePassengersRepository(passengers: passengers),
          effectiveAccess: _remoteAccess(
            eventId: ev.id,
            assignments: [
              _eventRoleAssignment(ev.id, EventAccessRole.coordinator),
            ],
          ),
        );

        await _tapAddColoButton(tester);

        // Categoria fixa em COLO, sem seletor para Adulto/Estudante/Menor
        expect(
          find.text('Categoria fixa: Colo (não ocupa assento)'),
          findsOneWidget,
        );

        // Tentativa de envio vazio é bloqueada por validação
        await tester.tap(find.byKey(const ValueKey('add-colo-submit-btn')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('add-colo-error-banner')),
          findsOneWidget,
        );
        expect(passagesRepo.addPassengerCalls, 0);

        // Seleciona Dia 1 + Dia 2 -> somente Maria Silva cobre ambos
        // (João só tem Dia 1; Bebê Existente é COLO; Carlos é de outra passagem)
        await tester.tap(find.byKey(const ValueKey('add-colo-day-day-1')));
        await tester.tap(find.byKey(const ValueKey('add-colo-day-day-2')));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('add-colo-responsible-field-none')),
        );
        await tester.pumpAndSettle();

        expect(find.text('Maria Silva').hitTestable(), findsWidgets);
        expect(find.text('João Dia Um').hitTestable(), findsNothing);
        expect(find.text('Bebê Existente').hitTestable(), findsNothing);
        expect(find.text('Carlos Outra Passagem').hitTestable(), findsNothing);

        // Fecha dropdown selecionando Maria Silva
        await tester.tap(find.text('Maria Silva').last);
        await tester.pumpAndSettle();

        // Sem data de nascimento ou documento, envio continua impedido
        await tester.enterText(
          find.byKey(const ValueKey('add-colo-name-field')),
          'Novo Bebê',
        );
        await tester.tap(find.byKey(const ValueKey('add-colo-submit-btn')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('add-colo-error-banner')),
          findsOneWidget,
        );
        expect(passagesRepo.addPassengerCalls, 0);
      },
    );

    testWidgets(
      'bloqueia inclusão quando há alterações não salvas, preserva edições e libera após salvar',
      (tester) async {
        final ev = _event();
        final days = _days(ev.id);
        final passengers = _initialPassengers(ev.id);
        final passage = _passage(ev.id, const [
          'p-adult-all',
          'p-adult-day1',
          'p-colo-existing',
        ]);
        final passagesRepo = _FakePassagesRepository(passage: passage);

        await _pumpPage(
          tester,
          eventId: ev.id,
          eventsRepo: _FakeEventsRepository(event: ev, days: days),
          passagesRepo: passagesRepo,
          passengersRepo: _FakePassengersRepository(passengers: passengers),
          effectiveAccess: _remoteAccess(
            eventId: ev.id,
            assignments: [
              _eventRoleAssignment(ev.id, EventAccessRole.coordinator),
            ],
          ),
        );

        // Edita o nome do comprador sem salvar
        final buyerField = find.widgetWithText(
          TextField,
          'Comprador / responsável da passagem',
        );
        await tester.enterText(buyerField, 'Maria Silva Alterada');
        await tester.pumpAndSettle();

        // Tenta abrir Incluir Colo -> deve avisar para salvar primeiro e NÃO abrir o formulário de Colo
        await _tapAddColoButton(tester);
        expect(find.text('Salve as alterações primeiro'), findsOneWidget);
        expect(
          find.textContaining('Salve primeiro as alterações da passagem'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('add-colo-name-field')), findsNothing);
        expect(passagesRepo.updateCalls, 0);
        expect(passagesRepo.addPassengerCalls, 0);

        await tester.tap(find.text('Entendi'));
        await tester.pumpAndSettle();

        // Confirma que a alteração pendente NÃO foi descartada
        expect(find.text('Maria Silva Alterada'), findsOneWidget);

        // Salva a alteração pendente (salva e fecha o formulário)
        final saveBtn = find.widgetWithText(FilledButton, 'Salvar alterações');
        await tester.scrollUntilVisible(
          saveBtn,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();
        expect(passagesRepo.updateCalls, 1);
        expect(passagesRepo.passage?.buyerName, 'Maria Silva Alterada');

        // Reabre a passagem já salva e confirma que Incluir Colo abre normalmente
        await _pumpPage(
          tester,
          eventId: ev.id,
          eventsRepo: _FakeEventsRepository(event: ev, days: days),
          passagesRepo: passagesRepo,
          passengersRepo: _FakePassengersRepository(passengers: passengers),
          effectiveAccess: _remoteAccess(
            eventId: ev.id,
            assignments: [
              _eventRoleAssignment(ev.id, EventAccessRole.coordinator),
            ],
          ),
        );
        expect(find.text('Maria Silva Alterada'), findsOneWidget);

        await _tapAddColoButton(tester);
        expect(
          find.byKey(const ValueKey('add-colo-name-field')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'controle de envio evita duplo clique, erro preserva dados e sucesso recarrega sem duplicação',
      (tester) async {
        final ev = _event();
        final days = _days(ev.id);
        final passengers = List<Passenger>.from(_initialPassengers(ev.id));
        final passage = _passage(ev.id, const [
          'p-adult-all',
          'p-adult-day1',
          'p-colo-existing',
        ]);

        late _FakePassagesRepository passagesRepo;
        final passengersRepo = _FakePassengersRepository(
          passengers: passengers,
        );

        Completer<StoreResult>? pendingCall;
        var shouldFail = true;

        passagesRepo = _FakePassagesRepository(
          passage: passage,
          onAddPassenger: (call) async {
            if (pendingCall != null) {
              return pendingCall.future;
            }
            if (shouldFail) {
              return const StoreResult.error(
                'Este passageiro já está cadastrado neste evento.',
              );
            }
            const addedId = 'p-colo-new-1';
            passengersRepo.passengers = [
              ...passengersRepo.passengers,
              Passenger(
                id: addedId,
                eventId: ev.id,
                passageId: passage.id,
                name: call.newPassenger.name,
                documentType: call.newPassenger.documentType,
                documentNumber: call.newPassenger.documentNumber,
                birthDate: call.newPassenger.birthDate,
                category: PassengerCategory.colo,
                responsiblePassengerId:
                    call.newPassenger.responsiblePassengerId,
                responsibleName: call.newPassenger.responsibleName,
                dayIds: call.newPassenger.dayIds,
              ),
            ];
            passagesRepo.passage = PassageGroup(
              id: passage.id,
              eventId: passage.eventId,
              buyerName: passage.buyerName,
              passengerIds: [...passage.passengerIds, addedId],
              paidCents: passage.paidCents,
              paymentMethod: passage.paymentMethod,
              createdAt: passage.createdAt,
              paymentRecords: passage.paymentRecords,
            );
            return const StoreResult.ok('Colo incluído.');
          },
        );

        await _pumpPage(
          tester,
          eventId: ev.id,
          eventsRepo: _FakeEventsRepository(event: ev, days: days),
          passagesRepo: passagesRepo,
          passengersRepo: passengersRepo,
          effectiveAccess: _remoteAccess(
            eventId: ev.id,
            assignments: [
              _eventRoleAssignment(ev.id, EventAccessRole.coordinator),
            ],
          ),
          watchProviders: true,
        );

        final listPassagesBefore = passagesRepo.listPassagesCalls;
        final listPassengersBefore = passengersRepo.listPassengersCalls;

        await _tapAddColoButton(tester);

        await tester.enterText(
          find.byKey(const ValueKey('add-colo-name-field')),
          'Helena Colo',
        );
        await tester.enterText(
          find.byKey(const ValueKey('add-colo-birth-date-field')),
          '10/05/2024',
        );
        await tester.enterText(
          find.byKey(const ValueKey('add-colo-doc-number-field')),
          'CERT-999',
        );
        await tester.tap(find.byKey(const ValueKey('add-colo-day-day-1')));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('add-colo-responsible-field-none')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Maria Silva').last);
        await tester.pumpAndSettle();

        // 1) Teste de controle de envio concorrente (loading desabilita botão)
        pendingCall = Completer<StoreResult>();
        await tester.tap(find.byKey(const ValueKey('add-colo-submit-btn')));
        await tester.pump();
        final submitBtnLoading = tester.widget<FilledButton>(
          find.byKey(const ValueKey('add-colo-submit-btn')),
        );
        expect(submitBtnLoading.onPressed, isNull);
        await tester.tap(
          find.byKey(const ValueKey('add-colo-submit-btn')),
          warnIfMissed: false,
        );
        await tester.pump();
        expect(passagesRepo.addPassengerCalls, 1);

        // Completa com erro -> diálogo permanece aberto e preserva dados
        pendingCall.complete(
          const StoreResult.error(
            'Este passageiro já está cadastrado neste evento.',
          ),
        );
        pendingCall = null;
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('add-colo-error-banner')),
          findsOneWidget,
        );
        expect(
          find.text('Este passageiro já está cadastrado neste evento.'),
          findsOneWidget,
        );
        expect(find.text('Helena Colo'), findsOneWidget);
        expect(find.text('10/05/2024'), findsOneWidget);
        expect(find.text('CERT-999'), findsOneWidget);

        // 2) Nova tentativa com sucesso -> fecha diálogo, invalida providers e recarrega sem duplicar
        shouldFail = false;
        await tester.tap(find.byKey(const ValueKey('add-colo-submit-btn')));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('add-colo-name-field')), findsNothing);
        expect(find.text('Colo incluído com sucesso.'), findsOneWidget);
        expect(passagesRepo.addPassengerCalls, 2);
        expect(
          passagesRepo.recordedAdds.last.newPassenger.category,
          PassengerCategory.colo,
        );
        expect(passagesRepo.listPassagesCalls, greaterThan(listPassagesBefore));
        expect(
          passengersRepo.listPassengersCalls,
          greaterThan(listPassengersBefore),
        );
        // Passageiro recém-incluído aparece exatamente uma vez na tela (sem duplicação)
        expect(find.text('Helena Colo'), findsOneWidget);
      },
    );

    testWidgets(
      'privacidade financeira: COLO não-isento oculta R\$ sem permissão financeira e exibe para Ajudante do Coordenador',
      (tester) async {
        final ev = _event(dailyFareCents: 4500, minimumPayingAge: 5);
        final days = _days(ev.id);
        final passengers = _initialPassengers(ev.id);
        final passage = _passage(ev.id, const [
          'p-adult-all',
          'p-adult-day1',
          'p-colo-existing',
        ]);

        // 1) Usuário com editPassages mas SEM viewFinancialData
        await _pumpPage(
          tester,
          eventId: ev.id,
          eventsRepo: _FakeEventsRepository(event: ev, days: days),
          passagesRepo: _FakePassagesRepository(passage: passage),
          passengersRepo: _FakePassengersRepository(passengers: passengers),
          effectiveAccess: _remoteAccess(
            eventId: ev.id,
            resolver: const _CustomPermissionResolver({
              SctPermission.viewPassages,
              SctPermission.editPassages,
            }),
          ),
        );

        await _tapAddColoButton(tester);
        await tester.enterText(
          find.byKey(const ValueKey('add-colo-birth-date-field')),
          '01/01/2018', // 8 anos no evento -> COLO não-isento
        );
        await tester.tap(find.byKey(const ValueKey('add-colo-day-day-1')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('add-colo-charge-warning')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('add-colo-financial-impact')),
          findsNothing,
        );
        expect(find.textContaining('R\$'), findsNothing);

        // 2) Ajudante do Coordenador (mantém leitura financeira integral e edição)
        await _pumpPage(
          tester,
          eventId: ev.id,
          eventsRepo: _FakeEventsRepository(event: ev, days: days),
          passagesRepo: _FakePassagesRepository(passage: passage),
          passengersRepo: _FakePassengersRepository(passengers: passengers),
          effectiveAccess: _remoteAccess(
            eventId: ev.id,
            assignments: [
              _eventRoleAssignment(
                ev.id,
                EventAccessRole.coordinatorHelper,
                permissions: const {
                  SctPermission.editPassages: true,
                  SctPermission.viewFinancialData: true,
                },
              ),
            ],
          ),
        );

        // Leitura financeira da passagem preservada
        expect(find.textContaining('R\$'), findsWidgets);

        await _tapAddColoButton(tester);
        await tester.enterText(
          find.byKey(const ValueKey('add-colo-birth-date-field')),
          '01/01/2018',
        );
        await tester.tap(find.byKey(const ValueKey('add-colo-day-day-1')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('add-colo-charge-warning')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('add-colo-financial-impact')),
          findsOneWidget,
        );
        final impactText = tester.widget<Text>(
          find.byKey(const ValueKey('add-colo-financial-impact')),
        );
        expect(impactText.data, contains('R\$'));
        expect(impactText.data, contains('45,00'));
      },
    );

    testWidgets(
      'preserva todos os bloqueios remotos (botão + Passageiro, exclusões, pagamentos, rateio e comprovantes)',
      (tester) async {
        final ev = _event();
        final days = _days(ev.id);
        final passengers = _initialPassengers(ev.id);
        final passage = _passage(ev.id, const [
          'p-adult-all',
          'p-adult-day1',
          'p-colo-existing',
        ]);

        await _pumpPage(
          tester,
          eventId: ev.id,
          eventsRepo: _FakeEventsRepository(event: ev, days: days),
          passagesRepo: _FakePassagesRepository(passage: passage),
          passengersRepo: _FakePassengersRepository(passengers: passengers),
          effectiveAccess: _remoteAccess(
            eventId: ev.id,
            assignments: [
              _eventRoleAssignment(ev.id, EventAccessRole.coordinator),
            ],
          ),
        );

        // + Passageiro genérico permanece desabilitado
        final addPassengerBtn = tester.widget<FilledButton>(
          find.ancestor(
            of: find.text('Passageiro'),
            matching: find.byType(FilledButton),
          ),
        );
        expect(addPassengerBtn.onPressed, isNull);

        // B.2.8.2B: Coordenador (canDeletePassages) tem remoção individual habilitada,
        // mas a exclusão integral da passagem permanece bloqueada.
        final removeBtns = tester
            .widgetList<IconButton>(
              find.ancestor(
                of: find.byTooltip('Remover passageiro'),
                matching: find.byType(IconButton),
              ),
            )
            .toList();
        expect(removeBtns, isNotEmpty);
        for (final btn in removeBtns) {
          expect(btn.onPressed, isNotNull);
        }

        // Sem botões de exclusão de passagem, registro de pagamento, rateio ou comprovantes
        expect(find.text('Excluir passagem'), findsNothing);
        expect(find.text('Registrar pagamento'), findsNothing);
        expect(find.text('Ratear pagamento'), findsNothing);
        expect(find.text('Anexar comprovante'), findsNothing);
        expect(
          find.byKey(const ValueKey('passage-remote-add-passenger-notice')),
          findsOneWidget,
        );
      },
    );
  });
}
