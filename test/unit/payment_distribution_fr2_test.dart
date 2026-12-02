import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/core/utils/allocation_financial_gate.dart';
import 'package:transport_logistics/core/utils/payment_destination_planner.dart';
import 'package:transport_logistics/core/widgets/money_cents_field.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/register_payment_page.dart';
import 'package:transport_logistics/features/event/widgets/passage_financial_summary.dart';
import 'package:transport_logistics/features/event/widgets/payment_beneficiaries_editor.dart';

import '../helpers/payment_beneficiary_test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore signedStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    return store;
  }

  ({String eventId, List<String> dayIds, String passageId, String passengerId})
  fixtureTwoDays({
    required LocalAppStore store,
    int fare = 5000,
    int initialPaidCents = 0,
    List<PaymentAllocationSpec>? initialAllocations,
  }) {
    final created = store.createEvent(
      theme: 'F-R2 evento',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 12, 1),
      end: DateTime(2026, 12, 2),
      dailyFareCents: fare,
    );
    expect(created.ok, isTrue);
    final eventId = created.message;
    final days = store.daysForEvent(eventId);
    expect(days, hasLength(2));
    final dayIds = days.map((d) => d.id).toList();

    final result = store.createPassage(
      eventId: eventId,
      buyerName: 'Comprador F-R2',
      paidCents: initialPaidCents,
      method: PaymentMethod.pix,
      confirmBypass: true,
      registrationDate: CivilDate.parse('2026-11-20'),
      paymentDate: initialPaidCents > 0 ? CivilDate.parse('2026-11-20') : null,
      payerNameSnapshot: 'Comprador F-R2',
      paymentAllocations: initialAllocations,
      passengers: [
        PassengerDraft(
          name: 'Passageiro A',
          category: PassengerCategory.adult,
          dayIds: dayIds,
        ),
      ],
    );
    expect(result.ok, isTrue);
    final passage = store
        .passagesForEvent(eventId)
        .firstWhere((p) => p.buyerName == 'Comprador F-R2');
    return (
      eventId: eventId,
      dayIds: dayIds,
      passageId: passage.id,
      passengerId: passage.passengerIds.single,
    );
  }

  group('F-R2 — PassageFinancialSummary ambiguidade', () {
    test('quitação da passagem ≠ destinação diária identificada', () {
      final data = PassageFinancialSummaryData.forAdditionalPayment(
        expectedCents: 10000,
        previouslyReceivedCents: 5000,
        receivedNowCents: 5000,
        hasAmbiguousDayDestination: true,
      );
      expect(data.isComplete, isTrue);
      expect(data.hasAmbiguousDayDestination, isTrue);
      expect(data.expectedCents, 10000);
      expect(data.totalReceivedCents, 10000);
    });
  });

  group('F-R2 — specsFromSelections', () {
    test('ignora células com zero centavos', () {
      final specs = specsFromSelections(const [
        PaymentCellSelection(passengerRef: 'p1', dayId: 'd1', amountCents: 0),
        PaymentCellSelection(
          passengerRef: 'p1',
          dayId: 'd2',
          amountCents: 5000,
        ),
      ]);
      expect(specs, hasLength(1));
      expect(specs.single.amountCents, 5000);
      expect(specs.single.dayId, 'd2');
    });
  });

  group('F-R2 Cenário A — parcial 1 pax / 2 dias', () {
    testWidgets('selecionar dias não preenche diária; destino manual = 50', (
      tester,
    ) async {
      final day1 = EventDay(
        id: 'd1',
        eventId: 'e1',
        date: DateTime(2026, 12, 1),
        label: 'Sexta',
      );
      final day2 = EventDay(
        id: 'd2',
        eventId: 'e1',
        date: DateTime(2026, 12, 2),
        label: 'Sábado',
      );
      var last = <PaymentCellSelection>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PaymentBeneficiariesEditor(
                candidates: const [
                  PaymentBeneficiaryCandidate(
                    ref: 'p1',
                    name: 'Ana',
                    selectableDayIds: ['d1', 'd2'],
                  ),
                ],
                eventDays: [day1, day2],
                paymentAmountCents: 5000,
                alreadyAllocatedByKey: const {},
                suggestedDueByKey: const {'p1|d1': 5000, 'p1|d2': 5000},
                onChanged: (s) => last = s,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final pending = PaymentDestinationPlanner.pendingByPassengerDay(
        candidates: const [
          (ref: 'p1', dayIds: ['d1', 'd2'], isPayingPassenger: true),
        ],
        dailyFareCents: 5000,
        alreadyAllocatedByKey: const {},
      );
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 5000,
        pendingByKey: pending,
        hasAmbiguousHistory: false,
      );
      expect(plan.mode, PaymentDestinationMode.requireExplicit);

      await tester.tap(find.text('01/12/2026 · Sexta'));
      await tester.pump();
      await tester.tap(find.text('02/12/2026 · Sábado'));
      await tester.pump();

      final field1 = find.byKey(const ValueKey('money-cents-field-p1|d1'));
      final field2 = find.byKey(const ValueKey('money-cents-field-p1|d2'));
      expect(field1, findsOneWidget);
      expect(field2, findsOneWidget);
      expect(tester.widget<TextField>(field1).controller!.text, '0,00');
      expect(tester.widget<TextField>(field2).controller!.text, '0,00');
      expect(last.fold<int>(0, (a, s) => a + s.amountCents), 0);
      expect(find.textContaining('ultrapassa o recebido'), findsNothing);
      expect(find.textContaining('Total indicado'), findsOneWidget);

      await tester.enterText(field1, '5000');
      await tester.pump();

      expect(last.where((s) => s.amountCents > 0), hasLength(1));
      expect(last.firstWhere((s) => s.dayId == 'd1').amountCents, 5000);
      expect(last.where((s) => s.dayId == 'd2').single.amountCents, 0);
      expect(last.fold<int>(0, (a, s) => a + s.amountCents), 5000);
      expect(find.textContaining('ultrapassa o recebido'), findsNothing);
    });

    test('gravação parcial consistente no store', () {
      final store = signedStore();
      final fx = fixtureTwoDays(store: store);
      final before = store.passageById(fx.passageId)!;
      expect(before.paidCents, 0);

      final result = store.addPayment(
        passageId: fx.passageId,
        extraCents: 5000,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-21'),
        payerNameSnapshot: 'Pagador',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: fx.passengerId,
            dayId: fx.dayIds.first,
            amountCents: 5000,
          ),
        ],
      );
      expect(result.ok, isTrue);
      final after = store.passageById(fx.passageId)!;
      expect(after.paidCents, 5000);
      expect(after.paymentRecords, hasLength(1));
      expect(after.paymentRecords.single.amountCents, 5000);
      expect(after.paymentRecords.single.allocations, hasLength(1));
      expect(after.paymentRecords.single.unallocatedCents, 0);
      expect(store.expectedCentsForPassage(after), 10000);
      expect(store.financialStatus(after), FinancialStatus.partial);
    });
  });

  group('F-R2 Cenário B — histórico ambíguo', () {
    testWidgets('resumo distingue quitação e destinação desconhecida', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PassageFinancialSummaryPanel(
              data: PassageFinancialSummaryData.forAdditionalPayment(
                expectedCents: 10000,
                previouslyReceivedCents: 5000,
                receivedNowCents: 5000,
                hasAmbiguousDayDestination: true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.text('O total devido pela passagem está quitado.'),
        findsOneWidget,
      );
      expect(
        find.textContaining('destinação por dia não está identificada'),
        findsOneWidget,
      );
      expect(find.text('Pagamento completo. Nada a receber.'), findsNothing);
      expect(find.text('Passagem quitada'), findsOneWidget);
    });

    test('novo recebimento não força overpay; ambiguidade permanece', () {
      final store = signedStore();
      // paidCents com allocations vazias = ambíguo.
      final fx = fixtureTwoDays(
        store: store,
        initialPaidCents: 5000,
        initialAllocations: const [],
      );
      final before = store.passageById(fx.passageId)!;
      expect(before.paidCents, 5000);
      expect(AllocationFinancialGate.hasAmbiguousPayments(before), isTrue);
      expect(before.paymentRecords.single.allocations, isEmpty);

      final pending = PaymentDestinationPlanner.pendingByPassengerDay(
        candidates: [
          (ref: fx.passengerId, dayIds: fx.dayIds, isPayingPassenger: true),
        ],
        dailyFareCents: 5000,
        alreadyAllocatedByKey: PaymentAllocationTotals.byPassengerDay(
          before.paymentRecords,
        ),
      );
      // Sem alocações explícitas, pendência por dia permanece integral.
      expect(pending.values.fold<int>(0, (a, b) => a + b), 10000);

      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 5000,
        pendingByKey: pending,
        hasAmbiguousHistory: true,
      );
      expect(plan.mode, PaymentDestinationMode.requireExplicit);
      expect(plan.autoCells, isEmpty);

      final result = store.addPayment(
        passageId: fx.passageId,
        extraCents: 5000,
        method: PaymentMethod.cash,
        paymentDate: CivilDate.parse('2026-11-22'),
        payerNameSnapshot: 'Pagador',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: fx.passengerId,
            dayId: fx.dayIds.first,
            amountCents: 5000,
          ),
        ],
      );
      expect(result.ok, isTrue);
      final after = store.passageById(fx.passageId)!;
      expect(after.paidCents, 10000);
      expect(store.expectedCentsForPassage(after), 10000);
      expect(store.financialStatus(after), FinancialStatus.paid);
      // Registro legado ambíguo intacto.
      expect(after.paymentRecords.first.allocations, isEmpty);
      expect(after.paymentRecords.last.allocations, hasLength(1));
      expect(AllocationFinancialGate.hasAmbiguousPayments(after), isTrue);
    });
  });

  group('F-R2 Cenário C — dois passageiros', () {
    testWidgets('selecionar ambos não gera 100 automaticamente', (
      tester,
    ) async {
      final day = EventDay(
        id: 'd1',
        eventId: 'e1',
        date: DateTime(2026, 12, 1),
        label: 'Único',
      );
      var last = <PaymentCellSelection>[];
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PaymentBeneficiariesEditor(
                candidates: const [
                  PaymentBeneficiaryCandidate(
                    ref: 'p1',
                    name: 'Ana',
                    selectableDayIds: ['d1'],
                  ),
                  PaymentBeneficiaryCandidate(
                    ref: 'p2',
                    name: 'Bruno',
                    selectableDayIds: ['d1'],
                  ),
                ],
                eventDays: [day],
                paymentAmountCents: 5000,
                alreadyAllocatedByKey: const {},
                suggestedDueByKey: const {'p1|d1': 5000, 'p2|d1': 5000},
                onChanged: (s) => last = s,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Slot 0 já vem com Ana; inclui e adiciona Bruno.
      await tester.tap(find.text('Incluir neste pagamento'));
      await tester.pump();
      await addPaymentBeneficiarySlot(tester);
      await selectPaymentBeneficiaryPassenger(
        tester,
        slotIndex: 1,
        passengerName: 'Bruno',
      );
      await tester.tap(find.text('Incluir neste pagamento'));
      await tester.pump();

      expect(last, hasLength(2));
      expect(last.every((s) => s.amountCents == 0), isTrue);
      expect(last.fold<int>(0, (a, s) => a + s.amountCents), 0);
      expect(find.textContaining('ultrapassa'), findsNothing);
      expect(find.textContaining('Total indicado'), findsOneWidget);
    });
  });

  group('F-R2 Cenário D — divisão manual', () {
    testWidgets('preserva valores digitados sem redistribuir', (tester) async {
      final day1 = EventDay(
        id: 'd1',
        eventId: 'e1',
        date: DateTime(2026, 12, 1),
        label: 'D1',
      );
      final day2 = EventDay(
        id: 'd2',
        eventId: 'e1',
        date: DateTime(2026, 12, 2),
        label: 'D2',
      );
      var last = <PaymentCellSelection>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PaymentBeneficiariesEditor(
                candidates: const [
                  PaymentBeneficiaryCandidate(
                    ref: 'p1',
                    name: 'Ana',
                    selectableDayIds: ['d1', 'd2'],
                  ),
                ],
                eventDays: [day1, day2],
                paymentAmountCents: 5000,
                alreadyAllocatedByKey: const {},
                suggestedDueByKey: const {'p1|d1': 5000, 'p1|d2': 5000},
                onChanged: (s) => last = s,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('01/12/2026 · D1'));
      await tester.pump();
      await tester.tap(find.text('02/12/2026 · D2'));
      await tester.pump();

      final f1 = find.byKey(const ValueKey('money-cents-field-p1|d1'));
      final f2 = find.byKey(const ValueKey('money-cents-field-p1|d2'));
      await tester.enterText(f1, '2000');
      await tester.pump();
      await tester.enterText(f2, '3000');
      await tester.pump();

      expect(last.firstWhere((s) => s.dayId == 'd1').amountCents, 2000);
      expect(last.firstWhere((s) => s.dayId == 'd2').amountCents, 3000);
      final specs = specsFromSelections(last);
      expect(specs.fold<int>(0, (a, s) => a + s.amountCents), 5000);
      expect(
        find.textContaining('Todo o valor recebido foi indicado'),
        findsOneWidget,
      );
    });
  });

  group('F-R2 Cenário E — sobrealocação', () {
    test('store bloqueia soma > recebimento sem mutar', () {
      final store = signedStore();
      final fx = fixtureTwoDays(store: store);
      final before = store.passageById(fx.passageId)!;

      final result = store.addPayment(
        passageId: fx.passageId,
        extraCents: 5000,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-21'),
        payerNameSnapshot: 'X',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: fx.passengerId,
            dayId: fx.dayIds[0],
            amountCents: 5000,
          ),
          PaymentAllocationSpec(
            passengerId: fx.passengerId,
            dayId: fx.dayIds[1],
            amountCents: 5000,
          ),
        ],
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('ultrapassa'));
      final after = store.passageById(fx.passageId)!;
      expect(after.paidCents, before.paidCents);
      expect(after.paymentRecords.length, before.paymentRecords.length);
    });

    testWidgets('editor mantém valor acima do restante e marca erro (F-R2.2)', (
      tester,
    ) async {
      final day1 = EventDay(
        id: 'd1',
        eventId: 'e1',
        date: DateTime(2026, 12, 1),
        label: 'D1',
      );
      final day2 = EventDay(
        id: 'd2',
        eventId: 'e1',
        date: DateTime(2026, 12, 2),
        label: 'D2',
      );
      var last = <PaymentCellSelection>[];
      var valid = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PaymentBeneficiariesEditor(
                candidates: const [
                  PaymentBeneficiaryCandidate(
                    ref: 'p1',
                    name: 'Ana',
                    selectableDayIds: ['d1', 'd2'],
                  ),
                ],
                eventDays: [day1, day2],
                paymentAmountCents: 5000,
                alreadyAllocatedByKey: const {},
                suggestedDueByKey: const {'p1|d1': 5000, 'p1|d2': 5000},
                onChanged: (s) => last = s,
                onValidityChanged: (ok) => valid = ok,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('01/12/2026 · D1'));
      await tester.pump();
      await tester.tap(find.text('02/12/2026 · D2'));
      await tester.pump();

      final f1 = find.byKey(const ValueKey('money-cents-field-p1|d1'));
      final f2 = find.byKey(const ValueKey('money-cents-field-p1|d2'));
      await tester.enterText(f1, '5000');
      await tester.pump();
      await tester.enterText(f2, '5000');
      await tester.pump();

      // F-R2.2: sem clamp — valor digitado permanece e o campo fica inválido.
      expect(last.firstWhere((s) => s.dayId == 'd1').amountCents, 5000);
      expect(last.firstWhere((s) => s.dayId == 'd2').amountCents, 5000);
      expect(last.fold<int>(0, (a, s) => a + s.amountCents), 10000);
      expect(valid, isFalse);
      expect(
        find.textContaining('ultrapassa o restante disponível'),
        findsWidgets,
      );
      expect(find.textContaining('ultrapassam o recebimento'), findsOneWidget);
      expect(tester.widget<TextField>(f2).controller!.text, '50,00');
    });
  });

  group('F-R2 Cenário F — pagamento acima do esperado', () {
    testWidgets('confirmação com excedente; cancelar não grava', (
      tester,
    ) async {
      final store = signedStore();
      final fx = fixtureTwoDays(store: store);
      // Quita integralmente primeiro.
      expect(
        store
            .addPayment(
              passageId: fx.passageId,
              extraCents: 10000,
              method: PaymentMethod.pix,
              paymentDate: CivilDate.parse('2026-11-21'),
              payerNameSnapshot: 'Pagador',
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerId: fx.passengerId,
                  dayId: fx.dayIds[0],
                  amountCents: 5000,
                ),
                PaymentAllocationSpec(
                  passengerId: fx.passengerId,
                  dayId: fx.dayIds[1],
                  amountCents: 5000,
                ),
              ],
            )
            .ok,
        isTrue,
      );
      final paidBefore = store.passageById(fx.passageId)!.paidCents;
      expect(paidBefore, 10000);

      await tester.binding.setSurfaceSize(const Size(900, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [localStoreProvider.overrideWith((ref) => store)],
          child: MaterialApp(
            theme: AppTheme.light,
            home: RegisterPaymentPage(
              eventId: fx.eventId,
              passageId: fx.passageId,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final amountField = find.byKey(
        const ValueKey('register-payment-amount-field'),
      );
      await tester.enterText(amountField, '1000');
      await tester.pumpAndSettle();

      // excessOnly: sem editor de beneficiários.
      expect(find.text('Para quem é este valor?'), findsNothing);

      await tester.ensureVisible(find.text('Registrar'));
      await tester.tap(find.text('Registrar'));
      await tester.pumpAndSettle();

      expect(find.text('Pagamento acima do esperado'), findsOneWidget);
      expect(find.textContaining('a mais'), findsWidgets);

      await tester.tap(find.text('Cancelar').last);
      await tester.pumpAndSettle();

      expect(store.passageById(fx.passageId)!.paidCents, paidBefore);
      expect(store.passageById(fx.passageId)!.paymentRecords, hasLength(1));
    });

    testWidgets('confirmar overpay registra e status permanece overpaid', (
      tester,
    ) async {
      final store = signedStore();
      final fx = fixtureTwoDays(store: store);
      expect(
        store
            .addPayment(
              passageId: fx.passageId,
              extraCents: 10000,
              method: PaymentMethod.pix,
              paymentDate: CivilDate.parse('2026-11-21'),
              payerNameSnapshot: 'Pagador',
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerId: fx.passengerId,
                  dayId: fx.dayIds[0],
                  amountCents: 5000,
                ),
                PaymentAllocationSpec(
                  passengerId: fx.passengerId,
                  dayId: fx.dayIds[1],
                  amountCents: 5000,
                ),
              ],
            )
            .ok,
        isTrue,
      );

      await tester.binding.setSurfaceSize(const Size(900, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [localStoreProvider.overrideWith((ref) => store)],
          child: MaterialApp(
            theme: AppTheme.light,
            home: RegisterPaymentPage(
              eventId: fx.eventId,
              passageId: fx.passageId,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('register-payment-amount-field')),
        '1000',
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Registrar'));
      await tester.tap(find.text('Registrar'));
      await tester.pumpAndSettle();

      expect(find.text('Pagamento acima do esperado'), findsOneWidget);
      await tester.tap(find.text('Confirmar'));
      await tester.pumpAndSettle();

      // excessOnly também pede confirmação do valor sem destinação.
      if (find.text('Parte do valor sem passageiro').evaluate().isNotEmpty) {
        await tester.tap(find.text('Confirmar'));
        await tester.pumpAndSettle();
      }

      final after = store.passageById(fx.passageId)!;
      expect(after.paidCents, 11000);
      expect(store.financialStatus(after), FinancialStatus.overpaid);
      expect(after.paymentRecords.last.amountCents, 1000);
      expect(after.paymentRecords.last.allocations, isEmpty);
    });
  });

  group('F-R2 — MoneyCentsField parse permanece em centavos', () {
    test('parse de entrada', () {
      expect(MoneyCentsField.parseCents('50,00'), 5000);
      expect(MoneyCentsField.parseCents('0,00'), 0);
    });
  });
}
