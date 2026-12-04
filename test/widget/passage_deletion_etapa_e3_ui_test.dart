import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/permission_resolver.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:transport_logistics/features/event/tabs/passages_tab.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<LocalAppStore> pumpTab(
    WidgetTester tester,
    LocalAppStore store, {
    BackendMode mode = BackendMode.local,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWith((ref) => store),
          backendModeProvider.overrideWith((ref) => mode),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          home: Scaffold(body: PassagesTab(eventId: SeedData.eventId)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return store;
  }

  LocalAppStore signedStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    return store;
  }

  ({String passageId, String aId, String bId}) createClean(
    LocalAppStore store, {
    int paidCents = 0,
  }) {
    final before = store
        .passagesForEvent(SeedData.eventId)
        .map((p) => p.id)
        .toSet();
    expect(
      store
          .createPassage(
            eventId: SeedData.eventId,
            buyerName: 'Comprador UI E3',
            paidCents: paidCents,
            method: PaymentMethod.pix,
            passengers: const [
              PassengerDraft(
                name: 'Nestor UI E3',
                category: PassengerCategory.adult,
                dayIds: ['day-1'],
              ),
              PassengerDraft(
                name: 'Creusa UI E3',
                category: PassengerCategory.adult,
                dayIds: ['day-1'],
              ),
            ],
            paymentAllocations: paidCents > 0
                ? const [
                    PaymentAllocationSpec(
                      passengerDraftIndex: 0,
                      dayId: 'day-1',
                      amountCents: 5000,
                    ),
                  ]
                : null,
            confirmBypass: true,
          )
          .ok,
      isTrue,
    );
    final passage = store
        .passagesForEvent(SeedData.eventId)
        .firstWhere((p) => !before.contains(p.id));
    return (
      passageId: passage.id,
      aId: passage.passengerIds[0],
      bId: passage.passengerIds[1],
    );
  }

  Future<void> openActionsForBuyer(WidgetTester tester, String buyer) async {
    final title = find.text(buyer);
    expect(title, findsWidgets);
    await tester.ensureVisible(title.first);
    await tester.tap(title.first);
    await tester.pumpAndSettle();
  }

  testWidgets('confirmação obrigatória e cancelamento não altera dados', (
    tester,
  ) async {
    final store = signedStore();
    final created = createClean(store);
    await pumpTab(tester, store);

    await openActionsForBuyer(tester, 'Comprador UI E3');
    await tester.tap(find.text('Excluir passagem'));
    await tester.pumpAndSettle();

    expect(find.text('Excluir passagem'), findsWidgets);
    expect(
      find.textContaining('Tem certeza de que deseja excluir esta passagem'),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(TextButton, 'Cancelar').last);
    await tester.pumpAndSettle();

    expect(store.passageById(created.passageId), isNotNull);
    expect(store.passengerById(created.aId), isNotNull);
  });

  testWidgets('confirma exclusão e remove da lista', (tester) async {
    final store = signedStore();
    final created = createClean(store, paidCents: 5000);
    final financeBefore = store.financeSummary(SeedData.eventId);
    await pumpTab(tester, store);

    expect(find.text('Comprador UI E3'), findsOneWidget);

    await openActionsForBuyer(tester, 'Comprador UI E3');
    await tester.tap(find.text('Excluir passagem').last);
    await tester.pumpAndSettle();

    // Confirma no diálogo (FilledButton).
    await tester.tap(find.widgetWithText(FilledButton, 'Excluir passagem'));
    await tester.pumpAndSettle();

    expect(store.passageById(created.passageId), isNull);
    expect(find.text('Comprador UI E3'), findsNothing);
    expect(store.eventById(SeedData.eventId), isNotNull);
    expect(
      store.financeSummary(SeedData.eventId).paidCents,
      financeBefore.paidCents - 5000,
    );
  });

  testWidgets('bloqueio por alocação ativa sem confirmação destrutiva', (
    tester,
  ) async {
    final store = signedStore();
    await pumpTab(tester, store);

    await openActionsForBuyer(tester, 'Ana Silva');
    await tester.tap(find.text('Excluir passagem'));
    await tester.pumpAndSettle();

    expect(find.text('Exclusão bloqueada'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Excluir passagem'), findsNothing);
    expect(store.passageById('pass-1'), isNotNull);
  });

  testWidgets('modo Supabase oferece ações autorizadas na UI', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final remoteEvent = TransportEvent(
      id: SeedData.eventId,
      theme: 'Evento Remoto E3',
      kind: EventKind.circuitAssembly,
      lifecycle: EventLifecycle.open,
      startDate: DateTime(2026, 8, 15),
      endDate: DateTime(2026, 8, 16),
      dailyFareCents: 5000,
    );
    final remotePassage = PassageGroup(
      id: 'pass-remote-e3',
      eventId: SeedData.eventId,
      buyerName: 'Comprador UI E3',
      passengerIds: const ['pax-remote-e3'],
      paidCents: 0,
      paymentMethod: PaymentMethod.pix,
      createdAt: DateTime(2026, 7, 1),
    );
    const remotePassenger = Passenger(
      id: 'pax-remote-e3',
      eventId: SeedData.eventId,
      passageId: 'pass-remote-e3',
      name: 'Nestor UI E3',
      category: PassengerCategory.adult,
      dayIds: ['day-1'],
    );
    const resolver = PermissionResolver();
    final remoteAccess = EventEffectiveAccess(
      eventId: SeedData.eventId,
      loadState: AuthorizationLoadState.ready,
      isRemote: true,
      context: const AuthorizationContext(
        userId: 'user-remote-e3',
        congregationId: 'cong-1',
        isEnvironmentAdmin: true,
        isCongregationMember: true,
        membershipActive: true,
        eventCongregationIds: {SeedData.eventId: 'cong-1'},
      ),
      resolver: resolver,
    );

    // Sem store.user: autorização e dados vêm exclusivamente dos providers remotos.
    final emptyLocalStore = LocalAppStore();
    expect(emptyLocalStore.user, isNull);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          localStoreProvider.overrideWith((ref) => emptyLocalStore),
          eventEffectiveAccessProvider(
            SeedData.eventId,
          ).overrideWith((ref) => remoteAccess),
          eventDetailProvider(
            SeedData.eventId,
          ).overrideWith((ref) async => remoteEvent),
          eventPassagesProvider(
            SeedData.eventId,
          ).overrideWith((ref) => Stream.value([remotePassage])),
          eventPassengersProvider(
            SeedData.eventId,
          ).overrideWith((ref) => Stream.value(const [remotePassenger])),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          home: const Scaffold(body: PassagesTab(eventId: SeedData.eventId)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Listagem remota exibe a passagem autorizada e o controle de edição,
    // mantendo exclusão, pagamento e criação ocultos/bloqueados.
    expect(find.text('Comprador UI E3'), findsOneWidget);
    expect(find.text('Nestor UI E3'), findsOneWidget);
    expect(find.byTooltip('Editar passagem'), findsOneWidget);
    expect(find.text('Excluir passagem'), findsNothing);
    expect(find.text('Registrar pagamento'), findsNothing);
    expect(find.text('Nova passagem'), findsOneWidget);
    expect(find.byTooltip('Financeiro da passagem'), findsOneWidget);
  });
}
