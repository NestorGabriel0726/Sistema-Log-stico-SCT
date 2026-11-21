import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/widgets/passage_financial_summary.dart';

void main() {
  group('PassageFinancialSummaryData', () {
    test('1) criação sem pagamento: pendente = esperado', () {
      final data = PassageFinancialSummaryData.forCreate(
        expectedCents: 9450,
        receivedNowCents: 0,
        payingPassengerCount: 3,
        coloPassengerCount: 1,
      );
      expect(data.previouslyReceivedCents, 0);
      expect(data.receivedNowCents, 0);
      expect(data.totalReceivedCents, 0);
      expect(data.pendingCents, 9450);
      expect(data.excessCents, 0);
      expect(data.isPartial, isFalse);
      expect(data.isComplete, isFalse);
      expect(data.status, FinancialStatus.unpaid);
    });

    test('2) criação com pagamento integral', () {
      final data = PassageFinancialSummaryData.forCreate(
        expectedCents: 3150,
        receivedNowCents: 3150,
        payingPassengerCount: 1,
        coloPassengerCount: 0,
      );
      expect(data.totalReceivedCents, 3150);
      expect(data.pendingCents, 0);
      expect(data.excessCents, 0);
      expect(data.isComplete, isTrue);
      expect(data.status, FinancialStatus.paid);
    });

    test('3) criação com pagamento parcial', () {
      final data = PassageFinancialSummaryData.forCreate(
        expectedCents: 6300,
        receivedNowCents: 2000,
        payingPassengerCount: 2,
        coloPassengerCount: 0,
      );
      expect(data.pendingCents, 4300);
      expect(data.isPartial, isTrue);
      expect(data.status, FinancialStatus.partial);
    });

    test('4–5) pagamento adicional parcial e que completa', () {
      final partial = PassageFinancialSummaryData.forAdditionalPayment(
        expectedCents: 9450,
        previouslyReceivedCents: 3150,
        receivedNowCents: 2000,
      );
      expect(partial.totalReceivedCents, 5150);
      expect(partial.pendingCents, 4300);
      expect(partial.previouslyReceivedCents, 3150);
      expect(partial.receivedNowCents, 2000);

      final complete = PassageFinancialSummaryData.forAdditionalPayment(
        expectedCents: 9450,
        previouslyReceivedCents: 3150,
        receivedNowCents: 6300,
      );
      expect(complete.totalReceivedCents, 9450);
      expect(complete.pendingCents, 0);
      expect(complete.isComplete, isTrue);
    });

    test('6) pagamento excedente', () {
      final data = PassageFinancialSummaryData.forAdditionalPayment(
        expectedCents: 3150,
        previouslyReceivedCents: 3150,
        receivedNowCents: 500,
      );
      expect(data.totalReceivedCents, 3650);
      expect(data.excessCents, 500);
      expect(data.pendingCents, 0);
      expect(data.hasExcess, isTrue);
      expect(data.status, FinancialStatus.overpaid);
    });

    test('12) valores permanecem em centavos inteiros', () {
      final data = PassageFinancialSummaryData.forCreate(
        expectedCents: 3150,
        receivedNowCents: 199,
        payingPassengerCount: 1,
        coloPassengerCount: 0,
      );
      expect(data.pendingCents, 2951);
      expect(data.totalReceivedCents, 199);
      expect(data.pendingCents + data.totalReceivedCents, data.expectedCents);
    });

    test('preserva recebimentos anteriores no acumulado', () {
      final data = PassageFinancialSummaryData.forAdditionalPayment(
        expectedCents: 10000,
        previouslyReceivedCents: 4000,
        receivedNowCents: 1000,
      );
      expect(data.previouslyReceivedCents, 4000);
      expect(data.totalReceivedCents, 5000);
      expect(data.pendingCents, 5000);
    });
  });
}
