import '../../domain/models.dart';

/// Filtros de status da tela Passagens (mesmos critérios da UI atual).
enum PassagesStatusFilter { all, finance, data, ok }

/// Contagens por filtro de status, derivadas dos mesmos critérios da lista.
class PassagesFilterCounts {
  final int all;
  final int finance;
  final int data;
  final int ok;

  const PassagesFilterCounts({
    required this.all,
    required this.finance,
    required this.data,
    required this.ok,
  });

  int forFilter(PassagesStatusFilter filter) => switch (filter) {
    PassagesStatusFilter.all => all,
    PassagesStatusFilter.finance => finance,
    PassagesStatusFilter.data => data,
    PassagesStatusFilter.ok => ok,
  };
}

/// Ocorrência de uma passagem em uma data civil (cadastro e/ou pagamentos).
class PassageDateOccurrence {
  final PassageGroup passage;
  final bool registeredOnDate;
  final List<PaymentRecord> paymentsOnDate;

  const PassageDateOccurrence({
    required this.passage,
    required this.registeredOnDate,
    required this.paymentsOnDate,
  });

  bool get matches => registeredOnDate || paymentsOnDate.isNotEmpty;

  /// Soma dos [PaymentRecord.amountCents] da data — sem somar alocações.
  int get receivedOnDateCents =>
      paymentsOnDate.fold<int>(0, (sum, r) => sum + r.amountCents);
}

/// Resultado da consulta cronológica por data (passagens únicas).
class PassagesDateQueryResult {
  final CivilDate date;
  final List<PassageDateOccurrence> items;

  const PassagesDateQueryResult({required this.date, required this.items});

  int get uniquePassageCount => items.length;

  int get registeredCount => items.where((i) => i.registeredOnDate).length;

  int get withPaymentsCount =>
      items.where((i) => i.paymentsOnDate.isNotEmpty).length;

  int get transactionCount =>
      items.fold<int>(0, (sum, i) => sum + i.paymentsOnDate.length);

  int get receivedCents =>
      items.fold<int>(0, (sum, i) => sum + i.receivedOnDateCents);
}

/// Consultas puras da tela Passagens (Etapa C) — testáveis sem UI.
abstract class PassagesQuery {
  static bool hasFinancePending(FinancialStatus status) =>
      status == FinancialStatus.unpaid || status == FinancialStatus.partial;

  static bool hasDataPending(Iterable<Passenger> passengers) =>
      passengers.any((p) => p.hasDataPending);

  static bool matchesStatusFilter({
    required PassagesStatusFilter filter,
    required FinancialStatus financialStatus,
    required Iterable<Passenger> passengers,
  }) {
    final financePending = hasFinancePending(financialStatus);
    final dataPending = hasDataPending(passengers);
    return switch (filter) {
      PassagesStatusFilter.all => true,
      PassagesStatusFilter.finance => financePending,
      PassagesStatusFilter.data => dataPending,
      PassagesStatusFilter.ok => !financePending && !dataPending,
    };
  }

  static PassagesFilterCounts countByStatus({
    required Iterable<PassageGroup> passages,
    required FinancialStatus Function(PassageGroup) financialStatusOf,
    required Iterable<Passenger> Function(PassageGroup) passengersOf,
  }) {
    var all = 0;
    var finance = 0;
    var data = 0;
    var ok = 0;
    for (final g in passages) {
      all++;
      final st = financialStatusOf(g);
      final pax = passengersOf(g);
      final financePending = hasFinancePending(st);
      final dataPending = hasDataPending(pax);
      if (financePending) finance++;
      if (dataPending) data++;
      if (!financePending && !dataPending) ok++;
    }
    return PassagesFilterCounts(all: all, finance: finance, data: data, ok: ok);
  }

  static bool matchesSearch({
    required PassageGroup passage,
    required String query,
    required Iterable<Passenger> passengers,
  }) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (passage.buyerName.toLowerCase().contains(q)) return true;
    return passengers.any((p) => p.name.toLowerCase().contains(q));
  }

  /// Pagamentos com [PaymentRecord.paymentDate] igual à data civil.
  /// Não inventa data para registros legados sem `paymentDate`.
  static List<PaymentRecord> paymentsOnDate(
    PassageGroup passage,
    CivilDate date,
  ) {
    return passage.paymentRecords
        .where((r) => r.paymentDate == date)
        .toList(growable: false);
  }

  static bool registeredOnDate(PassageGroup passage, CivilDate date) =>
      passage.registrationDate == date;

  /// Uma entrada por passagem (ID único), mesmo com vários acontecimentos.
  static PassagesDateQueryResult queryByDate({
    required Iterable<PassageGroup> passages,
    required CivilDate date,
  }) {
    final items = <PassageDateOccurrence>[];
    for (final g in passages) {
      final registered = registeredOnDate(g, date);
      final payments = paymentsOnDate(g, date);
      if (!registered && payments.isEmpty) continue;
      items.add(
        PassageDateOccurrence(
          passage: g,
          registeredOnDate: registered,
          paymentsOnDate: payments,
        ),
      );
    }
    return PassagesDateQueryResult(date: date, items: items);
  }

  /// Indica se há recebimentos consolidados sem data civil rastreável.
  static bool hasUndatedReceivedValue(PassageGroup passage) {
    if (passage.paidCents <= 0) return false;
    if (passage.paymentRecords.isEmpty) return true;
    return passage.paymentRecords.any((r) => r.paymentDate == null);
  }
}
