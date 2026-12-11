import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/repositories/operational_id_pages.dart'
    show OperationalPageDiag, readOperationalIdPages;

String id(int n) => 'e4110000-0000-4000-8000-${n.toString().padLeft(12, '0')}';

void main() {
  test('R4.3A collects 1205 IDs under a smaller server cap until empty', () async {
    final source = List.generate(1205, (i) => <String, dynamic>{
      'id': id(i + 1), 'scope': 'selected',
    });
    var requests = 0;
    final result = await readOperationalIdPages(
      checkScope: () {},
      accepts: (row) => row['scope'] == 'selected',
      readPage: (cursor, limit) async {
        requests++;
        expect(limit, 200);
        return source.where((r) => cursor == null ||
            (r['id'] as String).compareTo(cursor) > 0).take(137).toList();
      },
    );
    expect(result, source);
    expect(requests, 10);
  });

  test('R4.3C allocation pageSize 1000 still terminates on empty page', () async {
    final source = List.generate(1205, (i) => <String, dynamic>{
      'id': id(i + 1), 'scope': 'selected',
    });
    var requests = 0;
    final pages = <OperationalPageDiag>[];
    final result = await readOperationalIdPages(
      checkScope: () {},
      pageSize: 1000,
      onPage: pages.add,
      accepts: (row) => row['scope'] == 'selected',
      readPage: (cursor, limit) async {
        requests++;
        expect(limit, 1000);
        return source.where((r) => cursor == null ||
            (r['id'] as String).compareTo(cursor) > 0).take(limit).toList();
      },
    );
    expect(result, source);
    expect(requests, 3); // 1000 + 205 + empty
    expect(pages.map((p) => p.rows).toList(), [1000, 205, 0]);
    expect(pages.first.hasCursor, isFalse);
    expect(pages[1].hasCursor, isTrue);
  });

  test('R4.3A rejects a repeated cursor and a foreign row', () async {
    for (final foreign in [false, true]) {
      await expectLater(readOperationalIdPages(
        checkScope: () {},
        accepts: (row) => row['scope'] == 'selected',
        readPage: (cursor, limit) async => [
          {'id': id(1), 'scope': cursor != null && foreign ? 'foreign' : 'selected'},
        ],
      ), throwsFormatException);
    }
    await expectLater(readOperationalIdPages(
      checkScope: () {},
      accepts: (row) => row['scope'] == 'selected',
      readPage: (cursor, limit) async => [{'id': id(1), 'scope': 'foreign'}],
    ), throwsFormatException);
  });

  test('R4.3A rejects retired context instead of returning a partial list', () async {
    var current = true;
    await expectLater(readOperationalIdPages(
      checkScope: () {
        if (!current) throw StateError('retired');
      },
      accepts: (_) => true,
      readPage: (cursor, limit) async {
        if (cursor != null) current = false;
        return [{'id': id(cursor == null ? 1 : 2)}];
      },
    ), throwsStateError);
  });
}
