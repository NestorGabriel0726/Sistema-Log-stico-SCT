part of 'realtime_private_r21_live_test.dart';

String? _r54OriginalViewDefinition;

// Candidate window is restricted to the local CI database. Keep the
// installed migration history, M82 RLS, legacy client routing and all
// existing read/replay/authority checks. Install the exact M83 by CLI.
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
  _r54OriginalViewDefinition=original;
  Future<void> cli(List<String> args) async {
    final result=await Process.run(args.first,args.skip(1).toList());
    expect(result.exitCode,0,reason:'R54 M83 disposable CLI step');
  }

  // Independent full-column owner digest of every existing row, including
  // cancelled passages and large fixtures. No payload or ID in output.
  Future<String> allRows()=>_sql("""
    BEGIN READ ONLY; SET LOCAL statement_timeout='8s';
    SELECT count(*)::text||':'||encode(sha256(convert_to(coalesce(
      jsonb_agg(to_jsonb(v) ORDER BY v.passage_id)::text,'[]'),'UTF8')),'hex')
    FROM public.passage_financial_summary v; ROLLBACK;
  """);
  Future<List<String>> actorRows({int expectedRoots=1}) async {
    final output=<String>[];
    for(final actor in actors) {
      final before=actor.jwt;
      final rows=await actor.client.from('passage_financial_summary').select()
          .eq('event_id',eid).order('passage_id').timeout(const Duration(seconds:8));
      expect(actor.jwt==before,isTrue);
      expect(rows.length,lessThanOrEqualTo(expectedRoots));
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
    await cli(['bash','tool/ci/r54_m83_release_identity.sh','restore']);
    await cli(['supabase','migration','up','--local']);
    await cli(['bash','tool/ci/r54_m83_release_identity.sh','installed']);
    final installed=await definition();
    expect(installed.contains('LATERAL'),isTrue);
    expect(await metadata(),originalMeta);
    expect(await policies(),originalPolicies);
    expect(await allRows(),baselineRows);
    expect(await actorRows(),baselineActors);
    stdout.writeln('PASS: R54 legacy LATERAL installed M83 exact all columns rows=${baselineRows.split(':').first} actors=${actors.length} unchanged metadata RLS');
    await body();
    final afterActors=await actorRows(expectedRoots:3);
    expect((jsonDecode(afterActors.first) as List),hasLength(3));
    // Independent original oracle with real full JWT claims and RLS,
    // no temporary replacement of the installed M83 view.
    final oldQuery=original.trim().replaceFirst(RegExp(r';$'),'');
    final originalActors=<String>[];
    for(final actor in actors) {
      final token=actor.jwt;
      final claims=utf8.decode(base64Url.decode(base64Url.normalize(token.split('.')[1]))).replaceAll("'","''");
      final raw=await _sql("BEGIN READ ONLY; SET LOCAL ROLE authenticated; "
        "SET LOCAL statement_timeout='8s'; SET LOCAL request.jwt.claim.sub=''; "
        "SET LOCAL request.jwt.claims='$claims'; "
        "SELECT coalesce(jsonb_agg(to_jsonb(v) ORDER BY v.passage_id),'[]'::jsonb)::text "
        "FROM ($oldQuery) v WHERE event_id='$eid'; ROLLBACK;");
      final rows=(jsonDecode(raw) as List).cast<Map<String,dynamic>>();
      originalActors.add(jsonEncode(rows.map((r)=>{
        for(final key in (r.keys.toList()..sort())) key:r[key]
      }).toList()));
      expect(actor.jwt,token);
    }
    expect(originalActors,afterActors);
    expect(await definition(),installed);
    stdout.writeln('PASS: R54 legacy LATERAL final authenticated full-column parity');
  } finally {
    await cli(['bash','tool/ci/r54_m83_release_identity.sh','installed']);
    expect(await metadata(),originalMeta);
    expect(await policies(),originalPolicies);
    expect(await _sql('SELECT count(*) FROM supabase_migrations.schema_migrations'),'83');
    stdout.writeln('PASS: R54 legacy LATERAL installed M83 retained exact catalog RLS and history');
  }
}
