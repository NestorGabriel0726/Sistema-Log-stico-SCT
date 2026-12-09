import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/repositories/supabase_passage_graph_reader.dart';
import 'package:transport_logistics/data/repositories/financial_realtime_dependencies.dart';

void main() {
  String id(String prefix, int n) =>
      '$prefix-0000-4000-8000-${n.toString().padLeft(12, '0')}';
  const event = 'event';
  final passage = id('e4480000', 1);
  final payment = id('e4490000', 1);
  final day = id('e44a0000', 1);
  Map<String, dynamic> root() => {
    'id': passage, 'event_id': event, 'status': 'ACTIVE',
    'buyer_name_snapshot': 'Buyer', 'created_at': '2026-12-04T03:00:00Z',
  };
  Map<String, dynamic> pay(int n) => {
    'id': id('e4490000', n), 'passage_id': passage,
    'status': n == 1205 ? 'VOIDED' : 'ACTIVE',
    'amount_cents': n == 1 ? 1205 : 1, 'payment_method': 'PIX',
    'allocations_known': n == 1, 'payment_date': '2026-12-04',
    'created_at': '2026-12-04T03:00:00Z',
    if (n == 1205) 'voided_at': '2026-12-05T03:00:00Z',
    if (n == 1205) 'void_reason': 'Synthetic',
  };

  Map<String, dynamic> snapshotData({int paymentCount = 0}) => {
    'event': {'id': event, 'congregation_id': 'environment'},
    'passages': [root()],
    'links': <Map<String, dynamic>>[],
    'payments': List.generate(paymentCount, (i) => {
      ...pay(i + 1), 'allocations_known': false,
    }),
    'allocations': <Map<String, dynamic>>[],
    'passengers': <Map<String, dynamic>>[],
    'passenger_days': <Map<String, dynamic>>[],
    'totals': [{
      'passage_id': passage, 'event_id': event, 'total_expected_cents': 0,
      'total_paid_cents': paymentCount == 0 ? 0 :
          1205 + paymentCount - 1 - (paymentCount >= 1205 ? 1 : 0),
    }],
  };
  Future<TransactionalFinancialRead> decode(Map<String, dynamic> data,
      {String? rootId}) => decodeTransactionalFinancialSnapshot(data,
      environmentId: 'environment', eventId: event, passageId: rootId,
      checkScope: () {});

  test('R4.2-C2B shared decoder preserves more than 5000 payments', () async {
    final result = await decode(snapshotData(paymentCount: 5001));
    expect(result.groups.single.paymentRecords.length, 5000);
    expect(result.groups.single.voidedPaymentRecords.single.id, id('e4490000', 1205));
    expect(result.groups.single.paidCents, 6204);
    expect(result.totals.single.paidCents, 6204);
  });

  test('R4.2-C2B shared decoder fails closed on scope and corrupt relations', () async {
    final foreign = snapshotData()
      ..['event'] = {'id': event, 'congregation_id': 'foreign'};
    final orphan = snapshotData()
      ..['payments'] = [{...pay(2), 'passage_id': id('e4480000', 2)}];
    final duplicate = snapshotData()
      ..['payments'] = [pay(2), pay(2)];
    final missing = snapshotData()..remove('allocations');
    final mismatch = snapshotData()
      ..['totals'] = [{
        'passage_id': passage, 'event_id': event,
        'total_expected_cents': 0, 'total_paid_cents': 1,
      }];
    for (final invalid in [foreign, orphan, duplicate, missing, mismatch]) {
      await expectLater(decode(invalid), throwsFormatException);
    }
  });

  test('R4.2-C2B shared decoder rejects missing targeted root', () async {
    await expectLater(decode(snapshotData(), rootId: id('e4480000', 2)),
        throwsFormatException);
    final result = await decode(snapshotData(), rootId: passage);
    expect(result.groups.single.id, passage);
    expect(result.totals.single.passageId, passage);
  });

  test('R4.2B candidate pages links, payments and allocations beyond 1000', () async {
    final data = <PassageGraphPart, List<Map<String, dynamic>>>{
      PassageGraphPart.passages: [root()],
      PassageGraphPart.links: List.generate(1205, (i) => {
        'id': id('e44b0000', i + 1), 'passage_id': passage,
        'event_passenger_id': id('e44c0000', i + 1),
      }),
      PassageGraphPart.payments: List.generate(1205, (i) => pay(i + 1)),
      PassageGraphPart.allocations: List.generate(1205, (i) => {
        'id': id('e44d0000', i + 1), 'payment_id': payment,
        'amount_cents': 1, 'passenger_name_snapshot': 'Synthetic',
        'event_date_snapshot': '2026-12-05',
        'passenger_days': {'event_passenger_id': id('e44c0000', i + 1), 'event_day_id': day},
      }),
    };
    final groups = await readPassageGraph(
      eventId: event, checkScope: () {},
      readPage: (part, parents, cursor, limit) async {
        expect(limit, 200);
        expect(parents.length, lessThanOrEqualTo(100));
        return data[part]!.where((row) {
          final parent = part == PassageGraphPart.allocations
              ? row['payment_id'] : row['passage_id'];
          return (part == PassageGraphPart.passages || parents.contains(parent)) &&
              (cursor == null || (row['id'] as String).compareTo(cursor) > 0);
        }).take(137).toList();
      },
    );
    final g = groups.single;
    expect(g.passengerIds.length, 1205);
    expect(g.paymentRecords.length, 1204);
    expect(g.voidedPaymentRecords.single.id, id('e4490000', 1205));
    expect(g.paidCents, 2408);
    expect(g.paymentRecords.first.allocatedCents, 1205);
    expect(g.paymentRecords.first.allocations!.length, 1205);
    expect(g.paymentRecords.last.allocations, isNull);
    requirePassageGraphPaidParity(groups, [
      RemotePassageTotals(passage, 12050000, 2408),
    ]);
    for (final bad in <List<RemotePassageTotals>>[
      [],
      [RemotePassageTotals(passage, 12050000, 2409)],
      [RemotePassageTotals(id('e4480000', 2), 12050000, 2408)],
    ]) {
      expect(() => requirePassageGraphPaidParity(groups, bad),
          throwsFormatException);
    }
  });

  test('R4.2B candidate rejects foreign child and repeated cursor', () async {
    for (final foreign in [true, false]) {
      await expectLater(readPassageGraph(
        eventId: event, checkScope: () {},
        readPage: (part, parents, cursor, limit) async {
          if (part == PassageGraphPart.passages) return cursor == null ? [root()] : [];
          if (part == PassageGraphPart.links) {
            return [{
              'id': id('e44b0000', 1),
              'passage_id': foreign ? id('e4480000', 2) : passage,
              'event_passenger_id': id('e44c0000', 1),
            }];
          }
          return [];
        },
      ), throwsFormatException);
    }
  });

  test('R4.2B candidate discards graph after scope retirement during child read', () async {
    final pending = Completer<List<Map<String, dynamic>>>();
    final started = Completer<void>();
    var active = true;
    final future = readPassageGraph(
      eventId: event,
      checkScope: () { if (!active) throw StateError('retired'); },
      readPage: (part, parents, cursor, limit) async {
        if (part == PassageGraphPart.passages) return cursor == null ? [root()] : [];
        started.complete();
        return pending.future;
      },
    );
    final rejected = expectLater(future, throwsStateError);
    await started.future;
    active = false;
    pending.complete([]);
    await rejected;
  });

  test('R4.2B-3 rejects changed metadata at identical paid cents and recovers', () async {
    var changed = false;
    Future<List<Map<String, dynamic>>> page(
        PassageGraphPart part, List<String> parents, String? cursor, int limit) async {
      if (cursor != null) return [];
      return switch (part) {
        PassageGraphPart.passages => [root()],
        PassageGraphPart.payments => [
          {...pay(2), 'notes': changed ? 'updated' : 'original'},
        ],
        _ => [],
      };
    }
    Future<List<RemotePassageTotals>> totals() async {
      changed = true;
      return [RemotePassageTotals(passage, 10000, 1)];
    }
    Future<void> authorize() async {}
    await expectLater(readVerifiedPassageGraph(
      eventId: event, checkScope: () {}, validateAuthority: authorize,
      readPage: page, loadTotals: totals,
    ), throwsFormatException);
    final recovered = await readVerifiedPassageGraph(
      eventId: event, checkScope: () {}, validateAuthority: authorize,
      readPage: page, loadTotals: totals,
    );
    expect(recovered.single.paidCents, 1);
    expect(recovered.single.paymentRecords.single.notes, 'updated');
  });

  test('R4.2B-3 denies authority revoked between scans before any replay', () async {
    var allowed = true;
    var pageCalls = 0;
    await expectLater(readVerifiedPassageGraph(
      eventId: event, checkScope: () {},
      validateAuthority: () async {
        if (!allowed) throw StateError('revoked');
      },
      readPage: (part, parents, cursor, limit) async {
        pageCalls++;
        return part == PassageGraphPart.passages && cursor == null ? [root()] : [];
      },
      loadTotals: () async {
        allowed = false;
        return [RemotePassageTotals(passage, 10000, 0)];
      },
    ), throwsStateError);
    // One root page + empty confirmation + empty links and payments.
    expect(pageCalls, 4);
  });

  test('R4.2B-4B targeted graph keeps cancelled root and rejects another id', () async {
    Future<List<Map<String, dynamic>>> page(
        PassageGraphPart part, List<String> parents, String? cursor, int limit) async {
      if (cursor != null) return [];
      return switch (part) {
        PassageGraphPart.passages => [{...root(), 'status': 'CANCELLED'}],
        PassageGraphPart.payments => [pay(1205)],
        _ => [],
      };
    }
    final rows = await readVerifiedPassageGraph(
      eventId: event, passageId: passage, checkScope: () {},
      validateAuthority: () async {}, readPage: page,
      loadTotals: () async => [RemotePassageTotals(passage, 0, 0)],
    );
    expect(rows.single.id, passage);
    expect(rows.single.paidCents, 0);
    expect(rows.single.voidedPaymentRecords.single.amountCents, 1);
    await expectLater(readPassageGraph(
      eventId: event, checkScope: () {}, readPage: page,
      passageId: id('e4480000', 2),
    ), throwsFormatException);
    await expectLater(readPassageGraph(
      eventId: event, checkScope: () {}, readPage: page,
    ), throwsFormatException);
  });

  test('R4.2 final summary rejects expected or paid changes after graph replay', () async {
    for (final changeExpected in [true, false]) {
      var totalsReads = 0;
      await expectLater(readVerifiedPassageGraph(
        eventId: event, checkScope: () {}, validateAuthority: () async {},
        readPage: (part, parents, cursor, limit) async {
          if (cursor != null) return [];
          return switch (part) {
            PassageGraphPart.passages => [root()],
            PassageGraphPart.payments => [pay(2)],
            _ => [],
          };
        },
        loadTotals: () async {
          totalsReads++;
          final changed = totalsReads == 2;
          return [RemotePassageTotals(
              passage, changed && changeExpected ? 20000 : 10000,
              changed && !changeExpected ? 0 : 1)];
        },
      ), throwsFormatException);
      expect(totalsReads, 2);
    }
  });
}
