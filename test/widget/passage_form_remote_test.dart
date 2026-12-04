import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/utils/document_type_codec.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/repositories/local_passages_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_error_mapper.dart';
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

class _UpdateCall {
  final String passageId;
  final String eventId;
  final String buyerName;
  final PaymentMethod method;
  final List<PassengerDraft> passengers;
  final List<String>? receiptPaths;

  _UpdateCall({
    required this.passageId,
    required this.eventId,
    required this.buyerName,
    required this.method,
    required this.passengers,
    required this.receiptPaths,
  });
}

class _FakePassagesRepository implements PassagesRepository {
  final Future<PassageGroup?> Function(String id) onGetPassage;
  final Future<StoreResult> Function(_UpdateCall call)? onUpdatePassage;
  int getPassageCalls = 0;
  int listPassagesCalls = 0;
  int createCalls = 0;
  int updateCalls = 0;
  int removePassengerCalls = 0;
  final List<_UpdateCall> recordedUpdates = [];

  _FakePassagesRepository({required this.onGetPassage, this.onUpdatePassage});

  @override
  Future<List<PassageGroup>> listPassages(String eventId) async {
    listPassagesCalls++;
    final p = await onGetPassage(eventId);
    return p == null ? const [] : [p];
  }

  @override
  Stream<List<PassageGroup>> watchPassages(String eventId) async* {
    yield await listPassages(eventId);
  }

  @override
  Future<PassageGroup?> getPassage(String id) {
    getPassageCalls++;
    return onGetPassage(id);
  }

  @override
  Future<StoreResult> createPassage({
    required String eventId,
    required String buyerName,
    required int paidCents,
    required PaymentMethod method,
    required List<PassengerDraft> passengers,
    List<String> receiptNotes = const [],
    List<String> receiptPaths = const [],
    String? receiptPath,
    String? receiptFileName,
    bool confirmBypass = false,
    CivilDate? registrationDate,
    CivilDate? paymentDate,
    String? payerId,
    String? payerNameSnapshot,
    List<PaymentAllocationSpec>? paymentAllocations,
  }) async {
    createCalls++;
    return const StoreResult.ok('ok');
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
    final call = _UpdateCall(
      passageId: passageId,
      eventId: eventId,
      buyerName: buyerName,
      method: method,
      passengers: passengers,
      receiptPaths: receiptPaths,
    );
    recordedUpdates.add(call);
    if (onUpdatePassage != null) {
      return onUpdatePassage!(call);
    }
    return const StoreResult.ok('ok');
  }

  @override
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  removePassengerFromPassage({
    required String passageId,
    required String passengerId,
  }) async {
    removePassengerCalls++;
    return (
      result: const StoreResult.ok('ok'),
      orphanReceiptCandidates: const <String>[],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SpyLocalPassagesRepository extends LocalPassagesRepository {
  int removePassengerCalls = 0;
  int updateCalls = 0;

  _SpyLocalPassagesRepository(super.store);

  @override
  Future<StoreResult> updatePassage({
    required String passageId,
    required String eventId,
    required String buyerName,
    required PaymentMethod method,
    required List<PassengerDraft> passengers,
    List<String>? receiptPaths,
  }) {
    updateCalls++;
    return super.updatePassage(
      passageId: passageId,
      eventId: eventId,
      buyerName: buyerName,
      method: method,
      passengers: passengers,
      receiptPaths: receiptPaths,
    );
  }

  @override
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  removePassengerFromPassage({
    required String passageId,
    required String passengerId,
  }) {
    removePassengerCalls++;
    return super.removePassengerFromPassage(
      passageId: passageId,
      passengerId: passengerId,
    );
  }
}

class _FakePassengersRepository implements PassengersRepository {
  final Future<List<Passenger>> Function(String eventId) onListPassengers;
  int listCalls = 0;

  _FakePassengersRepository({required this.onListPassengers});

  @override
  Future<List<Passenger>> listPassengers(String eventId) {
    listCalls++;
    return onListPassengers(eventId);
  }

  @override
  Stream<List<Passenger>> watchPassengers(String eventId) async* {
    yield await listPassengers(eventId);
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

  const remoteEventId = 'evt-remote-999';
  const remotePassageId = 'pass-remote-999';

  final remoteEvent = TransportEvent(
    id: remoteEventId,
    theme: 'Assembleia Remota',
    kind: EventKind.circuitAssembly,
    lifecycle: EventLifecycle.open,
    startDate: DateTime(2026, 8, 15),
    endDate: DateTime(2026, 8, 16),
    dailyFareCents: 4500,
    minimumPayingAge: 6,
  );

  final remoteDays = [
    EventDay(
      id: 'day-r1',
      eventId: remoteEventId,
      date: DateTime(2026, 8, 15),
      label: 'Sábado Remoto',
    ),
    EventDay(
      id: 'day-r2',
      eventId: remoteEventId,
      date: DateTime(2026, 8, 16),
      label: 'Domingo Remoto',
    ),
  ];

  final remotePassage = PassageGroup(
    id: remotePassageId,
    eventId: remoteEventId,
    buyerName: 'Comprador Remoto',
    passengerIds: const ['pax-r1', 'pax-r2'],
    paidCents: 9000,
    paymentMethod: PaymentMethod.pix,
    receiptNotes: const ['PIX remoto'],
    receiptPaths: const ['/local/nao-deve-aparecer.jpg'],
    createdAt: DateTime(2026, 7, 1),
  );

  final remotePassengers = [
    Passenger(
      id: 'pax-r1',
      eventId: remoteEventId,
      passageId: remotePassageId,
      name: 'Adulto Remoto',
      documentType: DocumentTypeCodec.other,
      documentNumber: 'ABC-999',
      category: PassengerCategory.adult,
      dayIds: const ['day-r1', 'day-r2'],
    ),
    Passenger(
      id: 'pax-r2',
      eventId: remoteEventId,
      passageId: remotePassageId,
      name: 'Bebê Remoto',
      documentType: DocumentTypeCodec.certidao,
      documentNumber: 'CERT-123',
      birthDate: DateTime(2024, 5, 1),
      category: PassengerCategory.colo,
      responsiblePassengerId: 'pax-r1',
      dayIds: const ['day-r1'],
    ),
  ];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    '1/5/6/7/8/13/14. edição remota autorizada chama updatePassage sem receiptPaths, '
    'bloqueia inclusão/exclusão/comprovantes, invalida providers após sucesso e não usa LocalAppStore',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final localStore = LocalAppStore();
      expect(localStore.eventById(remoteEventId), isNull);
      expect(localStore.passageById(remotePassageId), isNull);

      var passagesProviderBuilds = 0;
      var passengersProviderBuilds = 0;

      final eventsRepo = _FakeEventsRepository(
        onGetEvent: (_) async => remoteEvent,
        onDaysForEvent: (_) async => remoteDays,
      );
      final passagesRepo = _FakePassagesRepository(
        onGetPassage: (_) async => remotePassage,
      );
      final passengersRepo = _FakePassengersRepository(
        onListPassengers: (_) async => remotePassengers,
      );

      final container = ProviderContainer(
        overrides: [
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          localStoreProvider.overrideWith((ref) => localStore),
          eventsRepositoryProvider.overrideWith((ref) => eventsRepo),
          passagesRepositoryProvider.overrideWith((ref) => passagesRepo),
          passengersRepositoryProvider.overrideWith((ref) => passengersRepo),
          eventPassagesProvider(remoteEventId).overrideWith((ref) {
            passagesProviderBuilds++;
            return Stream.value([remotePassage]);
          }),
          eventPassengersProvider(remoteEventId).overrideWith((ref) {
            passengersProviderBuilds++;
            return Stream.value(remotePassengers);
          }),
          eventEffectiveAccessProvider(
            remoteEventId,
          ).overrideWith((ref) => _remoteAccess(eventId: remoteEventId)),
        ],
      );
      addTearDown(container.dispose);

      // Ativa os providers antes da edição para comprovar invalidação posterior.
      final subPassages = container.listen(
        eventPassagesProvider(remoteEventId),
        (_, __) {},
      );
      final subPassengers = container.listen(
        eventPassengersProvider(remoteEventId),
        (_, __) {},
      );
      addTearDown(subPassages.close);
      addTearDown(subPassengers.close);
      expect(passagesProviderBuilds, 1);
      expect(passengersProviderBuilds, 1);

      var popped = false;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  final res = await Navigator.push<Object?>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const PassageFormPage(
                        eventId: remoteEventId,
                        passageId: remotePassageId,
                      ),
                    ),
                  );
                  if (res == true) popped = true;
                },
                child: const Text('Abrir'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir'));
      await tester.pumpAndSettle();

      // Carregou dados remotos + renderizou CERTIDAO e OTHER sem crash.
      expect(find.text('Comprador Remoto'), findsOneWidget);
      expect(find.text('Adulto Remoto'), findsWidgets);
      expect(find.text('Bebê Remoto'), findsOneWidget);
      expect(find.text('Certidão'), findsOneWidget);
      expect(find.text('Outro'), findsOneWidget);

      // Aviso de escopo controlado e proteção de comprovantes.
      expect(
        find.byKey(const ValueKey('passage-remote-edit-scope-notice')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('passage-remote-receipts-notice')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('passage-remote-add-passenger-notice')),
        findsOneWidget,
      );
      expect(find.text('Anexar arquivo'), findsNothing);
      expect(find.text('Tirar foto'), findsNothing);
      expect(find.text('nao-deve-aparecer.jpg'), findsNothing);

      // Inclusão de novos passageiros desabilitada no modo remoto.
      final addPassengerBtn = find.widgetWithText(FilledButton, 'Passageiro');
      expect(tester.widget<FilledButton>(addPassengerBtn).onPressed, isNull);

      // Com B.2.8.2B, o Coordenador (canDeletePassages) visualiza a remoção
      // individual habilitada, enquanto a edição não aciona remoção implícita.
      final removeBtns = tester.widgetList<IconButton>(
        find.widgetWithIcon(IconButton, Icons.delete_outline),
      );
      expect(removeBtns.length, 2);
      for (final btn in removeBtns) {
        expect(btn.onPressed, isNotNull);
      }

      // Edita o nome do comprador e salva.
      final buyerField = find.widgetWithText(TextField, 'Comprador Remoto');
      await tester.enterText(buyerField, 'Comprador Remoto Editado');
      await tester.pump();

      final saveBtn = find.widgetWithText(FilledButton, 'Salvar alterações');
      await tester.scrollUntilVisible(
        saveBtn,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.widget<FilledButton>(saveBtn).onPressed, isNotNull);

      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(passagesRepo.updateCalls, 1);
      expect(passagesRepo.createCalls, 0);
      expect(passagesRepo.removePassengerCalls, 0);

      final call = passagesRepo.recordedUpdates.single;
      expect(call.passageId, remotePassageId);
      expect(call.eventId, remoteEventId);
      expect(call.buyerName, 'Comprador Remoto Editado');
      expect(call.method, PaymentMethod.pix);
      expect(call.receiptPaths, isNull);
      expect(call.passengers.map((p) => p.id).toList(), ['pax-r1', 'pax-r2']);

      // Providers invalidados após sucesso e página fechou com true.
      expect(passagesProviderBuilds, 2);
      expect(passengersProviderBuilds, 2);
      expect(popped, isTrue);

      // Nenhum fallback para LocalAppStore.
      expect(localStore.passageById(remotePassageId), isNull);
    },
  );

  testWidgets(
    '10/12/13. erro EXPECTED_AMOUNT_BELOW_RECEIVED exibe mensagem amigável, '
    'preserva formulário e não invalida providers',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      var passagesProviderBuilds = 0;
      var passengersProviderBuilds = 0;

      final eventsRepo = _FakeEventsRepository(
        onGetEvent: (_) async => remoteEvent,
        onDaysForEvent: (_) async => remoteDays,
      );
      final passagesRepo = _FakePassagesRepository(
        onGetPassage: (_) async => remotePassage,
        onUpdatePassage: (_) async => mapSupabaseError(
          Exception('PostgrestException: EXPECTED_AMOUNT_BELOW_RECEIVED'),
        ),
      );
      final passengersRepo = _FakePassengersRepository(
        onListPassengers: (_) async => remotePassengers,
      );

      final container = ProviderContainer(
        overrides: [
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          eventsRepositoryProvider.overrideWith((ref) => eventsRepo),
          passagesRepositoryProvider.overrideWith((ref) => passagesRepo),
          passengersRepositoryProvider.overrideWith((ref) => passengersRepo),
          eventPassagesProvider(remoteEventId).overrideWith((ref) {
            passagesProviderBuilds++;
            return Stream.value([remotePassage]);
          }),
          eventPassengersProvider(remoteEventId).overrideWith((ref) {
            passengersProviderBuilds++;
            return Stream.value(remotePassengers);
          }),
          eventEffectiveAccessProvider(
            remoteEventId,
          ).overrideWith((ref) => _remoteAccess(eventId: remoteEventId)),
        ],
      );
      addTearDown(container.dispose);

      final subPassages = container.listen(
        eventPassagesProvider(remoteEventId),
        (_, __) {},
      );
      final subPassengers = container.listen(
        eventPassengersProvider(remoteEventId),
        (_, __) {},
      );
      addTearDown(subPassages.close);
      addTearDown(subPassengers.close);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: PassageFormPage(
              eventId: remoteEventId,
              passageId: remotePassageId,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Comprador Remoto'),
        'Edição Rejeitada Financeiramente',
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

      expect(passagesRepo.updateCalls, 1);
      expect(
        find.textContaining('valor esperado abaixo do total já recebido'),
        findsOneWidget,
      );

      // Fecha diálogo/mensagem se aberto em modal ou snackbar e confirma preservação do formulário.
      expect(
        find.widgetWithText(TextField, 'Edição Rejeitada Financeiramente'),
        findsOneWidget,
      );
      expect(passagesProviderBuilds, 1);
      expect(passengersProviderBuilds, 1);
    },
  );

  testWidgets(
    '11/12. erro de integridade COLO vindo do backend exibe mensagem amigável e preserva formulário',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final eventsRepo = _FakeEventsRepository(
        onGetEvent: (_) async => remoteEvent,
        onDaysForEvent: (_) async => remoteDays,
      );
      final passagesRepo = _FakePassagesRepository(
        onGetPassage: (_) async => remotePassage,
        onUpdatePassage: (_) async => mapSupabaseError(
          Exception('PostgrestException: RESPONSIBLE_MISSING_COLO_DAYS'),
        ),
      );
      final passengersRepo = _FakePassengersRepository(
        onListPassengers: (_) async => remotePassengers,
      );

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
            home: PassageFormPage(
              eventId: remoteEventId,
              passageId: remotePassageId,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Comprador Remoto'),
        'Edição Rejeitada Colo',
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

      expect(passagesRepo.updateCalls, 1);
      expect(
        find.textContaining(
          'dias de transporte do Colo devem estar nos dias do responsável',
        ),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(TextField, 'Edição Rejeitada Colo'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    '7. ajudante autorizado com edit_passages edita sem controles de pagamento ou comprovantes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final eventsRepo = _FakeEventsRepository(
        onGetEvent: (_) async => remoteEvent,
        onDaysForEvent: (_) async => remoteDays,
      );
      final passagesRepo = _FakePassagesRepository(
        onGetPassage: (_) async => remotePassage,
      );
      final passengersRepo = _FakePassengersRepository(
        onListPassengers: (_) async => remotePassengers,
      );

      final helperAccess = _remoteAccess(
        eventId: remoteEventId,
        isAdmin: false,
        assignments: const [
          AccessAssignment(
            id: 'a-helper-edit',
            congregationId: 'cong-1',
            userId: 'user-remote-1',
            role: EventAccessRole.coordinatorHelper,
            scopeKind: AssignmentScopeKind.selectedEvents,
            eventIds: [remoteEventId],
            permissions: {
              SctPermission.viewPassages: true,
              SctPermission.editPassages: true,
            },
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            eventsRepositoryProvider.overrideWith((ref) => eventsRepo),
            passagesRepositoryProvider.overrideWith((ref) => passagesRepo),
            passengersRepositoryProvider.overrideWith((ref) => passengersRepo),
            eventEffectiveAccessProvider(
              remoteEventId,
            ).overrideWith((ref) => helperAccess),
          ],
          child: const MaterialApp(
            home: PassageFormPage(
              eventId: remoteEventId,
              passageId: remotePassageId,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Edição permitida, mas sem alteração de pagamentos nem comprovantes.
      expect(
        find.widgetWithText(FilledButton, 'Salvar alterações'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('passage-paid-money-field')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('passage-remote-receipts-notice')),
        findsOneWidget,
      );
      expect(find.text('Anexar arquivo'), findsNothing);
      expect(find.text('Tirar foto'), findsNothing);
      expect(
        find.textContaining('O valor já recebido não é alterado aqui'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    '9. revalidação no salvamento bloqueia chamada à RPC quando canEditPassages é revogado',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final allowEdit = StateProvider<bool>((ref) => true);

      final eventsRepo = _FakeEventsRepository(
        onGetEvent: (_) async => remoteEvent,
        onDaysForEvent: (_) async => remoteDays,
      );
      final passagesRepo = _FakePassagesRepository(
        onGetPassage: (_) async => remotePassage,
      );
      final passengersRepo = _FakePassengersRepository(
        onListPassengers: (_) async => remotePassengers,
      );

      final container = ProviderContainer(
        overrides: [
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          eventsRepositoryProvider.overrideWith((ref) => eventsRepo),
          passagesRepositoryProvider.overrideWith((ref) => passagesRepo),
          passengersRepositoryProvider.overrideWith((ref) => passengersRepo),
          eventEffectiveAccessProvider(remoteEventId).overrideWith((ref) {
            final allowed = ref.watch(allowEdit);
            return _remoteAccess(
              eventId: remoteEventId,
              isAdmin: allowed,
              assignments: allowed
                  ? const []
                  : const [
                      AccessAssignment(
                        id: 'a-cap',
                        congregationId: 'cong-1',
                        userId: 'user-remote-1',
                        role: EventAccessRole.busCaptain,
                        scopeKind: AssignmentScopeKind.selectedEvents,
                        eventIds: [remoteEventId],
                        authorizedVehicleIds: ['veh-1'],
                      ),
                    ],
            );
          }),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: PassageFormPage(
              eventId: remoteEventId,
              passageId: remotePassageId,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Revoga permissão antes de salvar -> tela bloqueia imediatamente e RPC nunca é chamada.
      container.read(allowEdit.notifier).state = false;
      await tester.pumpAndSettle();

      expect(find.text('Sem permissão para editar passagens'), findsOneWidget);
      expect(passagesRepo.updateCalls, 0);
    },
  );

  testWidgets(
    'edição remota mostra loading antes de concluir sem falso Passagem não encontrada',
    (tester) async {
      final passageCompleter = Completer<PassageGroup?>();
      final eventsRepo = _FakeEventsRepository(
        onGetEvent: (_) async => remoteEvent,
        onDaysForEvent: (_) async => remoteDays,
      );
      final passagesRepo = _FakePassagesRepository(
        onGetPassage: (_) => passageCompleter.future,
      );
      final passengersRepo = _FakePassengersRepository(
        onListPassengers: (_) async => remotePassengers,
      );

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
            home: PassageFormPage(
              eventId: remoteEventId,
              passageId: remotePassageId,
            ),
          ),
        ),
      );

      await tester.pump();
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('Passagem não encontrada'), findsNothing);

      passageCompleter.complete(null);
      await tester.pumpAndSettle();

      expect(find.text('Passagem não encontrada'), findsOneWidget);
    },
  );

  testWidgets('edição remota exibe erro explícito quando getPassage falha', (
    tester,
  ) async {
    final eventsRepo = _FakeEventsRepository(
      onGetEvent: (_) async => remoteEvent,
      onDaysForEvent: (_) async => remoteDays,
    );
    final passagesRepo = _FakePassagesRepository(
      onGetPassage: (_) async => throw Exception('network failure'),
    );
    final passengersRepo = _FakePassengersRepository(
      onListPassengers: (_) async => const [],
    );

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
          home: PassageFormPage(
            eventId: remoteEventId,
            passageId: remotePassageId,
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('Erro ao carregar passagem'), findsOneWidget);
    expect(find.text('Tentar novamente'), findsOneWidget);
    expect(find.text('Passagem não encontrada'), findsNothing);
  });

  testWidgets('4. criação remota carrega o formulário autorizado', (
    tester,
  ) async {
    final eventsRepo = _FakeEventsRepository(
      onGetEvent: (_) async => remoteEvent,
      onDaysForEvent: (_) async => remoteDays,
    );
    final passagesRepo = _FakePassagesRepository(
      onGetPassage: (_) async => null,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          eventsRepositoryProvider.overrideWith((ref) => eventsRepo),
          passagesRepositoryProvider.overrideWith((ref) => passagesRepo),
          eventEffectiveAccessProvider(
            remoteEventId,
          ).overrideWith((ref) => _remoteAccess(eventId: remoteEventId)),
        ],
        child: const MaterialApp(home: PassageFormPage(eventId: remoteEventId)),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('Cadastro remoto em preparação'), findsNothing);
    expect(find.text('Nova passagem'), findsOneWidget);
    expect(find.byKey(const ValueKey('passage-create-business-date')), findsOneWidget);
    expect(passagesRepo.createCalls, 0);
  });

  testWidgets(
    '2/3/9. autorização fail-closed bloqueia loading, erro e ausência de canEditPassages sem chamar RPC',
    (tester) async {
      final passagesRepo = _FakePassagesRepository(
        onGetPassage: (_) async => remotePassage,
      );

      // 1. Loading
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            passagesRepositoryProvider.overrideWith((ref) => passagesRepo),
            eventEffectiveAccessProvider(remoteEventId).overrideWith(
              (ref) => _remoteAccess(
                eventId: remoteEventId,
                loadState: AuthorizationLoadState.loading,
              ),
            ),
          ],
          child: const MaterialApp(
            home: PassageFormPage(
              eventId: remoteEventId,
              passageId: remotePassageId,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(passagesRepo.getPassageCalls, 0);
      expect(passagesRepo.updateCalls, 0);

      // 2. Erro de autorização
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            passagesRepositoryProvider.overrideWith((ref) => passagesRepo),
            eventEffectiveAccessProvider(remoteEventId).overrideWith(
              (ref) => _remoteAccess(
                eventId: remoteEventId,
                loadState: AuthorizationLoadState.error,
                errorMessage: 'Falha ao hidratar permissões.',
              ),
            ),
          ],
          child: const MaterialApp(
            home: PassageFormPage(
              eventId: remoteEventId,
              passageId: remotePassageId,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Permissões indisponíveis'), findsOneWidget);
      expect(passagesRepo.getPassageCalls, 0);
      expect(passagesRepo.updateCalls, 0);

      // 3. Autenticado porém sem canEditPassages (ex.: apenas capitão de veículo)
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            passagesRepositoryProvider.overrideWith((ref) => passagesRepo),
            eventEffectiveAccessProvider(remoteEventId).overrideWith(
              (ref) => _remoteAccess(
                eventId: remoteEventId,
                isAdmin: false,
                assignments: const [
                  AccessAssignment(
                    id: 'a-1',
                    congregationId: 'cong-1',
                    userId: 'user-remote-1',
                    role: EventAccessRole.busCaptain,
                    scopeKind: AssignmentScopeKind.selectedEvents,
                    eventIds: [remoteEventId],
                    authorizedVehicleIds: ['veh-1'],
                  ),
                ],
              ),
            ),
          ],
          child: const MaterialApp(
            home: PassageFormPage(
              eventId: remoteEventId,
              passageId: remotePassageId,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Sem permissão para editar passagens'), findsOneWidget);
      expect(passagesRepo.getPassageCalls, 0);
      expect(passagesRepo.updateCalls, 0);
    },
  );

  testWidgets(
    '14. erro remoto ao carregar evento não faz fallback para LocalAppStore',
    (tester) async {
      final localStore = LocalAppStore();
      final eventsRepo = _FakeEventsRepository(
        onGetEvent: (_) async => throw Exception('supabase timeout'),
        onDaysForEvent: (_) async => remoteDays,
      );
      final passagesRepo = _FakePassagesRepository(
        onGetPassage: (_) async => remotePassage,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            localStoreProvider.overrideWith((ref) => localStore),
            eventsRepositoryProvider.overrideWith((ref) => eventsRepo),
            passagesRepositoryProvider.overrideWith((ref) => passagesRepo),
            eventEffectiveAccessProvider(
              SeedData.eventId,
            ).overrideWith((ref) => _remoteAccess(eventId: SeedData.eventId)),
          ],
          child: const MaterialApp(
            home: PassageFormPage(
              eventId: SeedData.eventId,
              passageId: 'pass-1',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Erro ao carregar dados do evento'), findsOneWidget);
      expect(find.text('Tentar novamente'), findsOneWidget);
      expect(passagesRepo.getPassageCalls, 0);
    },
  );

  testWidgets(
    'PassagesTab remoto lê providers remotos, respeita canEditPassages e oculta pagamento/exclusão',
    (tester) async {
      final localStore = LocalAppStore();
      expect(localStore.user, isNull);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            localStoreProvider.overrideWith((ref) => localStore),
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

      expect(find.text('Comprador Remoto'), findsOneWidget);
      expect(find.byTooltip('Editar passagem'), findsOneWidget);
      expect(find.byTooltip('Financeiro da passagem'), findsOneWidget);
      expect(find.text('Excluir passagem'), findsNothing);
      expect(find.text('Nova passagem'), findsOneWidget);
    },
  );

  testWidgets(
    '15. preservação do comportamento local: adicionar/remover draft_N e salvar edição local normalmente',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final localStore = LocalAppStore();
      localStore.signIn(name: 'Carlos', role: UserRole.coordinator);
      final spyPassagesRepo = _SpyLocalPassagesRepository(localStore);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            localStoreProvider.overrideWith((ref) => localStore),
            passagesRepositoryProvider.overrideWith((ref) => spyPassagesRepo),
          ],
          child: const MaterialApp(
            home: PassageFormPage(
              eventId: SeedData.eventId,
              passageId: 'pass-1',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final initialDeleteButtons = find.byTooltip('Remover passageiro');
      final initialCount = tester.widgetList(initialDeleteButtons).length;

      final addPassengerBtn = find.widgetWithText(FilledButton, 'Passageiro');
      await tester.scrollUntilVisible(
        addPassengerBtn,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.widget<FilledButton>(addPassengerBtn).onPressed, isNotNull);
      await tester.tap(addPassengerBtn);
      await tester.pumpAndSettle();

      final afterAddButtons = find.byTooltip('Remover passageiro');
      final afterAddCount = tester.widgetList(afterAddButtons).length;
      expect(afterAddCount, initialCount + 1);

      // Remove o último passageiro (rascunho não persistido draft_N).
      await tester.scrollUntilVisible(
        afterAddButtons.last,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(afterAddButtons.last);
      await tester.pumpAndSettle();

      expect(
        tester.widgetList(find.byTooltip('Remover passageiro')).length,
        initialCount,
      );
      expect(find.text('Remoção indisponível'), findsNothing);
      expect(spyPassagesRepo.removePassengerCalls, 0);

      // Salva edição local e confirma persistência via LocalPassagesRepository.
      final saveBtn = find.widgetWithText(FilledButton, 'Salvar alterações');
      await tester.scrollUntilVisible(
        saveBtn,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(spyPassagesRepo.updateCalls, 1);
    },
  );
}
