import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/repositories/unavailable_operational_repositories.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/permission_resolver.dart';
import 'package:transport_logistics/domain/authorization/sct_permission.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/passages_repository.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:transport_logistics/features/event/tabs/passages_tab.dart';

class _FakeRemotePassagesRepository implements PassagesRepository {
  final Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  Function(String passageId)?
  onDeletePassage;

  final List<String> deleteCalls = <String>[];

  _FakeRemotePassagesRepository({this.onDeletePassage});

  @override
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  deletePassage({required String passageId}) async {
    deleteCalls.add(passageId);
    if (onDeletePassage != null) {
      return onDeletePassage!(passageId);
    }
    return (
      result: const StoreResult.ok('Passagem excluída com sucesso.'),
      orphanReceiptCandidates: const <String>[],
    );
  }

  @override
  Future<List<PassageGroup>> listPassages(String eventId) async => const [];

  @override
  Future<PassageGroup?> getPassage(String id) async => null;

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
  }) async => const StoreResult.error('not used');

  @override
  Future<StoreResult> updatePassage({
    required String passageId,
    required String eventId,
    required String buyerName,
    required PaymentMethod method,
    required List<PassengerDraft> passengers,
    List<String>? receiptPaths,
  }) async => const StoreResult.error('not used');

  @override
  Future<StoreResult> addPayment({
    required String passageId,
    required int extraCents,
    required PaymentMethod method,
    String? receiptNote,
    String? receiptPath,
    String? receiptFileName,
    CivilDate? paymentDate,
    String? payerId,
    String? payerNameSnapshot,
    List<PaymentAllocationSpec>? paymentAllocations,
  }) async => const StoreResult.error('not used');

  @override
  Future<StoreResult> addPassenger({
    required String passageId,
    required PassengerDraft newPassenger,
  }) async => const StoreResult.error('not used');

  @override
  Future<StoreResult> addPassengerAndPayment({
    required String passageId,
    required PassengerDraft newPassenger,
    required int extraCents,
    required PaymentMethod method,
    String? receiptNote,
    String? receiptPath,
    String? receiptFileName,
    CivilDate? paymentDate,
    String? payerId,
    String? payerNameSnapshot,
    List<PaymentAllocationSpec>? paymentAllocations,
  }) async => const StoreResult.error('not used');

  @override
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  removePassengerFromPassage({
    required String passageId,
    required String passengerId,
  }) async => (
    result: const StoreResult.error('not used'),
    orphanReceiptCandidates: const <String>[],
  );

  @override
  Stream<List<PassageGroup>> watchPassages(String eventId) =>
      const Stream.empty();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const eventId = '11111111-1111-4111-8111-111111111111';
  const congId = '22222222-2222-4222-8222-222222222222';
  const passageId = '33333333-3333-4333-8333-333333333333';
  const pax1Id = '44444444-4444-4444-8444-444444444444';
  const pax2Id = '55555555-5555-4555-8555-555555555555';
  const dayId = '66666666-6666-4666-8666-666666666666';
  const vehicleId = '77777777-7777-4777-8777-777777777777';
  const resolver = PermissionResolver();

  final remoteEvent = TransportEvent(
    id: eventId,
    theme: 'Assembleia Remota B283B',
    kind: EventKind.circuitAssembly,
    lifecycle: EventLifecycle.open,
    startDate: DateTime(2026, 8, 15),
    endDate: DateTime(2026, 8, 16),
    dailyFareCents: 5000,
  );

  final remotePassage = PassageGroup(
    id: passageId,
    eventId: eventId,
    buyerName: 'Comprador Remoto B283B',
    passengerIds: const [pax1Id, pax2Id],
    paidCents: 0,
    paymentMethod: PaymentMethod.pix,
    createdAt: DateTime(2026, 7, 1),
  );

  const remotePassengers = <Passenger>[
    Passenger(
      id: pax1Id,
      eventId: eventId,
      passageId: passageId,
      name: 'Joao Responsavel',
      category: PassengerCategory.adult,
      dayIds: [dayId],
    ),
    Passenger(
      id: pax2Id,
      eventId: eventId,
      passageId: passageId,
      name: 'Lucas Colo',
      category: PassengerCategory.colo,
      dayIds: [dayId],
      responsiblePassengerId: pax1Id,
    ),
  ];

  EventEffectiveAccess buildAccess({
    AuthorizationLoadState loadState = AuthorizationLoadState.ready,
    String? errorMessage,
    bool isEnvironmentAdmin = false,
    List<AccessAssignment> assignments = const [],
  }) {
    return EventEffectiveAccess(
      eventId: eventId,
      loadState: loadState,
      isRemote: true,
      errorMessage: errorMessage,
      context: loadState == AuthorizationLoadState.ready
          ? AuthorizationContext(
              userId: 'user-b283b',
              congregationId: congId,
              isEnvironmentAdmin: isEnvironmentAdmin,
              isCongregationMember: true,
              membershipActive: true,
              assignments: assignments,
              eventCongregationIds: const {eventId: congId},
              vehicleEventIds: const {vehicleId: eventId},
            )
          : const AuthorizationContext(),
      resolver: resolver,
    );
  }

  AccessAssignment eventAssignment(
    EventAccessRole role, {
    Map<SctPermission, bool> permissions = const {},
    List<String> vehicleIds = const [],
  }) {
    return AccessAssignment(
      id: 'assign-${role.name}',
      congregationId: congId,
      userId: 'user-b283b',
      role: role,
      scopeKind: AssignmentScopeKind.specificEvent,
      eventIds: const [eventId],
      authorizedVehicleIds: vehicleIds,
      permissions: permissions,
    );
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('FASE B.2.8.3B — Autorização na interface (PassagesTab remoto)', () {
    Future<void> pumpRemoteTab(
      WidgetTester tester, {
      required EventEffectiveAccess access,
      PassagesRepository? passagesRepo,
      List<PassageGroup>? passages,
      List<Passenger>? passengers,
    }) async {
      await tester.binding.setSurfaceSize(const Size(1280, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final emptyLocalStore = LocalAppStore();
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            localStoreProvider.overrideWith((ref) => emptyLocalStore),
            eventEffectiveAccessProvider(eventId).overrideWith((ref) => access),
            eventDetailProvider(
              eventId,
            ).overrideWith((ref) async => remoteEvent),
            eventPassagesProvider(
              eventId,
            ).overrideWith((ref) => Stream.value(passages ?? [remotePassage])),
            eventPassengersProvider(eventId).overrideWith(
              (ref) => Stream.value(passengers ?? remotePassengers),
            ),
            if (passagesRepo != null)
              passagesRepositoryProvider.overrideWithValue(passagesRepo),
          ],
          child: MaterialApp(
            theme: AppTheme.light,
            darkTheme: AppTheme.dark,
            home: const Scaffold(body: PassagesTab(eventId: eventId)),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('Administrador autorizado visualiza ação Excluir passagem', (
      tester,
    ) async {
      await pumpRemoteTab(
        tester,
        access: buildAccess(isEnvironmentAdmin: true),
      );

      expect(find.text('Comprador Remoto B283B'), findsOneWidget);
      expect(find.byTooltip('Excluir passagem'), findsOneWidget);
    });

    testWidgets('Coordenador autorizado visualiza ação Excluir passagem', (
      tester,
    ) async {
      await pumpRemoteTab(
        tester,
        access: buildAccess(
          assignments: [eventAssignment(EventAccessRole.coordinator)],
        ),
      );

      expect(find.text('Comprador Remoto B283B'), findsOneWidget);
      expect(find.byTooltip('Excluir passagem'), findsOneWidget);
    });

    testWidgets(
      'Ajudante do Coordenador com flag explícita delete_passages visualiza a ação mesmo sem edit_passages',
      (tester) async {
        await pumpRemoteTab(
          tester,
          access: buildAccess(
            assignments: [
              eventAssignment(
                EventAccessRole.coordinatorHelper,
                permissions: const {
                  SctPermission.viewPassages: true,
                  SctPermission.editPassages: false,
                  SctPermission.deletePassages: true,
                },
              ),
            ],
          ),
        );

        expect(find.text('Comprador Remoto B283B'), findsOneWidget);
        expect(find.byTooltip('Excluir passagem'), findsOneWidget);
        expect(find.byTooltip('Editar passagem'), findsNothing);
      },
    );

    testWidgets(
      'Ajudante do Coordenador sem flag delete_passages não visualiza ação Excluir passagem',
      (tester) async {
        await pumpRemoteTab(
          tester,
          access: buildAccess(
            assignments: [
              eventAssignment(
                EventAccessRole.coordinatorHelper,
                permissions: const {
                  SctPermission.viewPassages: true,
                  SctPermission.editPassages: true,
                  SctPermission.deletePassages: false,
                },
              ),
            ],
          ),
        );

        expect(find.text('Comprador Remoto B283B'), findsOneWidget);
        expect(find.byTooltip('Editar passagem'), findsOneWidget);
        expect(find.byTooltip('Excluir passagem'), findsNothing);
      },
    );

    testWidgets('Capitão e Ajudante de veículo não visualizam a ação', (
      tester,
    ) async {
      for (final role in const [
        EventAccessRole.busCaptain,
        EventAccessRole.captainHelper,
      ]) {
        final access = buildAccess(
          assignments: [
            eventAssignment(
              role,
              vehicleIds: const [vehicleId],
              permissions: const {SctPermission.deletePassages: true},
            ),
          ],
        );
        expect(access.canDeletePassages, isFalse);

        await pumpRemoteTab(tester, access: access);

        expect(find.byTooltip('Excluir passagem'), findsNothing);
      }
    });

    testWidgets(
      'estados loading, error e idle bloqueiam a ação de forma fail-closed',
      (tester) async {
        final repo = _FakeRemotePassagesRepository();

        // Loading (não usar pumpAndSettle por causa do CircularProgressIndicator)
        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              eventEffectiveAccessProvider(eventId).overrideWith(
                (ref) => buildAccess(loadState: AuthorizationLoadState.loading),
              ),
              passagesRepositoryProvider.overrideWithValue(repo),
            ],
            child: MaterialApp(
              theme: AppTheme.light,
              home: const Scaffold(body: PassagesTab(eventId: eventId)),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.byTooltip('Excluir passagem'), findsNothing);
        expect(repo.deleteCalls, isEmpty);

        // Error e Idle
        for (final state in const [
          AuthorizationLoadState.error,
          AuthorizationLoadState.idle,
        ]) {
          await pumpRemoteTab(
            tester,
            access: buildAccess(
              loadState: state,
              errorMessage: 'Falha ao carregar permissões.',
            ),
            passagesRepo: repo,
          );
          expect(find.byTooltip('Excluir passagem'), findsNothing);
          expect(find.text('Permissões indisponíveis'), findsOneWidget);
          expect(repo.deleteCalls, isEmpty);
        }
      },
    );
  });

  group('FASE B.2.8.3B — Fluxo de exclusão remota, concorrência e erros', () {
    testWidgets(
      'exibe confirmação antes da RPC (sem valores financeiros) e cancelar não chama o repositório',
      (tester) async {
        final repo = _FakeRemotePassagesRepository();
        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              localStoreProvider.overrideWith((ref) => LocalAppStore()),
              eventEffectiveAccessProvider(eventId).overrideWith(
                (ref) => buildAccess(
                  assignments: [eventAssignment(EventAccessRole.coordinator)],
                ),
              ),
              eventDetailProvider(
                eventId,
              ).overrideWith((ref) async => remoteEvent),
              eventPassagesProvider(
                eventId,
              ).overrideWith((ref) => Stream.value([remotePassage])),
              eventPassengersProvider(
                eventId,
              ).overrideWith((ref) => Stream.value(remotePassengers)),
              passagesRepositoryProvider.overrideWithValue(repo),
            ],
            child: MaterialApp(
              theme: AppTheme.light,
              home: const Scaffold(body: PassagesTab(eventId: eventId)),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Excluir passagem'));
        await tester.pumpAndSettle();

        expect(find.byType(AlertDialog), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining('Comprador Remoto B283B'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining('Joao Responsavel'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining(
              'Pagamentos e comprovantes não são apagados',
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining('R\$'),
          ),
          findsNothing,
        );
        expect(repo.deleteCalls, isEmpty);

        await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
        await tester.pumpAndSettle();

        expect(find.byType(AlertDialog), findsNothing);
        expect(repo.deleteCalls, isEmpty);
        expect(find.text('Comprador Remoto B283B'), findsOneWidget);
      },
    );

    testWidgets(
      'impede duplo envio, desabilita edição/exclusão, exibe progresso e bloqueia saída durante a RPC; após sucesso invalida providers e atualiza lista',
      (tester) async {
        final completer =
            Completer<
              ({StoreResult result, List<String> orphanReceiptCandidates})
            >();
        var currentPassages = <PassageGroup>[remotePassage];
        var currentPassengers = List<Passenger>.of(remotePassengers);
        var passagesReads = 0;
        var passengersReads = 0;

        final repo = _FakeRemotePassagesRepository(
          onDeletePassage: (id) {
            return completer.future;
          },
        );

        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              localStoreProvider.overrideWith((ref) => LocalAppStore()),
              eventEffectiveAccessProvider(
                eventId,
              ).overrideWith((ref) => buildAccess(isEnvironmentAdmin: true)),
              eventDetailProvider(
                eventId,
              ).overrideWith((ref) async => remoteEvent),
              eventPassagesProvider(eventId).overrideWith((ref) {
                passagesReads++;
                return Stream.value(List<PassageGroup>.of(currentPassages));
              }),
              eventPassengersProvider(eventId).overrideWith((ref) {
                passengersReads++;
                return Stream.value(List<Passenger>.of(currentPassengers));
              }),
              passagesRepositoryProvider.overrideWithValue(repo),
            ],
            child: MaterialApp(
              navigatorKey: navKey,
              theme: AppTheme.light,
              home: Builder(
                builder: (ctx) => Scaffold(
                  body: ElevatedButton(
                    onPressed: () {
                      Navigator.of(ctx).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const Scaffold(
                            body: PassagesTab(eventId: eventId),
                          ),
                        ),
                      );
                    },
                    child: const Text('Abrir passagens'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Abrir passagens'));
        await tester.pumpAndSettle();
        expect(find.text('Comprador Remoto B283B'), findsOneWidget);
        expect(passagesReads, 1);
        expect(passengersReads, 1);

        // Abre confirmação e confirma exclusão
        await tester.tap(find.byTooltip('Excluir passagem'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Excluir passagem'));
        await tester.pump();

        // Em andamento: 1 chamada apenas, progresso visível, botões desabilitados, saída bloqueada
        expect(repo.deleteCalls, [passageId]);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        final deleteBtn = tester.widget<IconButton>(
          find.ancestor(
            of: find.byTooltip('Excluir passagem'),
            matching: find.byType(IconButton),
          ),
        );
        expect(deleteBtn.onPressed, isNull);

        final editBtn = tester.widget<IconButton>(
          find.ancestor(
            of: find.byTooltip('Editar passagem'),
            matching: find.byType(IconButton),
          ),
        );
        expect(editBtn.onPressed, isNull);

        // Tenta tocar novamente no botão de exclusão e tenta sair da tela
        await tester.tap(
          find.byTooltip('Excluir passagem'),
          warnIfMissed: false,
        );
        await tester.pump();
        expect(repo.deleteCalls, hasLength(1));

        await navKey.currentState!.maybePop();
        await tester.pump();
        expect(find.byType(PassagesTab), findsOneWidget);

        // Conclui RPC com sucesso e simula backend já sem a passagem
        currentPassages = const [];
        currentPassengers = const [];
        completer.complete((
          result: const StoreResult.ok('Passagem excluída com sucesso.'),
          orphanReceiptCandidates: const <String>[],
        ));
        await tester.pumpAndSettle();

        expect(passagesReads, greaterThan(1));
        expect(passengersReads, greaterThan(1));
        expect(find.text('Comprador Remoto B283B'), findsNothing);
        expect(find.text('Passagem excluída com sucesso.'), findsOneWidget);

        // Após término, voltar volta a ser permitido e remove a tela da pilha
        await navKey.currentState!.maybePop();
        await tester.pumpAndSettle();
        expect(find.byType(PassagesTab), findsNothing);
      },
    );

    testWidgets(
      'erro do servidor (pagamento ou dependência operacional) preserva tela, dados e não invalida providers',
      (tester) async {
        const serverErrors = <String>[
          'Esta passagem possui registros financeiros e não pode ser excluída.',
          'Esta passagem possui registros operacionais vinculados e não pode ser excluída.',
        ];

        for (final errorMsg in serverErrors) {
          var passagesReads = 0;
          var passengersReads = 0;
          final repo = _FakeRemotePassagesRepository(
            onDeletePassage: (_) async => (
              result: StoreResult.error(errorMsg),
              orphanReceiptCandidates: const <String>[],
            ),
          );

          await tester.binding.setSurfaceSize(const Size(1280, 1800));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          await tester.pumpWidget(
            ProviderScope(
              key: UniqueKey(),
              overrides: [
                backendModeProvider.overrideWith((ref) => BackendMode.supabase),
                localStoreProvider.overrideWith((ref) => LocalAppStore()),
                eventEffectiveAccessProvider(
                  eventId,
                ).overrideWith((ref) => buildAccess(isEnvironmentAdmin: true)),
                eventDetailProvider(
                  eventId,
                ).overrideWith((ref) async => remoteEvent),
                eventPassagesProvider(eventId).overrideWith((ref) {
                  passagesReads++;
                  return Stream.value([remotePassage]);
                }),
                eventPassengersProvider(eventId).overrideWith((ref) {
                  passengersReads++;
                  return Stream.value(remotePassengers);
                }),
                passagesRepositoryProvider.overrideWithValue(repo),
              ],
              child: MaterialApp(
                theme: AppTheme.light,
                home: const Scaffold(body: PassagesTab(eventId: eventId)),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byTooltip('Excluir passagem'));
          await tester.pumpAndSettle();
          await tester.tap(
            find.widgetWithText(FilledButton, 'Excluir passagem'),
          );
          await tester.pumpAndSettle();

          expect(repo.deleteCalls, [passageId]);
          expect(find.text(errorMsg), findsOneWidget);
          expect(find.text('Comprador Remoto B283B'), findsOneWidget);
          expect(passagesReads, 1);
          expect(passengersReads, 1);
        }
      },
    );

    testWidgets(
      'revalida autorização imediatamente antes de chamar o repositório (revogação durante confirmação)',
      (tester) async {
        final accessStateProvider = StateProvider<EventEffectiveAccess>(
          (ref) => buildAccess(isEnvironmentAdmin: true),
        );
        final repo = _FakeRemotePassagesRepository();

        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        late WidgetRef capturedRef;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              localStoreProvider.overrideWith((ref) => LocalAppStore()),
              eventEffectiveAccessProvider(
                eventId,
              ).overrideWith((ref) => ref.watch(accessStateProvider)),
              eventDetailProvider(
                eventId,
              ).overrideWith((ref) async => remoteEvent),
              eventPassagesProvider(
                eventId,
              ).overrideWith((ref) => Stream.value([remotePassage])),
              eventPassengersProvider(
                eventId,
              ).overrideWith((ref) => Stream.value(remotePassengers)),
              passagesRepositoryProvider.overrideWithValue(repo),
            ],
            child: MaterialApp(
              theme: AppTheme.light,
              home: Consumer(
                builder: (context, ref, _) {
                  capturedRef = ref;
                  return const Scaffold(body: PassagesTab(eventId: eventId));
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Excluir passagem'));
        await tester.pumpAndSettle();

        // Revoga permissão enquanto o diálogo está aberto
        capturedRef.read(accessStateProvider.notifier).state = buildAccess(
          assignments: [
            eventAssignment(
              EventAccessRole.coordinatorHelper,
              permissions: const {
                SctPermission.viewPassages: true,
                SctPermission.deletePassages: false,
              },
            ),
          ],
        );
        await tester.pump();

        await tester.tap(find.widgetWithText(FilledButton, 'Excluir passagem'));
        await tester.pumpAndSettle();

        expect(repo.deleteCalls, isEmpty);
        expect(find.text('Sem permissão para esta operação.'), findsOneWidget);
      },
    );

    testWidgets(
      'ausência do backend remoto não provoca fallback para LocalAppStore',
      (tester) async {
        final localStore = LocalAppStore();
        localStore.signIn(name: 'Admin Local', role: UserRole.coordinator);
        final localPassagesBefore = localStore
            .passagesForEvent(SeedData.eventId)
            .length;

        await tester.binding.setSurfaceSize(const Size(1280, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              localStoreProvider.overrideWith((ref) => localStore),
              eventEffectiveAccessProvider(
                eventId,
              ).overrideWith((ref) => buildAccess(isEnvironmentAdmin: true)),
              eventDetailProvider(
                eventId,
              ).overrideWith((ref) async => remoteEvent),
              eventPassagesProvider(
                eventId,
              ).overrideWith((ref) => Stream.value([remotePassage])),
              eventPassengersProvider(
                eventId,
              ).overrideWith((ref) => Stream.value(remotePassengers)),
              passagesRepositoryProvider.overrideWithValue(
                const UnavailablePassagesRepository(),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.light,
              home: const Scaffold(body: PassagesTab(eventId: eventId)),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Excluir passagem'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Excluir passagem'));
        await tester.pumpAndSettle();

        expect(find.text('Comprador Remoto B283B'), findsOneWidget);
        expect(
          localStore.passagesForEvent(SeedData.eventId).length,
          localPassagesBefore,
        );
      },
    );

    testWidgets('modo local preserva fluxo de exclusão anterior intacto', (
      tester,
    ) async {
      final store = LocalAppStore();
      store.signIn(name: 'Coordenador Local', role: UserRole.coordinator);
      final beforeIds = store
          .passagesForEvent(SeedData.eventId)
          .map((p) => p.id)
          .toSet();
      expect(
        store
            .createPassage(
              eventId: SeedData.eventId,
              buyerName: 'Comprador Local Preservado',
              paidCents: 0,
              method: PaymentMethod.pix,
              passengers: const [
                PassengerDraft(
                  name: 'Passageiro Local B283B',
                  category: PassengerCategory.adult,
                  dayIds: ['day-1'],
                ),
              ],
              confirmBypass: true,
            )
            .ok,
        isTrue,
      );
      final created = store
          .passagesForEvent(SeedData.eventId)
          .firstWhere((p) => !beforeIds.contains(p.id));

      await tester.binding.setSurfaceSize(const Size(1280, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            backendModeProvider.overrideWith((ref) => BackendMode.local),
            localStoreProvider.overrideWith((ref) => store),
          ],
          child: MaterialApp(
            theme: AppTheme.light,
            home: const Scaffold(body: PassagesTab(eventId: SeedData.eventId)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Comprador Local Preservado'));
      await tester.tap(find.text('Comprador Local Preservado'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Excluir passagem'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Excluir passagem'));
      await tester.pumpAndSettle();

      expect(store.passageById(created.id), isNull);
      expect(find.text('Comprador Local Preservado'), findsNothing);
    });
  });
}
