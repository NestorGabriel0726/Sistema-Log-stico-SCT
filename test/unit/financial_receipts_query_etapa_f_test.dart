import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/financial_receipts_query.dart';

void main() {
  PaymentAllocation alloc({
    required String passengerId,
    required String name,
    required String dayId,
    required int cents,
  }) => PaymentAllocation(
    passengerId: passengerId,
    passengerNameSnapshot: name,
    dayId: dayId,
    eventDate: CivilDate.parse('2026-10-16'),
    amountCents: cents,
  );

  PassageGroup passage({
    required String id,
    required String buyer,
    required int paidCents,
    required List<PaymentRecord> records,
  }) => PassageGroup(
    id: id,
    eventId: 'ev',
    buyerName: buyer,
    passengerIds: const ['p1'],
    paidCents: paidCents,
    createdAt: DateTime(2026, 10, 1),
    paymentRecords: records,
  );

  group('Pix, espécie e mistos', () {
    test('recebimento em Pix', () {
      final result = FinancialReceiptsQuery.query(
        passages: [
          passage(
            id: 'a',
            buyer: 'A',
            paidCents: 18150,
            records: [
              PaymentRecord(
                amountCents: 18150,
                method: PaymentMethod.pix,
                paymentDate: CivilDate.parse('2026-11-15'),
                payerNameSnapshot: 'A',
              ),
            ],
          ),
        ],
      );
      expect(result.days, hasLength(1));
      expect(result.days.single.pixCents, 18150);
      expect(result.days.single.cashCents, 0);
      expect(result.periodPixCents, 18150);
      expect(result.periodTotalCents, 18150);
    });

    test('recebimento em espécie', () {
      final result = FinancialReceiptsQuery.query(
        passages: [
          passage(
            id: 'a',
            buyer: 'A',
            paidCents: 5000,
            records: [
              PaymentRecord(
                amountCents: 5000,
                method: PaymentMethod.cash,
                paymentDate: CivilDate.parse('2026-11-15'),
              ),
            ],
          ),
        ],
      );
      expect(result.days.single.cashCents, 5000);
      expect(result.periodCashCents, 5000);
    });

    test('ambos os métodos no mesmo dia', () {
      final result = FinancialReceiptsQuery.query(
        passages: [
          passage(
            id: 'a',
            buyer: 'A',
            paidCents: 23150,
            records: [
              PaymentRecord(
                amountCents: 18150,
                method: PaymentMethod.pix,
                paymentDate: CivilDate.parse('2026-11-15'),
              ),
              PaymentRecord(
                amountCents: 5000,
                method: PaymentMethod.cash,
                paymentDate: CivilDate.parse('2026-11-15'),
              ),
            ],
          ),
        ],
      );
      final day = result.days.single;
      expect(day.pixCents, 18150);
      expect(day.cashCents, 5000);
      expect(day.totalCents, 23150);
      expect(day.transactionCount, 2);
    });
  });

  group('agrupamento e períodos', () {
    test('agrupa vários pagamentos por data e separa dias', () {
      final result = FinancialReceiptsQuery.query(
        passages: [
          passage(
            id: 'a',
            buyer: 'A',
            paidCents: 30000,
            records: [
              PaymentRecord(
                amountCents: 10000,
                method: PaymentMethod.pix,
                paymentDate: CivilDate.parse('2026-11-15'),
              ),
              PaymentRecord(
                amountCents: 5000,
                method: PaymentMethod.pix,
                paymentDate: CivilDate.parse('2026-11-15'),
              ),
              PaymentRecord(
                amountCents: 15000,
                method: PaymentMethod.cash,
                paymentDate: CivilDate.parse('2026-11-16'),
              ),
            ],
          ),
        ],
      );
      expect(result.days, hasLength(2));
      expect(result.days[0].date.value, '2026-11-15');
      expect(result.days[0].totalCents, 15000);
      expect(result.days[1].date.value, '2026-11-16');
      expect(result.days[1].totalCents, 15000);
    });

    test('filtra um dia específico', () {
      final day = CivilDate.parse('2026-11-16');
      final result = FinancialReceiptsQuery.query(
        passages: [
          passage(
            id: 'a',
            buyer: 'A',
            paidCents: 30000,
            records: [
              PaymentRecord(
                amountCents: 10000,
                method: PaymentMethod.pix,
                paymentDate: CivilDate.parse('2026-11-15'),
              ),
              PaymentRecord(
                amountCents: 20000,
                method: PaymentMethod.pix,
                paymentDate: day,
              ),
            ],
          ),
        ],
        rangeStart: day,
        rangeEnd: day,
      );
      expect(result.days, hasLength(1));
      expect(result.periodTotalCents, 20000);
    });

    test('filtra período e normalizeRange troca extremos', () {
      final result = FinancialReceiptsQuery.query(
        passages: [
          passage(
            id: 'a',
            buyer: 'A',
            paidCents: 45000,
            records: [
              PaymentRecord(
                amountCents: 10000,
                method: PaymentMethod.pix,
                paymentDate: CivilDate.parse('2026-11-14'),
              ),
              PaymentRecord(
                amountCents: 20000,
                method: PaymentMethod.pix,
                paymentDate: CivilDate.parse('2026-11-15'),
              ),
              PaymentRecord(
                amountCents: 15000,
                method: PaymentMethod.cash,
                paymentDate: CivilDate.parse('2026-11-16'),
              ),
            ],
          ),
        ],
        rangeStart: CivilDate.parse('2026-11-16'),
        rangeEnd: CivilDate.parse('2026-11-15'),
      );
      expect(result.rangeStart!.value, '2026-11-15');
      expect(result.rangeEnd!.value, '2026-11-16');
      expect(result.periodTotalCents, 35000);
      expect(result.periodPixCents, 20000);
      expect(result.periodCashCents, 15000);
    });

    test('limpeza do filtro (sem range) restaura visão geral datada', () {
      final withFilter = FinancialReceiptsQuery.query(
        passages: [
          passage(
            id: 'a',
            buyer: 'A',
            paidCents: 30000,
            records: [
              PaymentRecord(
                amountCents: 10000,
                method: PaymentMethod.pix,
                paymentDate: CivilDate.parse('2026-11-15'),
              ),
              PaymentRecord(
                amountCents: 20000,
                method: PaymentMethod.cash,
                paymentDate: CivilDate.parse('2026-11-16'),
              ),
            ],
          ),
        ],
        rangeStart: CivilDate.parse('2026-11-15'),
        rangeEnd: CivilDate.parse('2026-11-15'),
      );
      expect(withFilter.periodTotalCents, 10000);

      final cleared = FinancialReceiptsQuery.query(
        passages: [
          passage(
            id: 'a',
            buyer: 'A',
            paidCents: 30000,
            records: [
              PaymentRecord(
                amountCents: 10000,
                method: PaymentMethod.pix,
                paymentDate: CivilDate.parse('2026-11-15'),
              ),
              PaymentRecord(
                amountCents: 20000,
                method: PaymentMethod.cash,
                paymentDate: CivilDate.parse('2026-11-16'),
              ),
            ],
          ),
        ],
      );
      expect(cleared.periodTotalCents, 30000);
      expect(cleared.days, hasLength(2));
    });
  });

  group('contagens e alocações', () {
    test('conta transações, passagens e beneficiários únicos', () {
      final result = FinancialReceiptsQuery.query(
        passages: [
          passage(
            id: 'pass-a',
            buyer: 'A',
            paidCents: 10000,
            records: [
              PaymentRecord(
                amountCents: 10000,
                method: PaymentMethod.pix,
                paymentDate: CivilDate.parse('2026-11-15'),
                allocations: [
                  alloc(
                    passengerId: 'n1',
                    name: 'Nestor',
                    dayId: 'd1',
                    cents: 5000,
                  ),
                  alloc(
                    passengerId: 'c1',
                    name: 'Creusa',
                    dayId: 'd1',
                    cents: 5000,
                  ),
                ],
              ),
            ],
          ),
          passage(
            id: 'pass-b',
            buyer: 'B',
            paidCents: 3000,
            records: [
              PaymentRecord(
                amountCents: 3000,
                method: PaymentMethod.cash,
                paymentDate: CivilDate.parse('2026-11-15'),
                allocations: [
                  alloc(
                    passengerId: 'n1',
                    name: 'Nestor',
                    dayId: 'd2',
                    cents: 3000,
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      expect(result.periodTransactionCount, 2);
      expect(result.uniquePassageCount, 2);
      expect(result.uniqueBeneficiaryCount, 2); // n1 e c1
      expect(result.periodTotalCents, 13000);
    });

    test('pagamento com vários beneficiários conta uma única transação', () {
      final result = FinancialReceiptsQuery.query(
        passages: [
          passage(
            id: 'pass-a',
            buyer: 'A',
            paidCents: 9000,
            records: [
              PaymentRecord(
                amountCents: 9000,
                method: PaymentMethod.pix,
                paymentDate: CivilDate.parse('2026-11-15'),
                allocations: [
                  alloc(passengerId: 'a', name: 'A', dayId: 'd1', cents: 3000),
                  alloc(passengerId: 'b', name: 'B', dayId: 'd1', cents: 3000),
                  alloc(passengerId: 'c', name: 'C', dayId: 'd1', cents: 3000),
                ],
              ),
            ],
          ),
        ],
      );
      expect(result.periodTransactionCount, 1);
      expect(result.periodTotalCents, 9000);
      expect(result.uniqueBeneficiaryCount, 3);
      // Não soma alocações de novo:
      expect(result.days.single.transactions.single.amountCents, 9000);
    });

    test('não conta alocações como recebimentos adicionais', () {
      final record = PaymentRecord(
        amountCents: 6300,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-15'),
        allocations: [
          alloc(passengerId: 'a', name: 'A', dayId: 'd1', cents: 3150),
          alloc(passengerId: 'b', name: 'B', dayId: 'd1', cents: 3150),
        ],
      );
      final result = FinancialReceiptsQuery.query(
        passages: [
          passage(id: 'p', buyer: 'X', paidCents: 6300, records: [record]),
        ],
      );
      expect(result.periodTotalCents, 6300);
      expect(result.periodTransactionCount, 1);
    });

    test(
      'sem alocações explícitas não inventa beneficiários (null ou lista vazia)',
      () {
        final result = FinancialReceiptsQuery.query(
          passages: [
            passage(
              id: 'p1',
              buyer: 'A',
              paidCents: 8000,
              records: [
                PaymentRecord(
                  amountCents: 5000,
                  method: PaymentMethod.pix,
                  paymentDate: CivilDate.parse('2026-11-15'),
                ),
                PaymentRecord(
                  amountCents: 3000,
                  method: PaymentMethod.cash,
                  paymentDate: CivilDate.parse('2026-11-15'),
                  allocations: const [],
                ),
              ],
            ),
          ],
        );
        expect(result.periodTransactionCount, 2);
        expect(result.periodTotalCents, 8000);
        expect(result.uniqueBeneficiaryCount, 0);
        expect(result.periodOtherCents, 0);
      },
    );
  });

  group('legados sem data', () {
    test('preserva pagamentos sem paymentDate fora da cronologia', () {
      final result = FinancialReceiptsQuery.query(
        passages: [
          passage(
            id: 'a',
            buyer: 'A',
            paidCents: 8000,
            records: [
              PaymentRecord(
                amountCents: 5000,
                method: PaymentMethod.pix,
                paymentDate: CivilDate.parse('2026-11-15'),
              ),
              PaymentRecord(
                amountCents: 3000,
                method: PaymentMethod.cash,
                // sem data
              ),
            ],
          ),
          PassageGroup(
            id: 'legacy',
            eventId: 'ev',
            buyerName: 'Legado',
            passengerIds: const ['lx'],
            paidCents: 7000,
            createdAt: DateTime(2026, 9, 1),
            paymentRecords: const [],
          ),
        ],
      );
      expect(result.periodTotalCents, 5000);
      expect(result.undated.recordsWithoutDateCents, 3000);
      expect(result.undated.recordsWithoutDateCount, 1);
      expect(result.undated.passagesWithoutRecordsCents, 7000);
      expect(result.undated.passagesWithoutRecordsCount, 1);
      expect(result.undated.totalCents, 10000);
      // Sem dupla contagem do paidCents da passagem com records:
      expect(result.undated.passagesWithoutRecordsCents, isNot(8000));
    });

    test('não usa createdAt/registrationDate como data de pagamento', () {
      final result = FinancialReceiptsQuery.query(
        passages: [
          PassageGroup(
            id: 'a',
            eventId: 'ev',
            buyerName: 'A',
            passengerIds: const ['p1'],
            paidCents: 4000,
            createdAt: DateTime(2026, 11, 15),
            registrationDate: CivilDate.parse('2026-11-15'),
            paymentRecords: [
              PaymentRecord(amountCents: 4000, method: PaymentMethod.pix),
            ],
          ),
        ],
        rangeStart: CivilDate.parse('2026-11-15'),
        rangeEnd: CivilDate.parse('2026-11-15'),
      );
      expect(result.days, isEmpty);
      expect(result.periodTotalCents, 0);
      expect(result.undated.recordsWithoutDateCents, 4000);
    });
  });
}
