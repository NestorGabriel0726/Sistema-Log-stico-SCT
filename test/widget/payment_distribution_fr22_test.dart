import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/core/formatters.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/widgets/payment_beneficiaries_editor.dart';

import '../helpers/payment_beneficiary_test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  group('validatePaymentCellAmount', () {
    test('prioriza saldo da célula sobre restante', () {
      final v = validatePaymentCellAmount(
        amountCents: 4000,
        cellDueCents: 3000,
        remainingReceiptCents: 5000,
      );
      expect(v.isValid, isFalse);
      expect(v.limitKind, PaymentCellLimitKind.cellDue);
      expect(v.maxAllowedCents, 3000);
      expect(v.message, contains('saldo pendente'));
      expect(v.message, contains(AppFormatters.cents(3000)));
    });

    test('detecta restante do recebimento', () {
      final v = validatePaymentCellAmount(
        amountCents: 2000,
        cellDueCents: 3000,
        remainingReceiptCents: 1500,
      );
      expect(v.isValid, isFalse);
      expect(v.limitKind, PaymentCellLimitKind.remainingReceipt);
      expect(v.maxAllowedCents, 1500);
      expect(v.message, contains('restante disponível'));
    });

    test('aceita valor no limite efetivo', () {
      final v = validatePaymentCellAmount(
        amountCents: 1500,
        cellDueCents: 3000,
        remainingReceiptCents: 1500,
      );
      expect(v.isValid, isTrue);
      expect(v.maxAllowedCents, 1500);
    });
  });

  group('F-R2.2 Cenário A — ultrapassar saldo da célula', () {
    testWidgets('preserva digitado, mostra erro e libera ao corrigir', (
      tester,
    ) async {
      var last = <PaymentCellSelection>[];
      var valid = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: SingleChildScrollView(
              child: PaymentBeneficiariesEditor(
                candidates: const [
                  PaymentBeneficiaryCandidate(
                    ref: 'p1',
                    name: 'Ana',
                    selectableDayIds: ['d1'],
                  ),
                ],
                eventDays: [day1],
                paymentAmountCents: 5000,
                alreadyAllocatedByKey: const {},
                suggestedDueByKey: const {'p1|d1': 3000},
                onChanged: (s) => last = s,
                onValidityChanged: (ok) => valid = ok,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Incluir neste pagamento'));
      await tester.pump();

      final field = find.byKey(const ValueKey('money-cents-field-p1|d1'));
      await tester.enterText(field, '4000');
      await tester.pump();

      expect(last.single.amountCents, 4000);
      expect(tester.widget<TextField>(field).controller!.text, '40,00');
      expect(valid, isFalse);
      expect(
        find.textContaining('ultrapassa o saldo pendente'),
        findsOneWidget,
      );
      expect(find.textContaining(AppFormatters.cents(3000)), findsWidgets);

      await tester.enterText(field, '3000');
      await tester.pump();
      expect(last.single.amountCents, 3000);
      expect(valid, isTrue);
      expect(find.textContaining('ultrapassa o saldo pendente'), findsNothing);
    });
  });

  group('F-R2.2 Cenário B — ultrapassar restante do recebimento', () {
    testWidgets('preserva digitado e bloqueia até corrigir', (tester) async {
      var last = <PaymentCellSelection>[];
      var valid = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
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
                eventDays: [day1],
                paymentAmountCents: 5000,
                alreadyAllocatedByKey: const {},
                suggestedDueByKey: const {'p1|d1': 5000, 'p2|d1': 3000},
                onChanged: (s) => last = s,
                onValidityChanged: (ok) => valid = ok,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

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

      final f1 = find.byKey(const ValueKey('money-cents-field-p1|d1'));
      final f2 = find.byKey(const ValueKey('money-cents-field-p2|d1'));
      await tester.enterText(f1, '3500');
      await tester.pump();
      expect(valid, isTrue);

      await tester.enterText(f2, '2000');
      await tester.pump();

      expect(last.firstWhere((s) => s.passengerRef == 'p2').amountCents, 2000);
      expect(tester.widget<TextField>(f2).controller!.text, '20,00');
      expect(valid, isFalse);
      // Com soma > recebimento, ambas as células podem reportar o restante.
      expect(
        find.textContaining('ultrapassa o restante disponível'),
        findsWidgets,
      );
      expect(
        tester.widget<TextField>(f2).decoration?.errorText,
        contains(AppFormatters.cents(1500)),
      );

      await tester.enterText(f2, '1500');
      await tester.pump();
      expect(last.firstWhere((s) => s.passengerRef == 'p2').amountCents, 1500);
      expect(valid, isTrue);
      expect(
        find.textContaining('ultrapassa o restante disponível'),
        findsNothing,
      );
    });
  });

  group('F-R2.2 Cenário C — limite dinâmico', () {
    testWidgets('alterar outra célula invalida sem alterar o valor digitado', (
      tester,
    ) async {
      var last = <PaymentCellSelection>[];
      var valid = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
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
                eventDays: [day1],
                paymentAmountCents: 5000,
                alreadyAllocatedByKey: const {},
                suggestedDueByKey: const {'p1|d1': 5000, 'p2|d1': 5000},
                onChanged: (s) => last = s,
                onValidityChanged: (ok) => valid = ok,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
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

      final f1 = find.byKey(const ValueKey('money-cents-field-p1|d1'));
      final f2 = find.byKey(const ValueKey('money-cents-field-p2|d1'));
      await tester.enterText(f1, '3500');
      await tester.pump();
      await tester.enterText(f2, '1500');
      await tester.pump();
      expect(valid, isTrue);

      // Aumenta a primeira célula: a segunda permanece 15,00 e fica inválida.
      await tester.enterText(f1, '4000');
      await tester.pump();

      expect(last.firstWhere((s) => s.passengerRef == 'p2').amountCents, 1500);
      expect(tester.widget<TextField>(f2).controller!.text, '15,00');
      expect(valid, isFalse);
      expect(
        find.textContaining('ultrapassa o restante disponível'),
        findsWidgets,
      );
      expect(
        tester.widget<TextField>(f2).decoration?.errorText,
        contains(AppFormatters.cents(1000)),
      );
    });
  });

  group('F-R2.2 Cenário D — retirar seleção', () {
    testWidgets('remove só a célula desmarcada; a outra permanece', (
      tester,
    ) async {
      var last = <PaymentCellSelection>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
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
                eventDays: [day1],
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

      final f1 = find.byKey(const ValueKey('money-cents-field-p1|d1'));
      final f2 = find.byKey(const ValueKey('money-cents-field-p2|d1'));
      await tester.enterText(f1, '2000');
      await tester.pump();
      await tester.enterText(f2, '3000');
      await tester.pump();
      expect(last, hasLength(2));

      // Desmarca Bruno.
      await tester.tap(find.text('Incluído neste pagamento').at(1));
      await tester.pump();

      expect(last, hasLength(1));
      expect(last.single.passengerRef, 'p1');
      expect(last.single.amountCents, 2000);
      expect(
        find.byKey(const ValueKey('money-cents-field-p2|d1')),
        findsNothing,
      );
      expect(tester.widget<TextField>(f1).controller!.text, '20,00');
    });
  });

  group('F-R2.2 Cenário E — estado visual e excesso', () {
    testWidgets('exibe excesso, erro semântico e restaura validade', (
      tester,
    ) async {
      var valid = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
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
                onChanged: (_) {},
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
      await tester.enterText(f1, '3500');
      await tester.pump();
      await tester.enterText(f2, '2500');
      await tester.pump();

      expect(valid, isFalse);
      expect(
        find.byKey(const ValueKey('beneficiaries-total-excess')),
        findsOneWidget,
      );
      expect(
        find.textContaining('ultrapassam o recebimento em'),
        findsOneWidget,
      );
      expect(find.textContaining(AppFormatters.cents(1000)), findsWidgets);

      final field2 = tester.widget<TextField>(f2);
      expect(field2.decoration?.errorText, isNotNull);
      expect(field2.decoration?.errorText, contains('restante disponível'));

      // Correção restabelece estado válido.
      await tester.enterText(f2, '1500');
      await tester.pump();
      expect(valid, isTrue);
      expect(
        find.byKey(const ValueKey('beneficiaries-total-excess')),
        findsNothing,
      );
      expect(
        find.textContaining('Todo o valor recebido foi indicado'),
        findsOneWidget,
      );
    });

    testWidgets('360x800 tema escuro com erro sem overflow', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 800),
              textScaler: TextScaler.linear(1.5),
            ),
            child: Scaffold(
              body: SingleChildScrollView(
                child: PaymentBeneficiariesEditor(
                  candidates: const [
                    PaymentBeneficiaryCandidate(
                      ref: 'p1',
                      name: 'Nestor Gabriel da Silva Oliveira',
                      selectableDayIds: ['d1'],
                    ),
                  ],
                  eventDays: [day1],
                  paymentAmountCents: 5000,
                  alreadyAllocatedByKey: const {},
                  suggestedDueByKey: const {'p1|d1': 3000},
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Incluir neste pagamento'));
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('money-cents-field-p1|d1')),
        '4000',
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        find.textContaining('ultrapassa o saldo pendente'),
        findsOneWidget,
      );
    });
  });

  group('F-R2.2 — specs válidas', () {
    test('validSpecsFromSelections ignora valores acima do limite', () {
      final specs = validSpecsFromSelections(
        paymentAmountCents: 5000,
        suggestedDueByKey: const {'p1|d1': 3000, 'p2|d1': 5000},
        selections: const [
          PaymentCellSelection(
            passengerRef: 'p1',
            dayId: 'd1',
            amountCents: 4000,
          ),
          PaymentCellSelection(
            passengerRef: 'p2',
            dayId: 'd1',
            amountCents: 1000,
          ),
        ],
      );
      expect(specs, hasLength(1));
      expect(specs.single.amountCents, 1000);
      expect(specs.single.passengerId, 'p2');
    });

    test('specsFromSelections continua ignorando zero', () {
      final specs = specsFromSelections(const [
        PaymentCellSelection(passengerRef: 'p1', dayId: 'd1', amountCents: 0),
        PaymentCellSelection(
          passengerRef: 'p1',
          dayId: 'd2',
          amountCents: 1500,
        ),
      ]);
      expect(specs, hasLength(1));
      expect(specs.single.amountCents, 1500);
    });
  });
}
