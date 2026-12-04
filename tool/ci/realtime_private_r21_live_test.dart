// R2.1-F7: explicit CI-only integration test, outside ordinary unit discovery.
// The preceding Python transport suite provides a synthetic event fixture.
// No remote URLs, privileged tokens or credentials in output.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/data/repositories/supabase_realtime.dart';

const _url = 'http://127.0.0.1:54321';
const _congregation = 'e2210000-0000-4000-8000-000000000003';
const _event = 'e2210000-0000-4000-8000-000000000004';

Future<String> _localKey() async {
  if (Platform.environment['GITHUB_ACTIONS'] != 'true' ||
      Platform.environment['SCT_R21_LIVE_TEST'] != '1') {
    throw StateError('R21 isolated CI context required');
  }
  final result = await Process.run('supabase', ['status', '-o', 'env']);
  if (result.exitCode != 0) throw StateError('Local stack status failed');
  final values = <String, String>{};
  for (final line in (result.stdout as String).split('\n')) {
    final match = RegExp(r'^([A-Z_]+)=(?:"([^"]*)"|([^\s]+))$')
        .firstMatch(line.trim());
    if (match != null) {
      values[match.group(1)!] = match.group(2) ?? match.group(3)!;
    }
  }
  if (values['API_URL'] != _url) {
    throw StateError('Unexpected local API address');
  }
  final key = values['ANON_KEY'] ?? values['PUBLISHABLE_KEY'];
  if (key == null || key.isEmpty) throw StateError('Local key missing');
  return key;
}

Future<String> _sql(String statement) async {
  final result = await Process.run(
    'psql',
    ['-XAtq', '-w', '-h', '127.0.0.1', '-p', '54322', '-U', 'postgres',
      '-d', 'postgres', '-v', 'ON_ERROR_STOP=1', '-c', statement],
    environment: {'PGPASSWORD': 'postgres'},
  );
  if (result.exitCode != 0) throw StateError('Local fixture SQL failed');
  return (result.stdout as String).trim();
}

void main() {
  test('R2.1-F7 actual Flutter hub receives authenticated private CDC', () async {
    final key = await _localKey();
    final client = SupabaseClient(_url, key);
    final hub = SupabaseRealtimeHub(client);
    StreamIterator<void>? iterator;
    try {
      // Direct SDK uses no anonymous subscription before sign-in.
      await expectLater(hub.watchTables(['events']), emitsDone);
      expect(client.getChannels(), isEmpty);
      final random = Random.secure();
      final password = List.generate(40, (_) => random.nextInt(16).toRadixString(16)).join();
      final email = 'r21-sdk-${DateTime.now().microsecondsSinceEpoch}@example.test';
      await client.auth.signUp(email: email, password: password);
      if (client.auth.currentSession == null) {
        await client.auth.signInWithPassword(email: email, password: password);
      }
      final id = client.auth.currentUser?.id;
      if (id == null || !RegExp(r'^[0-9a-f-]{36}$').hasMatch(id)) {
        throw StateError('Invalid synthetic Auth session');
      }
      // Existing fixture and actual membership policy, no client bypass.
      await _sql("""
        INSERT INTO public.profiles(id,email,full_name)
        SELECT id,email,'R21 SDK member' FROM auth.users WHERE id='$id'
        ON CONFLICT (id) DO NOTHING;
        INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
        VALUES ('$_congregation','$id','MEMBER','ACTIVE');
      """);
      final visible = await client.from('events').select('id').eq('id', _event);
      expect(visible.length, 1);
      iterator = StreamIterator(hub.watchTables(['events'], eventId: _event));
      expect(await iterator.moveNext().timeout(const Duration(seconds: 30)), isTrue);
      expect(client.getChannels().length, 1);
      // watchTables has no timer; a second notification must come from the
      // subscribed SDK channel, not the authenticated read fallback.
      final next = iterator.moveNext();
      final changed = await _sql("""
        UPDATE public.events SET theme='R21 SDK committed marker'
        WHERE id='$_event' RETURNING id;
      """);
      expect(changed == _event, isTrue);
      expect(await next.timeout(const Duration(seconds: 20)), isTrue);
      final current = await client.from('events').select('theme').eq('id', _event).single();
      expect(current['theme'], 'R21 SDK committed marker');
      // The real hub exposes only void invalidations, not row payloads.
      print('PASS: R2.1-F7 real Flutter private CDC and authenticated snapshot');
    } catch (_) {
      // Do not emit SDK exception bodies (could include credentials).
      fail('R2.1-F7 real Flutter private channel validation failed');
    } finally {
      await iterator?.cancel();
      await hub.dispose();
      await client.dispose();
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
