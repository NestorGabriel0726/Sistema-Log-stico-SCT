import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/repositories/financial_snapshot_page_verifier.dart';

void main() {
  const sid = 'e4480000-0000-4000-8000-000000000001';
  const eid = 'e4480000-0000-4000-8000-000000000002';
  const env = 'e4480000-0000-4000-8000-000000000003';
  String hash(String value) => sha256.convert(utf8.encode(value)).toString();
  final payload = jsonEncode([{
    'ordinal': 1, 'kind': 'event', 'row_id': eid,
    'body': {'id': eid, 'congregation_id': env, 'name': 'São João'},
  }]);
  Map<String, dynamic> manifest() => {
    'id': sid, 'environment_id': env, 'event_id': eid, 'passage_id': null,
    'count': 1, 'page_size': 100,
    'counts': {'event': 1, 'passages': 0, 'links': 0, 'payments': 0,
      'allocations': 0, 'passengers': 0, 'passenger_days': 0, 'totals': 0},
    'page_hashes': [hash(payload)],
  };
  FinancialSnapshotPageVerifier verifier([Map<String, dynamic>? m]) =>
      FinancialSnapshotPageVerifier(m ?? manifest(), environmentId: env, eventId: eid);
  Map<String, dynamic> page() => {
    'id': sid, 'after': 0, 'last': 1, 'count': 1,
    'payload': payload, 'sha256': hash(payload),
  };
  Map<String, dynamic> end() => {
    'id': sid, 'after': 1, 'last': 1, 'count': 0,
    'payload': '[]', 'sha256': hash('[]'),
  };

  test('R4.2-C2B verifies exact UTF8 bytes and requires terminal page', () {
    final v = verifier();
    expect(v.accept(page()).length, 1);
    expect(v.finished, isFalse);
    expect(v.accept(end()), isEmpty);
    expect(v.finished, isTrue);
    expect(() => v.accept(end()), throwsFormatException);
  });
  test('R4.2-C2B rejects tampering including recomputed digest', () {
    final v = verifier();
    final changed = payload.replaceFirst('São João', 'Alterado');
    expect(() => v.accept({...page(), 'payload': changed}), throwsFormatException);
    expect(() => v.accept({...page(), 'payload': changed, 'sha256': hash(changed)}), throwsFormatException);
    expect(v.accept(page()).length, 1);
  });
  test('R4.2-C2B rejects early end, replay, wrong scope and cursor', () {
    final v = verifier();
    expect(() => v.accept(end()), throwsFormatException);
    expect(() => v.accept({...page(), 'id': eid}), throwsFormatException);
    expect(() => v.accept({...page(), 'after': 100}), throwsFormatException);
    expect(v.accept(page()).length, 1);
    expect(() => v.accept(page()), throwsFormatException);
    expect(v.accept(end()), isEmpty);
  });
  test('R4.2-C2B rejects missing hashes and inconsistent manifest', () {
    expect(() => verifier({...manifest(), 'page_hashes': []}), throwsFormatException);
    expect(() => verifier({...manifest(), 'count': 2}), throwsFormatException);
    expect(() => verifier({...manifest(), 'event_id': env}), throwsFormatException);
    expect(() => verifier({...manifest(), 'page_size': 99}), throwsFormatException);
  });
}
