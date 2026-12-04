import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/formatters.dart';
import 'package:transport_logistics/core/utils/document_type_codec.dart';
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
import 'package:transport_logistics/features/event/event_detail_page.dart';
import 'package:transport_logistics/features/event/tabs/passages_tab.dart';

class _FakeEventsRepository implements EventsRepository {
  final Future<TransportEvent?> Function(String id) onGetEvent;
  final Future<List<EventDay>> Function(String eventId) onDaysForEvent;

  _FakeEventsRepository({
    required this.onGetEvent,
    required this.onDaysForEvent,
  });

  @override
  Future<TransportEvent?> getEvent(String id, {bool includeDeleted = false}) =>
      onGetEvent(id);

  @override
  Future<List<EventDay>> daysForEvent(String eventId) =>
      onDaysForEvent(eventId);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePassagesRepository implements PassagesRepository {
  PassageGroup currentPassage;
  int updateCalls = 0;

  _FakePassagesRepository({required this.currentPassage});

  @override
  Future<PassageGroup?> getPassage(String id) async =>
      id == currentPassage.id ? currentPassage : null;

  @override
  Future<List<PassageGroup>> listPassages(String eventId) async => [
    currentPassage,
  ];

  @override
  Stream<List<PassageGroup>> watchPassages(String eventId) async* {
    yield [currentPassage];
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
    currentPassage = PassageGroup(
      id: currentPassage.id,
      eventId: currentPassage.eventId,
      buyerName: buyerName.trim(),
      passengerIds: currentPassage.passengerIds,
      paidCents: currentPassage.paidCents,
      paymentMethod: method,
      receiptNotes: currentPassage.receiptNotes,
      receiptPaths: currentPassage.receiptPaths,
      createdAt: currentPassage.createdAt,
    );
    return const StoreResult.ok('ok');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePassengersRepository implements PassengersRepository {
  final List<Passenger> passengers;

  _FakePassengersRepository(this.passengers);

  @override
  Future<List<Passenger>> listPassengers(String eventId) async => passengers;

  @override
  Stream<List<Passenger>> watchPassengers(String eventId) async* {
    yield passengers;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

EventEffectiveAccess _remoteAccess({
  required String eventId,
  AuthorizationLoadState loadState = AuthorizationLoadState.ready,
  bool isAdmin = true,
  List<AccessAssignment> assignments = const [],
  String? errorMessage,
}) {
  const resolver = PermissionResolver();
  if (loadState != AuthorizationLoadState.ready) {
    return EventEffectiveAccess(
      eventId: eventId,
      loadState: loadState,
      isRemote: true,
      context: const AuthorizationContext(),
      resolver: resolver,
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
    resolver: resolver,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const remoteEventId = 'evt-remote-b265';
  const remotePassageId = 'pass-remote-b265';

  final remoteEvent = TransportEvent(
    id: remoteEventId,
    theme: 'Assembleia B.2.6.5',
    kind: EventKind.circuitAssembly,
    lifecycle: EventLifecycle.open,
    startDate: DateTime(2026, 9, 12),
    endDate: DateTime(2026, 9, 13),
    dailyFareCents: 5000,
    minimumPayingAge: 6,
  );

  final remoteDays = [
    EventDay(
      id: 'day-b1',
      eventId: remoteEventId,
      date: DateTime(2026, 9, 12),
      label: 'Sábado',
    ),
    EventDay(
      id: 'day-b2',
      eventId: remoteEventId,
      date: DateTime(2026, 9, 13),
      label: 'Domingo',
    ),
  ];

  final remotePassage = PassageGroup(
    id: remotePassageId,
    eventId: remoteEventId,
    buyerName: 'Comprador Lista Remota',
    passengerIds: const ['pax-b1'],
    paidCents: 5000,
    paymentMethod: PaymentMethod.pix,
    createdAt: DateTime(2026, 8, 1),
  );

  const remotePassengers = [
    Passenger(
      id: 'pax-b1',
      eventId: remoteEventId,
      passageId: remotePassageId,
      name: 'Passageiro Lista Remota',
      documentType: DocumentTypeCodec.cpf,
      documentNumber: '12345678900',
      category: PassengerCategory.adult,
      dayIds: ['day-b1', 'day-b2'],
    ),
  ];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    '1/12/13/14. listagem remota exibe passagens existentes e oferece criação autorizada',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            eventEffectiveAccessProvider(
              remoteEventId,
            ).overrideWith((ref) => _remoteAccess(eventId: remoteEventId)),
            eventDetailProvider(
              remoteEventId,
            ).overrideWith((ref) async => remoteEvent),
            eventPassagesProvider(
              remoteEventId,
            ).overrideWith((ref) => Stream.value([remotePassage])),
            eventPassengersProvider(
              remoteEventId,
            ).overrideWith((ref) => Stream.value(remotePassengers)),
          ],
          child: const MaterialApp(
            home: Scaffold(body: PassagesTab(eventId: remoteEventId)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Comprador Lista Remota'), findsOneWidget);
      expect(find.text('Passageiro Lista Remota'), findsOneWidget);
      expect(find.text('Esperado'), findsOneWidget);
      expect(find.text(AppFormatters.cents(10000)), findsOneWidget);
      expect(find.text(AppFormatters.cents(5000)), findsWidgets);
      expect(find.byTooltip('Editar passagem'), findsOneWidget);

      expect(find.text('Nova passagem'), findsOneWidget);
      expect(find.byTooltip('Financeiro da passagem'), findsOneWidget);
      expect(find.text('Excluir passagem'), findsNothing);
    },
  );

  testWidgets('2/12. estado vazio remoto oferece criação autorizada', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          eventEffectiveAccessProvider(
            remoteEventId,
          ).overrideWith((ref) => _remoteAccess(eventId: remoteEventId)),
          eventDetailProvider(
            remoteEventId,
          ).overrideWith((ref) async => remoteEvent),
          eventPassagesProvider(
            remoteEventId,
          ).overrideWith((ref) => Stream.value(const <PassageGroup>[])),
          eventPassengersProvider(
            remoteEventId,
          ).overrideWith((ref) => Stream.value(const <Passenger>[])),
        ],
        child: const MaterialApp(
          home: Scaffold(body: PassagesTab(eventId: remoteEventId)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Nenhuma passagem'), findsOneWidget);
    expect(find.text('Nova passagem'), findsOneWidget);
  });

  testWidgets('3. estado de carregamento remoto exibe indicador sem fallback', (
    tester,
  ) async {
    final passagesController = StreamController<List<PassageGroup>>();
    addTearDown(passagesController.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          eventEffectiveAccessProvider(
            remoteEventId,
          ).overrideWith((ref) => _remoteAccess(eventId: remoteEventId)),
          eventDetailProvider(
            remoteEventId,
          ).overrideWith((ref) async => remoteEvent),
          eventPassagesProvider(
            remoteEventId,
          ).overrideWith((ref) => passagesController.stream),
          eventPassengersProvider(
            remoteEventId,
          ).overrideWith((ref) => Stream.value(remotePassengers)),
        ],
        child: const MaterialApp(
          home: Scaffold(body: PassagesTab(eventId: remoteEventId)),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Nenhuma passagem'), findsNothing);
  });

  testWidgets(
    '4/5. erro remoto exibe tentar novamente sem fallback para LocalAppStore e recupera ao tentar novamente',
    (tester) async {
      // SeedData.eventId existe no LocalAppStore com passagens locais ("Ana Silva"),
      // mas no modo remoto jamais pode fazer fallback.
      final localStore = LocalAppStore();
      expect(localStore.passagesForEvent(SeedData.eventId), isNotEmpty);

      var attempts = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            localStoreProvider.overrideWith((ref) => localStore),
            eventEffectiveAccessProvider(
              SeedData.eventId,
            ).overrideWith((ref) => _remoteAccess(eventId: SeedData.eventId)),
            eventDetailProvider(
              SeedData.eventId,
            ).overrideWith((ref) async => remoteEvent),
            eventPassagesProvider(SeedData.eventId).overrideWith((ref) {
              attempts++;
              if (attempts == 1) {
                return Stream<List<PassageGroup>>.error(
                  Exception('supabase offline'),
                );
              }
              return Stream.value([remotePassage]);
            }),
            eventPassengersProvider(
              SeedData.eventId,
            ).overrideWith((ref) => Stream.value(remotePassengers)),
          ],
          child: const MaterialApp(
            home: Scaffold(body: PassagesTab(eventId: SeedData.eventId)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Erro ao carregar passagens'), findsOneWidget);
      expect(find.text('Ana Silva'), findsNothing);
      expect(find.text('Tentar novamente'), findsOneWidget);

      await tester.tap(find.text('Tentar novamente'));
      await tester.pumpAndSettle();

      expect(attempts, 2);
      expect(find.text('Comprador Lista Remota'), findsOneWidget);
      expect(find.text('Ana Silva'), findsNothing);
    },
  );

  testWidgets(
    '6. bloqueio sem autorização de visualização (e em loading/erro) não dispara leitura remota',
    (tester) async {
      var passagesReads = 0;

      // 6a. Loading de autorização
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            eventEffectiveAccessProvider(remoteEventId).overrideWith(
              (ref) => _remoteAccess(
                eventId: remoteEventId,
                loadState: AuthorizationLoadState.loading,
              ),
            ),
            eventPassagesProvider(remoteEventId).overrideWith((ref) {
              passagesReads++;
              return Stream.value([remotePassage]);
            }),
          ],
          child: const MaterialApp(
            home: Scaffold(body: PassagesTab(eventId: remoteEventId)),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(passagesReads, 0);

      // 6b. Erro de autorização -> bloqueia sem ler passagens
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            eventEffectiveAccessProvider(remoteEventId).overrideWith(
              (ref) => _remoteAccess(
                eventId: remoteEventId,
                loadState: AuthorizationLoadState.error,
                errorMessage: 'Falha ao hidratar permissões',
              ),
            ),
            eventPassagesProvider(remoteEventId).overrideWith((ref) {
              passagesReads++;
              return Stream.value([remotePassage]);
            }),
          ],
          child: const MaterialApp(
            home: Scaffold(body: PassagesTab(eventId: remoteEventId)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Permissões indisponíveis'), findsOneWidget);
      expect(passagesReads, 0);

      // 6c. Sem canViewPassages (usuário sem atribuição para o evento)
      final noViewAccess = _remoteAccess(
        eventId: remoteEventId,
        isAdmin: false,
        assignments: const [],
      );
      expect(noViewAccess.canViewPassages, isFalse);

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            eventEffectiveAccessProvider(
              remoteEventId,
            ).overrideWith((ref) => noViewAccess),
            eventPassagesProvider(remoteEventId).overrideWith((ref) {
              passagesReads++;
              return Stream.value([remotePassage]);
            }),
          ],
          child: const MaterialApp(
            home: Scaffold(body: PassagesTab(eventId: remoteEventId)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Sem permissão para visualizar passagens'),
        findsOneWidget,
      );
      expect(passagesReads, 0);
    },
  );

  testWidgets(
    '7/9/10. Capitão sem leitura financeira não acessa registros brutos nem edição',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final captainAccess = _remoteAccess(
        eventId: remoteEventId,
        isAdmin: false,
        assignments: const [
          AccessAssignment(
            id: 'a-captain',
            congregationId: 'cong-1',
            userId: 'user-remote-1',
            role: EventAccessRole.busCaptain,
            scopeKind: AssignmentScopeKind.selectedEvents,
            eventIds: [remoteEventId],
            authorizedVehicleIds: ['veh-1'],
          ),
        ],
      );
      expect(captainAccess.canViewPassages, isTrue);
      expect(captainAccess.canEditPassages, isFalse);
      expect(captainAccess.canViewFinancialData, isFalse);
      expect(captainAccess.canReadPassageRecords, isFalse);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            eventEffectiveAccessProvider(
              remoteEventId,
            ).overrideWith((ref) => captainAccess),
            eventPassagesProvider(
              remoteEventId,
            ).overrideWith((ref) => Stream.value([remotePassage])),
            eventPassengersProvider(
              remoteEventId,
            ).overrideWith((ref) => Stream.value(remotePassengers)),
          ],
          child: const MaterialApp(
            home: Scaffold(body: PassagesTab(eventId: remoteEventId)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Raw passage records are blocked by RLS. Even a stale mocked payload
      // must not render. Passenger/vehicle lists are tested separately.
      expect(find.text('Sem permissão para visualizar passagens'), findsOneWidget);
      expect(find.text('Comprador Lista Remota'), findsNothing);
      expect(find.text('Passageiro Lista Remota'), findsNothing);

      // Sem ação de edição nem criação.
      expect(find.byTooltip('Editar passagem'), findsNothing);
      expect(find.text('Editar passagem'), findsNothing);
      expect(find.text('Nova passagem'), findsNothing);

      // Zero vazamento financeiro em textos, chips, filtros ou valores.
      expect(find.text('Esperado'), findsNothing);
      expect(find.text('Recebido'), findsNothing);
      expect(find.text('Pendente'), findsNothing);
      expect(find.text('Quitado'), findsNothing);
      expect(find.textContaining('Pend. financeira'), findsNothing);
      expect(find.textContaining('Tudo OK'), findsNothing);
      expect(find.textContaining('R\$'), findsNothing);
      expect(find.textContaining('PIX'), findsNothing);

      // No raw record card or edit navigation is exposed.
      expect(find.text('Salvar alterações'), findsNothing);
    },
  );

  testWidgets(
    '11. Ajudante do Coordenador preserva leitura financeira na listagem remota e só vê edição se autorizado',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final helperReadOnlyAccess = _remoteAccess(
        eventId: remoteEventId,
        isAdmin: false,
        assignments: const [
          AccessAssignment(
            id: 'a-helper',
            congregationId: 'cong-1',
            userId: 'user-remote-1',
            role: EventAccessRole.coordinatorHelper,
            scopeKind: AssignmentScopeKind.selectedEvents,
            eventIds: [remoteEventId],
            permissions: {
              SctPermission.viewPassages: true,
              SctPermission.editPassages: false,
            },
          ),
        ],
      );
      expect(helperReadOnlyAccess.canViewPassages, isTrue);
      expect(helperReadOnlyAccess.canViewFinancialData, isTrue);
      expect(helperReadOnlyAccess.canEditPassages, isFalse);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            eventEffectiveAccessProvider(
              remoteEventId,
            ).overrideWith((ref) => helperReadOnlyAccess),
            eventDetailProvider(
              remoteEventId,
            ).overrideWith((ref) async => remoteEvent),
            eventPassagesProvider(
              remoteEventId,
            ).overrideWith((ref) => Stream.value([remotePassage])),
            eventPassengersProvider(
              remoteEventId,
            ).overrideWith((ref) => Stream.value(remotePassengers)),
          ],
          child: const MaterialApp(
            home: Scaffold(body: PassagesTab(eventId: remoteEventId)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Preserva leitura financeira.
      expect(find.text('Esperado'), findsOneWidget);
      expect(find.text('Recebido'), findsOneWidget);
      expect(find.text(AppFormatters.cents(10000)), findsOneWidget);
      expect(find.text(AppFormatters.cents(5000)), findsWidgets);
      expect(find.textContaining('Pend. financeira'), findsOneWidget);

      // Sem canEditPassages -> sem botão de editar.
      expect(find.byTooltip('Editar passagem'), findsNothing);
    },
  );

  testWidgets(
    '8/12. EventDetailPage remoto integra aba Passagens sem FAB de criação, navega para PassageFormPage e atualiza lista após salvar',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final eventsRepo = _FakeEventsRepository(
        onGetEvent: (_) async => remoteEvent,
        onDaysForEvent: (_) async => remoteDays,
      );
      final passagesRepo = _FakePassagesRepository(
        currentPassage: remotePassage,
      );
      final passengersRepo = _FakePassengersRepository(remotePassengers);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            eventsRepositoryProvider.overrideWith((ref) => eventsRepo),
            passagesRepositoryProvider.overrideWith((ref) => passagesRepo),
            passengersRepositoryProvider.overrideWith((ref) => passengersRepo),
            eventEffectiveAccessProvider(
              remoteEventId,
            ).overrideWith((ref) => _remoteAccess(eventId: remoteEventId)),
          ],
          child: const MaterialApp(
            home: EventDetailPage(eventId: remoteEventId),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Remote navigation exposes authorized operational tabs without the local FAB.
      expect(
        find.byKey(const ValueKey('remote-event-detail-tab-bar')),
        findsOneWidget,
      );
      expect(find.text('Detalhes'), findsOneWidget);
      expect(find.text('Passagens'), findsOneWidget);
      expect(find.text('Veículos'), findsOneWidget);
      expect(find.text('Passageiros'), findsOneWidget);
      expect(find.text('Ônibus'), findsNothing);
      expect(find.text('Check-in'), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsNothing);

      // Abre a aba Passagens.
      await tester.tap(find.text('Passagens'));
      await tester.pumpAndSettle();

      expect(find.text('Comprador Lista Remota'), findsOneWidget);

      // Navega para edição da passagem real.
      await tester.tap(find.byTooltip('Editar passagem'));
      await tester.pumpAndSettle();

      expect(find.text('Editar passagem'), findsOneWidget);
      expect(
        find.widgetWithText(TextField, 'Comprador Lista Remota'),
        findsOneWidget,
      );

      // Edita e salva remotamente.
      await tester.enterText(
        find.widgetWithText(TextField, 'Comprador Lista Remota'),
        'Comprador Atualizado Remoto',
      );
      await tester.pump();

      final saveBtn = find.widgetWithText(FilledButton, 'Salvar alterações');
      await tester.scrollUntilVisible(
        saveBtn,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      // Retornou à listagem e refletiu o estado atualizado via invalidação dos providers.
      expect(passagesRepo.updateCalls, 1);
      expect(find.text('Comprador Atualizado Remoto'), findsOneWidget);
      expect(find.text('Comprador Lista Remota'), findsNothing);
    },
  );
}
