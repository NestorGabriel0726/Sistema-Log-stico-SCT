part of 'realtime_private_r21_live_test.dart';

// Candidate window is restricted to the local CI database. Keep the
// installed migration history, M82 RLS, legacy client routing and all
// existing read/replay/authority checks. Restore the exact view in finally.
Future<void> _withR54LegacyViewCandidate({
  required String eventId,
  required List<_R5Actor> actors,
  required Future<void> Function() body,
}) async {
  expect(Platform.environment['GITHUB_ACTIONS'],'true');
  expect(Platform.environment['SCT_R21_LIVE_TEST'],'1');
  expect(Platform.environment['SCT_R5_INTEGRATED'],'1');
  final eid=_r5Uuid(eventId);
  expect(await _sql('SELECT count(*) FROM supabase_migrations.schema_migrations'),'82');
  const relation='public.passage_financial_summary';
  Future<String> definition()=>_sql("SELECT pg_get_viewdef('$relation'::regclass,false)");
  Future<String> metadata()=>_sql("""
    SELECT jsonb_build_object('class',to_jsonb(c),
      'columns',(SELECT jsonb_agg(to_jsonb(a) ORDER BY a.attnum)
        FROM pg_attribute a WHERE a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped))::text
    FROM pg_class c WHERE c.oid='$relation'::regclass
  """);
  Future<String> policies()=>_sql("""
    SELECT jsonb_agg(to_jsonb(p) ORDER BY p.schemaname,p.tablename,p.policyname)::text
    FROM pg_policies p WHERE schemaname IN ('public','storage')
  """);
  final original=await definition();
  expect(original.contains('GROUP BY'),isTrue);
  expect(original.contains('LATERAL'),isFalse);
  final originalMeta=await metadata(), originalPolicies=await policies();
  expect((jsonDecode(originalMeta) as Map)['class']['reloptions'],contains('security_invoker=true'));
  final candidate=await File('tool/ci/r54_legacy_summary_candidate.sql').readAsString();

  // Independent full-column owner digest of every existing row, including
  // cancelled passages and large fixtures. No payload or ID in output.
  Future<String> allRows()=>_sql("""
    BEGIN READ ONLY; SET LOCAL statement_timeout='8s';
    SELECT count(*)::text||':'||encode(sha256(convert_to(coalesce(
      jsonb_agg(to_jsonb(v) ORDER BY v.passage_id)::text,'[]'),'UTF8')),'hex')
    FROM public.passage_financial_summary v; ROLLBACK;
  """);
  Future<List<String>> actorRows() async {
    final output=<String>[];
    for(final actor in actors) {
      final before=actor.jwt;
      final rows=await actor.client.from('passage_financial_summary').select()
          .eq('event_id',eid).order('passage_id').timeout(const Duration(seconds:8));
      expect(actor.jwt==before,isTrue);
      expect(rows.length,lessThanOrEqualTo(1));
      final canonical=rows.map((r)=>{
        for(final key in (r.keys.toList()..sort())) key:r[key]
      }).toList();
      output.add(jsonEncode(canonical));
    }
    return output;
  }
  final baselineRows=await allRows();
  expect(int.parse(baselineRows.split(':').first),greaterThanOrEqualTo(5001));
  final baselineActors=await actorRows();
  try {
    await _sql("BEGIN; SET LOCAL statement_timeout='8s'; $candidate COMMIT;");
    expect(await metadata(),originalMeta);
    expect(await policies(),originalPolicies);
    expect(await allRows(),baselineRows);
    expect(await actorRows(),baselineActors);
    stdout.writeln('PASS: R54 legacy LATERAL installed CI candidate exact all columns rows=${baselineRows.split(':').first} actors=${actors.length} unchanged metadata RLS');
    await body();
    final afterActors=await actorRows();
    // Verify final business state against restored original, not merely the
    // empty/unpaid initial case. The original remains the independent oracle.
    await _sql("BEGIN; SET LOCAL statement_timeout='8s'; CREATE OR REPLACE VIEW $relation WITH (security_invoker=true) AS $original; COMMIT;");
    expect(await definition(),original);
    expect(await actorRows(),afterActors);
    stdout.writeln('PASS: R54 legacy LATERAL final authenticated full-column parity');
  } finally {
    // Idempotent restoration in both ordinary and exceptional paths.
    if(await definition()!=original) {
      await _sql("BEGIN; SET LOCAL statement_timeout='8s'; CREATE OR REPLACE VIEW $relation WITH (security_invoker=true) AS $original; COMMIT;");
    }
    expect(await definition(),original);
    expect(await metadata(),originalMeta);
    expect(await policies(),originalPolicies);
    expect(await _sql('SELECT count(*) FROM supabase_migrations.schema_migrations'),'82');
    stdout.writeln('PASS: R54 legacy LATERAL original view restored exact catalog RLS and M82 history');
  }
}
