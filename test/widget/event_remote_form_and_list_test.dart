import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/auth_mode.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/permission_resolver.dart';
import 'package:transport_logistics/domain/authorization/sct_permission.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/events_repository.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:transport_logistics/features/events/event_form_page.dart';
import 'package:transport_logistics/features/events/events_page.dart';

class _CreateCall {
  final String theme;
  final EventKind kind;
  final DateTime start;
  final DateTime end;
  final int dailyFareCents;
  final int minimumPayingAge;

  const _CreateCall({
    required this.theme,
    required this.kind,
    required this.start,
    required this.end,
    required this.dailyFareCents,
    required this.minimumPayingAge,
  });
}

class _FakeRemoteEventsRepository implements EventsRepository {
  List<TransportEvent> events;
  final Map<String, List<EventDay>> daysByEvent;
  Future<StoreResult> Function(_CreateCall call)? onCreate;
  Future<StoreResult> Function(TransportEvent event)? onUpdate;

  final List<_CreateCall> createCalls = [];
  final List<TransportEvent> updateCalls = [];
  int watchEventsCount = 0;
  int getEventCount = 0;
  int daysForEventCount = 0;

  _FakeRemoteEventsRepository({
    List<TransportEvent>? events,
    Map<String, List<EventDay>>? daysByEvent,
    this.onCreate,
    this.onUpdate,
  }) : events = List<TransportEvent>.from(events ?? const []),
       daysByEvent = daysByEvent ?? {};

  @override
  Future<List<TransportEvent>> listEvents({bool includeDeleted = false}) async {
    return List<TransportEvent>.unmodifiable(events);
  }

  @override
  Stream<List<TransportEvent>> watchEvents({bool includeDeleted = false}) {
    watchEventsCount++;
    return Stream.value(List<TransportEvent>.unmodifiable(events));
  }

  @override
  Future<TransportEvent?> getEvent(
    String id, {
    bool includeDeleted = false,
  }) async {
    getEventCount++;
    for (final e in events) {
      if (e.id == id) return e;
    }
    return null;
  }

  @override
  Future<List<EventDay>> daysForEvent(String eventId) async {
    daysForEventCount++;
    return daysByEvent[eventId] ?? const [];
  }

  @override
  Future<StoreResult> createEvent({
    required String theme,
    required EventKind kind,
    required DateTime start,
    required DateTime end,
    required int dailyFareCents,
    int minimumPayingAge = 6,
    DateTime? passageDeadline,
    DateTime? preliminaryListDeadline,
    DateTime? finalListDeadline,
  }) async {
    final call = _CreateCall(
      theme: theme,
      kind: kind,
      start: start,
      end: end,
      dailyFareCents: dailyFareCents,
      minimumPayingAge: minimumPayingAge,
    );
    createCalls.add(call);
    if (onCreate != null) {
      return onCreate!(call);
    }
    const newId = 'evt-remote-created';
    events = [
      ...events,
      TransportEvent(
        id: newId,
        theme: theme,
        kind: kind,
        lifecycle: EventLifecycle.open,
        startDate: start,
        endDate: end,
        dailyFareCents: dailyFareCents,
        minimumPayingAge: minimumPayingAge,
      ),
    ];
    return const StoreResult.ok(newId);
  }

  @override
  Future<StoreResult> updateEvent(TransportEvent event) async {
    updateCalls.add(event);
    if (onUpdate != null) {
      return onUpdate!(event);
    }
    events = [for (final e in events) e.id == event.id ? event : e];
    return const StoreResult.ok();
  }

  final List<String> impactCalls = [];
  final List<String> deleteCalls = [];
  Future<EventDeletionImpact> Function(String eventId)? onDescribeImpact;
  Future<StoreResult> Function(String id, bool confirmed)? onDelete;

  @override
  Future<EventDeletionImpact> describeDeletionImpact(String eventId) async {
    impactCalls.add(eventId);
    if (onDescribeImpact != null) {
      return onDescribeImpact!(eventId);
    }
    final ev = events.where((e) => e.id == eventId).firstOrNull;
    return EventDeletionImpact(
      eventTheme: ev?.theme ?? '',
      passengerCount: 3,
      passageCount: 2,
      vehicleCount: 1,
      allocationCount: 2,
      checkInCount: 1,
      paidCents: 15000,
      hasFinancialRecords: true,
      paymentCount: 2,
      receiptCount: 1,
      staffCount: 3,
    );
  }

  @override
  Future<StoreResult> deleteEvent(String id, {bool confirmed = false}) async {
    deleteCalls.add(id);
    if (onDelete != null) {
      return onDelete!(id, confirmed);
    }
    events = [
      for (final e in events)
        if (e.id != id) e,
    ];
    return const StoreResult.ok();
  }

  @override
  Future<List<EventStaffMember>> getEventTeam(String eventId) async => const [];

  @override
  Future<StoreResult> updateStaffPermissions(
    String eventId,
    String userId,
    Map<String, bool> permissions,
  ) async => const StoreResult.error('não usado');

  @override
  Future<StoreResult> removeEventStaff(String eventId, String userId) async =>
      const StoreResult.error('não usado');

  @override
  Future<StoreResult> updateCheckInSettings({
    required String eventId,
    required bool captainCheckinEnabled,
    required bool helperCheckinEnabled,
  }) async => const StoreResult.error('não usado');
}

class _CountingHydrationNotifier extends AuthorizationHydrationNotifier {
  final AuthorizationSnapshot initialSnapshot;
  int refreshCalls = 0;

  _CountingHydrationNotifier(this.initialSnapshot);

  @override
  AuthorizationSnapshot build() => initialSnapshot;

  @override
  Future<void> refresh() async {
    refreshCalls++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const congId = 'cong-1';
  const eventAId = 'evt-a';
  const eventBId = 'evt-b';

  final eventA = TransportEvent(
    id: eventAId,
    theme: 'Congresso Remoto A',
    kind: EventKind.regionalConvention,
    lifecycle: EventLifecycle.inProgress,
    startDate: DateTime(2026, 10, 10),
    endDate: DateTime(2026, 10, 12),
    dailyFareCents: 4500,
    minimumPayingAge: 6,
    captainCheckinEnabled: false,
    helperCheckinEnabled: true,
  );

  final eventB = TransportEvent(
    id: eventBId,
    theme: 'Assembleia Remota B',
    kind: EventKind.circuitAssembly,
    lifecycle: EventLifecycle.open,
    startDate: DateTime(2026, 11, 1),
    endDate: DateTime(2026, 11, 2),
    dailyFareCents: 3000,
  );

  AuthorizationSnapshot adminSnapshot() => const AuthorizationSnapshot(
    loadState: AuthorizationLoadState.ready,
    context: AuthorizationContext(
      userId: 'admin-1',
      congregationId: congId,
      isEnvironmentAdmin: true,
      isCongregationMember: true,
      membershipActive: true,
      eventCongregationIds: {eventAId: congId, eventBId: congId},
    ),
  );

  AuthorizationSnapshot coordinatorASnapshot() => const AuthorizationSnapshot(
    loadState: AuthorizationLoadState.ready,
    context: AuthorizationContext(
      userId: 'coord-a',
      congregationId: congId,
      isEnvironmentAdmin: false,
      isCongregationMember: true,
      membershipActive: true,
      assignments: [
        AccessAssignment(
          id: 'assign-a',
          userId: 'coord-a',
          congregationId: congId,
          scopeKind: AssignmentScopeKind.specificEvent,
          eventIds: [eventAId],
          role: EventAccessRole.coordinator,
        ),
      ],
      eventCongregationIds: {eventAId: congId, eventBId: congId},
    ),
  );

  AuthorizationSnapshot helperSnapshot() => const AuthorizationSnapshot(
    loadState: AuthorizationLoadState.ready,
    context: AuthorizationContext(
      userId: 'helper-1',
      congregationId: congId,
      isEnvironmentAdmin: false,
      isCongregationMember: true,
      membershipActive: true,
      assignments: [
        AccessAssignment(
          id: 'assign-h',
          userId: 'helper-1',
          congregationId: congId,
          scopeKind: AssignmentScopeKind.specificEvent,
          eventIds: [eventAId],
          role: EventAccessRole.coordinatorHelper,
          permissions: {SctPermission.editPassages: true},
        ),
      ],
      eventCongregationIds: {eventAId: congId, eventBId: congId},
    ),
  );

  Finder themeFieldFinder() => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.labelText == 'Tema do evento',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Etapa C.1 — Eventos remotos (criação, edição e autorização)', () {
    testWidgets(
      '1 e 6 e 8) Admin autorizado cria evento via EventsRepository sem escrita local e atualiza lista e autorização',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = LocalAppStore(applyOperationalSeed: false);
        final repo = _FakeRemoteEventsRepository(events: [eventA]);
        final hydration = _CountingHydrationNotifier(adminSnapshot());

        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              localStoreProvider.overrideWith((ref) => store),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              eventsRepositoryProvider.overrideWithValue(repo),
              authorizationHydrationProvider.overrideWith(() => hydration),
            ],
            child: MaterialApp(theme: AppTheme.light, home: const EventsPage()),
          ),
        );
        await tester.pumpAndSettle();

        // Admin vê FAB de criação e edição, mas NÃO vê exclusão remota.
        expect(find.byKey(const Key('events-fab-new')), findsOneWidget);
        expect(find.byTooltip('Editar evento'), findsOneWidget);
        expect(find.byTooltip('Excluir evento'), findsNothing);

        final initialWatches = repo.watchEventsCount;

        await tester.tap(find.byKey(const Key('events-fab-new')));
        await tester.pumpAndSettle();

        expect(find.text('Novo evento'), findsOneWidget);
        await tester.enterText(themeFieldFinder(), 'Congresso Novo Remoto');
        await tester.enterText(
          find.byKey(const ValueKey('money-cents-field')),
          '5500',
        );
        await tester.pump();

        final createBtn = find.widgetWithText(FilledButton, 'Criar evento');
        await tester.ensureVisible(createBtn);
        await tester.tap(createBtn);
        await tester.pumpAndSettle();

        // Chamou apenas o repositório remoto, sem tocar no LocalAppStore.
        expect(repo.createCalls, hasLength(1));
        expect(repo.createCalls.single.theme, 'Congresso Novo Remoto');
        expect(repo.createCalls.single.dailyFareCents, 5500);
        expect(store.listEvents(), isEmpty);

        // Lista recarregada e autorização re-hidratada.
        expect(repo.watchEventsCount, greaterThan(initialWatches));
        expect(hydration.refreshCalls, 1);
        expect(find.text('Congresso Novo Remoto'), findsOneWidget);
      },
    );

    testWidgets(
      '2) Usuário sem autorização administrativa (Coordenador e Ajudante) não vê FAB e é bloqueado ao abrir criação',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        for (final snapshot in [coordinatorASnapshot(), helperSnapshot()]) {
          final storeList = LocalAppStore(applyOperationalSeed: false);
          // Mesmo com store.user coordenador, modo remoto não deve usá-lo.
          storeList.signIn(name: 'Local Coord', role: UserRole.coordinator);
          await storeList.flushPersist();

          final repo = _FakeRemoteEventsRepository(events: [eventA, eventB]);
          await tester.pumpWidget(
            ProviderScope(
              key: UniqueKey(),
              overrides: [
                localStoreProvider.overrideWith((ref) => storeList),
                backendModeProvider.overrideWith((ref) => BackendMode.supabase),
                authModeProvider.overrideWith((ref) => AuthMode.supabase),
                eventsRepositoryProvider.overrideWithValue(repo),
                authorizationHydrationProvider.overrideWith(
                  () => _CountingHydrationNotifier(snapshot),
                ),
              ],
              child: MaterialApp(
                theme: AppTheme.light,
                home: const EventsPage(),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('events-fab-new')), findsNothing);

          // Acesso direto ao EventFormPage em modo criação é bloqueado.
          final storeForm = LocalAppStore(applyOperationalSeed: false);
          storeForm.signIn(name: 'Local Coord', role: UserRole.coordinator);
          await storeForm.flushPersist();
          await tester.pumpWidget(
            ProviderScope(
              key: UniqueKey(),
              overrides: [
                localStoreProvider.overrideWith((ref) => storeForm),
                backendModeProvider.overrideWith((ref) => BackendMode.supabase),
                authModeProvider.overrideWith((ref) => AuthMode.supabase),
                eventsRepositoryProvider.overrideWithValue(repo),
                authorizationHydrationProvider.overrideWith(
                  () => _CountingHydrationNotifier(snapshot),
                ),
              ],
              child: MaterialApp(
                theme: AppTheme.light,
                home: const EventFormPage(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('Sem permissão para criar eventos'), findsOneWidget);
          expect(
            find.widgetWithText(FilledButton, 'Criar evento'),
            findsNothing,
          );
          expect(repo.createCalls, isEmpty);
          expect(storeForm.listEvents(), isEmpty);
        }
      },
    );

    testWidgets(
      '3, 6 e 8) Coordenador autorizado edita apenas seu evento, preserva campos não editados e atualiza lista, detalhe e dias',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = LocalAppStore(applyOperationalSeed: false);
        final repo = _FakeRemoteEventsRepository(
          events: [eventA, eventB],
          daysByEvent: {
            eventAId: [
              EventDay(
                id: 'd1',
                eventId: eventAId,
                date: DateTime(2026, 10, 10),
                label: 'Dia 1',
              ),
            ],
          },
        );

        late ProviderContainer container;
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              localStoreProvider.overrideWith((ref) => store),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              eventsRepositoryProvider.overrideWithValue(repo),
              authorizationHydrationProvider.overrideWith(
                () => _CountingHydrationNotifier(coordinatorASnapshot()),
              ),
            ],
            child: Consumer(
              builder: (context, ref, _) {
                container = ProviderScope.containerOf(context);
                // Observa detalhe e dias para validar invalidação após edição.
                ref.watch(eventDetailProvider(eventAId));
                ref.watch(eventDaysProvider(eventAId));
                return MaterialApp(
                  theme: AppTheme.light,
                  home: const EventsPage(),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Coordenador do Evento A vê exatamente 1 botão editar (apenas no Evento A), sem FAB e sem excluir.
        expect(find.byKey(const Key('events-fab-new')), findsNothing);
        expect(find.byTooltip('Editar evento'), findsOneWidget);
        expect(find.byTooltip('Excluir evento'), findsNothing);

        final watchesBefore = repo.watchEventsCount;
        final detailReadsBefore = repo.getEventCount;
        final daysReadsBefore = repo.daysForEventCount;

        await tester.tap(find.byTooltip('Editar evento'));
        await tester.pumpAndSettle();

        expect(find.text('Editar evento'), findsOneWidget);
        await tester.enterText(themeFieldFinder(), 'Congresso A Editado');
        await tester.pump();

        final saveBtn = find.widgetWithText(FilledButton, 'Salvar alterações');
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        expect(repo.updateCalls, hasLength(1));
        final updated = repo.updateCalls.single;
        expect(updated.id, eventAId);
        expect(updated.theme, 'Congresso A Editado');
        // Campos não editados pelo formulário preservados integralmente:
        expect(updated.lifecycle, EventLifecycle.inProgress);
        expect(updated.captainCheckinEnabled, isFalse);
        expect(updated.helperCheckinEnabled, isTrue);
        expect(store.listEvents(), isEmpty);

        // Lista, detalhe e dias invalidados e recarregados.
        expect(repo.watchEventsCount, greaterThan(watchesBefore));
        expect(repo.getEventCount, greaterThan(detailReadsBefore));
        expect(repo.daysForEventCount, greaterThan(daysReadsBefore));
        expect(find.text('Congresso A Editado'), findsOneWidget);
        expect(
          container.read(eventDetailProvider(eventAId)).value?.theme,
          'Congresso A Editado',
        );
      },
    );

    testWidgets(
      '4) Usuário sem autorização no evento não vê editar e é bloqueado ao abrir EventFormPage(existing)',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final repo = _FakeRemoteEventsRepository(events: [eventA, eventB]);

        // Ajudante não tem canManageEvent em nenhum evento.
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              localStoreProvider.overrideWith(
                (ref) => LocalAppStore(applyOperationalSeed: false),
              ),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              eventsRepositoryProvider.overrideWithValue(repo),
              authorizationHydrationProvider.overrideWith(
                () => _CountingHydrationNotifier(helperSnapshot()),
              ),
            ],
            child: MaterialApp(theme: AppTheme.light, home: const EventsPage()),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byTooltip('Editar evento'), findsNothing);

        // Coordenador do Evento A tentando abrir edição do Evento B -> bloqueado.
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              localStoreProvider.overrideWith(
                (ref) => LocalAppStore(applyOperationalSeed: false),
              ),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              eventsRepositoryProvider.overrideWithValue(repo),
              authorizationHydrationProvider.overrideWith(
                () => _CountingHydrationNotifier(coordinatorASnapshot()),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.light,
              home: EventFormPage(existing: eventB),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Sem permissão para editar este evento'),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(FilledButton, 'Salvar alterações'),
          findsNothing,
        );
        expect(repo.updateCalls, isEmpty);
      },
    );

    testWidgets(
      '5) Carregamento, erro e ausência de AuthMode.supabase bloqueiam criação e edição (fail-closed)',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        Future<LocalAppStore> localCoordStore() async {
          final s = LocalAppStore(applyOperationalSeed: false);
          s.signIn(name: 'Local Coord', role: UserRole.coordinator);
          await s.flushPersist();
          return s;
        }

        final repo = _FakeRemoteEventsRepository(events: [eventA]);

        // Loading na listagem e no formulário
        final s1 = await localCoordStore();
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              localStoreProvider.overrideWith((ref) => s1),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              eventsRepositoryProvider.overrideWithValue(repo),
              authorizationHydrationProvider.overrideWith(
                () => _CountingHydrationNotifier(
                  const AuthorizationSnapshot(
                    loadState: AuthorizationLoadState.loading,
                  ),
                ),
              ),
            ],
            child: MaterialApp(theme: AppTheme.light, home: const EventsPage()),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(find.byKey(const Key('events-fab-new')), findsNothing);
        expect(find.byTooltip('Editar evento'), findsNothing);

        final s2 = await localCoordStore();
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              localStoreProvider.overrideWith((ref) => s2),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              eventsRepositoryProvider.overrideWithValue(repo),
              authorizationHydrationProvider.overrideWith(
                () => _CountingHydrationNotifier(
                  const AuthorizationSnapshot(
                    loadState: AuthorizationLoadState.loading,
                  ),
                ),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.light,
              home: EventFormPage(existing: eventA),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(
          find.widgetWithText(FilledButton, 'Salvar alterações'),
          findsNothing,
        );

        // Error na criação e edição
        final s3 = await localCoordStore();
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              localStoreProvider.overrideWith((ref) => s3),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              eventsRepositoryProvider.overrideWithValue(repo),
              authorizationHydrationProvider.overrideWith(
                () => _CountingHydrationNotifier(
                  const AuthorizationSnapshot(
                    loadState: AuthorizationLoadState.error,
                    errorMessage: 'Falha ao hidratar permissões.',
                  ),
                ),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.light,
              home: const EventFormPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Permissões indisponíveis'), findsOneWidget);
        expect(find.widgetWithText(FilledButton, 'Criar evento'), findsNothing);

        // BackendMode.supabase sem AuthMode.supabase -> fail-closed
        final s4 = await localCoordStore();
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              localStoreProvider.overrideWith((ref) => s4),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              authModeProvider.overrideWith((ref) => AuthMode.local),
              eventsRepositoryProvider.overrideWithValue(repo),
            ],
            child: MaterialApp(theme: AppTheme.light, home: const EventsPage()),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('events-fab-new')), findsNothing);
        expect(find.byTooltip('Editar evento'), findsNothing);
      },
    );

    testWidgets(
      '7) Erro do servidor não fecha o formulário, preserva dados digitados e não invalida providers',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = LocalAppStore(applyOperationalSeed: false);
        final repo = _FakeRemoteEventsRepository(
          events: [eventA],
          onUpdate: (_) async => const StoreResult.error(
            'Não é possível reduzir o período: existem passageiros vinculados aos dias removidos.',
          ),
        );

        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              localStoreProvider.overrideWith((ref) => store),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              eventsRepositoryProvider.overrideWithValue(repo),
              authorizationHydrationProvider.overrideWith(
                () => _CountingHydrationNotifier(coordinatorASnapshot()),
              ),
            ],
            child: MaterialApp(
              navigatorKey: navKey,
              theme: AppTheme.light,
              home: const EventsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final watchesBefore = repo.watchEventsCount;
        await tester.tap(find.byTooltip('Editar evento'));
        await tester.pumpAndSettle();

        await tester.enterText(themeFieldFinder(), 'Alteração Preservada');
        await tester.pump();

        final saveBtn = find.widgetWithText(FilledButton, 'Salvar alterações');
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        // Continua no formulário com texto preservado e exibe erro.
        expect(find.byType(EventFormPage), findsOneWidget);
        expect(
          find.textContaining('Não é possível reduzir o período'),
          findsOneWidget,
        );
        final field = tester.widget<TextField>(themeFieldFinder());
        expect(field.controller?.text, 'Alteração Preservada');
        // Não invalidou o catálogo em erro e não gravou no store local.
        expect(repo.watchEventsCount, watchesBefore);
        expect(store.listEvents(), isEmpty);
      },
    );

    testWidgets('duplo clique e saída durante envio remoto são bloqueados', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1280, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final completer = Completer<StoreResult>();
      final repo = _FakeRemoteEventsRepository(
        events: [eventA],
        onCreate: (_) => completer.future,
      );
      final navKey = GlobalKey<NavigatorState>();

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            authModeProvider.overrideWith((ref) => AuthMode.supabase),
            eventsRepositoryProvider.overrideWithValue(repo),
            authorizationHydrationProvider.overrideWith(
              () => _CountingHydrationNotifier(adminSnapshot()),
            ),
          ],
          child: MaterialApp(
            navigatorKey: navKey,
            theme: AppTheme.light,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<bool>(
                      builder: (_) => const EventFormPage(),
                    ),
                  ),
                  child: const Text('Abrir'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Abrir'));
      await tester.pumpAndSettle();

      await tester.enterText(themeFieldFinder(), 'Evento Em Voo');
      await tester.pump();

      final createBtn = find.widgetWithText(FilledButton, 'Criar evento');
      await tester.ensureVisible(createBtn);
      await tester.tap(createBtn);
      await tester.pump();
      await tester.tap(createBtn, warnIfMissed: false);
      await tester.pump();

      expect(repo.createCalls, hasLength(1));

      // Tentativa de voltar durante o envio é bloqueada pelo PopScope.
      await navKey.currentState!.maybePop();
      await tester.pump();
      expect(find.byType(EventFormPage), findsOneWidget);

      completer.complete(const StoreResult.ok('evt-created-ok'));
      await tester.pumpAndSettle();
      expect(find.byType(EventFormPage), findsNothing);
    });

    testWidgets(
      'revalidação antes do envio bloqueia mutação se permissão expirar antes do clique',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        var allowEdit = true;
        final repo = _FakeRemoteEventsRepository(events: [eventA]);
        const resolver = PermissionResolver();

        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              eventsRepositoryProvider.overrideWithValue(repo),
              eventEffectiveAccessProvider(eventAId).overrideWith(
                (ref) => EventEffectiveAccess(
                  eventId: eventAId,
                  loadState: allowEdit
                      ? AuthorizationLoadState.ready
                      : AuthorizationLoadState.error,
                  isRemote: true,
                  context: allowEdit
                      ? coordinatorASnapshot().effectiveContext
                      : const AuthorizationContext(),
                  resolver: resolver,
                  errorMessage: allowEdit
                      ? null
                      : 'Sessão de autorização revogada.',
                ),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.light,
              home: EventFormPage(existing: eventA),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Revoga permissão e invalida o provider sem sair do formulário.
        allowEdit = false;
        final container = ProviderScope.containerOf(
          tester.element(find.byType(EventFormPage)),
        );
        container.invalidate(eventEffectiveAccessProvider(eventAId));

        final saveBtn = find.widgetWithText(FilledButton, 'Salvar alterações');
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        expect(repo.updateCalls, isEmpty);
        expect(find.text('Permissões indisponíveis'), findsOneWidget);
      },
    );

    testWidgets(
      '9) Modo local continua criando e editando eventos via LocalAppStore como antes',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = LocalAppStore();
        store.signIn(name: 'Carlos', role: UserRole.coordinator);
        final beforeCount = store.listEvents().length;

        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [localStoreProvider.overrideWith((ref) => store)],
            child: MaterialApp(theme: AppTheme.light, home: const EventsPage()),
          ),
        );
        await tester.pumpAndSettle();

        // Local mantém FAB, editar e excluir.
        expect(find.byKey(const Key('events-fab-new')), findsOneWidget);
        expect(find.byTooltip('Editar evento'), findsWidgets);
        expect(find.byTooltip('Excluir evento'), findsWidgets);

        await tester.tap(find.byKey(const Key('events-fab-new')));
        await tester.pumpAndSettle();

        await tester.enterText(themeFieldFinder(), 'Evento Local C1');
        await tester.pump();

        final createBtn = find.widgetWithText(FilledButton, 'Criar evento');
        await tester.ensureVisible(createBtn);
        await tester.tap(createBtn);
        await tester.pumpAndSettle();

        expect(store.listEvents().length, beforeCount + 1);
        expect(
          store.listEvents().any((e) => e.theme == 'Evento Local C1'),
          isTrue,
        );
      },
    );
  });

  group('Etapa C.2 — Arquivamento remoto de eventos em EventsPage', () {
    Widget buildRemoteEventsPage({
      required _FakeRemoteEventsRepository repo,
      required AuthorizationSnapshot snapshot,
      LocalAppStore? localStore,
      _CountingHydrationNotifier? hydration,
    }) {
      final store = localStore ?? LocalAppStore(applyOperationalSeed: false);
      final notifier = hydration ?? _CountingHydrationNotifier(snapshot);
      return ProviderScope(
        key: UniqueKey(),
        overrides: [
          localStoreProvider.overrideWith((ref) => store),
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          authModeProvider.overrideWith((ref) => AuthMode.supabase),
          eventsRepositoryProvider.overrideWithValue(repo),
          authorizationHydrationProvider.overrideWith(() => notifier),
        ],
        child: MaterialApp(theme: AppTheme.light, home: const EventsPage()),
      );
    }

    testWidgets(
      'C2-1) Visibilidade: Admin vê Arquivar evento em todos; Coordenador só no seu; Ajudante/loading/error ocultam; sem Excluir físico',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        // 1. Admin vê Arquivar evento nos 2 cards e nunca vê ícone de lixeira
        final repo = _FakeRemoteEventsRepository(events: [eventA, eventB]);
        await tester.pumpWidget(
          buildRemoteEventsPage(repo: repo, snapshot: adminSnapshot()),
        );
        await tester.pumpAndSettle();

        expect(find.byTooltip('Arquivar evento'), findsNWidgets(2));
        expect(find.byIcon(Icons.archive_outlined), findsNWidgets(2));
        expect(find.byIcon(Icons.delete_outline), findsNothing);

        // 2. Coordenador do eventA vê Arquivar apenas no eventA
        await tester.pumpWidget(
          buildRemoteEventsPage(repo: repo, snapshot: coordinatorASnapshot()),
        );
        await tester.pumpAndSettle();

        expect(find.byTooltip('Arquivar evento'), findsOneWidget);
        expect(
          find.byKey(const Key('event-action-delete-$eventAId')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('event-action-delete-$eventBId')),
          findsNothing,
        );

        // 3. Ajudante não vê Arquivar em nenhum evento
        await tester.pumpWidget(
          buildRemoteEventsPage(repo: repo, snapshot: helperSnapshot()),
        );
        await tester.pumpAndSettle();
        expect(find.byTooltip('Arquivar evento'), findsNothing);

        // 4. Loading e error ocultam Arquivar (fail-closed)
        for (final state in const [
          AuthorizationLoadState.loading,
          AuthorizationLoadState.error,
        ]) {
          await tester.pumpWidget(
            buildRemoteEventsPage(
              repo: repo,
              snapshot: AuthorizationSnapshot(
                loadState: state,
                errorMessage: 'Falha de autorização',
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.byTooltip('Arquivar evento'),
            findsNothing,
            reason: 'state=$state',
          );
        }
      },
    );

    testWidgets(
      'C2-2) Arquivamento remoto exibe impacto real, impede duplo envio, invalida providers e atualiza hidratação após sucesso sem escrita local',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final localStore = LocalAppStore(applyOperationalSeed: false);
        final archiveCompleter = Completer<StoreResult>();
        final hydration = _CountingHydrationNotifier(coordinatorASnapshot());
        final repo = _FakeRemoteEventsRepository(events: [eventA, eventB]);
        repo.onDelete = (id, confirmed) {
          expect(confirmed, isTrue);
          return archiveCompleter.future.then((res) {
            if (res.ok) {
              repo.events = [
                for (final e in repo.events)
                  if (e.id != id) e,
              ];
            }
            return res;
          });
        };

        await tester.pumpWidget(
          buildRemoteEventsPage(
            repo: repo,
            snapshot: coordinatorASnapshot(),
            localStore: localStore,
            hydration: hydration,
          ),
        );
        await tester.pumpAndSettle();

        final container = ProviderScope.containerOf(
          tester.element(find.byType(EventsPage)),
        );
        // Pré-aquece detail e days para comprovar invalidação pós-sucesso.
        await container.read(eventDetailProvider(eventAId).future);
        await container.read(eventDaysProvider(eventAId).future);
        final watchBefore = repo.watchEventsCount;
        final getBefore = repo.getEventCount;
        final daysBefore = repo.daysForEventCount;

        await tester.tap(
          find.byKey(const Key('event-action-delete-$eventAId')),
        );
        await tester.pumpAndSettle();

        // Diálogo exibe impacto real vindo da RPC e explica preservação do histórico.
        expect(find.text('Arquivar evento'), findsWidgets);
        expect(
          find.textContaining('nenhum registro será apagado'),
          findsOneWidget,
        );
        expect(find.text('• 3 passageiro(s)'), findsOneWidget);
        expect(find.text('• 1 veículo(s)'), findsOneWidget);
        expect(find.text('• 2 passagens registradas'), findsOneWidget);
        expect(find.text('• 2 alocação(ões)'), findsOneWidget);
        expect(find.text('• 1 check-in(s)'), findsOneWidget);
        expect(find.textContaining('2 pagamento(s)'), findsOneWidget);
        expect(find.text('• 1 comprovante(s)'), findsOneWidget);
        expect(find.text('• 3 membro(s) de equipe'), findsOneWidget);
        expect(
          find.byKey(const Key('event-archive-financial-notice')),
          findsOneWidget,
        );
        expect(repo.impactCalls, [eventAId]);

        // Tenta acionar confirmação duas vezes enquanto a RPC está em voo.
        final confirmBtn = find.byKey(
          const Key('event-archive-confirm-button'),
        );
        await tester.tap(confirmBtn);
        await tester.pump();
        await tester.tap(confirmBtn, warnIfMissed: false);
        await tester.pump();

        expect(repo.deleteCalls, [eventAId]);
        expect(hydration.refreshCalls, 0);

        // Conclui com sucesso remoto.
        archiveCompleter.complete(const StoreResult.ok());
        await tester.pumpAndSettle();

        expect(repo.watchEventsCount, greaterThan(watchBefore));
        expect(hydration.refreshCalls, 1);
        expect(find.text('Congresso Remoto A'), findsNothing);
        expect(find.text('Assembleia Remota B'), findsOneWidget);
        expect(localStore.listEvents(includeDeleted: true), isEmpty);

        // Releitura confirma invalidação de detail e days.
        await container.read(eventDetailProvider(eventAId).future);
        await container.read(eventDaysProvider(eventAId).future);
        expect(repo.getEventCount, greaterThan(getBefore));
        expect(repo.daysForEventCount, greaterThan(daysBefore));
      },
    );

    testWidgets(
      'C2-3) Falha do servidor no arquivamento mantém o evento na lista, exibe erro e não invalida providers',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final hydration = _CountingHydrationNotifier(adminSnapshot());
        final repo = _FakeRemoteEventsRepository(events: [eventA]);
        repo.onDelete = (_, __) async =>
            const StoreResult.error('Sem permissão para esta operação.');

        await tester.pumpWidget(
          buildRemoteEventsPage(
            repo: repo,
            snapshot: adminSnapshot(),
            hydration: hydration,
          ),
        );
        await tester.pumpAndSettle();

        final watchBefore = repo.watchEventsCount;

        await tester.tap(
          find.byKey(const Key('event-action-delete-$eventAId')),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('event-archive-confirm-button')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('event-archive-submit-error')),
          findsOneWidget,
        );
        expect(find.text('Sem permissão para esta operação.'), findsOneWidget);
        expect(hydration.refreshCalls, 0);
        expect(repo.watchEventsCount, watchBefore);

        // Fecha o diálogo e confirma que o evento segue intacto na tela.
        await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
        await tester.pumpAndSettle();

        expect(find.text('Congresso Remoto A'), findsOneWidget);
      },
    );

    testWidgets(
      'C2-4) Erro na consulta de impacto bloqueia confirmação de arquivamento',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final repo = _FakeRemoteEventsRepository(events: [eventA]);
        repo.onDescribeImpact = (_) async =>
            throw Exception('PERMISSION_DENIED');

        await tester.pumpWidget(
          buildRemoteEventsPage(repo: repo, snapshot: adminSnapshot()),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('event-action-delete-$eventAId')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('event-archive-load-error')),
          findsOneWidget,
        );
        final confirmButton = tester.widget<FilledButton>(
          find.byKey(const Key('event-archive-confirm-button')),
        );
        expect(confirmButton.onPressed, isNull);
        expect(repo.deleteCalls, isEmpty);
      },
    );

    testWidgets(
      'C2-5) Regressão modo local: exclusão local preserva diálogo Excluir evento e LocalAppStore',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = LocalAppStore(applyOperationalSeed: false);
        store.signIn(name: 'Carlos', role: UserRole.coordinator);
        final created = store.createEvent(
          theme: 'Evento Local Para Excluir',
          kind: EventKind.other,
          start: DateTime(2027, 6, 1),
          end: DateTime(2027, 6, 1),
          dailyFareCents: 2000,
        );
        expect(created.ok, isTrue);
        await store.flushPersist();

        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [localStoreProvider.overrideWith((ref) => store)],
            child: MaterialApp(theme: AppTheme.light, home: const EventsPage()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byTooltip('Excluir evento'), findsOneWidget);
        expect(find.byTooltip('Arquivar evento'), findsNothing);

        await tester.tap(find.byTooltip('Excluir evento'));
        await tester.pumpAndSettle();

        expect(find.text('Excluir evento'), findsOneWidget);
        await tester.tap(find.widgetWithText(FilledButton, 'Excluir'));
        await tester.pumpAndSettle();

        expect(store.listEvents(), isEmpty);
      },
    );
  });
}
