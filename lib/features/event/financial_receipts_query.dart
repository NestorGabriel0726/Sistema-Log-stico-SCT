import 'package:flutter/foundation.dart';

import '../../domain/models.dart';

/// Detalhe de uma transação datada (uma [PaymentRecord], contada uma vez).
@immutable
class ReceiptTransactionDetail {
  final PaymentRecord record;
  final String passageId;
  final String buyerName;
  final List<String> beneficiaryNames;
  final List<String> eventDayLabels;

  const ReceiptTransactionDetail({
    required this.record,
    required this.passageId,
    required this.buyerName,
    required this.beneficiaryNames,
    required this.eventDayLabels,
  });

  int get amountCents => record.amountCents;
  PaymentMethod get method => record.method;
  String? get payerName => record.payerNameSnapshot;
  String? get receiptPath => record.receiptPath;
}

/// Agregação de recebimentos em uma data civil de pagamento.
@immutable
class ReceiptsByDateBucket {
  final CivilDate date;
  final int pixCents;
  final int cashCents;
  final int otherCents;
  final List<ReceiptTransactionDetail> transactions;

  const ReceiptsByDateBucket({
    required this.date,
    required this.pixCents,
    required this.cashCents,
    required this.otherCents,
    required this.transactions,
  });

  int get totalCents => pixCents + cashCents + otherCents;
  int get transactionCount => transactions.length;
}

/// Recebimentos que não entram na consulta cronológica.
@immutable
class UndatedReceiptsSummary {
  /// Soma de [PaymentRecord.amountCents] com `paymentDate == null`.
  final int recordsWithoutDateCents;

  /// Quantidade de records sem data.
  final int recordsWithoutDateCount;

  /// `paidCents` de passagens sem nenhum [PaymentRecord] (legado pré-rastreamento).
  final int passagesWithoutRecordsCents;

  /// Quantidade de passagens nesse caso.
  final int passagesWithoutRecordsCount;

  const UndatedReceiptsSummary({
    required this.recordsWithoutDateCents,
    required this.recordsWithoutDateCount,
    required this.passagesWithoutRecordsCents,
    required this.passagesWithoutRecordsCount,
  });

  int get totalCents => recordsWithoutDateCents + passagesWithoutRecordsCents;

  bool get hasValues => totalCents > 0;
}

/// Resultado da consulta de recebimentos por data (Etapa F).
@immutable
class FinancialReceiptsQueryResult {
  final CivilDate? rangeStart;
  final CivilDate? rangeEnd;
  final List<ReceiptsByDateBucket> days;
  final UndatedReceiptsSummary undated;
  final int periodPixCents;
  final int periodCashCents;
  final int periodOtherCents;
  final int periodTransactionCount;
  final int uniquePassageCount;

  /// Passageiros distintos com `passengerId` em alocações explícitas do período.
  /// Não inclui legados sem alocação nem inventa beneficiários.
  final int uniqueBeneficiaryCount;

  const FinancialReceiptsQueryResult({
    required this.rangeStart,
    required this.rangeEnd,
    required this.days,
    required this.undated,
    required this.periodPixCents,
    required this.periodCashCents,
    required this.periodOtherCents,
    required this.periodTransactionCount,
    required this.uniquePassageCount,
    required this.uniqueBeneficiaryCount,
  });

  int get periodTotalCents =>
      periodPixCents + periodCashCents + periodOtherCents;

  bool get hasDatedReceipts => days.isNotEmpty;
}

/// Consultas puras do Dashboard financeiro por data (Etapa F).
abstract class FinancialReceiptsQuery {
  static int compareCivilDate(CivilDate a, CivilDate b) =>
      a.value.compareTo(b.value);

  static bool isInRange({
    required CivilDate date,
    required CivilDate? start,
    required CivilDate? end,
  }) {
    if (start != null && compareCivilDate(date, start) < 0) return false;
    if (end != null && compareCivilDate(date, end) > 0) return false;
    return true;
  }

  /// Normaliza intervalo: se só um extremo existir, o outro o espelha;
  /// se início > fim, troca.
  static ({CivilDate? start, CivilDate? end}) normalizeRange({
    CivilDate? start,
    CivilDate? end,
  }) {
    if (start == null && end == null) return (start: null, end: null);
    if (start != null && end == null) return (start: start, end: start);
    if (start == null && end != null) return (start: end, end: end);
    if (compareCivilDate(start!, end!) > 0) {
      return (start: end, end: start);
    }
    return (start: start, end: end);
  }

  static int centsForMethod(PaymentRecord record, PaymentMethod method) {
    return record.method == method ? record.amountCents : 0;
  }

  /// Classifica pelo enum real (`PaymentMethod` = somente `pix` e `cash`).
  /// O campo `other` permanece 0 enquanto não houver outros métodos no modelo;
  /// não reclassifica valores desconhecidos como Pix ou espécie.
  static ({int pix, int cash, int other}) classifyAmount(PaymentRecord record) {
    return switch (record.method) {
      PaymentMethod.pix => (pix: record.amountCents, cash: 0, other: 0),
      PaymentMethod.cash => (pix: 0, cash: record.amountCents, other: 0),
    };
  }

  static ReceiptTransactionDetail detailFor({
    required PassageGroup passage,
    required PaymentRecord record,
    required Map<String, String> dayLabelsById,
  }) {
    final allocs = record.allocations;
    final names = <String>[];
    final days = <String>[];
    if (allocs != null) {
      final seenNames = <String>{};
      final seenDays = <String>{};
      for (final a in allocs) {
        if (seenNames.add(a.passengerId)) {
          names.add(a.passengerNameSnapshot);
        }
        if (seenDays.add(a.dayId)) {
          days.add(dayLabelsById[a.dayId] ?? a.dayId);
        }
      }
    }
    return ReceiptTransactionDetail(
      record: record,
      passageId: passage.id,
      buyerName: passage.buyerName,
      beneficiaryNames: names,
      eventDayLabels: days,
    );
  }

  /// Agrega recebimentos datados e resume legados sem data.
  ///
  /// - [rangeStart]/[rangeEnd] nulos = visão geral (todas as datas).
  /// - Soma apenas [PaymentRecord.amountCents] (nunca alocações).
  /// - Não inventa datas a partir de `createdAt` / `registrationDate`.
  static FinancialReceiptsQueryResult query({
    required Iterable<PassageGroup> passages,
    CivilDate? rangeStart,
    CivilDate? rangeEnd,
    Map<String, String> dayLabelsById = const {},
  }) {
    final range = normalizeRange(start: rangeStart, end: rangeEnd);
    final start = range.start;
    final end = range.end;

    final byDate = <String, List<ReceiptTransactionDetail>>{};
    var undatedRecordCents = 0;
    var undatedRecordCount = 0;
    var legacyNoRecordsCents = 0;
    var legacyNoRecordsCount = 0;

    for (final g in passages) {
      if (g.paymentRecords.isEmpty) {
        if (g.paidCents > 0) {
          legacyNoRecordsCents += g.paidCents;
          legacyNoRecordsCount++;
        }
        continue;
      }

      for (final r in g.paymentRecords) {
        final date = r.paymentDate;
        if (date == null) {
          undatedRecordCents += r.amountCents;
          undatedRecordCount++;
          continue;
        }
        if (!isInRange(date: date, start: start, end: end)) continue;
        byDate
            .putIfAbsent(date.value, () => <ReceiptTransactionDetail>[])
            .add(
              detailFor(passage: g, record: r, dayLabelsById: dayLabelsById),
            );
      }
    }

    final days = <ReceiptsByDateBucket>[];
    final sortedKeys = byDate.keys.toList()..sort();
    var periodPix = 0;
    var periodCash = 0;
    var periodOther = 0;
    var periodTx = 0;
    final passageIds = <String>{};
    final beneficiaryIds = <String>{};

    for (final key in sortedKeys) {
      final txs = byDate[key]!;
      var pix = 0;
      var cash = 0;
      var other = 0;
      for (final t in txs) {
        final c = classifyAmount(t.record);
        pix += c.pix;
        cash += c.cash;
        other += c.other;
        periodTx++;
        passageIds.add(t.passageId);
        final allocs = t.record.allocations;
        if (allocs != null) {
          for (final a in allocs) {
            beneficiaryIds.add(a.passengerId);
          }
        }
      }
      periodPix += pix;
      periodCash += cash;
      periodOther += other;
      days.add(
        ReceiptsByDateBucket(
          date: CivilDate.parse(key),
          pixCents: pix,
          cashCents: cash,
          otherCents: other,
          transactions: List.unmodifiable(txs),
        ),
      );
    }

    return FinancialReceiptsQueryResult(
      rangeStart: start,
      rangeEnd: end,
      days: List.unmodifiable(days),
      undated: UndatedReceiptsSummary(
        recordsWithoutDateCents: undatedRecordCents,
        recordsWithoutDateCount: undatedRecordCount,
        passagesWithoutRecordsCents: legacyNoRecordsCents,
        passagesWithoutRecordsCount: legacyNoRecordsCount,
      ),
      periodPixCents: periodPix,
      periodCashCents: periodCash,
      periodOtherCents: periodOther,
      periodTransactionCount: periodTx,
      uniquePassageCount: passageIds.length,
      uniqueBeneficiaryCount: beneficiaryIds.length,
    );
  }
}
