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
          .eq('event_id',eid)
          // postgrest 2.9.1 defaults to DESC; the SQL oracle uses ASC.
          .order('passage_id',ascending:true).timeout(const Duration(seconds:8));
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
    // Compare both SQL definitions in the SAME transaction and claim
    // context, then separately compare the actual HTTP projection. This
    // distinguishes business/RLS drift from wire representation differences.
    // No identifiers, field values, JWTs or raw assertion payloads in logs.
    const columns=<String>{
      'passage_id','event_id','buyer_person_id','buyer_name_snapshot',
      'passage_status','created_at','daily_fare_cents','total_passengers',
      'total_expected_cents','total_paid_cents','balance_cents','financial_status',
    };
    List<Map<String,dynamic>> decodeRows(dynamic raw)=>
      (raw is String?jsonDecode(raw) as List:raw as List).cast<Map<String,dynamic>>();
    Map<String,Map<String,dynamic>> indexed(List<Map<String,dynamic>> rows) {
      final out=<String,Map<String,dynamic>>{};
      for(final row in rows) {
        expect(row.keys.toSet(),columns,reason:'R54 exact column contract');
        final id=_r5Uuid(row['passage_id'] as String);
        expect(out.containsKey(id),isFalse,reason:'R54 duplicate passage');
        out[id]=row;
      }
      expect(out.length,rows.length);
      return out;
    }
    void compare(List<Map<String,dynamic>> left,List<Map<String,dynamic>> right,
        {required String label,required String actor,bool wire=false}) {
      final l=indexed(left),r=indexed(right);
      final sameIds=l.keys.toSet().difference(r.keys.toSet()).isEmpty &&
        r.keys.toSet().difference(l.keys.toSet()).isEmpty;
      final sameOrder=left.length==right.length &&
        List.generate(left.length,(i)=>left[i]['passage_id']==right[i]['passage_id'])
          .every((same)=>same);
      final differences=<String,int>{};
      for(final id in l.keys.where(r.containsKey)) {
        for(final col in columns) {
          final x=l[id]![col], y=r[id]![col];
          // PostgreSQL jsonb and PostgREST JSON may serialize an identical
          // timestamp differently. Compare exact UTC microseconds on the
          // wire only. SQL-to-SQL comparisons remain strictly unchanged.
          final same=wire && col=='created_at' && x is String && y is String
            ? DateTime.parse(x).toUtc().microsecondsSinceEpoch==
              DateTime.parse(y).toUtc().microsecondsSinceEpoch
            : x==y;
          if(!same) differences[col]=(differences[col]??0)+1;
        }
      }
      stdout.writeln('R54_M83_FINAL_PARITY layer=$label actor=$actor '
        'left_rows=${left.length} right_rows=${right.length} '
        'same_ids=$sameIds same_order=$sameOrder columns=${columns.length} differing_columns=$differences');
      expect(sameIds && sameOrder && differences.isEmpty,isTrue,
        reason:'R54 $label exact rows and every field for $actor');
    }
    const labels=['admin','coordinator','helper','captain','assistant','member','external'];
    expect(actors.length,labels.length);
    for(var i=0;i<actors.length;i++) {
      final actor=actors[i],label=labels[i];
      final token=actor.jwt;
      final claims=utf8.decode(base64Url.decode(base64Url.normalize(token.split('.')[1]))).replaceAll("'","''");
      final raw=await _sql("BEGIN READ ONLY; SET LOCAL ROLE authenticated; "
        "SET LOCAL statement_timeout='8s'; SET LOCAL request.jwt.claim.sub=''; "
        "SET LOCAL request.jwt.claims='$claims'; "
        "SELECT jsonb_build_object("
        "'original',(SELECT coalesce(jsonb_agg(to_jsonb(v) ORDER BY v.passage_id),'[]'::jsonb) "
        "FROM ($oldQuery) v WHERE event_id='$eid'),"
        "'installed',(SELECT coalesce(jsonb_agg(to_jsonb(v) ORDER BY v.passage_id),'[]'::jsonb) "
        "FROM public.passage_financial_summary v WHERE event_id='$eid'))::text; ROLLBACK;");
      final pair=jsonDecode(raw) as Map;
      final oldRows=decodeRows(pair['original']);
      final newRows=decodeRows(pair['installed']);
      final httpRows=decodeRows(afterActors[i]);
      compare(oldRows,newRows,label:'sql',actor:label);
      compare(newRows,httpRows,label:'http',actor:label,wire:true);
      // Preserve the ordered API contract independently of map comparison.
      expect(httpRows.map((r)=>r['passage_id']).toList(),
        newRows.map((r)=>r['passage_id']).toList(),reason:'R54 exact HTTP order');
      expect(actor.jwt,token);
    }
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
