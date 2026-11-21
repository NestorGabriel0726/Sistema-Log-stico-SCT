import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/core/utils/allocation_financial_gate.dart';
import 'package:transport_logistics/core/utils/payment_destination_planner.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  group('PaymentDestinationPlanner — criação', () {
    Map<String, int> createPending({
      required int passengers,
      required List<String> dayIds,
      required int fare,
      Set<int> nonPayingIndexes = const {},
    }) {
      return PaymentDestinationPlanner.pendingByPassengerDay(
        candidates: [
          for (var i = 0; i < passengers; i++)
            (
              ref: 'draft:$i',
              dayIds: dayIds,
              isPayingPassenger: !nonPayingIndexes.contains(i),
            ),
        ],
        dailyFareCents: fare,
        alreadyAllocatedByKey: const {},
      );
    }

    test('1) nova passagem integral → autoComplete', () {
      final pending = createPending(passengers: 2, dayIds: ['d1'], fare: 3150);
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 6300,
        pendingByKey: pending,
        hasAmbiguousHistory: false,
      );
      expect(plan.mode, PaymentDestinationMode.autoComplete);
      expect(plan.destinedCents, 6300);
      expect(plan.unindicatedCents, 0);
      expect(plan.autoCells, hasLength(2));
      expect(plan.showsBeneficiaryEditor, isFalse);
      expect(
        plan.primaryMessage,
        'Todos os passageiros estão incluídos neste pagamento.',
      );
      final specs = plan.toAllocationSpecs();
      expect(specs.fold<int>(0, (s, a) => s + a.amountCents), 6300);
    });

    test('2) nova passagem parcial → requireExplicit', () {
      final pending = createPending(passengers: 2, dayIds: ['d1'], fare: 3150);
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 3000,
        pendingByKey: pending,
        hasAmbiguousHistory: false,
      );
      expect(plan.mode, PaymentDestinationMode.requireExplicit);
      expect(plan.autoCells, isEmpty);
      expect(plan.showsBeneficiaryEditor, isTrue);
      expect(
        plan.primaryMessage,
        'Escolha para quais passageiros este valor será utilizado.',
      );
    });

    test('3) nova passagem excedente → autoCoverPending', () {
      final pending = createPending(passengers: 1, dayIds: ['d1'], fare: 3150);
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 4000,
        pendingByKey: pending,
        hasAmbiguousHistory: false,
      );
      expect(plan.mode, PaymentDestinationMode.autoCoverPending);
      expect(plan.destinedCents, 3150);
      expect(plan.unindicatedCents, 850);
      expect(plan.autoCells.single.pendingCents, 3150);
      expect(plan.showsBeneficiaryEditor, isFalse);
      expect(plan.excessDetailMessage, contains('sem indicação'));
    });

    test('12) evento de um dia', () {
      final pending = createPending(
        passengers: 3,
        dayIds: ['only'],
        fare: 5000,
      );
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 15000,
        pendingByKey: pending,
        hasAmbiguousHistory: false,
      );
      expect(plan.mode, PaymentDestinationMode.autoComplete);
      expect(plan.autoCells.every((c) => c.dayId == 'only'), isTrue);
    });

    test('13) vários dias com passageiros em dias diferentes', () {
      final pending = PaymentDestinationPlanner.pendingByPassengerDay(
        candidates: const [
          (
            ref: 'draft:0',
            dayIds: ['sex', 'sab'],
            isPayingPassenger: true,
          ), // Ana
          (ref: 'draft:1', dayIds: ['sex'], isPayingPassenger: true), // João
          (ref: 'draft:2', dayIds: ['sab'], isPayingPassenger: true), // Maria
        ],
        dailyFareCents: 3150,
        alreadyAllocatedByKey: const {},
      );
      expect(pending.values.fold(0, (a, b) => a + b), 12600);

      // Ana já paga sexta
      final afterAna = PaymentDestinationPlanner.pendingByPassengerDay(
        candidates: const [
          (ref: 'draft:0', dayIds: ['sex', 'sab'], isPayingPassenger: true),
          (ref: 'draft:1', dayIds: ['sex'], isPayingPassenger: true),
          (ref: 'draft:2', dayIds: ['sab'], isPayingPassenger: true),
        ],
        dailyFareCents: 3150,
        alreadyAllocatedByKey: const {'draft:0|sex': 3150},
      );
      expect(afterAna['draft:0|sex'], 0);
      expect(afterAna.values.fold(0, (a, b) => a + b), 9450);

      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 9450,
        pendingByKey: afterAna,
        hasAmbiguousHistory: false,
      );
      expect(plan.mode, PaymentDestinationMode.autoComplete);
      expect(plan.autoCells, hasLength(3));
      expect(
        plan.autoCells.any(
          (c) => c.passengerRef == 'draft:0' && c.dayId == 'sex',
        ),
        isFalse,
      );
    });

    test('14) COLO não entra nas destinações automáticas', () {
      final pending = createPending(
        passengers: 2,
        dayIds: ['d1'],
        fare: 3150,
        nonPayingIndexes: {1},
      );
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 3150,
        pendingByKey: pending,
        hasAmbiguousHistory: false,
      );
      expect(plan.mode, PaymentDestinationMode.autoComplete);
      expect(plan.autoCells, hasLength(1));
      expect(plan.autoCells.single.passengerRef, 'draft:0');
    });
  });

  group('PaymentDestinationPlanner — pagamento adicional', () {
    test('4) quita exatamente todas as pendências', () {
      final pending = <String, int>{'p1|d1': 3150, 'p2|d1': 3150};
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 6300,
        pendingByKey: pending,
        hasAmbiguousHistory: false,
      );
      expect(plan.mode, PaymentDestinationMode.autoComplete);
      expect(plan.destinedCents, 6300);
    });

    test('5) adicional parcial', () {
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 2000,
        pendingByKey: const {'p1|d1': 3150, 'p2|d1': 3150},
        hasAmbiguousHistory: false,
      );
      expect(plan.mode, PaymentDestinationMode.requireExplicit);
      expect(plan.autoCells, isEmpty);
    });

    test('6) adicional excedente', () {
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 7000,
        pendingByKey: const {'p1|d1': 3150},
        hasAmbiguousHistory: false,
      );
      expect(plan.mode, PaymentDestinationMode.autoCoverPending);
      expect(plan.destinedCents, 3150);
      expect(plan.unindicatedCents, 3850);
    });

    test('7) respeita alocações explícitas anteriores', () {
      final pending = PaymentDestinationPlanner.pendingByPassengerDay(
        candidates: const [
          (ref: 'p1', dayIds: ['d1', 'd2'], isPayingPassenger: true),
          (ref: 'p2', dayIds: ['d1'], isPayingPassenger: true),
        ],
        dailyFareCents: 3150,
        alreadyAllocatedByKey: const {'p1|d1': 3150},
      );
      expect(pending['p1|d1'], 0);
      expect(pending.values.fold(0, (a, b) => a + b), 6300);
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 6300,
        pendingByKey: pending,
        hasAmbiguousHistory: false,
      );
      expect(plan.mode, PaymentDestinationMode.autoComplete);
      expect(
        plan.autoCells.any((c) => c.passengerRef == 'p1' && c.dayId == 'd1'),
        isFalse,
      );
    });

    test('8) legado allocations == null → nunca auto', () {
      final passage = PassageGroup(
        id: 'x',
        eventId: 'e',
        buyerName: 'X',
        passengerIds: const ['p1'],
        paidCents: 5000,
        createdAt: DateTime(2026, 1, 1),
        paymentRecords: [
          PaymentRecord(amountCents: 5000, method: PaymentMethod.pix),
        ],
      );
      expect(AllocationFinancialGate.hasAmbiguousPayments(passage), isTrue);
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 3150,
        pendingByKey: const {'p1|d1': 3150},
        hasAmbiguousHistory: true,
      );
      expect(plan.mode, PaymentDestinationMode.requireExplicit);
      expect(plan.autoCells, isEmpty);
      expect(
        plan.primaryMessage,
        'Existem pagamentos anteriores sem passageiros identificados.',
      );
    });

    test('9) allocations == [] → nunca auto', () {
      final passage = PassageGroup(
        id: 'x',
        eventId: 'e',
        buyerName: 'X',
        passengerIds: const ['p1'],
        paidCents: 5000,
        createdAt: DateTime(2026, 1, 1),
        paymentRecords: [
          PaymentRecord(
            amountCents: 5000,
            method: PaymentMethod.pix,
            allocations: const [],
          ),
        ],
      );
      expect(AllocationFinancialGate.hasAmbiguousPayments(passage), isTrue);
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 3150,
        pendingByKey: const {'p1|d1': 3150},
        hasAmbiguousHistory: PaymentDestinationPlanner.isAmbiguousPassage(
          passage,
        ),
      );
      expect(plan.mode, PaymentDestinationMode.requireExplicit);
    });

    test('10) unallocatedCents > 0 → nunca auto', () {
      final passage = PassageGroup(
        id: 'x',
        eventId: 'e',
        buyerName: 'X',
        passengerIds: const ['p1'],
        paidCents: 5000,
        createdAt: DateTime(2026, 1, 1),
        paymentRecords: [
          PaymentRecord(
            amountCents: 5000,
            method: PaymentMethod.pix,
            allocations: [
              PaymentAllocation(
                passengerId: 'p1',
                passengerNameSnapshot: 'A',
                dayId: 'd1',
                eventDate: CivilDate.parse('2026-10-16'),
                amountCents: 2000,
              ),
            ],
          ),
        ],
      );
      expect(passage.paymentRecords.single.unallocatedCents, 3000);
      expect(AllocationFinancialGate.hasAmbiguousPayments(passage), isTrue);
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 3150,
        pendingByKey: const {'p1|d1': 1150},
        hasAmbiguousHistory: true,
      );
      expect(plan.mode, PaymentDestinationMode.requireExplicit);
      expect(plan.autoCells, isEmpty);
    });

    test('11) paidCents > 0 sem records → nunca auto', () {
      final passage = PassageGroup(
        id: 'x',
        eventId: 'e',
        buyerName: 'X',
        passengerIds: const ['p1'],
        paidCents: 5000,
        createdAt: DateTime(2026, 1, 1),
        paymentRecords: const [],
      );
      expect(AllocationFinancialGate.hasAmbiguousPayments(passage), isTrue);
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 3150,
        pendingByKey: const {'p1|d1': 3150},
        hasAmbiguousHistory: true,
      );
      expect(plan.mode, PaymentDestinationMode.requireExplicit);
    });

    test('15–16) soma e saldos individuais respeitados no plano auto', () {
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 10000,
        pendingByKey: const {'p1|d1': 3150, 'p2|d1': 3150},
        hasAmbiguousHistory: false,
      );
      expect(plan.destinedCents, 6300);
      expect(plan.destinedCents <= plan.receivedNowCents, isTrue);
      for (final c in plan.autoCells) {
        expect(c.pendingCents, 3150);
      }
      expect(
        plan.toAllocationSpecs().fold<int>(0, (s, a) => s + a.amountCents),
        lessThanOrEqualTo(plan.receivedNowCents),
      );
    });

    test('já quitado: excessOnly sem novas destinações', () {
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 5000,
        pendingByKey: const {'p1|d1': 0},
        hasAmbiguousHistory: false,
      );
      expect(plan.mode, PaymentDestinationMode.excessOnly);
      expect(plan.autoCells, isEmpty);
      expect(plan.unindicatedCents, 5000);
    });
  });
}
