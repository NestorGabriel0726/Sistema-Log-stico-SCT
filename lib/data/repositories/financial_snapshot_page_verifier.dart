import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Candidate transport integrity contract. A trusted authenticated manifest
/// commits to ordered page bytes, not a signature or replacement for RLS,
/// the operational lease, TLS or the graph decoder.
class FinancialSnapshotPageVerifier {
  FinancialSnapshotPageVerifier(Map<String, dynamic> manifest, {
    required String environmentId,
    required String eventId,
    String? passageId,
  }) {
    final id = manifest['id'];
    final count = manifest['count'];
    final hashes = manifest['page_hashes'];
    final counts = manifest['counts'];
    if (id is! String || !_uuid.hasMatch(id) ||
        manifest['environment_id'] != environmentId ||
        manifest['event_id'] != eventId ||
        !manifest.containsKey('passage_id') ||
        manifest['passage_id'] != passageId ||
        manifest['page_size'] != pageSize ||
        count is! int || count < 1 || count > 100000 ||
        hashes is! List || hashes.length != (count + pageSize - 1) ~/ pageSize ||
        hashes.any((h) => h is! String || !_hash.hasMatch(h)) ||
        counts is! Map || counts.length != _kinds.length ||
        !_kinds.every((k) => counts[k] is int &&
            (counts[k] as int) >= 0 && (counts[k] as int) <= count)) {
      throw const FormatException('Invalid financial page manifest');
    }
    final total = _kinds.fold<int>(0, (sum, k) => sum + (counts[k] as int));
    if (total != count || counts['event'] != 1 ||
        counts['passages'] != counts['totals'] ||
        counts['links'] != counts['passengers'] ||
        (passageId != null && counts['passages'] != 1)) {
      throw const FormatException('Invalid financial manifest counts');
    }
    snapshotId = id;
    rowCount = count;
    _hashes = List<String>.unmodifiable(hashes.cast<String>());
  }

  static const pageSize = 100;
  static const _kinds = <String>{
    'event', 'passages', 'links', 'payments', 'allocations',
    'passengers', 'passenger_days', 'totals',
  };
  static final _uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
  static final _hash = RegExp(r'^[0-9a-f]{64}$');
  late final String snapshotId;
  late final int rowCount;
  late final List<String> _hashes;
  int _cursor = 0;
  bool _finished = false;

  bool get finished => _finished;

  /// Verifies before decoding. A rejected page never advances the cursor.
  /// The caller must finish the stream and validate graph/authority before
  /// publishing any materialized financial data.
  List<dynamic> accept(Map<String, dynamic> page) {
    final payload = page['payload'];
    final suppliedHash = page['sha256'];
    final remaining = rowCount - _cursor;
    final size = remaining < pageSize ? remaining : pageSize;
    if (_finished || page['id'] != snapshotId ||
        page['after'] != _cursor || page['last'] != _cursor + size ||
        page['count'] != size || payload is! String ||
        payload.length > 1048576 || suppliedHash is! String) {
      throw const FormatException('Invalid financial page envelope');
    }
    final bytes = utf8.encode(payload);
    if (bytes.length > 1048576) {
      throw const FormatException('Financial page byte budget exceeded');
    }
    final computed = sha256.convert(bytes).toString();
    final expected = size == 0
        ? sha256.convert(utf8.encode('[]')).toString()
        : _hashes[_cursor ~/ pageSize];
    if (computed != suppliedHash || computed != expected) {
      throw const FormatException('Financial page digest mismatch');
    }
    final entries = jsonDecode(payload);
    if (entries is! List || entries.length != size ||
        (size == 0 && payload != '[]')) {
      throw const FormatException('Invalid financial page payload');
    }
    for (var i = 0; i < entries.length; i++) {
      final row = entries[i];
      if (row is! Map || row['ordinal'] != _cursor + i + 1 ||
          !_kinds.contains(row['kind']) || row['row_id'] is! String ||
          !_uuid.hasMatch(row['row_id'] as String) || row['body'] is! Map ||
          (row['body'] as Map)[row['kind'] == 'totals' ? 'passage_id' : 'id'] != row['row_id']) {
        throw const FormatException('Invalid financial page row');
      }
    }
    _cursor += size;
    if (size == 0) _finished = true;
    return entries;
  }
}
