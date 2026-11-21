import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/core/formatters.dart';
import 'package:transport_logistics/core/utils/domain_calculations.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  group('Cálculos de domínio', () {
    final eventDate = DateTime(2026, 10, 15);

    test('calculateAgeOnDate — útil operacionalmente; não define isenção', () {
      final beforeBirthday = DateTime(2020, 10, 20);
      expect(
        DomainCalculations.calculateAgeOnDate(
          birthDate: beforeBirthday,
          targetDate: eventDate,
        ),
        5,
      );

      final onBirthday = DateTime(2020, 10, 15);
      expect(
        DomainCalculations.calculateAgeOnDate(
          birthDate: onBirthday,
          targetDate: eventDate,
        ),
        6,
      );

      final afterBirthday = DateTime(2020, 10, 10);
      expect(
        DomainCalculations.calculateAgeOnDate(
          birthDate: afterBirthday,
          targetDate: eventDate,
        ),
        6,
      );
    });

    test('calculatePassengerDueCents — somente pagantes geram cobrança', () {
      final duePagante = DomainCalculations.calculatePassengerDueCents(
        selectedDaysCount: 3,
        dailyFareCents: 5000,
        isPayingPassenger: true,
      );
      expect(duePagante, 15000);
      expect(AppFormatters.cents(duePagante), contains('150,00'));

      final dueColo = DomainCalculations.calculatePassengerDueCents(
        selectedDaysCount: 3,
        dailyFareCents: 5000,
        isPayingPassenger: false,
      );
      expect(dueColo, 0);
      expect(AppFormatters.cents(dueColo), contains('0,00'));
    });

    test('calculateFinancialStatus — contrato E1', () {
      expect(
        DomainCalculations.calculateFinancialStatus(
          expectedCents: 0,
          paidCents: 0,
        ),
        'NOT_APPLICABLE',
      );
      expect(
        DomainCalculations.calculateFinancialStatus(
          expectedCents: 0,
          paidCents: 500,
        ),
        'OVERPAID',
      );
      expect(
        DomainCalculations.calculateFinancialStatus(
          expectedCents: 3150,
          paidCents: 0,
        ),
        'UNPAID',
      );
      expect(
        DomainCalculations.calculateFinancialStatus(
          expectedCents: 3150,
          paidCents: 1000,
        ),
        'PARTIALLY_PAID',
      );
      expect(
        DomainCalculations.calculateFinancialStatus(
          expectedCents: 3150,
          paidCents: 3150,
        ),
        'PAID',
      );
      expect(
        DomainCalculations.calculateFinancialStatus(
          expectedCents: 3150,
          paidCents: 4000,
        ),
        'OVERPAID',
      );
      expect(
        AppFormatters.fromCode(
          DomainCalculations.calculateFinancialStatus(
            expectedCents: 0,
            paidCents: 0,
          ),
        ),
        FinancialStatus.notApplicable,
      );
    });

    test('PassengerDomain — idade não isenta; só COLO não paga', () {
      for (final c in [
        PassengerCategory.adult,
        PassengerCategory.student,
        PassengerCategory.minor,
      ]) {
        expect(PassengerDomain.isPayingPassenger(c), isTrue, reason: c.name);
        expect(PassengerDomain.occupiesSeat(c), isTrue, reason: c.name);
      }
      expect(
        PassengerDomain.isPayingPassenger(PassengerCategory.colo),
        isFalse,
      );
      expect(PassengerDomain.occupiesSeat(PassengerCategory.colo), isFalse);
      expect(PassengerDomain.needsResponsible(PassengerCategory.colo), isTrue);
      expect(
        PassengerDomain.needsResponsible(PassengerCategory.adult),
        isFalse,
      );
    });
  });
}
