part of 'realtime_private_r21_live_test.dart';

Future<void> _runM612CaptureArms({
  required String financialEvent,
  required Future<dynamic> Function(String eventId) openPaged,
  required Future<dynamic> Function(String sid) closePaged,
  required Future<void> Function(bool enabled)? setIdentityCandidate,
}) async {
  if (Platform.environment['SCT_M84_CAPTURE_ARMS'] != '1') return;
  expect(setIdentityCandidate, isNotNull);
  Future<void> toggleM84(String mode) async {
    final result = await Process.run(
      'bash',
      ['tool/ci/r612_m84_capture_m84_toggle.sh', mode],
      workingDirectory: Directory.current.path,
    );
    expect(result.exitCode, 0, reason: 'M84 capture toggle $mode');
  }
  final rounds = int.tryParse(Platform.environment['SCT_M84_CAPTURE_ROUNDS'] ?? '3') ?? 3;
  Future<void> measureArm(String label, int round, Future<void> Function() prep) async {
    await prep();
    final timer = Stopwatch()..start();
    try {
      final manifest = Map<String, dynamic>.from(await openPaged(financialEvent) as Map);
      timer.stop();
      final sid = manifest['id'] as String;
      expect(manifest['count'], 25013);
      expect((manifest['page_hashes'] as List), hasLength(251));
      stdout.writeln(
        'M612_CAPTURE_ARM=$label round=$round outcome=ok elapsed_ms=${timer.elapsedMilliseconds} '
        'rows=${manifest['count']} pages=251',
      );
      expect(await closePaged(sid), isTrue);
      expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.rows WHERE snapshot_id='$sid'"), '0');
    } on PostgrestException catch (error) {
      timer.stop();
      stdout.writeln(
        'M612_CAPTURE_ARM=$label round=$round outcome=error ${_safeError(error)} elapsed_ms=${timer.elapsedMilliseconds}',
      );
      if (error.code != '57014') rethrow;
      return;
    } finally {
      timer.stop();
    }
    await _sampleR44OpenActivity(round);
  }
  stdout.writeln('M612_CAPTURE_ARMS begin rounds=$rounds');
  for (var round = 1; round <= rounds; round++) {
    await measureArm('A_original_rls', round, () async {
      await setIdentityCandidate!(false);
      await _prepareR44Stats('m612_arm_a_original_r$round');
    });
    await measureArm('B_m83_identity', round, () async {
      await setIdentityCandidate!(true);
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
  await setIdentityCandidate!(true);
  stdout.writeln('PASS: M612 CAPTURE arms A/B/C/D measured via signed HTTP open_snapshot');
}