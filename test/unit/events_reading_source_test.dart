import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/config/supabase_client.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/repositories/supabase_events_repository.dart';
import 'package:transport_logistics/data/repositories/unavailable_events_repository.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/events_repository.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:go_router/go_router.dart';
import 'package:transport_logistics/features/event/event_detail_page.dart';
import 'package:transport_logistics/features/events/events_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const remoteTheme = 'Congresso somente remoto';

  test('modo local lê os eventos do LocalAppStore', () async {
    final store = LocalAppStore();
    final container = ProviderContainer(
      overrides: [localStoreProvider.overrideWith((ref) => store)],
    );
    addTearDown(container.dispose);

    final repo = container.read(eventsRepositoryProvider);
    final events = await repo.listEvents();
    expect(events.map((e) => e.theme), store.listEvents().map((e) => e.theme));
    expect(events, isNotEmpty);
  });

  test('modo Supabase usa SupabaseEventsRepository e não o store', () {
    final store = LocalAppStore();
    final container = ProviderContainer(
      overrides: [
        localStoreProvider.overrideWith((ref) => store),
        backendModeProvider.overrideWith((ref) => BackendMode.supabase),
        supabaseClientProvider.overrideWith(
          (ref) =>
              SupabaseClient('https://example.supabase.co', 'public-anon-key'),
        ),
      ],
    );
    addTearDown(container.dispose);

    expect(
      container.read(eventsRepositoryProvider),
      isA<SupabaseEventsRepository>(),
    );
  });

  test('sem cliente remoto a listagem falha e não lê o seed', () async {
    final store = LocalAppStore();
    final container = ProviderContainer(
      overrides: [
        localStoreProvider.overrideWith((ref) => store),
        backendModeProvider.overrideWith((ref) => BackendMode.supabase),
        supabaseClientProvider.overrideWith((ref) => null),
      ],
    );
    addTearDown(container.dispose);

    final repo = container.read(eventsRepositoryProvider);
    expect(repo, isA<UnavailableEventsRepository>());
    await expectLater(repo.listEvents(), throwsA(isA<StateError>()));
    expect(store.listEvents(), isNotEmpty);
  });

  test('store sem seed não traz o evento de demonstração', () {
    final seeded = LocalAppStore();
    final remoteSession = LocalAppStore(applyOperationalSeed: false);
    expect(seeded.listEvents(), isNotEmpty);
    expect(remoteSession.listEvents(), isEmpty);
  });

  testWidgets('falha remota não mostra o evento local', (tester) async {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    final localTheme = store.listEvents().first.theme;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWith((ref) => store),
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          eventsRepositoryProvider.overrideWith(
            (ref) => _ScriptedEventsRepository(error: StateError('rede')),
          ),
        ],
        child: const MaterialApp(home: EventsPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(localTheme), findsNothing);
    expect(find.textContaining('leitura no Supabase falhou'), findsOneWidget);
  });

  testWidgets('lista remota mostra só o repositório Supabase', (tester) async {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    final localTheme = store.listEvents().first.theme;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWith((ref) => store),
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          eventsRepositoryProvider.overrideWith(
            (ref) => _ScriptedEventsRepository(
              events: [
                TransportEvent(
                  id: 'remote-1',
                  theme: remoteTheme,
                  kind: EventKind.other,
                  lifecycle: EventLifecycle.open,
                  startDate: DateTime(2026, 5, 1),
                  endDate: DateTime(2026, 5, 2),
                  dailyFareCents: 3500,
                ),
              ],
            ),
          ),
        ],
        child: const MaterialApp(home: EventsPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(remoteTheme), findsOneWidget);
    expect(find.text(localTheme), findsNothing);
    expect(find.text('—'), findsWidgets);
  });

  test('detalhe local continua no repositório do store', () async {
    final store = LocalAppStore();
    final container = ProviderContainer(
      overrides: [localStoreProvider.overrideWith((ref) => store)],
    );
    addTearDown(container.dispose);
    final event = store.listEvents().first;
    final repo = container.read(eventsRepositoryProvider);
    final loaded = await repo.getEvent(event.id);
    final days = await repo.daysForEvent(event.id);
    expect(loaded?.theme, event.theme);
    expect(days, isNotEmpty);
    expect(days.map((d) => d.eventId).toSet(), {event.id});
  });

  testWidgets('detalhe local mostra o tema e um dia do store', (tester) async {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    final event = store.listEvents().first;
    final dayLabel = store.daysForEvent(event.id).first.label;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MaterialApp(home: EventDetailPage(eventId: event.id)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(event.theme), findsWidgets);
    expect(find.textContaining(dayLabel), findsWidgets);
  });

  testWidgets('detalhe remoto usa evento e dias do repositório', (
    tester,
  ) async {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    final localTheme = store.listEvents().first.theme;
    final localDay = store
        .daysForEvent(store.listEvents().first.id)
        .first
        .label;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWith((ref) => store),
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          eventsRepositoryProvider.overrideWith(
            (ref) => _ScriptedEventsRepository(
              events: [
                TransportEvent(
                  id: 'remote-1',
                  theme: remoteTheme,
                  kind: EventKind.other,
                  lifecycle: EventLifecycle.open,
                  startDate: DateTime(2026, 5, 1),
                  endDate: DateTime(2026, 5, 2),
                  dailyFareCents: 3500,
                ),
              ],
              days: [
                EventDay(
                  id: 'd2',
                  eventId: 'remote-1',
                  date: DateTime(2026, 5, 2),
                  label: 'Dia remoto 2',
                ),
                EventDay(
                  id: 'd1',
                  eventId: 'remote-1',
                  date: DateTime(2026, 5, 1),
                  label: 'Dia remoto 1',
                ),
              ],
            ),
          ),
        ],
        child: const MaterialApp(home: EventDetailPage(eventId: 'remote-1')),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(remoteTheme), findsOneWidget);
    expect(find.textContaining('Dia remoto 2'), findsOneWidget);
    expect(find.textContaining('Dia remoto 1'), findsOneWidget);
    expect(find.text(localTheme), findsNothing);
    expect(find.textContaining(localDay), findsNothing);
  });

  testWidgets('falha do detalhe remoto não mostra o evento local', (
    tester,
  ) async {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    final localTheme = store.listEvents().first.theme;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWith((ref) => store),
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          eventsRepositoryProvider.overrideWith(
            (ref) => _ScriptedEventsRepository(error: StateError('rede')),
          ),
        ],
        child: const MaterialApp(home: EventDetailPage(eventId: 'remote-1')),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(localTheme), findsNothing);
    expect(
      find.textContaining('Não foi possível ler o evento'),
      findsOneWidget,
    );
  });

  testWidgets('falha dos dias remotos não usa dias locais', (tester) async {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    final localDay = store
        .daysForEvent(store.listEvents().first.id)
        .first
        .label;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWith((ref) => store),
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          eventsRepositoryProvider.overrideWith(
            (ref) => _ScriptedEventsRepository(
              events: [
                TransportEvent(
                  id: 'remote-1',
                  theme: remoteTheme,
                  kind: EventKind.other,
                  lifecycle: EventLifecycle.open,
                  startDate: DateTime(2026, 5, 1),
                  endDate: DateTime(2026, 5, 2),
                  dailyFareCents: 3500,
                ),
              ],
              daysError: StateError('dias'),
            ),
          ),
        ],
        child: const MaterialApp(home: EventDetailPage(eventId: 'remote-1')),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(remoteTheme), findsOneWidget);
    expect(find.textContaining('Não foi possível ler os dias'), findsOneWidget);
    expect(find.textContaining(localDay), findsNothing);
  });

  testWidgets('evento remoto inexistente não usa o store', (tester) async {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    final localTheme = store.listEvents().first.theme;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWith((ref) => store),
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          eventsRepositoryProvider.overrideWith(
            (ref) => _ScriptedEventsRepository(),
          ),
        ],
        child: const MaterialApp(home: EventDetailPage(eventId: 'ausente')),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Evento não encontrado'), findsOneWidget);
    expect(find.text(localTheme), findsNothing);
  });

  testWidgets('evento remoto sem dias mostra estado vazio', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          eventsRepositoryProvider.overrideWith(
            (ref) => _ScriptedEventsRepository(
              events: [
                TransportEvent(
                  id: 'remote-1',
                  theme: remoteTheme,
                  kind: EventKind.other,
                  lifecycle: EventLifecycle.open,
                  startDate: DateTime(2026, 5, 1),
                  endDate: DateTime(2026, 5, 1),
                  dailyFareCents: 0,
                ),
              ],
            ),
          ),
        ],
        child: const MaterialApp(home: EventDetailPage(eventId: 'remote-1')),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Nenhum dia cadastrado'), findsOneWidget);
    expect(find.textContaining('Não foi possível'), findsNothing);
  });

  testWidgets('a listagem abre o detalhe com o id remoto', (tester) async {
    final store = LocalAppStore();
    final router = GoRouter(
      initialLocation: '/events',
      routes: [
        GoRoute(path: '/events', builder: (_, __) => const EventsPage()),
        GoRoute(
          path: '/events/:id',
          builder: (_, state) =>
              EventDetailPage(eventId: state.pathParameters['id']!),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWith((ref) => store),
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          eventsRepositoryProvider.overrideWith(
            (ref) => _ScriptedEventsRepository(
              events: [
                TransportEvent(
                  id: 'remote-9',
                  theme: remoteTheme,
                  kind: EventKind.other,
                  lifecycle: EventLifecycle.open,
                  startDate: DateTime(2026, 6, 1),
                  endDate: DateTime(2026, 6, 1),
                  dailyFareCents: 1000,
                ),
              ],
              days: [
                EventDay(
                  id: 'day-9',
                  eventId: 'remote-9',
                  date: DateTime(2026, 6, 1),
                  label: 'Dia do id remoto',
                ),
              ],
            ),
          ),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(remoteTheme));
    await tester.pumpAndSettle();

    expect(find.textContaining('Dia do id remoto'), findsOneWidget);
    expect(find.text(store.listEvents().first.theme), findsNothing);
  });

  testWidgets('detalhe sem cliente remoto não usa o store', (tester) async {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    final localTheme = store.listEvents().first.theme;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWith((ref) => store),
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          supabaseClientProvider.overrideWith((ref) => null),
        ],
        child: const MaterialApp(home: EventDetailPage(eventId: 'qualquer')),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(localTheme), findsNothing);
    expect(
      find.textContaining('Não foi possível ler o evento'),
      findsOneWidget,
    );
  });
}

class _ScriptedEventsRepository implements EventsRepository {
  _ScriptedEventsRepository({
    this.events = const [],
    this.days = const [],
    this.error,
    this.daysError,
  });

  final List<TransportEvent> events;
  final List<EventDay> days;
  final Object? error;
  final Object? daysError;

  @override
  Future<List<TransportEvent>> listEvents({bool includeDeleted = false}) async {
    if (error != null) throw error!;
    return events;
  }

  @override
  Stream<List<TransportEvent>> watchEvents({bool includeDeleted = false}) {
    if (error != null) return Stream.error(error!);
    return Stream.value(events);
  }

  @override
  Future<TransportEvent?> getEvent(
    String id, {
    bool includeDeleted = false,
  }) async {
    if (error != null) throw error!;
    for (final event in events) {
      if (event.id == id) return event;
    }
    return null;
  }

  @override
  Future<List<EventDay>> daysForEvent(String eventId) async {
    if (daysError != null) throw daysError!;
    return days.where((day) => day.eventId == eventId).toList();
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
    return const StoreResult.error('não usado');
  }

  @override
  Future<StoreResult> updateEvent(TransportEvent event) async {
    return const StoreResult.error('não usado');
  }

  @override
  Future<EventDeletionImpact> describeDeletionImpact(String eventId) {
    throw UnimplementedError();
  }

  @override
  Future<StoreResult> deleteEvent(String id, {bool confirmed = false}) async {
    return const StoreResult.error('não usado');
  }

  @override
  Future<List<EventStaffMember>> getEventTeam(String eventId) async => const [];

  @override
  Future<StoreResult> updateStaffPermissions(
    String eventId,
    String userId,
    Map<String, bool> permissions,
  ) async {
    return const StoreResult.error('não usado');
  }

  @override
  Future<StoreResult> removeEventStaff(String eventId, String userId) async {
    return const StoreResult.error('não usado');
  }

  @override
  Future<StoreResult> updateCheckInSettings({
    required String eventId,
    required bool captainCheckinEnabled,
    required bool helperCheckinEnabled,
  }) async {
    return const StoreResult.error('não usado');
  }
}
