import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/repositories/operational_chronological_pages.dart';

String _id(int i) => '00000000-0000-0000-0000-${i.toString().padLeft(12, '0')}';
Map<String, dynamic> _row(int i) => {
  'id': _id(i), 'created_at': i <= 250
      ? '2026-12-09T00:00:00Z' : '2026-12-10T00:00:00Z',
  'scope': 'authorized',
};

void main() {
  final ascending = List.generate(1205, (i) => _row(i + 1));
  Future<List<Map<String, dynamic>>> scan(bool forward, {int? count}) {
    final ordered = forward ? ascending : ascending.reversed.toList();
    return readOperationalChronologicalPages(
      ascending: forward, maxRows: count, checkScope: () {},
      accepts: (row) => row['scope'] == 'authorized',
      readPage: (timestamp, id, limit) async {
        final start = id == null ? 0 : ordered.indexWhere((row) =>
            row['id'] == id && row['created_at'] == timestamp) + 1;
        final capped = limit < 137 ? limit : 137;
        return ordered.skip(start).take(capped).toList();
      },
    );
  }

  test('R4 chronological receipts preserve 1205 identities under cap and ties', () async {
    expect(await scan(true), ascending);
  });

  test('R4 chronological history reads beyond 1000 in exact descending order', () async {
    expect(await scan(false, count: 1100), ascending.reversed.take(1100).toList());
    expect(await scan(false, count: 1300), ascending.reversed.toList());
  });

  test('R4 chronological scan rejects repeated cursor and foreign rows', () async {
    for (final second in [_row(1), {..._row(2), 'scope': 'foreign'}]) {
      var calls = 0;
      await expectLater(readOperationalChronologicalPages(
        ascending: true, checkScope: () {},
        accepts: (row) => row['scope'] == 'authorized',
        readPage: (_, _, _) async => [calls++ == 0 ? _row(1) : second],
      ), throwsFormatException);
    }
  });

  test('R4 chronological scan rejects obsolete authority before returning partial rows', () async {
    var active = true;
    await expectLater(readOperationalChronologicalPages(
      ascending: true,
      checkScope: () { if (!active) throw StateError('revoked'); },
      accepts: (_) => true,
      readPage: (_, id, _) async {
        if (id != null) active = false;
        return [id == null ? _row(1) : _row(2)];
      },
    ), throwsStateError);
  });
}
