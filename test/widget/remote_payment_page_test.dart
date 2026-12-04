import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/permission_resolver.dart';
import 'package:transport_logistics/domain/authorization/sct_permission.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/passages_repository.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:transport_logistics/features/event/remote_payment_page.dart';

const eventId = 'evt';
const passageId = 'passage';
const dayId = 'day';
const passengerId = 'pax';

class _Repo implements PassagesRepository, RemotePaymentMaintenance {
  int adds = 0;
  int voids = 0;
  int reconciles = 0;
  int? amount;
  String? payer;
  String? reason;
  List<PaymentAllocationSpec>? specs;
  StoreResult result = const StoreResult.ok();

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
  }) async {
    adds++;
    amount = extraCents;
    payer = payerNameSnapshot;
    specs = paymentAllocations;
    expect(passageId, 'passage');
    expect(receiptPath, isNull);
    expect(paymentDate, isNotNull);
    return result;
  }

  @override
  Future<StoreResult> voidPayment({required String paymentId, required String reason}) async {
    voids++;
    this.reason = reason;
    expect(paymentId, 'active');
    return result;
  }

  @override
  Future<StoreResult> reconcilePaymentAllocations({
    required String paymentId, required List<PaymentAllocationSpec> paymentAllocations,
  }) async {
    reconciles++;
    specs = paymentAllocations;
    expect(paymentId, 'active');
    return result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

EventEffectiveAccess access({bool admin = true, EventAccessRole role = EventAccessRole.coordinatorHelper}) =>
    EventEffectiveAccess(
      eventId: eventId, loadState: AuthorizationLoadState.ready, isRemote: true,
      context: AuthorizationContext(
        userId: 'user', congregationId: 'cong', isEnvironmentAdmin: admin,
        isCongregationMember: true, membershipActive: true,
        eventCongregationIds: const {eventId: 'cong'},
        assignments: admin ? const [] : [
          AccessAssignment(id: 'assignment', congregationId: 'cong', userId: 'user',
            role: role, scopeKind: AssignmentScopeKind.selectedEvents,
            eventIds: const [eventId], permissions: const {SctPermission.editPassages: true}),
        ],
      ),
      resolver: const PermissionResolver(),
    );

void main() {
  final event = TransportEvent(id: eventId, theme: 'Evento', kind: EventKind.circuitAssembly,
    lifecycle: EventLifecycle.open, startDate: DateTime(2027, 7, 10),
    endDate: DateTime(2027, 7, 10), dailyFareCents: 5000);
  final day = EventDay(id: dayId, eventId: eventId, date: DateTime(2027, 7, 10), label: 'Sábado');
  const passenger = Passenger(id: passengerId, eventId: eventId, passageId: passageId,
    name: 'Passageiro Teste', dayIds: [dayId]);
  final active = PaymentRecord(id: 'active', amountCents: 1000, method: PaymentMethod.pix,
    allocations: const []);
  final voided = PaymentRecord(id: 'voided', amountCents: 1000, method: PaymentMethod.cash,
    voidedAt: DateTime(2026, 12, 4), voidReason: 'Duplicidade', allocations: const []);
  PassageGroup group({bool withActive = false}) => PassageGroup(
    id: passageId, eventId: eventId, buyerName: 'Comprador', passengerIds: const [passengerId],
    paidCents: withActive ? 1000 : 0, createdAt: DateTime(2026, 12, 4),
    paymentRecords: withActive ? [active] : [], voidedPaymentRecords: [voided],
  );

  Future<void> mount(WidgetTester tester, _Repo repo, EventEffectiveAccess a, {bool withActive = false}) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(ProviderScope(overrides: [
      backendModeProvider.overrideWith((ref) => BackendMode.supabase),
      localStoreProvider.overrideWith((ref) => throw StateError('local data must not be read')),
      eventEffectiveAccessProvider(eventId).overrideWith((ref) => a),
      eventDetailProvider(eventId).overrideWith((ref) async => event),
      eventDaysProvider(eventId).overrideWith((ref) async => [day]),
      eventPassagesProvider(eventId).overrideWith((ref) => Stream.value([group(withActive: withActive)])),
      eventPassengersProvider(eventId).overrideWith((ref) => Stream.value([passenger])),
      passagesRepositoryProvider.overrideWithValue(repo),
    ], child: const MaterialApp(home: RemotePaymentPage(eventId: eventId, passageId: passageId))));
    await tester.pumpAndSettle();
  }

  testWidgets('remote payment uses explicit automatic allocation and no local store', (tester) async {
    final repo = _Repo();
    await mount(tester, repo, access());
    await tester.enterText(find.byKey(const ValueKey('remote-payment-amount')), '5000');
    await tester.pumpAndSettle();
    final submit = find.byKey(const ValueKey('remote-payment-submit'));
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(repo.adds, 0);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, 'Confirmar'));
    await tester.pumpAndSettle();
    expect(repo.adds, 1);
    expect(repo.amount, 5000);
    expect(repo.payer, 'Comprador');
    expect(repo.specs, hasLength(1));
    expect(repo.specs!.single.passengerId, passengerId);
    expect(repo.specs!.single.dayId, dayId);
    expect(repo.specs!.single.amountCents, 5000);
  });

  testWidgets('helper reads active and voided history but cannot write', (tester) async {
    final repo = _Repo();
    await mount(tester, repo, access(admin: false), withActive: true);
    expect(find.text('Pagamentos ativos'), findsOneWidget);
    expect(find.text('Pagamentos estornados'), findsOneWidget);
    expect(find.text('Motivo: Duplicidade'), findsOneWidget);
    expect(find.byKey(const ValueKey('remote-payment-submit')), findsNothing);
    expect(find.text('Estornar'), findsNothing);
    expect(find.text('Reconciliar destinações'), findsNothing);
    expect(repo.adds + repo.voids + repo.reconciles, 0);
  });

  testWidgets('coordinator assigned to event can write', (tester) async {
    final repo = _Repo();
    await mount(tester, repo, access(admin: false, role: EventAccessRole.coordinator), withActive: true);
    expect(find.byKey(const ValueKey('remote-payment-submit')), findsOneWidget);
    expect(find.text('Estornar'), findsOneWidget);
    expect(find.text('Reconciliar destinações'), findsOneWidget);
  });

  testWidgets('uncertain payment response resets input and does not retry', (tester) async {
    final repo = _Repo()..result = const StoreResult.error('Resposta não confirmada.');
    await mount(tester, repo, access());
    await tester.enterText(find.byKey(const ValueKey('remote-payment-amount')), '5000');
    await tester.pumpAndSettle();
    final submit = find.byKey(const ValueKey('remote-payment-submit'));
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Confirmar'));
    await tester.pumpAndSettle();
    expect(repo.adds, 1);
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
  });

  testWidgets('captain cannot read financial data', (tester) async {
    final repo = _Repo();
    await mount(tester, repo, access(admin: false, role: EventAccessRole.busCaptain));
    expect(find.text('Sem permissão para consultar pagamentos.'), findsOneWidget);
    expect(find.text('Pagamentos ativos'), findsNothing);
  });

  testWidgets('reconcile legacy destinations does not create a receipt', (tester) async {
    final repo = _Repo();
    await mount(tester, repo, access(), withActive: true);
    final action = find.text('Reconciliar destinações');
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('reconcile-pax|day')), '1000');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Salvar destinações'));
    await tester.pumpAndSettle();
    expect(repo.reconciles, 1);
    expect(repo.adds, 0);
    expect(repo.specs!.single.amountCents, 1000);
  });

  testWidgets('void requires a reason and only calls logical void', (tester) async {
    final repo = _Repo();
    await mount(tester, repo, access(), withActive: true);
    final action = find.text('Estornar');
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pumpAndSettle();
    final confirm = find.widgetWithText(FilledButton, 'Confirmar estorno');
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    await tester.enterText(find.widgetWithText(TextField, 'Motivo obrigatório'), 'Pagamento duplicado');
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(repo.voids, 1);
    expect(repo.reason, 'Pagamento duplicado');
    expect(repo.adds + repo.reconciles, 0);
  });
}
