/// Lógica e regras de negócio de domínio puras.
abstract class DomainCalculations {
  /// Calcula a idade exata de uma pessoa na data de referência.
  /// Usada na isenção de Colo (idade na data do evento).
  static int calculateAgeOnDate({
    required DateTime birthDate,
    required DateTime targetDate,
  }) {
    int age = targetDate.year - birthDate.year;
    if (targetDate.month < birthDate.month ||
        (targetDate.month == birthDate.month &&
            targetDate.day < birthDate.day)) {
      age--;
    }
    return age;
  }

  /// Calcula o valor devido (em centavos) de um passageiro individual.
  ///
  /// Somente [isPayingPassenger] gera cobrança. Colo isento por idade
  /// (ou demais não pagantes) retorna zero.
  static int calculatePassengerDueCents({
    required int selectedDaysCount,
    required int dailyFareCents,
    required bool isPayingPassenger,
  }) {
    if (!isPayingPassenger) return 0;
    if (selectedDaysCount <= 0 || dailyFareCents <= 0) return 0;
    return selectedDaysCount * dailyFareCents;
  }

  /// Determina o status financeiro de uma passagem.
  ///
  /// `expected == 0` e `paid == 0` → NOT_APPLICABLE.
  /// `expected == 0` e `paid > 0` → OVERPAID (não ocultar recebimento).
  static String calculateFinancialStatus({
    required int expectedCents,
    required int paidCents,
  }) {
    if (expectedCents == 0) {
      if (paidCents > 0) return 'OVERPAID';
      return 'NOT_APPLICABLE';
    }
    if (paidCents <= 0) return 'UNPAID';
    if (paidCents < expectedCents) return 'PARTIALLY_PAID';
    if (paidCents == expectedCents) return 'PAID';
    return 'OVERPAID';
  }
}
