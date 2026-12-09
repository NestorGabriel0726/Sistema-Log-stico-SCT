import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/repositories/paged_financial_snapshot_reader.dart';

void main() {
  const sid = 'e4530000-0000-4000-8000-000000000001';
  const eid = 'e4530000-0000-4000-8000-000000000002';
  const env = 'e4530000-0000-4000-8000-000000000003';
  String hash(String value) => sha256.convert(utf8.encode(value)).toString();
  final payload = jsonEncode([{
    'ordinal': 1, 'kind': 'event', 'row_id': eid,
    'body': {'id': eid, 'congregation_id': env},
  }]);
  Map<String, dynamic> manifest() => {
    'id': sid, 'environment_id': env, 'event_id': eid, 'passage_id': null,
    'count': 1, 'page_size': 100,
    'counts': {'event': 1, 'passages': 0, 'links': 0, 'payments': 0,
      'allocations': 0, 'passengers': 0, 'passenger_days': 0, 'totals': 0},
    'page_hashes': [hash(payload)],
  };
  Map<String, dynamic> page(int after) => {
    'id': sid, 'after': after, 'last': 1, 'count': after == 0 ? 1 : 0,
    'payload': after == 0 ? payload : '[]',
    'sha256': hash(after == 0 ? payload : '[]'),
  };

  test('paged reader verifies terminal, closes and returns one graph plus totals', () async {
    final cursors = <int>[];
    var checks = 0;
    var closes = 0;
    final result = await readVerifiedFinancialPages(
      environmentId: env, eventId: eid, checkScope: () {},
      validateAuthority: () async { checks++; },
      open: () async => manifest(),
      readPage: (id, after) async {
        expect(id, sid);
        cursors.add(after);
        return page(after);
      },
      close: (id) async { expect(id, sid); closes++; return true; },
    );
    expect(result.groups, isEmpty);
    expect(result.totals, isEmpty);
    expect(cursors, [0, 1]);
    expect(closes, 1);
    expect(checks, 3);
  });

  test('paged reader never publishes without confirmed close', () async {
    await expectLater(readVerifiedFinancialPages(
      environmentId: env, eventId: eid, checkScope: () {},
      validateAuthority: () async {},
      open: () async => manifest(),
      readPage: (_, after) async => page(after),
      close: (_) async => false,
    ), throwsStateError);
  });

  test('paged reader rejects invalid terminal and attempts cleanup', () async {
    var closes = 0;
    await expectLater(readVerifiedFinancialPages(
      environmentId: env, eventId: eid, checkScope: () {},
      validateAuthority: () async {},
      open: () async => manifest(),
      readPage: (_, after) async => after == 0
          ? page(after) : {...page(after), 'sha256': hash(payload)},
      close: (_) async { closes++; return true; },
    ), throwsFormatException);
    expect(closes, 1);
  });

  test('paged reader does not retry an unconfirmed close', () async {
    var closes = 0;
    await expectLater(readVerifiedFinancialPages(
      environmentId: env, eventId: eid, checkScope: () {},
      validateAuthority: () async {},
      open: () async => manifest(),
      readPage: (_, after) async => page(after),
      close: (_) async { closes++; return false; },
    ), throwsStateError);
    expect(closes, 1);
  });

  test('paged reader rejects authority loss after successful close', () async {
    var checks = 0;
    var closes = 0;
    await expectLater(readVerifiedFinancialPages(
      environmentId: env, eventId: eid, checkScope: () {},
      validateAuthority: () async {
        if (++checks == 3) throw StateError('Authority revoked');
      },
      open: () async => manifest(),
      readPage: (_, after) async => page(after),
      close: (_) async { closes++; return true; },
    ), throwsStateError);
    expect(closes, 1);
  });

  test('paged reader rejects revoked scope between pages without new credentials', () async {
    var current = true;
    var closes = 0;
    await expectLater(readVerifiedFinancialPages(
      environmentId: env, eventId: eid,
      checkScope: () { if (!current) throw StateError('Scope revoked'); },
      validateAuthority: () async {},
      open: () async => manifest(),
      readPage: (_, after) async { current = false; return page(after); },
      close: (_) async { closes++; return true; },
    ), throwsStateError);
    expect(closes, 0);
  });
}
