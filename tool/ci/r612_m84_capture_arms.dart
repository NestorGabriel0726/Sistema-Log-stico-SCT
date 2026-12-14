part of 'realtime_private_r21_live_test.dart';

Future<void> _runM612CaptureArms({
  required String financialEvent,
  required Future<dynamic> Function(String eventId) openPaged,
  required Future<dynamic> Function(String sid) closePaged,
  required Future<void> Function(bool enabled)? setIdentityCandidate,
}) async {
  if (Platform.environment['SCT_M84_CAPTURE_ARMS'] != '1') return;
  expect(setIdentityCandidate, isNotNull);
  // The caller has already restored the original predicates. Restore that
  // state before returning to the unchanged historical timed gate.
  var identityInstalled = false;
  var m84Installed = false;
  Future<void> identity(bool enabled) async {
    if (identityInstalled == enabled) return;
    await setIdentityCandidate!(enabled);
    identityInstalled = enabled;
  }
  Future<void> toggleM84(String mode) async {
    final result = await Process.run(
      'bash', ['tool/ci/r612_m84_capture_m84_toggle.sh', mode],
      workingDirectory: Directory.current.path,
    );
    expect(result.exitCode, 0, reason: 'M84 capture toggle $mode');
    m84Installed = mode == 'apply';
  }
  final rounds = int.tryParse(Platform.environment['SCT_M84_CAPTURE_ROUNDS'] ?? '3') ?? 3;
  expect(rounds, 3);
  Object? reference;
  var failures = 0;
  Future<void> measureArm(String label, int round, Future<void> Function() prep) async {
    await prep();
    final timer = Stopwatch()..start();
    String? sid;
    try {
      final manifest = Map<String, dynamic>.from(await openPaged(financialEvent) as Map);
      timer.stop();
      sid = manifest['id'] as String;
      expect(manifest['count'], 25013);
      expect((manifest['page_hashes'] as List), hasLength(251));
      final commitment = [manifest['counts'], manifest['page_hashes']];
      reference ??= commitment;
      expect(commitment, reference, reason: 'M612 exact snapshot parity');
      stdout.writeln(
        'M612_CAPTURE_ARM=$label round=$round outcome=ok elapsed_ms=${timer.elapsedMilliseconds} '
        'rows=${manifest['count']} pages=251',
      );
      if (timer.elapsedMilliseconds > 8000) failures++;
    } on PostgrestException catch (error) {
      timer.stop();
      stdout.writeln(
        'M612_CAPTURE_ARM=$label round=$round outcome=error ${_safeError(error)} elapsed_ms=${timer.elapsedMilliseconds}',
      );
      if (error.code != '57014') rethrow;
      failures++;
    } finally {
      timer.stop();
      if (sid != null) {
        expect(await closePaged(sid), isTrue);
        expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.rows WHERE snapshot_id='$sid'"), '0');
      }
      await _sampleR44OpenActivity(round);
    }
  }
  stdout.writeln('M612_CAPTURE_ARMS begin rounds=$rounds');
  try {
    for (var round = 1; round <= rounds; round++) {
      await measureArm('A_original_rls', round, () async {
        await identity(false);
        await _prepareR44Stats('m612_arm_a_original_r$round');
      });
      await measureArm('B_m83_identity', round, () async {
        await identity(true);
        await _prepareR44Stats('m612_arm_b_m83_r$round');
      });
      await measureArm('C_m84_applied', round, () async {
        await toggleM84('apply');
        await _prepareR44Stats('m612_arm_c_m84_r$round');
      });
      await measureArm('D_m84_rollback', round, () async {
        await toggleM84('rollback');
        await _prepareR44Stats('m612_arm_d_rollback_r$round');
      });
    }
  } finally {
    if (m84Installed) await toggleM84('rollback');
    await identity(false);
  }
  stdout.writeln('M612_CAPTURE_DIAGNOSTICS complete rounds=$rounds failures=$failures');
  expect(failures, 0, reason: 'M612 CAPTURE budget or RPC failure');
  stdout.writeln('PASS: M612 CAPTURE arms A/B/C/D measured via signed HTTP open_snapshot');
}

// Independent acceptance after M83 installation. Reuse the exact historical
// large event and obtain one real signed session for all twelve arms.
Future<void> _verifyM612CaptureAfterM83(String key) async {
  const financialEvent = 'e4460000-0000-4000-8000-000000000001';
  Future<void> assertM83() async {
    final result = await Process.run(
      'bash', ['tool/ci/r54_m83_release_identity.sh', 'installed'],
      workingDirectory: Directory.current.path,
    );
    expect(result.exitCode, 0, reason: 'M612 requires exact installed M83');
  }
  await assertM83();
  expect(await _sql("SELECT count(*) FROM public.passages "
      "WHERE event_id='$financialEvent' AND status<>'CANCELLED'"), '5001');
  final storage = _MemoryPkceStorage();
  final client = SupabaseClient(_url, key, authOptions: AuthClientOptions(
    authFlowType: AuthFlowType.pkce, pkceAsyncStorage: storage,
  ));
  var identityInstalled = true;
  Future<void> setIdentity(bool enabled) async {
    if (identityInstalled == enabled) return;
    await _setR54IdentityCandidate(enabled);
    identityInstalled = enabled;
  }
  try {
    final random = Random.secure();
    final password = List.generate(40, (_) => random.nextInt(16).toRadixString(16)).join();
    final email = 'r612-capture-${DateTime.now().microsecondsSinceEpoch}@example.test';
    await client.auth.signUp(email: email, password: password);
    if (client.auth.currentSession == null) {
      await client.auth.signInWithPassword(email: email, password: password);
    }
    final user = client.auth.currentUser!.id;
    expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(user), isTrue);
    await _sql("""
      BEGIN;
      INSERT INTO public.profiles(id,email,full_name)
      SELECT id,email,'R612 synthetic capture reader' FROM auth.users WHERE id='$user'
      ON CONFLICT (id) DO NOTHING;
      INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
      VALUES ('$_congregation','$user','ADMIN','ACTIVE');
      COMMIT;
    """);
    final token = client.auth.currentSession!.accessToken;
    // Exact installed projection, original RLS and signed claims. Read-only
    // plan diagnosis after mandatory measurements, never a fallback.
    Future<void> diagnoseOriginalPlan() async {
      final claims = utf8.decode(base64Url.decode(
        base64Url.normalize(token.split('.')[1]))).replaceAll("'", "''");
      final source = await _sql("SELECT pg_get_functiondef("
        "'sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)'::regprocedure)");
      const start = '  WITH ctx AS MATERIALIZED (';
      const end = 'FROM records ORDER BY k,id LIMIT 100001;';
      const insert = 'INSERT INTO sct_financial_snapshot_private.rows(snapshot_id,ordinal,kind,row_id,body)';
      expect(source.split(start), hasLength(2));
      expect(source.split(end), hasLength(2));
      final from = source.indexOf(start);
      final to = source.indexOf(end, from);
      expect(to, greaterThan(from));
      final capture = source.substring(from,to+end.length);
      expect(capture.split(insert),hasLength(2));
      final projection = capture.replaceFirst(insert,'')
        .replaceAll(RegExp(r'\bp_environment_id\b'),r'$1')
        .replaceAll(RegExp(r'\bp_event_id\b'),r'$2')
        .replaceAll(RegExp(r'\bp_passage_id\b'),r'$3')
        .replaceAll(RegExp(r'\bv_id\b'),r'$4');
      final hash = await _sql("SELECT encode(sha256(convert_to(pg_get_functiondef("
        "'sct_financial_snapshot_private.open_snapshot(uuid,uuid,uuid)'::regprocedure),'UTF8')),'hex')");
      expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(hash),isTrue);
      stdout.writeln('R612_CAPTURE_PLAN_SOURCE sha256=$hash original_rls=true');
      for (final mode in ['force_custom_plan','force_generic_plan']) {
        final clock = Stopwatch()..start();
        try {
          final raw = await _sql("BEGIN READ ONLY; SET LOCAL ROLE sct_financial_snapshot_executor; "
            "SET LOCAL statement_timeout='8s'; SET LOCAL plan_cache_mode='$mode'; "
            "SET LOCAL request.jwt.claim.sub=''; SET LOCAL request.jwt.claims='$claims'; "
            "PREPARE r612_projection(uuid,uuid,uuid,uuid) AS $projection "
            "EXPLAIN (FORMAT JSON, SETTINGS) EXECUTE r612_projection("
            "'$_congregation','$financialEvent',NULL,'00000000-0000-4000-8000-000000000001'); ROLLBACK;");
          final doc = (jsonDecode(raw) as List).single as Map;
          final scans = <String,int>{};
          void visit(Map node) {
            final relation = node['Relation Name'];
            if (relation is String && ['events','passages','passage_passengers',
              'event_passengers','passenger_days','payments','payment_allocations'].contains(relation)) {
              final name = "$relation:${node['Node Type']}";
              scans[name] = (scans[name] ?? 0) + 1;
            }
            for (final child in (node['Plans'] as List? ?? const [])) {
              visit(child as Map);
            }
          }
          visit(doc['Plan'] as Map);
          stdout.writeln('R612_CAPTURE_ORIGINAL_PLAN mode=$mode outcome=ok scans=$scans elapsed_ms=${clock.elapsedMilliseconds}');
        } catch (error) {
          stdout.writeln('R612_CAPTURE_ORIGINAL_PLAN mode=$mode outcome=error ${_safeError(error)} elapsed_ms=${clock.elapsedMilliseconds}');
        }
      }
    }
    Future<dynamic> openPaged(String eventId) async {
      expect(client.auth.currentSession!.accessToken == token, isTrue,
          reason: 'M612 original signed session unchanged');
      return client.rpc('sct_financial_snapshot_open', params: {
        'p_environment_id': _congregation,
        'p_event_id': eventId,
        'p_passage_id': null,
      }).timeout(const Duration(seconds: 20));
    }
    Future<dynamic> closePaged(String sid) =>
      client.rpc('sct_financial_snapshot_close', params: {
        'p_snapshot_id': sid,
        'p_environment_id': _congregation,
        'p_event_id': financialEvent,
      }).timeout(const Duration(seconds: 10));

    await setIdentity(false);
    await _prepareR44Stats('m612_post_m83_original_warm');
    var warmFailed = false;
    final warmClock = Stopwatch()..start();
    try {
      final warm = Map<String, dynamic>.from(await openPaged(financialEvent) as Map);
      final warmSid = warm['id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(warmSid), isTrue);
      try {
        expect(warm['count'], 25013);
        expect(warm['page_hashes'], hasLength(251));
      } finally {
        expect(await closePaged(warmSid), isTrue);
      }
      expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.rows "
          "WHERE snapshot_id='$warmSid'"), '0');
      stdout.writeln('PASS: M612 CAPTURE exact M83 history, signed warm control');
    } on PostgrestException catch (error) {
      if (error.code != '57014') rethrow;
      warmFailed = true;
      stdout.writeln('R612_CAPTURE_WARM outcome=error code=57014 elapsed_ms=${warmClock.elapsedMilliseconds} acceptance_failed=true');
      // Keep the failed control mandatory while collecting independent arms.
      // No retry of the warm request or substitution of optimized results.
      expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.snapshots "
        "WHERE owner_id='$user'"), '0');
    } finally {
      warmClock.stop();
    }
    var armsFailed = true;
    try {
      await _runM612CaptureArms(
        financialEvent: financialEvent,
        openPaged: openPaged,
        closePaged: closePaged,
        setIdentityCandidate: setIdentity,
      );
      armsFailed = false;
    } finally {
      if (warmFailed || armsFailed) {
        await setIdentity(false);
        try {
          await diagnoseOriginalPlan();
        } catch (error) {
          stdout.writeln('R612_CAPTURE_ORIGINAL_PLAN outcome=error ${_safeError(error)}');
        }
      }
    }
    expect(warmFailed, isFalse, reason: 'M612 original warm control failed; measurements do not replace it');
  } finally {
    try {
      await setIdentity(true);
      await assertM83();
    } finally {
      try {
        if (client.auth.currentSession != null) await client.auth.signOut();
      } finally {
        await client.dispose();
        storage.clear();
      }
    }
  }
}
