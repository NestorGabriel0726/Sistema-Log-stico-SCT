// R2.1-F7: explicit CI-only integration test, outside ordinary unit discovery.
// The preceding Python transport suite provides a synthetic event fixture.
// No remote URLs, privileged tokens or credentials in output.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/config/supabase_client.dart';
import 'package:transport_logistics/data/operational_read_context.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/data/repositories/supabase_realtime.dart';

const _url = 'http://127.0.0.1:54321';
const _congregation = 'e2210000-0000-4000-8000-000000000003';
const _event = 'e2210000-0000-4000-8000-000000000004';
const _otherCongregation = 'e2210000-0000-4000-8000-000000000015';
const _otherEvent = 'e2210000-0000-4000-8000-000000000016';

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

// R2.1-F9: test-process-only storage for the real SDK's PKCE verifier.
class _MemoryPkceStorage extends GotrueAsyncStorage {
  final _items = <String, String>{};
  int writes = 0;

  @override
  Future<String?> getItem({required String key}) async => _items[key];

  @override
  Future<void> setItem({required String key, required String value}) async {
    _items[key] = value;
    writes++;
  }

  @override
  Future<void> removeItem({required String key}) async {
    _items.remove(key);
  }

  void clear() => _items.clear();
}

bool _missingPkceStorage(Object error) =>
    error is AssertionError &&
    error.message == 'You need to provide asyncStorage to perform pkce flow.';

// Reproduce the exact original constructor and email signup path. The
// pinned GoTrue SDK asserts before sending the HTTP request. An unrelated
// exception, unexpected success or session is a test failure, not a pass.
Future<void> _verifyMissingPkceStorage(String key) async {
  final client = SupabaseClient(_url, key);
  try {
    final random = Random.secure();
    final password = List.generate(40, (_) => random.nextInt(16).toRadixString(16)).join();
    final email = 'r21-pkce-negative-${DateTime.now().microsecondsSinceEpoch}@example.test';
    var reproduced = false;
    try {
      await client.auth.signUp(email: email, password: password);
    } catch (error) {
      if (!_missingPkceStorage(error)) rethrow;
      reproduced = true;
    }
    expect(reproduced, isTrue, reason: 'Expected missing PKCE storage assertion');
    expect(client.auth.currentSession, isNull);
    stdout.writeln('PASS: R2.1-F9 original SDK constructor reproduces missing PKCE storage assertion');
  } finally {
    await client.dispose();
  }
}

// Fixed stage names and allowlisted error categories only. Never stringify
// an exception, response, channel topic, token or user identifier.
String _safeError(Object error) {
  if (error is AuthException) {
    final status = error.statusCode;
    final safeStatus = const {'400', '401', '403', '422', '429', '500', '502', '503'}
        .contains(status) ? status : 'other';
    final code = error.code;
    final safeCode = const {
      'email_address_invalid', 'email_address_not_authorized',
      'email_exists', 'user_already_exists', 'invalid_credentials',
      'email_not_confirmed', 'over_request_rate_limit',
      'over_email_send_rate_limit', 'signup_disabled',
      'validation_failed', 'unexpected_failure', 'weak_password',
      'bad_jwt', 'session_not_found',
    }.contains(code) ? code : 'other';
    return 'auth status=$safeStatus code=$safeCode';
  }
  if (error is PostgrestException) {
    final code = error.code;
    final safeCode = const {
      '42501', '23503', '23505', '23514', '23502', 'P0001',
      'PGRST116', 'PGRST301', 'PGRST302', 'PGRST303',
    }.contains(code) ? code : 'other';
    return 'postgrest code=$safeCode';
  }
  if (_missingPkceStorage(error)) return 'pkce_storage_missing';
  if (error is AssertionError) return 'sdk_assertion';
  if (error is TimeoutException) return 'timeout';
  if (error is SocketException) return 'socket';
  if (error is HttpException) return 'http';
  if (error is ProcessException) return 'process';
  if (error is StateError) return 'state';
  if (error is TestFailure) return 'assertion';
  if (error is FormatException) return 'format';
  if (error is _FixtureSqlFailure) return 'sql state=${error.state}';
  return 'unexpected';
}

class _FixtureSqlFailure implements Exception {
  const _FixtureSqlFailure(this.state);
  final String state;
}

Future<String> _sql(String statement) async {
  final result = await Process.run(
    'psql',
    ['-XAtq', '-w', '-h', '127.0.0.1', '-p', '54322', '-U', 'postgres',
      '-d', 'postgres', '-v', 'ON_ERROR_STOP=1', '-v', 'VERBOSITY=verbose', '-c', statement],
    environment: {'PGPASSWORD': 'postgres'},
  );
  if (result.exitCode != 0) {
    final match = RegExp(r'(?:ERROR|FATAL):\s+([0-9A-Z]{5}):')
        .firstMatch(result.stderr as String);
    throw _FixtureSqlFailure(match?.group(1) ?? 'unavailable');
  }
  return (result.stdout as String).trim();
}

Future<void> _awaitChannelCount(SupabaseClient client, int count) async {
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  while (client.getChannels().length != count) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('Unexpected number of owned channels');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

/// Local TCP fault injection: the SDK uses real HTTP and WebSocket traffic
/// through a loopback-only proxy. Cutting it destroys existing sockets and
/// rejects new connections until restored. Never changes the server tenant.
class _LocalLink {
  _LocalLink(this.server);
  final ServerSocket server;
  final _sockets = <Socket>{};
  bool _online = true;
  int _generation = 0;

  static Future<_LocalLink> start() async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final link = _LocalLink(server);
    server.listen((socket) => unawaited(link._accept(socket)));
    return link;
  }

  String get url => 'http://127.0.0.1:${server.port}';

  Future<void> _accept(Socket downstream) async {
    if (!_online) {
      downstream.destroy();
      return;
    }
    final generation = _generation;
    _sockets.add(downstream);
    Socket? upstream;
    try {
      final peer = await Socket.connect(InternetAddress.loopbackIPv4, 54321,
          timeout: const Duration(seconds: 5));
      upstream = peer;
      if (!_online || generation != _generation) {
        peer.destroy();
        downstream.destroy();
        return;
      }
      _sockets.add(peer);
      Future<void> forward(Socket from, Socket to) async {
        try {
          await for (final bytes in from) {
            to.add(bytes);
            await to.flush();
          }
        } catch (_) {
          // A cut intentionally terminates both sides of the link.
        } finally {
          from.destroy();
          to.destroy();
        }
      }
      await Future.wait([forward(downstream, peer), forward(peer, downstream)]);
    } catch (_) {
      downstream.destroy();
      upstream?.destroy();
    } finally {
      _sockets.remove(downstream);
      _sockets.remove(upstream);
    }
  }

  void cut() {
    _online = false;
    _generation++;
    for (final socket in List.of(_sockets)) { socket.destroy(); }
    _sockets.clear();
  }

  void restore() => _online = true;

  Future<void> dispose() async {
    cut();
    await server.close();
  }
}

Future<void> _until(bool Function() predicate, {int seconds = 40}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) throw TimeoutException('Recovery barrier');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

Future<void> _verifyNetworkRecovery(String key, String email, String password) async {
  final link = await _LocalLink.start();
  final storage = _MemoryPkceStorage();
  final client = SupabaseClient(link.url, key, authOptions: AuthClientOptions(
    authFlowType: AuthFlowType.pkce, pkceAsyncStorage: storage,
  ));
  final hub = SupabaseRealtimeHub(client);
  StreamSubscription<void>? transport;
  StreamSubscription<String>? snapshots;
  var signals = 0;
  var transportErrors = 0;
  var readErrors = 0;
  final values = <String>[];
  try {
    await client.auth.signInWithPassword(email: email, password: password);
    final stamp = SupabaseRealtimeHub.sessionStamp(client.auth.currentSession);
    expect(stamp, isNotNull);
    transport = hub.watchTables(['events'], eventId: _event).listen(
      (_) => signals++, onError: (Object _) => transportErrors++,
    );
    snapshots = hub.watchSnapshots<String>(['events'], () async {
      final row = await client.from('events').select('theme').eq('id', _event).single();
      return row['theme'] as String;
    }, eventId: _event).listen(values.add, onError: (Object _) => readErrors++);
    await _until(() => signals > 0 && values.isNotEmpty);
    await _awaitChannelCount(client, 2);
    final initial = values.last;
    stdout.writeln('R23_NETWORK ready');
    link.cut();
    await _until(() => transportErrors > 0);
    final missed = await _sql("""
      UPDATE public.events SET theme='R23 disconnected marker'
      WHERE id='$_event' RETURNING id;
    """);
    expect(missed == _event, isTrue);
    await _until(() => readErrors > 0);
    expect(values.last, initial);
    expect(values, isNot(contains('R23 disconnected marker')));
    final beforeReconnect = signals;
    stdout.writeln('R23_NETWORK missed commit and read error verified');
    link.restore();
    await _until(() => signals > beforeReconnect &&
        values.contains('R23 disconnected marker'), seconds: 65);
    expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession) == stamp, isTrue);
    await _awaitChannelCount(client, 2);
    stdout.writeln('R23_NETWORK private rejoin and authenticated reconciliation verified');
    // Prove live CDC independently of the periodic read path.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final beforeUpdate = signals;
    final changed = await _sql("""
      UPDATE public.events SET theme='R23 recovered CDC marker'
      WHERE id='$_event' RETURNING id;
    """);
    expect(changed == _event, isTrue);
    await _until(() => signals > beforeUpdate && values.contains('R23 recovered CDC marker'));
    // Unexpected closure of one owned channel must recreate that slot only.
    // Isolate the transport-only watch first: the SDK can reorder channels
    // after reconnect, so list position alone cannot establish ownership.
    await snapshots.cancel();
    snapshots = null;
    await _awaitChannelCount(client, 1);
    final first = client.getChannels().single;
    final beforeClose = signals;
    await client.removeChannel(first);
    await _until(() => signals > beforeClose && client.getChannels().length == 1,
        seconds: 40);
    expect(client.getChannels().contains(first), isFalse);
    final afterReplacement = signals;
    final replacementChanged = await _sql("""
      UPDATE public.events SET theme='R23 replacement CDC marker'
      WHERE id='$_event' RETURNING id;
    """);
    expect(replacementChanged == _event, isTrue);
    await _until(() => signals > afterReplacement);
    await transport.cancel();
    transport = null;
    await _awaitChannelCount(client, 0);
    stdout.writeln('PASS: R2.3 actual TCP interruption, missed commit reconciliation, private CDC recovery and owned-channel replacement');
  } finally {
    await transport?.cancel();
    await snapshots?.cancel();
    // Restore connectivity for deterministic unsubscribe cleanup.
    link.restore();
    await hub.dispose();
    await client.dispose();
    await link.dispose();
    storage.clear();
  }
}

void main() {
  test('R2.1-F7 actual Flutter hub receives authenticated private CDC', () async {
    SupabaseClient? cleanupClient;
    SupabaseRealtimeHub? cleanupHub;
    StreamIterator<void>? iterator;
    StreamIterator<void>? secondIterator;
    StreamSubscription<int>? oldSnapshot;
    final pkceStorage = _MemoryPkceStorage();
    var stage = 'local_key';
    void step(String next) {
      stdout.writeln('R21_SDK completed=$stage next=$next');
      stage = next;
    }
    stdout.writeln('R21_SDK begin=$stage');
    try {
      final key = await _localKey();
      step('pkce_missing_storage_control');
      await _verifyMissingPkceStorage(key);
      step('client_create');
      final client = cleanupClient = SupabaseClient(
        _url,
        key,
        authOptions: AuthClientOptions(
          authFlowType: AuthFlowType.pkce,
          pkceAsyncStorage: pkceStorage,
        ),
      );
      final hub = cleanupHub = SupabaseRealtimeHub(client);
      step('anonymous_no_channel');
      // Direct SDK uses no anonymous subscription before sign-in.
      await expectLater(hub.watchTables(['events']), emitsDone);
      expect(client.getChannels(), isEmpty);
      step('auth_signup');
      final random = Random.secure();
      final password = List.generate(40, (_) => random.nextInt(16).toRadixString(16)).join();
      final email = 'r21-sdk-${DateTime.now().microsecondsSinceEpoch}@example.test';
      await client.auth.signUp(email: email, password: password);
      step('pkce_verifier_written');
      expect(pkceStorage.writes > 0, isTrue);
      if (client.auth.currentSession == null) {
        step('auth_password_login');
        await client.auth.signInWithPassword(email: email, password: password);
      }
      step('auth_session');
      expect(client.auth.currentSession != null, isTrue);
      final id = client.auth.currentUser?.id;
      if (id == null || !RegExp(r'^[0-9a-f-]{36}$').hasMatch(id)) {
        throw StateError('Invalid synthetic Auth session');
      }
      // Existing fixture and actual membership policy, no client bypass.
      step('fixture_membership');
      await _sql("""
        INSERT INTO public.profiles(id,email,full_name)
        SELECT id,email,'R21 SDK member' FROM auth.users WHERE id='$id'
        ON CONFLICT (id) DO NOTHING;
        INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
        VALUES ('$_congregation','$id','MEMBER','ACTIVE');
      """);
      step('authenticated_read');
      final visible = await client.from('events').select('id').eq('id', _event);
      expect(visible.length, 1);
      step('private_channel_create');
      iterator = StreamIterator(hub.watchTables(['events'], eventId: _event));
      step('private_channel_ready');
      expect(await iterator.moveNext().timeout(const Duration(seconds: 30)), isTrue);
      step('channel_count');
      expect(client.getChannels().length, 1);
      // watchTables has no timer; a second notification must come from the
      // subscribed SDK channel, not the authenticated read fallback.
      step('committed_update');
      final next = iterator.moveNext();
      final changed = await _sql("""
        UPDATE public.events SET theme='R21 SDK committed marker'
        WHERE id='$_event' RETURNING id;
      """);
      expect(changed == _event, isTrue);
      step('cdc_delivery');
      expect(await next.timeout(const Duration(seconds: 20)), isTrue);
      step('updated_authenticated_read');
      final current = await client.from('events').select('theme').eq('id', _event).single();
      expect(current['theme'], 'R21 SDK committed marker');
      // The real hub exposes only void invalidations, not row payloads.
      step('verified');
      stdout.writeln('PASS: R2.1-F7 real Flutter private CDC and authenticated snapshot');

      step('r22_independent_channels');
      secondIterator = StreamIterator(hub.watchTables(['events'], eventId: _event));
      expect(await secondIterator.moveNext().timeout(const Duration(seconds: 30)), isTrue);
      expect(client.getChannels().length, 2);
      await iterator.cancel();
      await _awaitChannelCount(client, 1);
      final remainingSignal = secondIterator.moveNext();
      final secondChanged = await _sql("""
        UPDATE public.events SET theme='R22 SDK remaining channel marker'
        WHERE id='$_event' RETURNING id;
      """);
      expect(secondChanged == _event, isTrue);
      expect(await remainingSignal.timeout(const Duration(seconds: 20)), isTrue);
      final secondRead = await client.from('events').select('theme').eq('id', _event).single();
      expect(secondRead['theme'], 'R22 SDK remaining channel marker');
      stdout.writeln('PASS: R2.2 independent watch cancellation preserves remaining live CDC');

      step('r22_logout_inflight');
      final originalStamp = SupabaseRealtimeHub.sessionStamp(client.auth.currentSession);
      final pendingRead = Completer<int>();
      final readStarted = Completer<void>();
      final oldDone = Completer<void>();
      final obsoleteValues = <int>[];
      final obsoleteErrors = <Object>[];
      oldSnapshot = hub.watchSnapshots<int>([], () {
        if (!readStarted.isCompleted) readStarted.complete();
        return pendingRead.future;
      }).listen(obsoleteValues.add,
          onError: (Object error) => obsoleteErrors.add(error),
          onDone: oldDone.complete);
      await readStarted.future.timeout(const Duration(seconds: 10));
      final closedOnLogout = secondIterator.moveNext();
      await client.auth.signOut();
      expect(await closedOnLogout.timeout(const Duration(seconds: 20)), isFalse);
      await oldDone.future.timeout(const Duration(seconds: 20));
      await _awaitChannelCount(client, 0);
      expect(client.auth.currentSession, isNull);

      step('r22_same_account_relogin');
      await client.auth.signInWithPassword(email: email, password: password);
      expect(client.auth.currentUser?.id == id, isTrue);
      final renewedStamp = SupabaseRealtimeHub.sessionStamp(client.auth.currentSession);
      expect(renewedStamp != null && renewedStamp != originalStamp, isTrue);
      pendingRead.complete(42);
      await Future<void>.delayed(Duration.zero);
      expect(obsoleteValues, isEmpty);
      expect(obsoleteErrors, hasLength(1));
      expect(obsoleteErrors.single, isA<StateError>());
      final newRead = await client.from('events').select('id').eq('id', _event);
      expect(newRead.length, 1);
      step('r22_verified');
      stdout.writeln('PASS: R2.2 logout cancels old channels and same-account relogin rejects obsolete read');

      step('r22_scope_fixture');
      await _sql("""
        INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
        VALUES ('$_otherCongregation','$id','MEMBER','ACTIVE');
      """);
      // Positive control: RLS allows both memberships. Client selection must
      // narrow the catalog and deny the other event before operational reads.
      final both = await client.from('events').select('id');
      expect(both.any((row) => row['id'] == _event), isTrue);
      expect(both.any((row) => row['id'] == _otherEvent), isTrue);
      var generation = 1;
      var activeEnvironment = _congregation;
      final owner = Object();
      OperationalReadScope scope() {
        final g = generation;
        final env = activeEnvironment;
        return OperationalReadScope(
          client: client, environmentId: env, userId: id,
          stamp: renewedStamp!, generation: g, owner: owner,
          isCurrent: () => generation == g && activeEnvironment == env &&
              SupabaseRealtimeHub.sessionStamp(client.auth.currentSession) == renewedStamp,
        );
      }
      final selected = StateProvider<OperationalReadScope?>((_) => scope());
      final container = ProviderContainer(overrides: [
        backendModeProvider.overrideWithValue(BackendMode.supabase),
        supabaseClientProvider.overrideWithValue(client),
        operationalReadScopeProvider.overrideWith((ref) => ref.watch(selected)),
      ]);
      final catalogSub = container.listen(eventsCatalogProvider, (_, __) {});
      try {
        step('r22_selected_catalog');
        final first = await container.read(eventsCatalogProvider.future)
            .timeout(const Duration(seconds: 20));
        expect(first.any((e) => e.id == _event), isTrue);
        expect(first.any((e) => e.id == _otherEvent), isFalse);
        final repo = container.read(eventsRepositoryProvider);
        expect(await repo.getEvent(_otherEvent), isNull);
        await expectLater(scope().requireEvent(_otherEvent), throwsStateError);
        final delayed = Completer<int>();
        final lease = OperationalReadLease(scope(), eventId: _event);
        final started = Completer<void>();
        final old = lease.read(() {
          started.complete();
          return delayed.future;
        });
        final rejection = expectLater(old, throwsStateError);
        await started.future.timeout(const Duration(seconds: 10));
        step('r22_switch_environment');
        activeEnvironment = _otherCongregation;
        generation++;
        container.read(selected.notifier).state = scope();
        final transitional = withoutObsoleteOperationalData(
            container.read(eventsCatalogProvider));
        expect(transitional.valueOrNull?.any((e) => e.id == _event) ?? false, isFalse);
        delayed.complete(99);
        await rejection;
        final second = await container.read(eventsCatalogProvider.future)
            .timeout(const Duration(seconds: 20));
        expect(second.any((e) => e.id == _otherEvent), isTrue);
        expect(second.any((e) => e.id == _event), isFalse);
        expect(await repo.getEvent(_event), isNull);
        await expectLater(scope().requireEvent(_event), throwsStateError);
        step('r22_environment_verified');
        stdout.writeln('PASS: R2.2 selected congregation catalog, foreign event denial and obsolete Riverpod read isolation');
      } finally {
        catalogSub.close();
        container.dispose();
      }
      step('r23_network_recovery');
      await _verifyNetworkRecovery(key, email, password);
      step('r23_verified');
    } catch (error, stack) {
      final line = RegExp(r'realtime_private_r21_live_test\.dart:(\d+):\d+')
          .firstMatch(stack.toString())?.group(1) ?? 'unavailable';
      fail('R2.1-F8 SDK failed stage=$stage category=${_safeError(error)} line=$line');
    } finally {
      // Cleanup must not replace an original diagnostic with a raw SDK error.
      try {
        await iterator?.cancel();
        await secondIterator?.cancel();
        await oldSnapshot?.cancel();
        await cleanupHub?.dispose();
        await cleanupClient?.dispose();
      } catch (error) {
        fail('R2.1-F8 SDK cleanup failed category=${_safeError(error)}');
      } finally {
        pkceStorage.clear();
      }
    }
  }, timeout: const Timeout(Duration(minutes: 4)));
}
