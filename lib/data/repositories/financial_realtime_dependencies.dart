/// Financial invalidations use only the existing published tables. Relations
/// containing allocation destinations and receipt paths remain SELECT-only.
abstract final class FinancialRealtimeDependencies {
  static const passages = ['passages', 'payments', 'event_passengers', 'event_days', 'events'];
  static const summaries = passages;
  static const attachments = <String>[];
  static const readOnly = ['payment_allocations', 'passage_passengers', 'passenger_days', 'payment_receipts'];
}
