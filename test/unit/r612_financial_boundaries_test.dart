import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/core/utils/domain_calculations.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/widgets/passage_financial_summary.dart';

void main() {
  group('R6.12 — limites financeiros do transporte', () {
    final event = TransportEvent(
      id: 'r612-family',
      theme: 'Synthetic family',
      kind: EventKind.regionalConvention,
      lifecycle: EventLifecycle.open,
      startDate: DateTime(2027, 7, 10),
      endDate: DateTime(2027, 7, 12),
      dailyFareCents: 12345,
      minimumPayingAge: 6,
    );

    test('mixed categories and selected days preserve exact contractual cents', () {
      final drafts = [
        PassengerDraft(id: 'guardian', name: 'Adult', category: PassengerCategory.adult, dayIds: ['d1', 'd2', 'd3']),
        PassengerDraft(name: 'Minor', category: PassengerCategory.minor, dayIds: ['d1', 'd3']),
        PassengerDraft(name: 'Student', category: PassengerCategory.student, dayIds: ['d2']),
        PassengerDraft(name: 'Exempt Colo', category: PassengerCategory.colo, birthDate: DateTime(2021, 7, 11), responsiblePassengerId: 'guardian', dayIds: ['d1', 'd2', 'd3']),
        PassengerDraft(name: 'Paying Colo', category: PassengerCategory.colo, birthDate: DateTime(2021, 7, 10), responsiblePassengerId: 'guardian', dayIds: ['d1', 'd3']),
      ];
      final dues = drafts.map((draft) => DomainCalculations.calculatePassengerDueCents(
        selectedDaysCount: draft.dayIds.length,
        dailyFareCents: event.dailyFareCents,
        isPayingPassenger: draft.isPayingForEvent(event),
      )).toList();
      expect(dues, [37035, 24690, 12345, 0, 24690]);
      expect(dues.fold<int>(0, (sum, due) => sum + due), 98760);
      expect(drafts.where((d) => d.occupiesSeatForEvent(event)), hasLength(4));
    });

    test('one cent below, exact and above settlement agree with summary', () {
      for (final row in [
        (98759, FinancialStatus.partial, 1, 0, false),
        (98760, FinancialStatus.paid, 0, 0, true),
        (98761, FinancialStatus.overpaid, 0, 1, false),
      ]) {
        final summary = PassageFinancialSummaryData.forAdditionalPayment(
          expectedCents: 98760,
          previouslyReceivedCents: 74070,
          receivedNowCents: row.$1 - 74070,
        );
        expect(summary.totalReceivedCents, row.$1);
        expect(summary.status, row.$2);
        expect(summary.pendingCents, row.$3);
        expect(summary.excessCents, row.$4);
        expect(summary.isComplete, row.$5);
        expect(summary.expectedCents + summary.excessCents,
            summary.totalReceivedCents + summary.pendingCents);
      }
    });

    test('zero fare still counts seats and exposes a positive receipt', () {
      final adult = PassengerDraft(name: 'Adult', category: PassengerCategory.adult, dayIds: ['d1']);
      final freeEvent = event.copyWith(dailyFareCents: 0);
      expect(adult.occupiesSeatForEvent(freeEvent), isTrue);
      expect(DomainCalculations.calculatePassengerDueCents(
        selectedDaysCount: 1, dailyFareCents: freeEvent.dailyFareCents,
        isPayingPassenger: adult.isPayingForEvent(freeEvent),
      ), 0);
      final summary = PassageFinancialSummaryData.forCreate(
        expectedCents: 0, receivedNowCents: 1,
        payingPassengerCount: 1, coloPassengerCount: 0,
      );
      expect(summary.status, FinancialStatus.overpaid);
      expect(summary.totalReceivedCents, 1);
      expect(summary.pendingCents, 0);
      expect(summary.excessCents, 1);
    });

    test('undesignated historical payment does not alter contractual totals', () {
      PassageFinancialSummaryData summary(bool ambiguous) =>
          PassageFinancialSummaryData.forAdditionalPayment(
            expectedCents: 98760, previouslyReceivedCents: 74070,
            receivedNowCents: 24690, hasAmbiguousDayDestination: ambiguous,
          );
      final identified = summary(false);
      final historical = summary(true);
      expect(historical.hasAmbiguousDayDestination, isTrue);
      expect(identified.hasAmbiguousDayDestination, isFalse);
      expect(historical.expectedCents, identified.expectedCents);
      expect(historical.totalReceivedCents, 98760);
      expect(historical.status, FinancialStatus.paid);
      expect(historical.pendingCents, 0);
      expect(historical.excessCents, 0);
    });
  });
}
