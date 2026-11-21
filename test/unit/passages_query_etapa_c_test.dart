import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/passages_query.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore store() {
    final s = LocalAppStore();
    s.signIn(name: 'Carlos', role: UserRole.coordinator);
    return s;
  }

  group('contadores de status', () {
    test('conta Todas, financeira, dados e OK com critérios reais', () {
      final s = store();
      final passages = s.passagesForEvent(SeedData.eventId);
      final counts = PassagesQuery.countByStatus(
        passages: passages,
        financialStatusOf: s.financialStatus,
        passengersOf: (g) =>
            g.passengerIds.map(s.passengerById).whereType<Passenger>().toList(),
      );

      expect(counts.all, passages.length);

      // Recalcula manualmente para garantir precisão.
      var financeManual = 0;
      var dataManual = 0;
      var okManual = 0;
      for (final g in passages) {
        final st = s.financialStatus(g);
        final pax = g.passengerIds.map(s.passengerById).whereType<Passenger>();
        final fp = PassagesQuery.hasFinancePending(st);
        final dp = PassagesQuery.hasDataPending(pax);
        if (fp) financeManual++;
        if (dp) dataManual++;
        if (!fp && !dp) okManual++;
      }
      expect(counts.finance, financeManual);
      expect(counts.data, dataManual);
      expect(counts.ok, okManual);
    });

    test('atualiza contagem financeira após registro de pagamento', () {
      final s = store();
      final before = PassagesQuery.countByStatus(
        passages: s.passagesForEvent(SeedData.eventId),
        financialStatusOf: s.financialStatus,
        passengersOf: (g) =>
            g.passengerIds.map(s.passengerById).whereType<Passenger>().toList(),
      );

      // pass-2 no seed: Bruno com 5000 pagos — completa o restante se houver pendência.
      final g = s.passageById('pass-2')!;
      final expected = s.expectedCentsForPassage(g);
      if (expected > g.paidCents) {
        final extra = expected - g.paidCents;
        final result = s.addPayment(
          passageId: g.id,
          extraCents: extra,
          method: PaymentMethod.pix,
          paymentDate: CivilDate.parse('2026-11-20'),
          payerNameSnapshot: g.buyerName,
          paymentAllocations: const [],
        );
        expect(result.ok, isTrue);
      }

      final after = PassagesQuery.countByStatus(
        passages: s.passagesForEvent(SeedData.eventId),
        financialStatusOf: s.financialStatus,
        passengersOf: (g) =>
            g.passengerIds.map(s.passengerById).whereType<Passenger>().toList(),
      );
      expect(after.all, before.all);
      expect(after.finance, lessThanOrEqualTo(before.finance));
    });
  });

  group('filtro por data', () {
    test('cadastro e pagamento na mesma data sem duplicar passagem', () {
      final s = store();
      final date = CivilDate.parse('2026-11-15');
      final created = s.createPassage(
        eventId: SeedData.eventId,
        buyerName: 'Nestor Gabriel',
        paidCents: 6300,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: date,
        paymentDate: date,
        payerNameSnapshot: 'Nestor Gabriel',
        paymentAllocations: const [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: 'day-1',
            amountCents: 3150,
          ),
          PaymentAllocationSpec(
            passengerDraftIndex: 1,
            dayId: 'day-1',
            amountCents: 3150,
          ),
        ],
        passengers: const [
          PassengerDraft(
            name: 'Nestor Gabriel',
            category: PassengerCategory.adult,
            dayIds: ['day-1'],
          ),
          PassengerDraft(
            name: 'Creusa Reis',
            category: PassengerCategory.adult,
            dayIds: ['day-1'],
          ),
        ],
      );
      expect(created.ok, isTrue);

      final result = PassagesQuery.queryByDate(
        passages: s.passagesForEvent(SeedData.eventId),
        date: date,
      );
      final matches = result.items
          .where((i) => i.passage.buyerName == 'Nestor Gabriel')
          .toList();
      expect(matches, hasLength(1));
      expect(matches.single.registeredOnDate, isTrue);
      expect(matches.single.paymentsOnDate, hasLength(1));
      expect(matches.single.receivedOnDateCents, 6300);
      expect(result.uniquePassageCount, greaterThanOrEqualTo(1));
      expect(result.transactionCount, greaterThanOrEqualTo(1));
    });

    test('vários pagamentos na mesma data: 1 passagem, N transações', () {
      final s = store();
      final date = CivilDate.parse('2026-12-01');
      s.createPassage(
        eventId: SeedData.eventId,
        buyerName: 'Multi Pay',
        paidCents: 2000,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-01'),
        paymentDate: date,
        payerNameSnapshot: 'Pagador A',
        paymentAllocations: const [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: 'day-1',
            amountCents: 2000,
          ),
        ],
        passengers: const [
          PassengerDraft(
            name: 'Pax',
            category: PassengerCategory.adult,
            dayIds: ['day-1', 'day-2'],
          ),
        ],
      );
      final passage = s
          .passagesForEvent(SeedData.eventId)
          .firstWhere((p) => p.buyerName == 'Multi Pay');
      final paxId = passage.passengerIds.first;
      s.addPayment(
        passageId: passage.id,
        extraCents: 3000,
        method: PaymentMethod.cash,
        paymentDate: date,
        payerNameSnapshot: 'Pagador B',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: paxId,
            dayId: 'day-2',
            amountCents: 3000,
          ),
        ],
      );

      final refreshed = s.passageById(passage.id)!;
      final result = PassagesQuery.queryByDate(
        passages: [refreshed],
        date: date,
      );
      expect(result.uniquePassageCount, 1);
      expect(result.transactionCount, 2);
      expect(result.receivedCents, 5000);
      expect(result.items.single.registeredOnDate, isFalse);
      expect(result.items.single.paymentsOnDate, hasLength(2));
      expect(
        result.items.single.paymentsOnDate.map((p) => p.payerNameSnapshot),
        containsAll(['Pagador A', 'Pagador B']),
      );
    });

    test('pagamentos em datas diferentes isolam totais por dia', () {
      final s = store();
      final d1 = CivilDate.parse('2026-12-01');
      final d2 = CivilDate.parse('2026-12-10');
      s.createPassage(
        eventId: SeedData.eventId,
        buyerName: 'Congresso Split',
        paidCents: 3150,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-20'),
        paymentDate: d1,
        payerNameSnapshot: 'Nestor Gabriel',
        paymentAllocations: const [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: 'day-1',
            amountCents: 3150,
          ),
        ],
        passengers: const [
          PassengerDraft(
            name: 'Nestor Gabriel',
            category: PassengerCategory.adult,
            dayIds: ['day-1', 'day-2'],
          ),
          PassengerDraft(
            name: 'Creusa Reis',
            category: PassengerCategory.adult,
            dayIds: ['day-1', 'day-2'],
          ),
        ],
      );
      final passage = s
          .passagesForEvent(SeedData.eventId)
          .firstWhere((p) => p.buyerName == 'Congresso Split');
      final creusaId = passage.passengerIds[1];
      s.addPayment(
        passageId: passage.id,
        extraCents: 3150,
        method: PaymentMethod.pix,
        paymentDate: d2,
        payerNameSnapshot: 'Nestor Gabriel',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: creusaId,
            dayId: 'day-2',
            amountCents: 3150,
          ),
        ],
      );

      final r1 = PassagesQuery.queryByDate(
        passages: [s.passageById(passage.id)!],
        date: d1,
      );
      final r2 = PassagesQuery.queryByDate(
        passages: [s.passageById(passage.id)!],
        date: d2,
      );
      expect(r1.receivedCents, 3150);
      expect(r2.receivedCents, 3150);
      expect(
        r1
            .items
            .single
            .paymentsOnDate
            .single
            .allocations!
            .single
            .passengerNameSnapshot,
        'Nestor Gabriel',
      );
      expect(
        r1
            .items
            .single
            .paymentsOnDate
            .single
            .allocations!
            .single
            .eventDate
            .value,
        '2026-10-16',
      );
      expect(
        r2
            .items
            .single
            .paymentsOnDate
            .single
            .allocations!
            .single
            .passengerNameSnapshot,
        'Creusa Reis',
      );
      expect(
        r2
            .items
            .single
            .paymentsOnDate
            .single
            .allocations!
            .single
            .eventDate
            .value,
        '2026-10-17',
      );
    });

    test('legado sem data não entra no filtro cronológico', () {
      final s = store();
      final date = CivilDate.parse('2026-11-15');
      // Seed passages: paymentRecords sem paymentDate.
      final result = PassagesQuery.queryByDate(
        passages: s.passagesForEvent(SeedData.eventId),
        date: date,
      );
      for (final item in result.items) {
        for (final r in item.paymentsOnDate) {
          expect(r.paymentDate, date);
        }
        if (item.registeredOnDate) {
          expect(item.passage.registrationDate, date);
        }
      }
      // Seed não tem registrationDate/paymentDate → nenhum match inventado.
      expect(result.uniquePassageCount, 0);
      expect(
        s
            .passagesForEvent(SeedData.eventId)
            .any(
              (p) =>
                  p.paidCents > 0 && PassagesQuery.hasUndatedReceivedValue(p),
            ),
        isTrue,
      );
    });

    test('não soma alocações ao total da data', () {
      final date = CivilDate.parse('2026-11-15');
      final passage = PassageGroup(
        id: 'x',
        eventId: SeedData.eventId,
        buyerName: 'X',
        passengerIds: const ['a', 'b'],
        paidCents: 6300,
        createdAt: DateTime(2026, 11, 15),
        registrationDate: date,
        paymentRecords: [
          PaymentRecord(
            id: 't1',
            amountCents: 6300,
            method: PaymentMethod.pix,
            paymentDate: date,
            payerNameSnapshot: 'X',
            allocations: [
              PaymentAllocation(
                passengerId: 'a',
                passengerNameSnapshot: 'A',
                dayId: 'day-1',
                eventDate: CivilDate.parse('2026-10-16'),
                amountCents: 3150,
              ),
              PaymentAllocation(
                passengerId: 'b',
                passengerNameSnapshot: 'B',
                dayId: 'day-1',
                eventDate: CivilDate.parse('2026-10-16'),
                amountCents: 3150,
              ),
            ],
          ),
        ],
      );
      final result = PassagesQuery.queryByDate(passages: [passage], date: date);
      expect(result.receivedCents, 6300);
      expect(result.transactionCount, 1);
      expect(result.uniquePassageCount, 1);
    });

    test('preserva paidCents ao consultar por data', () {
      final s = store();
      final before = {
        for (final p in s.passagesForEvent(SeedData.eventId)) p.id: p.paidCents,
      };
      PassagesQuery.queryByDate(
        passages: s.passagesForEvent(SeedData.eventId),
        date: CivilDate.parse('2026-11-15'),
      );
      for (final p in s.passagesForEvent(SeedData.eventId)) {
        expect(p.paidCents, before[p.id]);
      }
    });
  });
}
