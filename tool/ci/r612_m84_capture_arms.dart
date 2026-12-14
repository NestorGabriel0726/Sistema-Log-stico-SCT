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
