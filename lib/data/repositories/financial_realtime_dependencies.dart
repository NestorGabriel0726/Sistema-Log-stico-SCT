/// Financial invalidations use only the existing published tables. Relations
/// containing allocation destinations and receipt paths remain SELECT-only.
abstract final class FinancialRealtimeDependencies {
  static const passages = ['passages', 'payments', 'event_passengers', 'event_days', 'events'];
  static const summaries = passages;
  static const attachments = <String>[];
  static const readOnly = ['payment_allocations', 'passage_passengers', 'passenger_days', 'payment_receipts'];
}

/// Server-side per-passage totals, checked against the same event's live
/// projections before the Dashboard exposes a financial figure.
class RemotePassageTotals {
  const RemotePassageTotals(this.passageId, this.expectedCents, this.paidCents);
  final String passageId;
  final int expectedCents;
  final int paidCents;

  factory RemotePassageTotals.fromRow(Map<String, dynamic> row, String eventId) {
    final id = row['passage_id'];
    final expected = row['total_expected_cents'];
    final paid = row['total_paid_cents'];
    if (row['event_id'] != eventId || id is! String || id.isEmpty ||
        expected is! int || expected < 0 || paid is! int || paid < 0) {
      throw const FormatException('Resumo financeiro remoto inválido.');
    }
    return RemotePassageTotals(id, expected, paid);
  }
}
