// R2.1-F7: explicit CI-only integration test, outside ordinary unit discovery.
// The preceding Python transport suite provides a synthetic event fixture.
// No remote URLs, privileged tokens or credentials in output.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:transport_logistics/data/repositories/financial_snapshot_page_verifier.dart';
import 'package:transport_logistics/data/repositories/paged_financial_snapshot_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/config/auth_mode.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/identity_providers.dart';
import 'package:transport_logistics/domain/authorization/sct_permission.dart';
import '../../test/support/real_network_test_binding.dart';
import 'package:transport_logistics/core/config/supabase_client.dart';
import 'package:transport_logistics/data/operational_read_context.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/data/repositories/supabase_receipts_repository.dart';
import 'package:transport_logistics/features/event/overview_snapshot.dart';
import 'package:transport_logistics/features/event/passengers_query.dart';
import 'package:transport_logistics/features/event/vehicle_operational_query.dart';
import 'package:transport_logistics/features/event/financial_receipts_query.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/data/repositories/supabase_realtime.dart';
import 'package:transport_logistics/data/notification_providers.dart';
import 'package:transport_logistics/data/repositories/supabase_notifications_repository.dart';
import 'package:transport_logistics/domain/repositories/notifications_repository.dart';
import 'package:transport_logistics/domain/repositories/notification_devices_repository.dart';
import 'package:transport_logistics/domain/repositories/device_proof_repository.dart';
import 'package:transport_logistics/features/notifications/push_client_controller.dart';
import '../../test/support/simulated_push_adapter.dart';
import 'package:transport_logistics/data/repositories/supabase_auth_repository.dart';
import 'package:transport_logistics/features/notifications/notification_navigation.dart';
import 'package:transport_logistics/data/repositories/supabase_events_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_vehicles_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_allocations_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_check_in_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_mappers.dart';
import 'package:transport_logistics/data/repositories/supabase_passengers_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_financial_totals_reader.dart';
import 'package:transport_logistics/data/repositories/financial_realtime_dependencies.dart';
import 'package:transport_logistics/data/repositories/supabase_passage_graph_reader.dart';
import 'package:transport_logistics/data/repositories/supabase_passages_repository.dart';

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
      '42501', '23503', '23505', '23514', '23502', 'P0001', '54000', '22000', '22023',
      'PGRST116', 'PGRST301', 'PGRST302', 'PGRST303',
      'PGRST100', 'PGRST101', 'PGRST102', 'PGRST108', 'PGRST125',
      '400', '401', '403', '404', '413', '414', '429', '431', '494',
      // Fixed codes only: distinguish server cancellation, resource and
      // pool/connection failures without exposing exception messages.
      '57014', '55P03', '40P01', '40001', '53200', '53300', '53400',
      '08000', '08003', '08006', '57P01', '57P02', '57P03',
      'PGRST000', 'PGRST001', 'PGRST002', 'PGRST003', 'PGRST121',
      'PGRSTX00', '502', '503', '504',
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
  // Aggregate transport counters only; never inspect or retain payloads.
  int upstreamBytes = 0;
  int downstreamBytes = 0;
  int connections = 0;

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
    connections++;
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
            if (identical(from, downstream)) {
              upstreamBytes += bytes.length;
            } else {
              downstreamBytes += bytes.length;
            }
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

/// Two independent real Auth clients, one continuously observing Riverpod
/// providers, the other writing via existing authorized RPCs. SQL is used
/// only for disposable fixtures and isolated row-change stimuli.
Future<void> _verifyOperationalDependencies(SupabaseClient reader, String key) async {
  const day = 'e2210000-0000-4000-8000-000000000005';
  const day2 = 'e2210000-0000-4000-8000-000000000006';
  const bus = 'e2210000-0000-4000-8000-000000000007';
  const stop = 'e2210000-0000-4000-8000-000000000018';
  const targetBus = 'e2240000-0000-4000-8000-000000000001';
  final storage = _MemoryPkceStorage();
  final writer = SupabaseClient(_url, key, authOptions: AuthClientOptions(
    authFlowType: AuthFlowType.pkce, pkceAsyncStorage: storage,
  ));
  ProviderContainer? container;
  final random = Random.secure();
  final password = List.generate(40, (_) => random.nextInt(16).toRadixString(16)).join();
  final email = 'r24-writer-${DateTime.now().microsecondsSinceEpoch}@example.test';
  try {
    await writer.auth.signUp(email: email, password: password);
    if (writer.auth.currentSession == null) {
      await writer.auth.signInWithPassword(email: email, password: password);
    }
    final readerId = reader.auth.currentUser!.id;
    final writerId = writer.auth.currentUser!.id;
    expect(readerId == writerId, isFalse);
    expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(writerId), isTrue);
    expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(readerId), isTrue);
    final beforeGrant = await reader.from('vehicles').select('id').eq('event_id', _event);
    expect(beforeGrant, isEmpty); // R2.1 read-only member cannot see operations.
    await _sql("""
      INSERT INTO public.profiles(id,email,full_name)
      SELECT id,email,'R24 synthetic writer' FROM auth.users WHERE id='$writerId'
      ON CONFLICT (id) DO NOTHING;
      INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
      VALUES ('$_congregation','$writerId','ADMIN','ACTIVE');
      UPDATE public.congregation_members SET role='ADMIN'
      WHERE congregation_id='$_congregation' AND user_id='$readerId';
      INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
      VALUES ('$targetBus','$_event','R24 target','BUS',40,40,'ACTIVE');
    """);
    final stamp = SupabaseRealtimeHub.sessionStamp(reader.auth.currentSession)!;
    var generation = 1;
    var environment = _congregation;
    final owner = Object();
    OperationalReadScope scope() {
      final g = generation, e = environment;
      return OperationalReadScope(client: reader, environmentId: e,
        userId: readerId, stamp: stamp, generation: g, owner: owner,
        isCurrent: () => generation == g && environment == e &&
          SupabaseRealtimeHub.sessionStamp(reader.auth.currentSession) == stamp);
    }
    final selected = StateProvider<OperationalReadScope?>((_) => scope());
    final c = container = ProviderContainer(overrides: [
      backendModeProvider.overrideWithValue(BackendMode.supabase),
      supabaseClientProvider.overrideWithValue(reader),
      operationalReadScopeProvider.overrideWith((ref) => ref.watch(selected)),
    ]);
    final catalog = eventsCatalogProvider;
    final detail = eventDetailProvider(_event);
    final days = eventDaysProvider(_event);
    final vehicles = eventVehiclesProvider(_event);
    final passengers = eventPassengersProvider(_event);
    final allocations = eventAllocationsProvider(_event);
    final checkIns = eventCheckInsProvider(_event);
    c.listen(catalog, (_, __) {});
    c.listen(detail, (_, __) {});
    c.listen(days, (_, __) {});
    c.listen(vehicles, (_, __) {});
    c.listen(passengers, (_, __) {});
    c.listen(allocations, (_, __) {});
    c.listen(checkIns, (_, __) {});
    List<T> currentList<T>(AsyncValue<List<T>> data) =>
      withoutObsoleteOperationalData(data).valueOrNull ?? <T>[];
    TransportEvent? currentEvent() =>
      withoutObsoleteOperationalData(c.read(detail)).valueOrNull;
    List<EventDay> currentDays() => currentList(c.read(days));
    List<Vehicle> currentVehicles() => currentList(c.read(vehicles));
    List<Passenger> currentPassengers() => currentList(c.read(passengers));
    List<Allocation> currentAllocations() => currentList(c.read(allocations));
    List<CheckInRecord> currentChecks() => currentList(c.read(checkIns));
    Future<Map<String,dynamic>> rpc(String name, Map<String,dynamic> params) async {
      final result = await writer.rpc(name, params: params);
      expect(result is Map && result['success'] == true, isTrue,
        reason: 'R24 authorized RPC: $name');
      return Map<String,dynamic>.from(result as Map);
    }
    await Future.wait<dynamic>([
      c.read(catalog.future), c.read(detail.future), c.read(days.future),
      c.read(vehicles.future), c.read(passengers.future), c.read(allocations.future),
      c.read(checkIns.future),
    ]).timeout(const Duration(seconds: 30));
    expect(currentDays().any((d) => d.id == day2), isTrue);
    expect(currentVehicles().any((v) => v.id == bus), isTrue);
    expect(currentPassengers(), isNotEmpty);
    stdout.writeln('R24_OPERATIONS ready');

    // Day-only mutation, unchanged event start/end. No manual invalidation.
    await _sql("UPDATE public.event_days SET label='R24 independent day' WHERE id='$day'");
    await _until(() => currentDays().any((d) => d.id == day && d.label == 'R24 independent day'));
    await _sql("UPDATE public.events SET theme='R24 event marker' WHERE id='$_event'");
    await _until(() => currentEvent()?.theme == 'R24 event marker' &&
        currentList(c.read(catalog)).any((e) => e.id == _event && e.theme == 'R24 event marker'));
    stdout.writeln('R24_OPERATIONS event and independent day verified');

    await _sql("UPDATE public.vehicle_stops SET name='R24 pickup marker' WHERE id='$stop'");
    await _until(() => currentVehicles().any((v) => v.id == bus &&
        v.stops.any((s) => s.id == stop && s.name == 'R24 pickup marker')));
    await rpc('set_vehicle_day_departure', {
      'p_vehicle_id': bus, 'p_event_day_id': day, 'p_departure_minutes': 375,
    });
    await _until(() => currentVehicles().any((v) => v.id == bus &&
        v.remoteDepartureSchedules.any((s) => s.dayId == day && s.departureMinutes == 375)));
    await rpc('set_vehicle_day_departure', {
      'p_vehicle_id': bus, 'p_event_day_id': day, 'p_departure_minutes': null,
    });
    await _until(() => currentVehicles().any((v) => v.id == bus &&
        !v.remoteDepartureSchedules.any((s) => s.dayId == day)));
    stdout.writeln('R24_OPERATIONS stop and departure insert/delete verified');

    // Synthetic passage setup only; no financial projection is watched.
    await rpc('create_passage_group', {
      'p_event_id': _event, 'p_buyer_name': 'R24 operational fixture',
      'p_paid_cents': 20000, 'p_payment_method': 'PIX',
      'p_passengers': [
        for (final name in ['R24 traveler A','R24 traveler B']) {
          'name': name, 'category': 'ADULT', 'day_ids': [day],
          'allocations': [{'event_day_id': day, 'amount_cents': 10000}],
        },
      ],
    });
    await rpc('create_passage_group', {
      'p_event_id': _event, 'p_buyer_name': 'R24 unpaid day fixture',
      'p_paid_cents': 0, 'p_payment_method': 'PIX',
      'p_passengers': [{'name': 'R24 day traveler','category': 'ADULT','day_ids': [day]}],
    });
    await _until(() => ['R24 traveler A','R24 traveler B','R24 day traveler'].every(
        (name) => currentPassengers().any((p) => p.name == name)));
    final traveler = currentPassengers().firstWhere((p) => p.name == 'R24 traveler A').id;
    final substitute = currentPassengers().firstWhere((p) => p.name == 'R24 traveler B').id;
    final dayTraveler = currentPassengers().firstWhere((p) => p.name == 'R24 day traveler').id;
    await rpc('replace_passenger_days', {
      'p_event_passenger_id': dayTraveler, 'p_day_ids': [day2],
    });
    await _until(() => currentPassengers().any((p) => p.id == dayTraveler &&
        p.dayIds.length == 1 && p.dayIds.single == day2));
    stdout.writeln('R24_OPERATIONS passenger creation and unpublished day link verified');

    final allocated = await rpc('allocate_passenger_for_day', {
      'p_passenger_id': traveler, 'p_event_day_id': day,
      'p_vehicle_id': bus, 'p_stop_id': stop,
    });
    final original = allocated['allocation_id'] as String;
    await _until(() => currentAllocations().any((a) => a.id == original &&
        a.isActive && a.stopId == stop && a.vehicleId == bus));
    await rpc('relocate_travel_group', {
      'p_allocation_ids': [original], 'p_target_vehicle_id': targetBus, 'p_stop_id': null,
    });
    await _until(() => currentAllocations().any((a) => a.id == original &&
        a.status == AllocationStatus.relocated && a.relocatedToVehicleId == targetBus) &&
        currentAllocations().any((a) => a.passengerId == traveler &&
          a.isActive && a.vehicleId == targetBus));
    final relocated = currentAllocations().firstWhere((a) =>
        a.passengerId == traveler && a.isActive).id;
    await rpc('set_checkin_outcome', {
      'p_allocation_id': relocated, 'p_trip_direction': 'OUTBOUND',
      'p_outcome': 'ATTENDED', 'p_confirm_early': true,
    });
    await _until(() => currentChecks().any((r) => r.allocationId == relocated &&
        r.direction == 'OUTBOUND' && r.isAttended));
    await rpc('set_checkin_outcome', {
      'p_allocation_id': relocated, 'p_trip_direction': 'RETURN',
      'p_outcome': 'ATTENDED', 'p_confirm_early': true,
    });
    await _until(() => currentChecks().any((r) => r.allocationId == relocated &&
        r.direction == 'RETURN' && r.isAttended));
    for (final direction in ['RETURN','OUTBOUND']) {
      await rpc('revert_checkin', {
        'p_allocation_id': relocated, 'p_trip_direction': direction,
      });
      await _until(() => c.read(checkIns).hasValue && !c.read(checkIns).hasError &&
        !c.read(checkIns).isLoading && !currentChecks().any((r) =>
          r.allocationId == relocated && r.direction == direction));
    }
    stdout.writeln('R24_OPERATIONS allocation, relocation, outbound/return and revert verified');
    final replaced = await rpc('substitute_allocated_passenger', {
      'p_allocation_id': relocated, 'p_substitute_passenger_id': substitute,
      'p_stop_id': null,
    });
    final replacement = replaced['allocation_id'] as String;
    await _until(() => currentAllocations().any((a) => a.id == relocated && !a.isActive) &&
        currentAllocations().any((a) => a.id == replacement && a.isActive &&
          a.passengerId == substitute && a.replacedPassengerId == traveler));
    await rpc('mark_passenger_desisted', {
      'p_allocation_id': replacement, 'p_reason': 'R24 fixture',
    });
    await _until(() => currentAllocations().any((a) => a.id == replacement &&
        a.status == AllocationStatus.desisted));
    stdout.writeln('R24_OPERATIONS substitution and withdrawal verified');

    // R2.5: observe actual financial providers using the same two distinct
    // authenticated sessions; no manual invalidation on the reader.
    final financial = eventPassagesProvider(_event);
    final totals = eventFinancialTotalsProvider(_event);
    c.listen(financial, (_, __) {});
    c.listen(totals, (_, __) {});
    await Future.wait<dynamic>([c.read(financial.future), c.read(totals.future)])
        .timeout(const Duration(seconds: 30));
    final groupId = currentList(c.read(financial)).firstWhere(
        (g) => g.passengerIds.contains(dayTraveler)).id;
    PassageGroup? group() => currentList(c.read(financial))
        .where((g) => g.id == groupId).firstOrNull;
    bool matchesTotals(int paid) => currentList(c.read(totals)).any(
      (t) => t.passageId == groupId && t.expectedCents == 10000 && t.paidCents == paid);
    expect(group()?.paidCents, 0);
    expect(matchesTotals(0), isTrue);
    final pix = await rpc('record_payment', {
      'p_passage_id': groupId, 'p_amount_cents': 6000,
      'p_payment_method': 'PIX', 'p_payment_date': '2026-12-04',
      'p_allocations_known': false, 'p_payer_name_snapshot': 'R25 synthetic payer',
    });
    final pixId = pix['payment_id'] as String;
    await _until(() => group()?.paidCents == 6000 && matchesTotals(6000) &&
        group()!.paymentRecords.any((r) => r.id == pixId && r.hasUnknownAllocations));
    await rpc('reconcile_payment_allocations', {
      'p_payment_id': pixId,
      'p_allocations': [{'passenger_id': dayTraveler, 'event_day_id': day2, 'amount_cents': 6000}],
    });
    await _until(() => group()?.paidCents == 6000 && matchesTotals(6000) &&
        group()!.paymentRecords.any((r) => r.id == pixId && r.allocatedCents == 6000));
    final cash = await rpc('record_payment', {
      'p_passage_id': groupId, 'p_amount_cents': 4000,
      'p_payment_method': 'CASH', 'p_payment_date': '2026-12-04',
      'p_allocations_known': true,
      'p_allocations': [{'passenger_id': dayTraveler, 'event_day_id': day2, 'amount_cents': 4000}],
    });
    final cashId = cash['payment_id'] as String;
    await _until(() => group()?.paidCents == 10000 && matchesTotals(10000));
    final dated = FinancialReceiptsQuery.query(passages: [group()!]);
    expect(dated.periodPixCents, 6000);
    expect(dated.periodCashCents, 4000);
    expect(dated.periodTransactionCount, 2);
    stdout.writeln('R25_FINANCE PIX, cash and allocation reconciliation verified');
    final attachments = paymentAttachmentsProvider(cashId);
    c.listen(attachments, (_, __) {});
    expect(await c.read(attachments.future).timeout(const Duration(seconds: 30)), isEmpty);
    final bytes = '%PDF-1.4\nR25 synthetic receipt\n%%EOF'.codeUnits;
    final upload = await SupabaseReceiptsRepository(writer).uploadReceipt(
      eventId: _event, paymentId: cashId, fileName: 'r25-synthetic.pdf',
      bytes: bytes, mimeType: 'application/pdf',
    );
    expect(upload.ok, isTrue, reason: 'R25 private receipt upload');
    await _until(() => currentList(c.read(attachments)).any((a) =>
      a.paymentId == cashId && a.fileName == 'r25-synthetic.pdf'));
    final attachment = currentList(c.read(attachments)).single;
    final downloaded = await SupabaseReceiptsRepository(reader, readScope: scope).download(attachment);
    expect(downloaded, bytes);
    expect(group()?.paidCents, 10000);
    await rpc('void_payment', {'p_payment_id': cashId, 'p_reason': 'R25 synthetic reversal'});
    await _until(() => group()?.paidCents == 6000 && matchesTotals(6000) &&
        group()!.voidedPaymentRecords.any((r) => r.id == cashId) &&
        !group()!.paymentRecords.any((r) => r.id == cashId));
    expect(currentList(c.read(attachments)).single.id, attachment.id);
    final afterVoid = FinancialReceiptsQuery.query(passages: [group()!]);
    expect(afterVoid.periodTotalCents, 6000);
    expect(afterVoid.periodCashCents, 0);
    final dashboard = OverviewSnapshot.fromData(
      event: currentEvent()!, days: currentDays(), passengers: currentPassengers(),
      vehicles: currentVehicles(), allocations: currentAllocations(),
      passages: currentList(c.read(financial)), serverTotals: currentList(c.read(totals)),
    );
    expect(dashboard.finance.paidCents, currentList(c.read(totals))
        .fold<int>(0, (sum, t) => sum + t.paidCents));
    stdout.writeln('R25_FINANCE private receipt sync, reversal history and Dashboard parity verified');


    // Same user has access to foreign metadata, but the active environment
    // must deny the foreign event until explicitly selected.
    await expectLater(scope().requireEvent(_otherEvent), throwsStateError);
    environment = _otherCongregation;
    generation++;
    c.read(selected.notifier).state = scope();
    await _until(() => currentList(c.read(catalog)).any((e) => e.id == _otherEvent) &&
        !currentList(c.read(catalog)).any((e) => e.id == _event) &&
        c.read(detail).hasError && c.read(days).hasError &&
        c.read(vehicles).hasError && c.read(passengers).hasError &&
        c.read(allocations).hasError && c.read(checkIns).hasError &&
        currentEvent() == null && currentDays().isEmpty &&
        currentVehicles().isEmpty && currentPassengers().isEmpty &&
        currentAllocations().isEmpty && currentChecks().isEmpty);
    stdout.writeln('PASS: R2.4 two authenticated users, live operational projections and environment isolation');
    await _until(() => c.read(financial).hasError && c.read(totals).hasError &&
        c.read(attachments).hasError && currentList(c.read(financial)).isEmpty &&
        currentList(c.read(totals)).isEmpty && currentList(c.read(attachments)).isEmpty);
    await expectLater(scope().requireFinance(_event), throwsStateError);
    await expectLater(SupabaseReceiptsRepository(reader, readScope: scope)
        .download(attachment), throwsStateError);
    // Denied financial role with a valid same-event membership. This
    // verifies RLS and the read guard, not R2.6 permission UI hydration.
    await _sql("UPDATE public.congregation_members SET role='MEMBER' WHERE congregation_id='$_congregation' AND user_id='$readerId'");
    expect(await reader.from('payments').select('id').eq('id', cashId), isEmpty);
    expect(await reader.from('payment_receipts').select('id').eq('payment_id',cashId), isEmpty);
    environment = _congregation;
    generation++;
    c.read(selected.notifier).state = scope();
    await expectLater(scope().requireFinance(_event), throwsStateError);
    await expectLater(SupabaseReceiptsRepository(reader, readScope: scope)
        .download(attachment), throwsStateError);
    stdout.writeln('PASS: R2.5 two authenticated users, financial totals, private attachments, reversal and denied reads');

    // R2.6 uses production identity/hydration/scope providers rather than the
    // controlled environment lease used for earlier projection tests.
    c.dispose();
    container = null;
    await reader.removeAllChannels();
    final active = container = ProviderContainer(overrides: [
      authModeProvider.overrideWithValue(AuthMode.supabase),
      backendModeProvider.overrideWithValue(BackendMode.supabase),
      supabaseClientProvider.overrideWithValue(reader),
    ]);
    final identity = active.read(identitySessionControllerProvider);
    await _until(() => identity.account?.id == readerId && !identity.session.restoring);
    expect((await identity.selectEnvironment(_congregation)).ok, isTrue);
    active.listen(operationalReadScopeProvider, (_, __) {});
    active.listen(eventEffectiveAccessProvider(_event), (_, __) {});
    final notifier = active.read(authorizationHydrationProvider.notifier);
    EventEffectiveAccess access() => active.read(eventEffectiveAccessProvider(_event));
    OperationalReadScope? liveScope() => active.read(operationalReadScopeProvider);
    await _until(() => access().isReady && liveScope() != null);
    expect(access().canViewFinancialData, isFalse);
    expect(access().canRegisterPassages, isFalse);
    final memberScope = liveScope()!;
    final originalStamp = SupabaseRealtimeHub.sessionStamp(reader.auth.currentSession);
    final helper = await rpc('assign_event_access', {
      'p_congregation_id': _congregation, 'p_user_id': readerId,
      'p_role': 'COORDINATOR_HELPER', 'p_scope_kind': 'SPECIFIC_EVENT',
      'p_event_ids': [_event], 'p_permissions': {'register_passages': true},
    });
    final helperId = helper['assignment_id'] as String;
    await notifier.reconcile();
    await _until(() => access().canRegisterPassages && access().canViewFinancialData &&
      liveScope() != null && liveScope() != memberScope);
    expect(memberScope.isCurrent(), isFalse);
    expect(access().canManagePayments, isFalse);
    final grantedScope = liveScope()!;
    active.listen(financial, (_, __) {});
    active.listen(attachments, (_, __) {});
    expect(await active.read(financial.future).timeout(const Duration(seconds: 30)), isNotEmpty);
    expect(await active.read(attachments.future).timeout(const Duration(seconds: 30)), isNotEmpty);
    await notifier.reconcile();
    expect(liveScope(), grantedScope);
    expect(grantedScope.isCurrent(), isTrue);
    await rpc('set_access_assignment_permission', {
      'p_assignment_id': helperId, 'p_permission': 'register_passages', 'p_is_granted': false,
    });
    // No forced provider invalidation or refresh: wait for production ACL poll.
    await _until(() => access().isReady && !access().canRegisterPassages &&
      access().canViewFinancialData && liveScope() != grantedScope, seconds: 45);
    expect(grantedScope.isCurrent(), isFalse);
    final readOnlyScope = liveScope()!;
    await rpc('revoke_event_access', {'p_assignment_id': helperId});
    await notifier.reconcile();
    await _until(() => access().isReady && !access().canViewFinancialData &&
      active.read(financial).hasError && active.read(attachments).hasError);
    expect(readOnlyScope.isCurrent(), isFalse);
    expect(withoutObsoleteOperationalData(active.read(financial)).hasValue, isFalse);
    expect(withoutObsoleteOperationalData(active.read(attachments)).hasValue, isFalse);
    await expectLater(reader.rpc('record_payment', params: {
      'p_passage_id': groupId, 'p_amount_cents': 1, 'p_payment_method': 'PIX',
    }), throwsA(isA<PostgrestException>()));
    stdout.writeln('R26_AUTH live permission poll, revocation and financial denial verified');

    final captain = await rpc('assign_event_access', {
      'p_congregation_id': _congregation, 'p_user_id': readerId,
      'p_role': 'CAPTAIN_HELPER', 'p_scope_kind': 'SPECIFIC_EVENT',
      'p_event_ids': [_event], 'p_vehicle_ids': [bus],
      'p_check_in_authorized': true, 'p_check_out_authorized': false,
    });
    final captainId = captain['assignment_id'] as String;
    await notifier.reconcile();
    await _until(() => access().can(SctPermission.performCheckIn, vehicleId: bus));
    expect(access().can(SctPermission.performCheckIn, vehicleId: targetBus), isFalse);
    expect(access().can(SctPermission.performCheckOut, vehicleId: bus), isFalse);
    final oldVehicleScope = liveScope()!;
    await rpc('set_access_assignment_vehicles', {
      'p_assignment_id': captainId, 'p_vehicle_ids': [targetBus],
    });
    await rpc('set_captain_helper_check_flags', {
      'p_assignment_id': captainId, 'p_check_in_authorized': false,
      'p_check_out_authorized': true,
    });
    await notifier.reconcile();
    await _until(() => access().can(SctPermission.performCheckOut, vehicleId: targetBus));
    expect(oldVehicleScope.isCurrent(), isFalse);
    expect(access().can(SctPermission.performCheckIn, vehicleId: bus), isFalse);
    expect(access().can(SctPermission.performCheckIn, vehicleId: targetBus), isFalse);
    expect(access().can(SctPermission.performCheckOut, vehicleId: bus), isFalse);
    await rpc('revoke_event_access', {'p_assignment_id': captainId});
    await notifier.reconcile();
    await _until(() => access().isReady && !access().hasEventAccess);
    final beforeRemoval = liveScope()!;
    await _sql("UPDATE public.congregation_members SET status='INACTIVE' WHERE congregation_id='$_congregation' AND user_id='$readerId'");
    await notifier.reconcile();
    await _until(() => liveScope() == null && !access().isReady);
    expect(beforeRemoval.isCurrent(), isFalse);
    expect(await reader.from('events').select('id').eq('id', _event), isEmpty);
    expect(SupabaseRealtimeHub.sessionStamp(reader.auth.currentSession), originalStamp);
    stdout.writeln('PASS: R2.6 real hydrated grant, periodic revocation, vehicle reassignment, check flags and membership denial with original session');

    // R2.7 combines the previous contracts in one overlapping scenario.
    // Restore the direct reader via fixture administration, not an app RPC.
    await _sql("UPDATE public.congregation_members SET role='ADMIN',status='ACTIVE' WHERE congregation_id='$_congregation' AND user_id='$readerId'");
    await notifier.reconcile();
    await _until(() => access().canManagePayments && liveScope() != null);
    active.listen(totals, (_, __) {});
    active.listen(allocations, (_, __) {});
    active.listen(checkIns, (_, __) {});
    active.listen(detail, (_, __) {});
    await Future.wait<dynamic>([
      active.read(financial.future), active.read(totals.future),
      active.read(allocations.future), active.read(checkIns.future),
      active.read(detail.future), active.read(attachments.future),
    ]).timeout(const Duration(seconds: 40));
    final directStamp = SupabaseRealtimeHub.sessionStamp(reader.auth.currentSession);
    final link = await _LocalLink.start();
    final thirdStorage = _MemoryPkceStorage();
    final observer = SupabaseClient(link.url, key, authOptions: AuthClientOptions(
      authFlowType: AuthFlowType.pkce, pkceAsyncStorage: thirdStorage,
    ));
    ProviderContainer? observerContainer;
    try {
      final observerEmail = 'r27-observer-${DateTime.now().microsecondsSinceEpoch}@example.test';
      final observerPassword = List.generate(40, (_) => random.nextInt(16).toRadixString(16)).join();
      await observer.auth.signUp(email: observerEmail, password: observerPassword);
      if (observer.auth.currentSession == null) {
        await observer.auth.signInWithPassword(email: observerEmail, password: observerPassword);
      }
      final observerId = observer.auth.currentUser!.id;
      expect({readerId, writerId, observerId}, hasLength(3));
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(observerId), isTrue);
      await _sql("""
        INSERT INTO public.profiles(id,email,full_name)
        SELECT id,email,'R27 synthetic observer' FROM auth.users WHERE id='$observerId'
        ON CONFLICT (id) DO NOTHING;
        INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
        VALUES ('$_congregation','$observerId','MEMBER','ACTIVE');
      """);
      Future<String> grantObserver() async {
        final result = await rpc('assign_event_access', {
          'p_congregation_id': _congregation, 'p_user_id': observerId,
          'p_role': 'COORDINATOR_HELPER', 'p_scope_kind': 'SPECIFIC_EVENT',
          'p_event_ids': [_event], 'p_permissions': <String,bool>{},
        });
        return result['assignment_id'] as String;
      }
      final observerGrant = await grantObserver();
      final o = observerContainer = ProviderContainer(overrides: [
        authModeProvider.overrideWithValue(AuthMode.supabase),
        backendModeProvider.overrideWithValue(BackendMode.supabase),
        supabaseClientProvider.overrideWithValue(observer),
      ]);
      final observerIdentity = o.read(identitySessionControllerProvider);
      await _until(() => observerIdentity.account?.id == observerId &&
          !observerIdentity.session.restoring);
      expect((await observerIdentity.selectEnvironment(_congregation)).ok, isTrue);
      o.listen(operationalReadScopeProvider, (_, __) {});
      o.listen(eventEffectiveAccessProvider(_event), (_, __) {});
      EventEffectiveAccess observerAccess() => o.read(eventEffectiveAccessProvider(_event));
      OperationalReadScope? observerScope() => o.read(operationalReadScopeProvider);
      await _until(() => observerAccess().canViewFinancialData && observerScope() != null);
      final oldScope = observerScope()!;
      final observerStamp = SupabaseRealtimeHub.sessionStamp(observer.auth.currentSession);
      final observerNotifier = o.read(authorizationHydrationProvider.notifier);
      o.listen(financial, (_, __) {});
      o.listen(totals, (_, __) {});
      o.listen(attachments, (_, __) {});
      o.listen(allocations, (_, __) {});
      o.listen(checkIns, (_, __) {});
      o.listen(detail, (_, __) {});
      await Future.wait<dynamic>([
        o.read(financial.future), o.read(totals.future), o.read(attachments.future),
        o.read(allocations.future), o.read(checkIns.future), o.read(detail.future),
      ]).timeout(const Duration(seconds: 40));
      PassageGroup? observedGroup(ProviderContainer target) =>
          currentList(target.read(financial)).where((g) => g.id == groupId).firstOrNull;
      bool observedTotals(ProviderContainer target, int paid) =>
          currentList(target.read(totals)).any((t) =>
            t.passageId == groupId && t.expectedCents == 10000 && t.paidCents == paid);
      expect(observedGroup(o)?.paidCents, 6000);
      expect(observedTotals(o, 6000), isTrue);
      expect(currentList(o.read(attachments)).any((a) => a.id == attachment.id), isTrue);
      await expectLater(oldScope.requireEvent(_otherEvent), throwsStateError);
      stdout.writeln('R27_INTEGRATED three real accounts and initial projections verified');

      // The third account loses both REST and WebSockets; other sessions
      // retain connectivity and compete for the same passenger-day balance.
      link.cut();
      await _until(() => o.read(financial).hasError, seconds: 45);
      expect(withoutObsoleteOperationalData(o.read(financial)).hasValue, isFalse);
      Future<String?> competingPayment(SupabaseClient actor, String method) async {
        try {
          final result = await actor.rpc('record_payment', params: {
            'p_passage_id': groupId, 'p_amount_cents': 3000,
            'p_payment_method': method, 'p_payment_date': '2026-12-04',
            'p_allocations_known': true,
            'p_allocations': [{'passenger_id': dayTraveler, 'event_day_id': day2, 'amount_cents': 3000}],
          });
          expect(result is Map && result['success'] == true, isTrue);
          return result['payment_id'] as String;
        } on PostgrestException catch (error) {
          expect(error.message, contains('PASSENGER_DAY_ALLOCATION_EXCEEDS_DAILY_FARE'));
          return null;
        }
      }
      final race = await Future.wait([
        competingPayment(writer, 'PIX'), competingPayment(reader, 'CASH'),
      ]).timeout(const Duration(seconds: 30));
      final winner = race.whereType<String>().toList();
      expect(winner, hasLength(1));
      await _until(() => observedGroup(active)?.paidCents == 9000 &&
          observedTotals(active, 9000));
      expect(observedGroup(active)!.paymentRecords.where((r) => r.id == winner.single),
          hasLength(1));
      // Positive reproduction of the financial gate: 9000 < 10000.
      final allocationParams = <String,dynamic>{
        'p_passenger_id': dayTraveler, 'p_event_day_id': day2,
        'p_vehicle_id': targetBus, 'p_stop_id': null,
      };
      await expectLater(writer.rpc('allocate_passenger_for_day', params: allocationParams),
          throwsA(isA<PostgrestException>().having(
            (e) => e.message, 'financial gate', contains('FINANCIAL_COVERAGE_PENDING'))));
      expect(currentList(active.read(allocations)).any((a) =>
          a.passengerId == dayTraveler && a.isActive), isFalse);
      expect(withoutObsoleteOperationalData(o.read(financial)).hasValue, isFalse);
      stdout.writeln('R27_INTEGRATED competing financial writes and unpaid allocation gate verified');

      // Revoke while disconnected. A restored connection with the original
      // JWT must not deliver a newly committed financial projection.
      await rpc('revoke_event_access', {'p_assignment_id': observerGrant});
      final finalPayment = await rpc('record_payment', {
        'p_passage_id': groupId, 'p_amount_cents': 1000,
        'p_payment_method': 'PIX', 'p_payment_date': '2026-12-04',
        'p_allocations_known': true,
        'p_allocations': [{'passenger_id': dayTraveler, 'event_day_id': day2, 'amount_cents': 1000}],
      });
      final finalId = finalPayment['payment_id'] as String;
      await _until(() => observedGroup(active)?.paidCents == 10000 &&
          observedTotals(active, 10000));
      stdout.writeln('R27_INTEGRATED final payment committed while observer revoked');
      final allocatedNow = await rpc('allocate_passenger_for_day', {
        'p_passenger_id': dayTraveler, 'p_event_day_id': day2,
        'p_vehicle_id': targetBus, 'p_stop_id': null,
      });
      final newAllocation = allocatedNow['allocation_id'] as String;
      await rpc('set_checkin_outcome', {
        'p_allocation_id': newAllocation, 'p_trip_direction': 'OUTBOUND',
        'p_outcome': 'ATTENDED', 'p_confirm_early': true,
      });
      bool operationallyCurrent(ProviderContainer target) =>
        currentList(target.read(allocations)).any((a) => a.id == newAllocation &&
          a.isActive && a.vehicleId == targetBus) &&
        currentList(target.read(checkIns)).any((r) => r.allocationId == newAllocation &&
          r.direction == 'OUTBOUND' && r.isAttended);
      await _until(() => operationallyCurrent(active));
      stdout.writeln('R27_INTEGRATED fully paid allocation and live check-in verified');
      var forbiddenFinancialDelivery = false;
      var monitorDenial = true;
      o.listen(financial, (_, next) {
        if (monitorDenial && withoutObsoleteOperationalData(next).hasValue) {
          forbiddenFinancialDelivery = true;
        }
      });
      link.restore();
      await _until(() => observerAccess().isReady && !observerAccess().canViewFinancialData &&
          o.read(financial).hasError && o.read(totals).hasError &&
          o.read(attachments).hasError, seconds: 65);
      expect(oldScope.isCurrent(), isFalse);
      expect(forbiddenFinancialDelivery, isFalse);
      expect(await observer.from('payments').select('id').eq('id', finalId), isEmpty);
      expect(await observer.from('payment_receipts').select('id').eq('payment_id',cashId), isEmpty);
      await expectLater(SupabaseReceiptsRepository(observer, readScope: observerScope)
          .download(attachment), throwsStateError);
      await expectLater(observer.rpc('void_payment', params: {
        'p_payment_id': finalId, 'p_reason': 'R27 denied reversal',
      }), throwsA(isA<PostgrestException>()));
      expect(SupabaseRealtimeHub.sessionStamp(observer.auth.currentSession), observerStamp);
      expect(SupabaseRealtimeHub.sessionStamp(reader.auth.currentSession), directStamp);
      stdout.writeln('R27_INTEGRATED reconnect with original revoked session denied');

      // Regrant is a new authority epoch. Both independent readers converge
      // to authoritative values without replaying either competing mutation.
      monitorDenial = false;
      final newGrant = await grantObserver();
      expect(newGrant, isNot(observerGrant));
      await observerNotifier.reconcile();
      await _until(() => observerAccess().canViewFinancialData &&
          observedGroup(o)?.paidCents == 10000 && observedTotals(o, 10000) &&
          operationallyCurrent(o) && currentList(o.read(attachments)).any((a) => a.id == attachment.id),
          seconds: 65);
      expect(oldScope.isCurrent(), isFalse);
      expect(observerScope() == oldScope, isFalse);
      final restoredGroup = observedGroup(o)!;
      expect(restoredGroup.paymentRecords.where((r) => r.id == finalId), hasLength(1));
      expect(restoredGroup.paymentRecords.where((r) => r.id == winner.single), hasLength(1));
      expect(restoredGroup.paymentRecords.fold<int>(0, (sum,r) => sum+r.amountCents), 10000);
      expect(restoredGroup.voidedPaymentRecords.any((r) => r.id == cashId), isTrue);
      final received = FinancialReceiptsQuery.query(passages: [restoredGroup]);
      expect(received.periodTotalCents, 10000);
      expect(received.periodTransactionCount, 3);
      final restoredScope = observerScope()!;
      stdout.writeln('R27_INTEGRATED regrant and authoritative reconciliation verified');
      try {
        await observerIdentity.signOut();
      } on AssertionError catch (error) {
        final message = error.toString();
        // Classify only known framework diagnostics; never print raw values.
        final category = message.contains('used after being disposed')
            ? 'disposed_notifier'
            : message.contains('Cannot use ref functions')
                ? 'outdated_provider_ref' : 'other_assertion';
        stdout.writeln('R27_LOGOUT category=$category');
        rethrow;
      }
      expect(identical(o.read(identitySessionControllerProvider), observerIdentity), isTrue);
      expect(observerIdentity.account, isNull);
      expect(observer.auth.currentSession, isNull);
      await _until(() => observerScope() == null &&
          withoutObsoleteOperationalData(o.read(financial)).hasValue == false);
      expect(restoredScope.isCurrent(), isFalse);
      await _awaitChannelCount(observer, 0);
      expect(observedGroup(active)?.paidCents, 10000);
      expect(operationallyCurrent(active), isTrue);
      stdout.writeln('PASS: R2.7 simultaneous sessions, competing writes, outage revocation, authorized reconciliation and isolated logout');
    } finally {
      link.restore();
      observerContainer?.dispose();
      await observer.dispose();
      await link.dispose();
      thirdStorage.clear();
    }



  } finally {
    container?.dispose();
    await reader.removeAllChannels();
    await writer.dispose();
    storage.clear();
  }
}


Future<void> _verifyNotificationSync(String key, String email, String password) async {
  final link = await _LocalLink.start();
  final storageA = _MemoryPkceStorage(), storageB = _MemoryPkceStorage();
  final a = SupabaseClient(link.url, key, authOptions: AuthClientOptions(
      authFlowType: AuthFlowType.pkce, pkceAsyncStorage: storageA));
  final b = SupabaseClient(_url, key, authOptions: AuthClientOptions(
      authFlowType: AuthFlowType.pkce, pkceAsyncStorage: storageB));
  final hubB = SupabaseRealtimeHub(b);
  NotificationsRepository? repoA, repoB;
  ProviderContainer? container;
  var generation = 0;
  final owner = Object();
  try {
    await a.auth.signInWithPassword(email: email, password: password);
    await b.auth.signInWithPassword(email: email, password: password);
    final user = a.auth.currentUser!.id;
    expect(b.auth.currentUser!.id, user);
    expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(user), isTrue);
    await _sql("""
      UPDATE public.congregation_members SET role='ADMIN',status='ACTIVE'
      WHERE user_id='$user' AND congregation_id IN ('$_congregation','$_otherCongregation');
      INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
      VALUES ('$_otherCongregation','$user','ADMIN','ACTIVE')
      ON CONFLICT (congregation_id,user_id) DO NOTHING;
    """);
    OperationalReadScope scope(SupabaseClient c, String env) {
      final stamp = SupabaseRealtimeHub.sessionStamp(c.auth.currentSession)!;
      final captured = generation;
      final account = c.auth.currentUser!.id;
      return OperationalReadScope(client: c, environmentId: env, userId: account,
          stamp: stamp, generation: captured, owner: owner,
          isCurrent: () => (!identical(c, a) || captured == generation) &&
              SupabaseRealtimeHub.sessionStamp(c.auth.currentSession) == stamp);
    }
    // Use a real provider on A and a second SDK-backed repository on B.
    final selected = StateProvider<OperationalReadScope?>((_) => scope(a, _congregation));
    final c = container = ProviderContainer(overrides: [
      operationalReadScopeProvider.overrideWith((ref) => ref.watch(selected)),
    ]);
    c.listen(notificationsProvider, (_, __) {});
    c.listen(unreadNotificationsProvider, (_, __) {});
    final reader = repoA = c.read(notificationsRepositoryProvider)!;
    final writer = repoB = createSupabaseNotificationsRepository(scope(b, _congregation), hubB,
        pageSize: 1, reconcileInterval: const Duration(days: 1));
    final observed = <NotificationSnapshot>[];
    final sub = writer.watch().listen(observed.add, onError: (Object _) {});
    try {
      await _until(() => c.read(notificationsProvider).hasValue && observed.isNotEmpty);
      final firstCount = c.read(unreadNotificationsProvider).requireValue;
      final initial = observed.last.total;
      Future<void> emit(String event, String marker) async {
        await _sql("""
          BEGIN;
          SET LOCAL ROLE authenticated;
          SET LOCAL request.jwt.claim.sub='$user';
          SET LOCAL request.jwt.claims='{"sub":"$user","role":"authenticated"}';
          UPDATE public.events SET theme='$marker' WHERE id='$event';
          COMMIT;
        """);
      }
      await emit(_event, 'R33 first event');
      await _until(() => c.read(unreadNotificationsProvider).valueOrNull == firstCount + 1 &&
          observed.last.total == initial + 1);
      final snapshot = observed.last;
      final first = snapshot.page(limit: 1).single;
      expect(first.environmentId, _congregation);
      final eventRepo = SupabaseEventsRepository(b, readScope: () => scope(b, _congregation));
      Future<bool> readEvent(String id) async => (await eventRepo.getEvent(id)) != null;
      expect(await authorizedNotificationDestination(
        repository: writer, notificationId: first.id,
        isCurrent: () => writer.isCurrent, canReadEvent: readEvent), _event);
      await emit(_otherEvent, 'R33 other environment');
      final foreignRows = await b.from('notifications').select('id')
        .eq('recipient_user_id', user).eq('congregation_id', _otherCongregation)
        .eq('event_id', _otherEvent).order('created_at', ascending: false).limit(1);
      expect(foreignRows, hasLength(1));
      expect(await authorizedNotificationDestination(
        repository: writer, notificationId: foreignRows.single['id'] as String,
        isCurrent: () => writer.isCurrent, canReadEvent: readEvent), isNull);
      await emit(_event, 'R33 newer event');
      await _until(() => c.read(unreadNotificationsProvider).valueOrNull == firstCount + 2 &&
          observed.last.total == initial + 2);
      expect(await writer.markAllRead(snapshot), firstCount + 1);
      await _until(() => c.read(unreadNotificationsProvider).valueOrNull == 1 &&
          observed.last.unreadCount == 1);
      final newest = observed.last.page(limit: 1).single;
      expect(newest.isUnread, isTrue);
      final parallel = await Future.wait([writer.markRead(newest.id), reader.markRead(newest.id)]);
      expect(parallel, [true, true]);
      final committedRead = (await writer.load()).page(limit: 1).single.readAt;
      expect(committedRead, isNotNull);
      expect(await writer.markRead(newest.id), isTrue);
      expect((await writer.load()).page(limit: 1).single.readAt, committedRead);
      await _until(() => c.read(unreadNotificationsProvider).valueOrNull == 0 &&
          observed.last.unreadCount == 0);
      stdout.writeln('PASS: R3.3 two authenticated SDK sessions, paginated history, cutoff and concurrent idempotent mark-read');
      link.cut();
      await _until(() => c.read(notificationsProvider).hasError, seconds: 65);
      expect(c.read(notificationsProvider).hasValue, isFalse);
      await emit(_event, 'R33 missed during outage');
      link.restore();
      await _until(() => c.read(unreadNotificationsProvider).valueOrNull == 1, seconds: 65);
      final oldRepo = reader;
      final oldSnapshot = c.read(notificationsProvider).requireValue;
      generation++;
      c.read(selected.notifier).state = scope(a, _otherCongregation);
      expect(c.read(notificationsProvider).valueOrNull, isNull);
      await expectLater(oldRepo.load(), throwsStateError);
      expect(() => oldSnapshot.total, throwsStateError);
      await _until(() => c.read(notificationsProvider).hasValue);
      final other = c.read(notificationsProvider).requireValue;
      expect(other.total, greaterThanOrEqualTo(1));
      expect(other.page().every((n) => n.environmentId == _otherCongregation), isTrue);
      expect(other.page().every((n) => n.recipientId == user), isTrue);
      final otherRepo = c.read(notificationsRepositoryProvider)!;
      await a.auth.signOut();
      c.read(selected.notifier).state = null;
      expect(c.read(notificationsProvider).hasValue, isFalse);
      await expectLater(otherRepo.markRead(first.id), throwsStateError);
      await _awaitChannelCount(a, 0);
      expect(writer.isCurrent, isTrue);
      expect((await writer.load()).unreadCount, 1);
      stdout.writeln('PASS: R3.3 real outage reconciliation, environment switch and logout discard obsolete notifications');

      // New login of the same account must obtain a new lease and read
      // persistent state, never resurrect an old repository or snapshot.
      await a.auth.signInWithPassword(email: email, password: password);
      generation++;
      c.read(selected.notifier).state = scope(a, _otherCongregation);
      await _until(() => c.read(notificationsProvider).hasValue);
      expect(c.read(notificationsProvider).requireValue.page().every(
          (n) => n.recipientId == user && n.environmentId == _otherCongregation), isTrue);
      await expectLater(otherRepo.load(), throwsStateError);
      await a.auth.signOut();
      c.read(selected.notifier).state = null;

      // A different real account in the SAME environment cannot read or
      // mark the prior account's notification, even with its identifier.
      final otherEmail = 'r33-isolation-${DateTime.now().microsecondsSinceEpoch}@example.test';
      final random = Random.secure();
      final otherPassword = List.generate(40, (_) => random.nextInt(16).toRadixString(16)).join();
      await a.auth.signUp(email: otherEmail, password: otherPassword);
      if (a.auth.currentSession == null) {
        await a.auth.signInWithPassword(email: otherEmail, password: otherPassword);
      }
      final otherUser = a.auth.currentUser!.id;
      expect(otherUser, isNot(user));
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(otherUser), isTrue);
      await _sql("""
        INSERT INTO public.profiles(id,email,full_name)
        SELECT id,email,'R33 isolation fixture' FROM auth.users WHERE id='$otherUser'
        ON CONFLICT (id) DO NOTHING;
        INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
        VALUES ('$_congregation','$otherUser','MEMBER','ACTIVE');
      """);
      generation++;
      c.read(selected.notifier).state = scope(a, _congregation);
      await _until(() => c.read(notificationsProvider).hasValue);
      expect(c.read(notificationsProvider).requireValue.total, 0);
      final isolated = c.read(notificationsRepositoryProvider)!;
      expect(await isolated.markRead(first.id), isFalse);
      expect((await isolated.load()).total, 0);
      expect(await authorizedNotificationDestination(
        repository: isolated, notificationId: first.id,
        isCurrent: () => isolated.isCurrent, canReadEvent: (_) async => true), isNull);
      expect(await authorizedNotificationDestination(
        repository: reader, notificationId: first.id,
        isCurrent: () => reader.isCurrent, canReadEvent: (_) async => true), isNull);
      stdout.writeln('PASS: R3.4 live navigation accepts visible event and rejects foreign environment, account and retired lease');
      expect(writer.isCurrent, isTrue);
      expect((await writer.load()).unreadCount, 1);
      stdout.writeln('PASS: R3.3 same-account relogin, persistent history and different-account isolation');
      NotificationDevicesRepository devices(SupabaseClient client, String env) {
        final stamp = SupabaseRealtimeHub.sessionStamp(client.auth.currentSession);
        return NotificationDevicesRepository(environmentId: env,
          checkScope: () {
            if (stamp == null || stamp != SupabaseRealtimeHub.sessionStamp(client.auth.currentSession)) {
              throw StateError('Retired device session');
            }
          },
          rpc: (name, params) async => await client.rpc(name, params: params));
      }
      final deviceB = devices(b, _congregation);
      final deviceA = devices(a, _congregation);
      final token = 'r35-synthetic-live-token-not-for-delivery';
      final b0 = await deviceB.open();
      final b1 = await deviceB.register(context: b0,
        platform: NotificationDevicePlatform.android, token: token);
      final a0 = await deviceA.open();
      expect(a0.deviceId, isNot(b1.deviceId));
      await expectLater(deviceA.register(context: a0,
        platform: NotificationDevicePlatform.web, token: token), throwsA(isA<PostgrestException>()));
      final bOther = devices(b, _otherCongregation);
      final otherContext = await bOther.open();
      expect(otherContext.generation, greaterThan(b1.generation));
      await expectLater(deviceB.register(context: b1,
        platform: NotificationDevicePlatform.android, token: token), throwsA(isA<PostgrestException>()));
      final bound = await bOther.register(context: otherContext,
        platform: NotificationDevicePlatform.android, token: token);
      expect(bound.active, isTrue);
      final a1 = await deviceA.register(context: a0,
        platform: NotificationDevicePlatform.web, token: 'r35-synthetic-other-live-token');
      expect(a1.active, isTrue);
      final authA = SupabaseAuthRepository(a);
      await authA.signOut();
      expect(a.auth.currentSession, isNull);
      await expectLater(deviceA.open(), throwsStateError);
      expect((await bOther.open()).active, isTrue);
      await _sql("DELETE FROM public.congregation_members WHERE user_id='$user' AND congregation_id='$_otherCongregation'");
      await expectLater(bOther.open(), throwsA(isA<PostgrestException>()));
      stdout.writeln('PASS: R3.5 real session registry, token isolation, environment retirement, logout and membership revocation');
      final proof=DeviceProofRepository(environmentId:_congregation,
        checkScope:() {
          if (b.auth.currentSession==null) throw StateError('Retired session');
        },
        rpc:(name,params) async=>await b.rpc(name,params:params));
      final status=await proof.status();
      final secured=await proof.select(generation:status['generation'] as int,revision:status['revision'] as int);
      final rev=await proof.consent(secured,true);
      const endpoint='r36b-synthetic-sdk-endpoint';
      final challenge=await proof.begin(generation:secured.generation,revision:rev,
        platform:NotificationDevicePlatform.android,token:endpoint);
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(challenge),isTrue);
      await expectLater(proof.complete(generation:secured.generation,revision:rev,challengeId:challenge,nonce:List.filled(64,'a').join()),throwsA(isA<PostgrestException>()));
      final nonce=await _sql("SELECT sct_device_private.simulate_proof_delivery('$challenge','$endpoint')");
      final verified=await proof.complete(generation:secured.generation,revision:rev,challengeId:challenge,nonce:nonce);
      expect(verified,rev+1);
      expect(await _sql("SELECT count(*) FROM sct_device_private.active_bindings"),'0');
      expect(await _sql("SELECT count(*) FROM sct_device_private.simulated_verified_bindings WHERE proof_id='$challenge'"),'1');
      await expectLater(proof.complete(generation:secured.generation,revision:verified,challengeId:challenge,nonce:nonce),throwsA(isA<PostgrestException>()));
      await expectLater(deviceB.open(),throwsA(isA<PostgrestException>()));
      // A real authorized SDK mutation generates a new canonical notification
      // and the outbox root in the same committed PostgreSQL transaction.
      final beforeOutbox=await b.from('notifications').select('id')
        .eq('recipient_user_id',user).eq('congregation_id',_congregation)
        .eq('event_id',_event);
      await b.from('events').update({'theme':'R36C SDK outbox event'}).eq('id',_event);
      final afterOutbox=await b.from('notifications').select('id')
        .eq('recipient_user_id',user).eq('congregation_id',_congregation)
        .eq('event_id',_event);
      expect(afterOutbox.length,beforeOutbox.length+1);
      final r36cRows=await b.from('notifications').select('id')
        .eq('recipient_user_id',user).eq('congregation_id',_congregation)
        .eq('event_id',_event).order('created_at',ascending:false).limit(1);
      expect(r36cRows,hasLength(1));
      final outboxNotice=r36cRows.single['id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(outboxNotice),isTrue);
      expect(beforeOutbox.any((row)=>row['id']==outboxNotice),isFalse);
      expect(await _sql("SELECT count(*) FROM sct_push_private.outbox WHERE notification_id='$outboxNotice' AND state='pending'"),'1');
      expect(await _sql("SELECT sct_push_private.expand_one('$outboxNotice')"),'1');
      expect(await _sql("SELECT sct_push_private.expand_one('$outboxNotice')"),'0');
      final handles=await _sql("SELECT job_id::text||'|'||lease_id::text FROM sct_push_private.claim(50,'$outboxNotice')");
      final parts=handles.split('|');
      expect(parts,hasLength(2));
      final job=parts[0], fence=parts[1];
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(job),isTrue);
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(fence),isTrue);
      expect(await _sql("SELECT count(*) FROM sct_push_private.claim(50,'$outboxNotice')"),'0');
      await expectLater(b.schema('sct_push_private').from('jobs').select('id'),throwsA(isA<PostgrestException>()));
      expect(await _sql("SELECT count(*) FROM sct_device_private.active_bindings"),'0');
      expect(await b.rpc('clear_secure_notification_device_context',params:{
        'p_congregation_id':_congregation,'p_generation':secured.generation,'p_revision':verified}),isTrue);
      expect(await _sql("SELECT count(*) FROM sct_device_private.simulated_verified_bindings WHERE proof_id='$challenge'"),'0');
      stdout.writeln('PASS: R3.6-B live simulated proof, replay and legacy bypass denied, fenced revocation, zero real destinations');
      expect(await _sql("SELECT sct_push_private.begin_simulated_attempt('$job','$fence')"),'f');
      expect(await _sql("SELECT state FROM sct_push_private.jobs WHERE id='$job'"),'suppressed');
      expect(await _sql("SELECT count(*) FROM sct_push_private.claim(50,'$outboxNotice')"),'0');
      stdout.writeln('PASS: R3.6-C live SDK atomic enqueue, simulated fanout, fenced claim and revocation, zero real destinations');
      final eStamp=SupabaseRealtimeHub.sessionStamp(b.auth.currentSession);
      var eCurrent=true;
      void checkE() {
        if (!eCurrent || eStamp==null || SupabaseRealtimeHub.sessionStamp(b.auth.currentSession)!=eStamp) {
          throw StateError('Retired simulated client');
        }
      }
      final eRepo=DeviceProofRepository(environmentId:_congregation,checkScope:checkE,
        rpc:(name,params) async=>await b.rpc(name,params:params));
      final eAdapter=TestPushAdapter(proof:(id,endpoint) async {
        expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(id),isTrue);
        expect(endpoint, startsWith('r36e-synthetic-'));
        return await _sql("SELECT sct_device_private.simulate_proof_delivery('$id','$endpoint')");
      });
      var reconciliations=0;
      final eController=PushClientController(repository:eRepo,adapter:eAdapter,
        checkScope:checkE,retireOffline:() async { throw StateError('Unexpected offline retirement'); },
        reconcile:(){reconciliations++;});
      try {
        eAdapter.decision=PushPermission.denied;
        await eController.enable();
        expect(eController.state,PushClientState.denied);
        expect(eAdapter.endpoints,0);
        eAdapter.decision=PushPermission.granted;
        await eController.enable();
        expect(eController.state,PushClientState.simulated);
        final initial=await eRepo.status();
        expect(await _sql("SELECT count(*) FROM sct_device_private.simulated_verified_bindings WHERE user_id='$user' AND congregation_id='$_congregation'"),'1');
        await eController.lifecycle(foreground:false);
        eAdapter.token='r36e-synthetic-sdk-rotated';
        eAdapter.rotationSignals.add(null);
        eAdapter.wakeSignals.add(null);
        expect(eAdapter.proofs,1);
        await eController.lifecycle(foreground:true);
        expect(eAdapter.proofs,2);
        final rotated=await eRepo.status();
        expect(rotated['revision'],(initial['revision'] as int)+1);
        expect(reconciliations,1);
        expect(await _sql("SELECT count(*) FROM sct_device_private.active_bindings"),'0');
        await eController.disable();
        expect(eController.state,PushClientState.disabled);
        expect(await _sql("SELECT count(*) FROM sct_device_private.simulated_verified_bindings WHERE user_id='$user' AND congregation_id='$_congregation'"),'0');
        eCurrent=false;
        await eController.enable();
        expect(eController.state,PushClientState.unavailable);
        expect(eAdapter.proofs,2);
        stdout.writeln('PASS: R3.6-E live SDK explicit consent, simulated proof rotation, lifecycle, revocation and retired scope, zero real destinations');
      } finally {
        eController.dispose();
        eRepo.retire();
        await eAdapter.close();
      }
    } finally {
      await sub.cancel();
    }
  } finally {
    link.restore();
    container?.dispose();
    repoA?.dispose();
    repoB?.dispose();
    await hubB.dispose();
    await a.dispose();
    await b.dispose();
    await link.dispose();
    storageA.clear();
    storageB.clear();
  }
}

// R4.3A: real catalog pagination after the existing financial volume gates.
// Owner SQL creates only disposable fixtures; the repository reads through Auth/RLS.
Future<void> _verifyCatalogPagination(String key, String creator) async {
  expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(creator),isTrue);
  const longEvent = 'e4610000-0000-4000-8000-000000000001';
  const archivedEvent = 'e4610000-0000-4000-8000-000000001206';
  final storage = _MemoryPkceStorage();
  final client = SupabaseClient(_url,key,authOptions:AuthClientOptions(
    authFlowType:AuthFlowType.pkce,pkceAsyncStorage:storage,
  ));
  try {
    final random = Random.secure();
    final password = List.generate(40, (_) => random.nextInt(16).toRadixString(16)).join();
    final email = 'r43-reader-${DateTime.now().microsecondsSinceEpoch}@example.test';
    await client.auth.signUp(email:email,password:password);
    if (client.auth.currentSession == null) {
      await client.auth.signInWithPassword(email:email,password:password);
    }
    final user = client.auth.currentUser!.id;
    expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(user),isTrue);
    expect(user,isNot(creator));
    await _sql("""
      BEGIN;
      INSERT INTO public.profiles(id,email,full_name)
      SELECT id,email,'R43 synthetic reader' FROM auth.users WHERE id='$user'
      ON CONFLICT (id) DO NOTHING;
      INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
      VALUES ('$_congregation','$user','ADMIN','ACTIVE'),
        ('$_otherCongregation','$user','MEMBER','ACTIVE');
      INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,status,created_by)
      SELECT ('e4610000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
        '$_congregation','R43 catalog synthetic ' || n,'REGIONAL_CONVENTION',
        date '2029-01-01'+(1206-n),
        date '2029-01-01'+(1206-n)+CASE WHEN n=1 THEN 1204 ELSE 0 END,
        10000,'OPEN','$creator'
      FROM generate_series(1,1206) AS n;
      INSERT INTO public.event_days(id,event_id,event_date,label,sequence_order)
      SELECT ('e4620000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
        '$longEvent',date '2029-01-01'+1205+(1205-n),
        'R43 synthetic day ' || (1206-n),1206-n
      FROM generate_series(1,1205) AS n;
      UPDATE public.events SET status='ARCHIVED' WHERE id='$archivedEvent';
      COMMIT;
    """);
    expect(await _sql("SELECT count(*) FROM public.events WHERE "
        "congregation_id='$_congregation' AND id::text LIKE 'e4610000-%' AND status<>'ARCHIVED'"),'1205');
    expect(await _sql("SELECT count(*) FROM public.event_days WHERE event_id='$longEvent'"),'1205');
    expect(await client.from('events').select('id')
        .eq('congregation_id',_congregation).neq('status','ARCHIVED').order('id'),hasLength(1000));
    expect(await client.from('event_days').select('id')
        .eq('event_id',longEvent).order('id'),hasLength(1000));
    expect((await client.from('events').select('id')
        .eq('id',_otherEvent).maybeSingle())?['id'],_otherEvent);
    final stamp = SupabaseRealtimeHub.sessionStamp(client.auth.currentSession)!;
    var generation = 1;
    final owner = Object();
    OperationalReadScope scope() {
      final captured = generation;
      return OperationalReadScope(client:client,environmentId:_congregation,
        userId:user,stamp:stamp,generation:captured,owner:owner,
        isCurrent:() => generation==captured &&
          SupabaseRealtimeHub.sessionStamp(client.auth.currentSession)==stamp);
    }
    final selected = scope();
    final repo = SupabaseEventsRepository(client,readScope:()=>selected);
    Future<List<String>> oracle(bool includeArchived) async {
      final filter = includeArchived ? '' : " AND status<>'ARCHIVED'";
      return (jsonDecode(await _sql("SELECT COALESCE(jsonb_agg(id ORDER BY start_date,id),'[]'::jsonb) "
          "FROM public.events WHERE congregation_id='$_congregation'$filter")) as List).cast<String>();
    }
    final expectedActive = await oracle(false);
    final expectedAll = await oracle(true);
    final active = await repo.listEvents();
    final all = await repo.listEvents(includeDeleted:true);
    expect(active.map((e)=>e.id).toList(),expectedActive);
    expect(all.map((e)=>e.id).toList(),expectedAll);
    expect(active.where((e)=>e.id.startsWith('e4610000-')),hasLength(1205));
    expect(all.where((e)=>e.id.startsWith('e4610000-')),hasLength(1206));
    expect(active.any((e)=>e.id==archivedEvent),isFalse);
    expect(all.singleWhere((e)=>e.id==archivedEvent).isDeleted,isTrue);
    expect(await repo.getEvent(archivedEvent),isNull);
    expect((await repo.getEvent(archivedEvent,includeDeleted:true))?.isDeleted,isTrue);
    final expectedDays = (jsonDecode(await _sql("SELECT jsonb_agg(id ORDER BY sequence_order,id) "
        "FROM public.event_days WHERE event_id='$longEvent'")) as List).cast<String>();
    final days = await repo.daysForEvent(longEvent);
    expect(days.map((day)=>day.id).toList(),expectedDays);
    expect(days,hasLength(1205));
    expect(days.every((day)=>day.eventId==longEvent),isTrue);
    expect(days.first.id,'e4620000-0000-4000-8000-000000001205');
    expect(days.last.id,'e4620000-0000-4000-8000-000000000001');
    stdout.writeln('PASS: R4.3A live catalog 1205 active 1206 including archived and 1205 days API cap 1000 exact identities ordering');
    expect(active.any((e)=>e.id==_otherEvent),isFalse);
    expect(all.any((e)=>e.id==_otherEvent),isFalse);
    expect(await repo.getEvent(_otherEvent),isNull);
    await expectLater(repo.daysForEvent(_otherEvent),throwsStateError);
    final missing = SupabaseEventsRepository(client,readScope:()=>null);
    await expectLater(missing.listEvents(),throwsStateError);
    await expectLater(missing.daysForEvent(longEvent),throwsStateError);
    // Real committed membership removal, original session, other membership intact.
    await _sql("DELETE FROM public.congregation_members "
        "WHERE congregation_id='$_congregation' AND user_id='$user'");
    try {
      expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession),stamp);
      expect(await client.from('events').select('id').eq('id',longEvent),isEmpty);
      expect(await repo.listEvents(),isEmpty);
      expect(await repo.listEvents(includeDeleted:true),isEmpty);
      expect(await repo.getEvent(longEvent),isNull);
      await expectLater(repo.daysForEvent(longEvent),throwsStateError);
      expect((await client.from('events').select('id').eq('id',_otherEvent).maybeSingle())?['id'],_otherEvent);
    } finally {
      await _sql("INSERT INTO public.congregation_members(congregation_id,user_id,role,status) "
          "VALUES ('$_congregation','$user','ADMIN','ACTIVE')");
    }
    generation++;
    await expectLater(repo.listEvents(),throwsStateError);
    await expectLater(repo.daysForEvent(longEvent),throwsStateError);
    final restored = scope();
    final recovered = SupabaseEventsRepository(client,readScope:()=>restored);
    expect((await recovered.listEvents()).map((e)=>e.id).toList(),expectedActive);
    expect((await recovered.daysForEvent(longEvent)).map((day)=>day.id).toList(),expectedDays);
    stdout.writeln('PASS: R4.3A selected environment real membership revocation unchanged session retired scope denial and authorized recovery');

    // R4.3B: reuse the long event only after both catalog markers. All
    // source data are synthetic, and the independent SQL oracle is owner-only.
    const primaryBus = 'e4710000-0000-4000-8000-000000000001';
    const secondBus = 'e4710000-0000-4000-8000-000000000002';
    const inactiveBus = 'e4710000-0000-4000-8000-000000001206';
    const otherBus = 'e4710000-0000-4000-8000-000000001207';
    const firstStop = 'e4720000-0000-4000-8000-000000000001';
    const firstDay = 'e4620000-0000-4000-8000-000000000001';
    await _sql("""
      BEGIN;
      UPDATE public.congregation_members SET role='ADMIN'
      WHERE congregation_id='$_otherCongregation' AND user_id='$user';
      INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status,created_by)
      SELECT ('e4710000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
        '$longEvent',CASE WHEN n<=250 THEN 'Ônibus, "Água"' WHEN n=251 THEN 'Águia' WHEN n=252 THEN 'Zebra' WHEN n=253 THEN 'Árvore' WHEN n=254 THEN 'onibus' ELSE 'R43 vehicle '||lpad((1206-n)::text,4,'0') END,
        'BUS',40,35,'ACTIVE','$creator'
      FROM generate_series(1,1205) AS n;
      INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status,created_by)
      VALUES ('$inactiveBus','$longEvent','R43 inactive','BUS',40,35,'INACTIVE','$creator'),
        ('$otherBus','$_otherEvent','R43 foreign','BUS',40,35,'ACTIVE','$creator');
      INSERT INTO public.vehicle_stops(id,vehicle_id,name,sequence)
      SELECT ('e4720000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
        '$primaryBus','R43 stop '||n,1206-n
      FROM generate_series(1,1205) AS n;
      INSERT INTO public.vehicle_stops(id,vehicle_id,name,sequence)
      VALUES ('e4720000-0000-4000-8000-000000001206','$inactiveBus','R43 inactive stop',1),
        ('e4720000-0000-4000-8000-000000001207','$secondBus','R43 second stop',1),
        ('e4720000-0000-4000-8000-000000001208','$otherBus','R43 foreign stop',1);
      INSERT INTO public.vehicle_day_schedules(vehicle_id,event_day_id,departure_minutes)
      SELECT '$primaryBus',id,360 FROM public.event_days WHERE event_id='$longEvent';
      INSERT INTO public.vehicle_day_schedules(vehicle_id,event_day_id,departure_minutes)
      VALUES ('$secondBus','$firstDay',420),('$inactiveBus','$firstDay',480);
      COMMIT;
    """);
    expect(await client.from('vehicles').select('id')
        .eq('event_id',longEvent).neq('status','INACTIVE').order('id'),hasLength(1000));
    expect(await client.from('vehicle_stops').select('id')
        .eq('vehicle_id',primaryBus).order('id'),hasLength(1000));
    expect(await client.from('vehicle_day_schedules').select('event_day_id')
        .eq('vehicle_id',primaryBus).order('event_day_id'),hasLength(1000));
    // Both environments are authorized by RLS, but the selected environment
    // must reject the foreign vehicle before assembling any child relation.
    expect((await client.from('vehicles').select('id').eq('id',otherBus).maybeSingle())?['id'],otherBus);
    final expectedVehicles = (jsonDecode(await _sql("SELECT jsonb_agg(id ORDER BY name,id) "
        "FROM public.vehicles WHERE event_id='$longEvent' AND status<>'INACTIVE'")) as List).cast<String>();
    final expectedStops = (jsonDecode(await _sql("SELECT jsonb_agg(id ORDER BY sequence,id) "
        "FROM public.vehicle_stops WHERE vehicle_id='$primaryBus'")) as List).cast<String>();
    final expectedSchedules = (jsonDecode(await _sql("SELECT jsonb_agg(event_day_id ORDER BY event_day_id) "
        "FROM public.vehicle_day_schedules WHERE vehicle_id='$primaryBus'")) as List).cast<String>();
    expect(expectedVehicles,hasLength(1205));
    expect(expectedStops,hasLength(1205));
    expect(expectedSchedules,hasLength(1205));
    void verifyVehicleGraph(List<Vehicle> values,{int firstMinutes=360,String stopName='R43 stop 1'}) {
      expect(values.map((v)=>v.id).toList(),expectedVehicles);
      expect(values.every((v)=>v.eventId==longEvent),isTrue);
      expect(values.every((v)=>v.physicalCapacity==40 && v.localCapacity==35),isTrue);
      final primary = values.singleWhere((v)=>v.id==primaryBus);
      expect(primary.stops.map((s)=>s.id).toList(),expectedStops);
      expect(primary.stops.singleWhere((s)=>s.id==firstStop).name,stopName);
      expect(primary.remoteDepartureSchedules.map((s)=>s.dayId).toList(),expectedSchedules);
      expect(primary.remoteDepartureSchedules.every((s)=>s.vehicleId==primaryBus &&
          s.departureMinutes==(s.dayId==firstDay?firstMinutes:360)),isTrue);
      final second=values.singleWhere((v)=>v.id==secondBus);
      expect(second.stops,hasLength(1));
      expect(second.remoteDepartureSchedules.single.dayId,firstDay);
      expect(second.remoteDepartureSchedules.single.departureMinutes,420);
      expect(values.where((v)=>v.id!=primaryBus && v.id!=secondBus)
          .every((v)=>v.stops.isEmpty && v.remoteDepartureSchedules.isEmpty),isTrue);
    }
    final vehicleRepo = SupabaseVehiclesRepository(client,readScope:()=>restored);
    verifyVehicleGraph(await vehicleRepo.listVehicles(longEvent));
    expect(await _sql("SELECT count(*) FROM public.vehicles WHERE event_id='$longEvent' AND name LIKE 'Ônibus,%'"),'250');
    stdout.writeln('PASS: R4.3B server collation exact accent punctuation and 250 equal name ties across pages');
    final targeted = (await vehicleRepo.getVehicle(primaryBus))!;
    expect(targeted.stops.map((s)=>s.id).toList(),expectedStops);
    expect(targeted.remoteDepartureSchedules.map((s)=>s.dayId).toList(),expectedSchedules);
    final inactive = (await vehicleRepo.getVehicle(inactiveBus))!;
    expect(inactive.id,inactiveBus);
    expect(inactive.stops.single.name,'R43 inactive stop');
    expect(inactive.remoteDepartureSchedules.single.departureMinutes,480);
    stdout.writeln('PASS: R4.3B live vehicle roots 1205 stops 1205 schedules 1205 independent API caps 1000 exact identities order inactive detail');
    await expectLater(vehicleRepo.listVehicles(_otherEvent),throwsStateError);
    await expectLater(vehicleRepo.getVehicle(otherBus),throwsStateError);
    final missingVehicles=SupabaseVehiclesRepository(client,readScope:()=>null);
    await expectLater(missingVehicles.listVehicles(longEvent),throwsStateError);
    await expectLater(missingVehicles.getVehicle(primaryBus),throwsStateError);
    // The actual Riverpod consumer, with real CDC dependencies, must refresh
    // complete graphs on a stop-only and a schedule-only change.
    final vehicleContainer=ProviderContainer(overrides:[
      backendModeProvider.overrideWithValue(BackendMode.supabase),
      supabaseClientProvider.overrideWithValue(client),
      operationalReadScopeProvider.overrideWithValue(restored),
    ]);
    final vehicleProvider=eventVehiclesProvider(longEvent);
    final vehicleSubscription=vehicleContainer.listen(vehicleProvider,(_,__){});
    try {
      verifyVehicleGraph(await vehicleContainer.read(vehicleProvider.future)
          .timeout(const Duration(seconds:30)));
      final providerRepo=vehicleContainer.read(vehiclesRepositoryProvider);
      expect(providerRepo,isA<SupabaseVehiclesRepository>());
      expect((await providerRepo.getVehicle(primaryBus))?.stops.length,1205);
      List<Vehicle>? visible()=>withoutObsoleteOperationalData(
          vehicleContainer.read(vehicleProvider)).valueOrNull;
      await _sql("UPDATE public.vehicle_stops SET name='R43 CDC stop' WHERE id='$firstStop'");
      await _until(()=>visible()?.any((v)=>v.id==primaryBus &&
          v.stops.any((s)=>s.id==firstStop && s.name=='R43 CDC stop'))??false);
      verifyVehicleGraph(visible()!,stopName:'R43 CDC stop');
      final changed=await client.rpc('set_vehicle_day_departure',params:{
        'p_vehicle_id':primaryBus,'p_event_day_id':firstDay,'p_departure_minutes':375,
      });
      expect(changed is Map && changed['success']==true,isTrue);
      await _until(()=>visible()?.any((v)=>v.id==primaryBus &&
          v.remoteDepartureSchedules.any((s)=>s.dayId==firstDay && s.departureMinutes==375))??false);
      verifyVehicleGraph(visible()!,firstMinutes:375,stopName:'R43 CDC stop');
    } finally {
      vehicleSubscription.close();
      vehicleContainer.dispose();
    }
    stdout.writeln('PASS: R4.3B actual provider and repository consumer stop and schedule CDC complete graph parity');
    await _sql("DELETE FROM public.congregation_members "
        "WHERE congregation_id='$_congregation' AND user_id='$user'");
    try {
      expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession),stamp);
      expect(await client.from('vehicles').select('id').eq('id',primaryBus),isEmpty);
      expect(await client.from('vehicle_stops').select('id').eq('vehicle_id',primaryBus),isEmpty);
      expect(await client.from('vehicle_day_schedules').select('event_day_id').eq('vehicle_id',primaryBus),isEmpty);
      await expectLater(vehicleRepo.listVehicles(longEvent),throwsStateError);
      expect(await vehicleRepo.getVehicle(primaryBus),isNull);
      expect((await client.from('vehicles').select('id').eq('id',otherBus).maybeSingle())?['id'],otherBus);
    } finally {
      await _sql("INSERT INTO public.congregation_members(congregation_id,user_id,role,status) "
          "VALUES ('$_congregation','$user','ADMIN','ACTIVE')");
    }
    generation++;
    await expectLater(vehicleRepo.listVehicles(longEvent),throwsStateError);
    await expectLater(vehicleRepo.getVehicle(primaryBus),throwsStateError);
    final vehicleRecoveredScope=scope();
    final vehicleRecovered=SupabaseVehiclesRepository(client,readScope:()=>vehicleRecoveredScope);
    verifyVehicleGraph(await vehicleRecovered.listVehicles(longEvent),firstMinutes:375,stopName:'R43 CDC stop');
    stdout.writeln('PASS: R4.3B real membership revocation unchanged session foreign scope retired lease and recovery');

    // R4.3C: only disposable data, after every prior gate. Zero fare is a
    // valid domain case (not a bypass); the ordinary RPC financial gate remains.
    // The deliberately oversized synthetic vehicle exercises one vehicle/day
    // beyond the API cap, not a real-world capacity recommendation.
    const allocationEvent='e4800000-0000-4000-8000-000000000001';
    const allocationDay='e4800000-0000-4000-8000-000000000002';
    const allocationBus='e4800000-0000-4000-8000-000000000003';
    const transferBus='e4800000-0000-4000-8000-000000000004';
    const allocationStop='e4800000-0000-4000-8000-000000000005';
    const foreignEvent='e4800000-0000-4000-8000-000000000006';
    const foreignDay='e4800000-0000-4000-8000-000000000007';
    const foreignBus='e4800000-0000-4000-8000-000000000008';
    const foreignAllocation='e4840000-0000-4000-8000-000000001208';
    String allocationId(int n)=>'e4840000-0000-4000-8000-${n.toString().padLeft(12,'0')}';
    String allocationPassenger(int n)=>'e4820000-0000-4000-8000-${n.toString().padLeft(12,'0')}';
    await _sql("""
      BEGIN;
      INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,status,created_by)
      VALUES ('$allocationEvent','$_congregation','R43C synthetic allocations','REGIONAL_CONVENTION','2029-01-01','2029-01-01',0,'OPEN','$user'),
        ('$foreignEvent','$_otherCongregation','R43C foreign allocation control','REGIONAL_CONVENTION','2029-01-01','2029-01-01',0,'OPEN','$user');
      INSERT INTO public.event_days(id,event_id,event_date,label,sequence_order)
      VALUES ('$allocationDay','$allocationEvent','2029-01-01','R43C day',1),
        ('$foreignDay','$foreignEvent','2029-01-01','R43C foreign day',1);
      INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status,created_by)
      VALUES ('$allocationBus','$allocationEvent','R43C synthetic capacity','BUS',1300,1300,'ACTIVE','$user'),
        ('$transferBus','$allocationEvent','R43C transfer','BUS',40,40,'ACTIVE','$user'),
        ('$foreignBus','$foreignEvent','R43C foreign','BUS',40,40,'ACTIVE','$user');
      INSERT INTO public.vehicle_stops(id,vehicle_id,name,sequence)
      VALUES ('$allocationStop','$allocationBus','R43C stop',1);
      INSERT INTO public.people(id,congregation_id,full_name,normalized_name)
      SELECT ('e4810000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
        CASE WHEN n=1208 THEN '$_otherCongregation'::uuid ELSE '$_congregation'::uuid END,
        'R43C traveler '||n,'r43c traveler '||n
      FROM generate_series(1,1208) AS n;
      INSERT INTO public.event_passengers(id,event_id,person_id,full_name_snapshot,category)
      SELECT ('e4820000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
        CASE WHEN n=1208 THEN '$foreignEvent'::uuid ELSE '$allocationEvent'::uuid END,
        ('e4810000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,'R43C traveler '||n,'ADULT'
      FROM generate_series(1,1208) AS n;
      INSERT INTO public.passages(id,event_id,buyer_person_id,buyer_name_snapshot,created_by)
      SELECT replace(id::text,'e4820000','e4830000')::uuid,event_id,person_id,full_name_snapshot,'$user'
      FROM public.event_passengers WHERE event_id IN ('$allocationEvent','$foreignEvent');
      INSERT INTO public.passage_passengers(passage_id,event_passenger_id)
      SELECT replace(id::text,'e4820000','e4830000')::uuid,id
      FROM public.event_passengers WHERE event_id IN ('$allocationEvent','$foreignEvent');
      INSERT INTO public.passenger_days(event_passenger_id,event_day_id)
      SELECT id,CASE WHEN event_id='$foreignEvent' THEN '$foreignDay'::uuid ELSE '$allocationDay'::uuid END
      FROM public.event_passengers WHERE event_id IN ('$allocationEvent','$foreignEvent');
      INSERT INTO public.passenger_allocations(id,passenger_day_id,vehicle_id,position,status,stop_id)
      SELECT replace(pd.event_passenger_id::text,'e4820000','e4840000')::uuid,pd.id,
        '$allocationBus',1206-right(pd.event_passenger_id::text,12)::integer,'ACTIVE','$allocationStop'
      FROM public.passenger_days pd JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
      WHERE ep.event_id='$allocationEvent' AND right(ep.id::text,12)::integer<=1205;
      INSERT INTO public.passenger_allocations(id,passenger_day_id,vehicle_id,position,status)
      SELECT replace(pd.event_passenger_id::text,'e4820000','e4840000')::uuid,pd.id,
        CASE WHEN ep.event_id='$foreignEvent' THEN '$foreignBus'::uuid ELSE '$allocationBus'::uuid END,
        1,'CANCELLED'
      FROM public.passenger_days pd JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
      WHERE ep.id IN ('${allocationPassenger(1206)}','${allocationPassenger(1208)}');
      COMMIT;
    """);
    expect(await client.from('operational_allocation_history').select('id')
        .eq('event_id',allocationEvent).eq('status','ACTIVE').order('id'),hasLength(1000));
    expect(await client.from('operational_allocation_history').select('id')
        .eq('vehicle_id',allocationBus).eq('event_day_id',allocationDay).order('id'),hasLength(1000));
    expect((await client.from('operational_allocation_history').select('id')
        .eq('id',foreignAllocation).maybeSingle())?['id'],foreignAllocation);
    final allocationScope=scope();
    final allocationRepo=SupabaseAllocationsRepository(client,readScope:()=>allocationScope);
    List<Object?> signature(Allocation x)=>[x.id,x.passengerId,x.vehicleId,x.dayId,x.position,
      x.status,x.stopId,x.relocatedToVehicleId,x.substitutePassengerId,x.replacedPassengerId];
    Future<List<Allocation>> allocationOracle({bool activeOnly=false,String? bus}) async {
      final active=activeOnly?" AND status='ACTIVE'":'';
      final vehicle=bus==null?'':" AND vehicle_id='$bus' AND event_day_id='$allocationDay'";
      final order=bus==null?'id':'position,id';
      final rows=jsonDecode(await _sql("SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY $order),'[]'::jsonb) "
          "FROM (SELECT * FROM public.operational_allocation_history WHERE event_id='$allocationEvent'$active$vehicle) q")) as List;
      return rows.map((r)=>allocationFromRow(Map<String,dynamic>.from(r as Map))).toList();
    }
    Future<void> verifyAllocations(List<Allocation> actual,{bool activeOnly=false,String? bus}) async {
      final expected=await allocationOracle(activeOnly:activeOnly,bus:bus);
      expect(actual.map(signature).toList(),expected.map(signature).toList());
    }
    final activeAllocations=await allocationRepo.listForEvent(allocationEvent);
    final allocationHistory=await allocationRepo.listForEvent(allocationEvent,activeOnly:false);
    // Diagnose the previously cancelled vehicle/day path under the same
    // authenticated role and session claims. No bypass or retry of the gate.
    final allocationClaims=jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(
        client.auth.currentSession!.accessToken.split('.')[1])))) as Map;
    final allocationSession=allocationClaims['session_id'] as String;
    expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(allocationSession),isTrue);
    final allocationFilters="vehicle_id='$allocationBus' AND event_day_id='$allocationDay'";
    final allocationOrder=" ORDER BY id LIMIT 200";
    final diagnosticQueries=<String,String>{
      'full_first':"SELECT * FROM public.operational_allocation_history WHERE $allocationFilters AND event_id='$allocationEvent'$allocationOrder",
      'full_later':"SELECT * FROM public.operational_allocation_history WHERE $allocationFilters AND event_id='$allocationEvent' AND id>'${allocationId(1000)}'$allocationOrder",
      'id_only':"SELECT id FROM public.operational_allocation_history WHERE $allocationFilters AND event_id='$allocationEvent'$allocationOrder",
      'without_redundant_event':"SELECT * FROM public.operational_allocation_history WHERE $allocationFilters$allocationOrder",
      'scope_day':"SELECT id,event_id FROM public.event_days WHERE id='$allocationDay' AND event_id='$allocationEvent'",
      'scope_vehicle':"SELECT id,event_id FROM public.vehicles WHERE id='$allocationBus'",
    };
    Future<void> allocationPlan(String label,String query,{bool analyze=false}) async {
      final timer=Stopwatch()..start();
      try {
        final mode=analyze?'ANALYZE, BUFFERS, TIMING OFF, FORMAT JSON':'FORMAT JSON';
        // Shorter diagnostic cap; the actual API and repository budgets are
        // unchanged. Only safe node counts/timings are printed.
        final raw=await _sql("BEGIN; SET LOCAL ROLE authenticated; "
            "SET LOCAL statement_timeout='3s'; SET LOCAL request.jwt.claim.sub='$user'; "
            "SET LOCAL request.jwt.claims='{\"sub\":\"$user\",\"role\":\"authenticated\",\"session_id\":\"$allocationSession\"}'; "
            "EXPLAIN ($mode) $query; ROLLBACK;");
        final result=(jsonDecode(raw) as List).single as Map;
        final plan=result['Plan'] as Map;
        final types=<String,int>{};
        var hashedFilters=0;
        var subplans=0;
        var maximumLoops=0;
        void inspect(Map node) {
          final type=node['Node Type']?.toString()??'unknown';
          types.update(type,(count)=>count+1,ifAbsent:()=>1);
          if ((node['Filter']?.toString()??'').contains('hashed SubPlan')) {
            hashedFilters++;
          }
          if (node['Parent Relationship']=='SubPlan') subplans++;
          final loops=(node['Actual Loops'] as num?)?.toInt()??0;
          if (loops>maximumLoops) maximumLoops=loops;
          for(final child in (node['Plans'] as List? ?? const [])) {
            inspect(child as Map);
          }
        }
        inspect(plan);
        stdout.writeln('R43C_PLAN label=$label analyze=$analyze nodes=$types '
            'subplans=$subplans hashed_filters=$hashedFilters max_loops=$maximumLoops '
            'estimated_cost=${plan['Total Cost']} rows=${plan['Actual Rows']??plan['Plan Rows']} '
            'execution_ms=${result['Execution Time']??0} elapsed_ms=${timer.elapsedMilliseconds}');
      } catch(error) {
        final category=error is _FixtureSqlFailure?error.state:_safeError(error);
        stdout.writeln('R43C_PLAN label=$label analyze=$analyze outcome=error category=$category elapsed_ms=${timer.elapsedMilliseconds}');
      } finally {
        timer.stop();
      }
    }
    for(final entry in diagnosticQueries.entries) {
      await allocationPlan(entry.key,entry.value);
    }
    late final List<Allocation> vehicleHistory;
    final vehicleHistoryTimer=Stopwatch()..start();
    try {
      vehicleHistory=await allocationRepo.listForVehicleDay(allocationBus,allocationDay);
      vehicleHistoryTimer.stop();
      stdout.writeln('R43C_TARGETED rows=${vehicleHistory.length} elapsed_ms=${vehicleHistoryTimer.elapsedMilliseconds}');
    } on PostgrestException catch(error) {
      if(error.code=='57014') {
        for(final label in ['full_first','full_later','id_only','without_redundant_event']) {
          await allocationPlan(label,diagnosticQueries[label]!,analyze:true);
        }
      }
      rethrow;
    }
    expect(activeAllocations,hasLength(1205));
    expect(allocationHistory,hasLength(1206));
    expect(vehicleHistory,hasLength(1206));
    await verifyAllocations(activeAllocations,activeOnly:true);
    await verifyAllocations(allocationHistory);
    await verifyAllocations(vehicleHistory,bus:allocationBus);
    expect(vehicleHistory.where((x)=>x.position==1),hasLength(2));
    // SQL retains CANCELLED; the established domain mapper exposes it as
    // desisted/non-active. Assert both layers without changing business rules.
    final cancelledId=allocationId(1206);
    expect((await client.from('operational_allocation_history').select('status')
        .eq('id',cancelledId).single())['status'],'CANCELLED');
    final cancelled=allocationHistory.singleWhere((x)=>x.id==cancelledId);
    expect(cancelled.status,AllocationStatus.desisted);
    expect(cancelled.isActive,isFalse);
    stdout.writeln('PASS: R4.3C live 1205 active 1206 history vehicle day API cap 1000 exact identities positions ties and cancelled history');
    await expectLater(allocationRepo.listForEvent(foreignEvent),throwsStateError);
    await expectLater(allocationRepo.listForVehicleDay(foreignBus,foreignDay),throwsStateError);
    await expectLater(allocationRepo.listForVehicleDay(allocationBus,foreignDay),throwsStateError);
    final missingAllocation=SupabaseAllocationsRepository(client,readScope:()=>null);
    await expectLater(missingAllocation.listForEvent(allocationEvent),throwsStateError);
    final allocationContainer=ProviderContainer(overrides:[
      backendModeProvider.overrideWithValue(BackendMode.supabase),
      supabaseClientProvider.overrideWithValue(client),
      operationalReadScopeProvider.overrideWithValue(allocationScope),
    ]);
    final allocationProvider=eventAllocationsProvider(allocationEvent);
    final allocationSubscription=allocationContainer.listen(allocationProvider,(_,__){});
    Future<Map<String,dynamic>> allocationRpc(String name,Map<String,dynamic> params) async {
      final result=await client.rpc(name,params:params);
      expect(result is Map && result['success']==true,isTrue,reason:'R43C authorized RPC: $name');
      return Map<String,dynamic>.from(result as Map);
    }
    try {
      await verifyAllocations(await allocationContainer.read(allocationProvider.future)
          .timeout(const Duration(seconds:30)));
      final consumerRepo=allocationContainer.read(allocationsRepositoryProvider);
      await verifyAllocations(await consumerRepo.listForVehicleDay(allocationBus,allocationDay),bus:allocationBus);
      List<Allocation> visibleAllocations()=>withoutObsoleteOperationalData(
          allocationContainer.read(allocationProvider)).valueOrNull??<Allocation>[];
      final original=allocationId(1);
      final traveler=allocationPassenger(1);
      final substitute=allocationPassenger(1207);
      await allocationRpc('relocate_travel_group',{
        'p_allocation_ids':[original],'p_target_vehicle_id':transferBus,'p_stop_id':null,
      });
      await _until(()=>visibleAllocations().any((x)=>x.id==original &&
          x.status==AllocationStatus.relocated && x.relocatedToVehicleId==transferBus) &&
          visibleAllocations().any((x)=>x.passengerId==traveler && x.isActive && x.vehicleId==transferBus));
      await verifyAllocations(visibleAllocations());
      final relocated=visibleAllocations().singleWhere((x)=>x.passengerId==traveler && x.isActive).id;
      final replaced=await allocationRpc('substitute_allocated_passenger',{
        'p_allocation_id':relocated,'p_substitute_passenger_id':substitute,'p_stop_id':null,
      });
      final replacement=replaced['allocation_id'] as String;
      await _until(()=>visibleAllocations().any((x)=>x.id==relocated && !x.isActive &&
          x.substitutePassengerId==substitute) &&
          visibleAllocations().any((x)=>x.id==replacement && x.isActive &&
            x.passengerId==substitute && x.replacedPassengerId==traveler));
      await verifyAllocations(visibleAllocations());
      await allocationRpc('mark_passenger_desisted',{
        'p_allocation_id':replacement,'p_reason':'R43C synthetic withdrawal',
      });
      await _until(()=>visibleAllocations().any((x)=>x.id==replacement &&
          x.status==AllocationStatus.desisted));
      expect(visibleAllocations(),hasLength(1208));
      await verifyAllocations(visibleAllocations());
      await verifyAllocations(await consumerRepo.listForEvent(allocationEvent),activeOnly:true);
      await verifyAllocations(await consumerRepo.listForVehicleDay(transferBus,allocationDay),bus:transferBus);
      expect(await _sql("SELECT count(*) FROM public.operational_allocation_history WHERE event_id='$allocationEvent' AND status='ACTIVE'"),'1204');
    } finally {
      allocationSubscription.close();
      allocationContainer.dispose();
    }
    stdout.writeln('PASS: R4.3C actual consumer CDC relocation substitution withdrawal exact historical links and 1208 rows');
    await _sql("DELETE FROM public.congregation_members WHERE congregation_id='$_congregation' AND user_id='$user'");
    try {
      expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession),stamp);
      expect(await client.from('operational_allocation_history').select('id')
          .eq('event_id',allocationEvent),isEmpty);
      await expectLater(allocationRepo.listForEvent(allocationEvent,activeOnly:false),throwsStateError);
      await expectLater(allocationRepo.listForVehicleDay(allocationBus,allocationDay),throwsStateError);
      expect((await client.from('operational_allocation_history').select('id')
          .eq('id',foreignAllocation).maybeSingle())?['id'],foreignAllocation);
    } finally {
      await _sql("INSERT INTO public.congregation_members(congregation_id,user_id,role,status) "
          "VALUES ('$_congregation','$user','ADMIN','ACTIVE')");
    }
    generation++;
    await expectLater(allocationRepo.listForEvent(allocationEvent),throwsStateError);
    await expectLater(allocationRepo.listForVehicleDay(allocationBus,allocationDay),throwsStateError);
    final recoveredAllocationScope=scope();
    final recoveredAllocationRepo=SupabaseAllocationsRepository(client,readScope:()=>recoveredAllocationScope);
    await verifyAllocations(await recoveredAllocationRepo.listForEvent(allocationEvent,activeOnly:false));
    await verifyAllocations(await recoveredAllocationRepo.listForVehicleDay(allocationBus,allocationDay),bus:allocationBus);
    stdout.writeln('PASS: R4.3C real membership revocation unchanged session foreign scope retired lease and authorized recovery');

    // R4.3D: reuse the 1204 remaining active allocations. Owner only seeds
    // disposable volume; all acceptance reads and mutations use the SDK.
    await _sql("""
      INSERT INTO public.check_ins(event_day_id,passenger_allocation_id,passenger_id,vehicle_id,trip_direction,outcome,performed_by,checked_in_at)
      SELECT pd.event_day_id,a.id,pd.event_passenger_id,a.vehicle_id,
        d.direction::public.trip_direction,
        CASE WHEN d.direction='OUTBOUND' THEN 'ATTENDED' ELSE 'ABSENT' END::public.check_in_outcome,
        '$user','2026-01-01T12:00:00Z'::timestamptz
      FROM public.passenger_allocations a
      JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
      CROSS JOIN (VALUES ('OUTBOUND'),('RETURN')) d(direction)
      WHERE pd.event_day_id='$allocationDay' AND a.status='ACTIVE';
      INSERT INTO public.check_ins(event_day_id,passenger_allocation_id,passenger_id,vehicle_id,trip_direction,outcome,performed_by,checked_in_at)
      SELECT pd.event_day_id,a.id,pd.event_passenger_id,a.vehicle_id,
        'OUTBOUND','ABSENT','$user','2026-01-01T12:00:00Z'
      FROM public.passenger_allocations a JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
      WHERE a.id='$foreignAllocation';
    """);
    expect(await client.from('operational_checkin_records').select('id')
        .eq('event_id',allocationEvent).order('id'),hasLength(1000));
    expect(await client.from('operational_checkin_records').select('id')
        .eq('event_id',foreignEvent),hasLength(1));
    final checkScope=scope();
    final checkRepo=SupabaseCheckInRepository(client,readScope:()=>checkScope);
    List<Object?> checkSignature(CheckInRecord r)=>[
      r.allocationId,r.direction,r.outcome,r.at.toUtc().microsecondsSinceEpoch,
    ];
    Future<void> verifyChecks(List<CheckInRecord> actual) async {
      final rows=jsonDecode(await _sql("SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY id),'[]'::jsonb) "
          "FROM (SELECT * FROM public.operational_checkin_records WHERE event_id='$allocationEvent') q")) as List;
      final expected=rows.map((r)=>checkInFromRow(Map<String,dynamic>.from(r as Map))).toList();
      expect(actual.map(checkSignature).toList(),expected.map(checkSignature).toList());
    }
    final checkContainer=ProviderContainer(overrides:[
      backendModeProvider.overrideWithValue(BackendMode.supabase),
      supabaseClientProvider.overrideWithValue(client),
      operationalReadScopeProvider.overrideWithValue(checkScope),
    ]);
    final checkProvider=eventCheckInsProvider(allocationEvent);
    final checkSubscription=checkContainer.listen(checkProvider,(_,__){});
    final combinedProvider=eventOperationalCheckInProvider(allocationEvent);
    final combinedSubscription=checkContainer.listen(combinedProvider,(_,__){});
    // Match the mounted Dashboard: retain both autoDispose FutureProviders
    // for the entire consumer proof, including their live dependencies.
    final detailProvider=eventDetailProvider(allocationEvent);
    final daysProvider=eventDaysProvider(allocationEvent);
    final detailSubscription=checkContainer.listen(detailProvider,(_,__){});
    final daysSubscription=checkContainer.listen(daysProvider,(_,__){});
    final targetCheck=allocationId(2);
    try {
      final initial=await checkContainer.read(checkProvider.future).timeout(const Duration(seconds:30));
      expect(initial,hasLength(2408));
      expect(initial.where((r)=>r.direction=='OUTBOUND' && r.isAttended),hasLength(1204));
      expect(initial.where((r)=>r.direction=='RETURN' && r.isAbsent),hasLength(1204));
      await verifyChecks(initial);
      await _until(()=>checkContainer.read(combinedProvider).hasValue);
      final combined=checkContainer.read(combinedProvider).requireValue;
      expect(combined.vehicles,hasLength(2));
      expect(combined.passengers,hasLength(1207));
      expect(combined.allocations,hasLength(1208));
      expect(combined.records,hasLength(2408));
      await verifyAllocations(combined.allocations);
      await verifyChecks(combined.records);
      final occupied=combined.occupancy(allocationBus,allocationDay).occupiedSeats+
          combined.occupancy(transferBus,allocationDay).occupiedSeats;
      expect(occupied,1204);
      expect(combined.segmentStatus(targetCheck,'OUTBOUND'),CheckInSegmentStatus.attended);
      expect(combined.segmentStatus(targetCheck,'RETURN'),CheckInSegmentStatus.absent);
      stdout.writeln('PASS: R4.3E four real providers complete history occupation and independent segments');
      // Exercise the exact pure projections called by Dashboard, Vehicles and
      // Passengers using the same four authenticated provider results.
      final event=await checkContainer.read(detailProvider.future)
          .timeout(const Duration(seconds:30));
      final days=await checkContainer.read(daysProvider.future)
          .timeout(const Duration(seconds:30));
      expect(event,isNotNull);
      final dashboard=OverviewSnapshot.fromData(event:event!,days:days,
        passengers:combined.passengers,vehicles:combined.vehicles,
        allocations:combined.allocations,passages:null);
      expect(dashboard.perDay.single.passengers,1207);
      final query=VehicleOperationalQuery(combined.allocations);
      for(final v in combined.vehicles) {
        final rows=query.rows(v.id,allocationDay);
        final expected=await allocationOracle(bus:v.id);
        expect(rows.map(signature).toList(),expected.map(signature).toList());
        final count=query.occupancy(v.id,allocationDay,combined.passengerById);
        final sqlCount=int.parse(await _sql("SELECT count(*) FROM public.operational_allocation_history "
          "WHERE event_id='$allocationEvent' AND vehicle_id='${v.id}' AND event_day_id='$allocationDay' AND status='ACTIVE'"));
        expect(count.occupiedSeats,sqlCount);
        expect(dashboard.stats.singleWhere((x)=>x.vehicleId==v.id).occupied,sqlCount);
      }
      final scoped=PassengersQuery.forVehicleScope(passengers:combined.passengers,
        allocations:combined.allocations,authorizedVehicleIds:{allocationBus});
      final scopedIds=jsonDecode(await _sql("SELECT coalesce(jsonb_agg(id ORDER BY id),'[]'::jsonb) FROM "
        "(SELECT DISTINCT event_passenger_id AS id FROM public.operational_allocation_history "
        "WHERE event_id='$allocationEvent' AND vehicle_id='$allocationBus') q")) as List;
      expect(scoped.map((p)=>p.id).toList()..sort(),scopedIds);
      final counts=PassengersQuery.countByFilter(passengers:combined.passengers,
        event:event,financialStatusOfPassage:(_)=>null);
      expect(counts.all,1207);
      expect(counts.unpaid,0);
      stdout.writeln('PASS: R4.3E Dashboard Vehicles Passengers shared projections exact SQL history and occupation');
      final consumerCheckRepo=checkContainer.read(checkInRepositoryProvider);
      expect(consumerCheckRepo,isA<SupabaseCheckInRepository>());
      expect(await consumerCheckRepo.hasCheckIn(targetCheck,'OUTBOUND'),isTrue);
      expect(await consumerCheckRepo.hasCheckIn(targetCheck,'RETURN'),isFalse);
      stdout.writeln('PASS: R4.3D live 2408 records API cap 1000 exact SQL parity and independent directions');
      List<CheckInRecord> visibleChecks()=>withoutObsoleteOperationalData(
          checkContainer.read(checkProvider)).valueOrNull??<CheckInRecord>[];
      await allocationRpc('set_checkin_outcome',{
        'p_allocation_id':targetCheck,'p_trip_direction':'RETURN',
        'p_outcome':'ATTENDED','p_confirm_early':true,
      });
      await _until(()=>visibleChecks().any((r)=>r.allocationId==targetCheck &&
          r.direction=='RETURN' && r.isAttended));
      await verifyChecks(visibleChecks());
      expect(await consumerCheckRepo.hasCheckIn(targetCheck,'RETURN'),isTrue);
      await allocationRpc('set_checkin_outcome',{
        'p_allocation_id':targetCheck,'p_trip_direction':'OUTBOUND',
        'p_outcome':'ABSENT','p_confirm_early':false,
      });
      await _until(()=>visibleChecks().any((r)=>r.allocationId==targetCheck &&
          r.direction=='OUTBOUND' && r.isAbsent));
      await verifyChecks(visibleChecks());
      expect(await consumerCheckRepo.hasCheckIn(targetCheck,'OUTBOUND'),isFalse);
      expect(await consumerCheckRepo.hasCheckIn(targetCheck,'RETURN'),isTrue);
      await allocationRpc('revert_checkin',{
        'p_allocation_id':targetCheck,'p_trip_direction':'RETURN',
      });
      await _until(()=>visibleChecks().length==2407 &&
          !visibleChecks().any((r)=>r.allocationId==targetCheck && r.direction=='RETURN'));
      await verifyChecks(visibleChecks());
      expect(await consumerCheckRepo.hasCheckIn(targetCheck,'RETURN'),isFalse);
      expect(visibleChecks().singleWhere((r)=>r.allocationId==targetCheck &&
          r.direction=='OUTBOUND').isAbsent,isTrue);
      stdout.writeln('PASS: R4.3D actual consumer CDC attendance absence reversal and exact SQL parity');
      await _until((){
        final current=checkContainer.read(combinedProvider).valueOrNull;
        return current!=null && current.records.length==2407 &&
            current.segmentStatus(targetCheck,'OUTBOUND')==CheckInSegmentStatus.absent &&
            current.segmentStatus(targetCheck,'RETURN')==CheckInSegmentStatus.pending;
      });
      final reconciled=checkContainer.read(combinedProvider).requireValue;
      await verifyChecks(reconciled.records);
      await verifyAllocations(reconciled.allocations);
      stdout.writeln('PASS: R4.3E combined consumer CDC reconciles reversal without dropping histories');
      // Owner writes are synthetic fixture changes only. The readers remain
      // authenticated, and no provider is manually invalidated.
      await _sql("BEGIN; UPDATE public.vehicles SET name='R43E CDC bus' WHERE id='$allocationBus'; "
          "UPDATE public.event_passengers SET full_name_snapshot='R43E CDC passenger' WHERE id='${allocationPassenger(2)}'; COMMIT;");
      await _until((){
        final current=checkContainer.read(combinedProvider).valueOrNull;
        return current!=null && current.vehicleById(allocationBus)?.name=='R43E CDC bus' &&
            current.passengerById(allocationPassenger(2))?.name=='R43E CDC passenger';
      });
      final updated=checkContainer.read(combinedProvider).requireValue;
      final updatedDashboard=OverviewSnapshot.fromData(event:event,days:days,
        passengers:updated.passengers,vehicles:updated.vehicles,allocations:updated.allocations,passages:null);
      expect(updatedDashboard.stats.singleWhere((x)=>x.vehicleId==allocationBus).vehicleName,'R43E CDC bus');
      expect(PassengersQuery.applyFilter(passengers:updated.passengers.where((p)=>
        PassengersQuery.matchesSearch(p,'R43E CDC passenger')),filter:PassengersStatusFilter.all,
        event:event,financialStatusOfPassage:(_)=>null).single.id,allocationPassenger(2));
      expect(updated.allocations,hasLength(1208));
      await verifyAllocations(updated.allocations);
      await verifyChecks(updated.records);
      stdout.writeln('PASS: R4.3E real vehicle passenger CDC reconciles Dashboard and search without invalidation');
    } finally {
      daysSubscription.close();
      detailSubscription.close();
      combinedSubscription.close();
      checkSubscription.close();
      checkContainer.dispose();
    }
    await expectLater(checkRepo.hasCheckIn(foreignAllocation,'OUTBOUND'),throwsStateError);
    final missingCheck=SupabaseCheckInRepository(client,readScope:()=>null);
    await expectLater(missingCheck.hasCheckIn(targetCheck,'OUTBOUND'),throwsStateError);
    await _sql("DELETE FROM public.congregation_members WHERE congregation_id='$_congregation' AND user_id='$user'");
    try {
      expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession),stamp);
      expect(await client.from('operational_checkin_records').select('id')
          .eq('event_id',allocationEvent),isEmpty);
      expect(await checkRepo.hasCheckIn(targetCheck,'OUTBOUND'),isFalse);
      final deniedContainer=ProviderContainer(overrides:[
        backendModeProvider.overrideWithValue(BackendMode.supabase),
        supabaseClientProvider.overrideWithValue(client),
        operationalReadScopeProvider.overrideWithValue(checkScope),
      ]);
      final deniedSubscription=deniedContainer.listen(combinedProvider,(_,__){});
      try {
        await _until(()=>deniedContainer.read(combinedProvider).hasError);
        expect(deniedContainer.read(combinedProvider).valueOrNull,isNull);
      } finally {
        deniedSubscription.close();
        deniedContainer.dispose();
      }
      stdout.writeln('PASS: R4.3E combined consumer rejects revoked membership with original session');
      expect(await client.from('operational_checkin_records').select('id')
          .eq('event_id',foreignEvent),hasLength(1));
      await expectLater(client.rpc('set_checkin_outcome',params:{
        'p_allocation_id':targetCheck,'p_trip_direction':'OUTBOUND',
        'p_outcome':'ATTENDED','p_confirm_early':true,
      }),throwsA(isA<PostgrestException>()));
    } finally {
      await _sql("INSERT INTO public.congregation_members(congregation_id,user_id,role,status) "
          "VALUES ('$_congregation','$user','ADMIN','ACTIVE')");
    }
    generation++;
    await expectLater(checkRepo.hasCheckIn(targetCheck,'OUTBOUND'),throwsStateError);
    final recoveredCheckScope=scope();
    final recoveredCheckContainer=ProviderContainer(overrides:[
      backendModeProvider.overrideWithValue(BackendMode.supabase),
      supabaseClientProvider.overrideWithValue(client),
      operationalReadScopeProvider.overrideWithValue(recoveredCheckScope),
    ]);
    final recoveredCheckSubscription=recoveredCheckContainer.listen(checkProvider,(_,__){});
    try {
      final recovered=await recoveredCheckContainer.read(checkProvider.future)
          .timeout(const Duration(seconds:30));
      expect(recovered,hasLength(2407));
      await verifyChecks(recovered);
    } finally {
      recoveredCheckSubscription.close();
      recoveredCheckContainer.dispose();
    }
    stdout.writeln('PASS: R4.3D real membership revocation unchanged session foreign scope retired lease and recovery');
    await _measureR44Pilot(key, user, allocationEvent, allocationDay,
        allocationBus, transferBus, allocationPassenger(2));



  } finally {
    await client.dispose();
    storage.clear();
  }
}

/// R4.4A: initial operational measurements, not an SLA or production load test.
/// Five distinct real Auth accounts share a disposable event. The larger
/// fixture is read by one account after the pilot. All reads use the same
/// scoped providers as the application.
Future<void> _measureR44Pilot(String key, String creator, String marginEvent,
    String marginDay, String marginBus, String transferBus,
    String marginPassenger) async {
  const event='e4900000-0000-4000-8000-000000000001';
  const day='e4900000-0000-4000-8000-000000000002';
  const bus='e4900000-0000-4000-8000-000000000003';
  await _sql("""
    BEGIN;
    INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,status,created_by)
    VALUES ('$event','$_congregation','R44 pilot synthetic','REGIONAL_CONVENTION','2029-01-01','2029-01-01',0,'OPEN','$creator');
    INSERT INTO public.event_days(id,event_id,event_date,label,sequence_order)
    VALUES ('$day','$event','2029-01-01','R44 pilot day',1);
    INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status,created_by)
    VALUES ('$bus','$event','R44 pilot bus','BUS',100,100,'ACTIVE','$creator');
    INSERT INTO public.event_passengers(id,event_id,person_id,full_name_snapshot,category)
    SELECT ('e4920000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
      '$event',('e4810000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
      'R44 synthetic passenger '||n,'ADULT' FROM generate_series(1,100) AS n;
    INSERT INTO public.passages(id,event_id,buyer_person_id,buyer_name_snapshot,created_by)
    SELECT replace(id::text,'e4920000','e4930000')::uuid,event_id,person_id,full_name_snapshot,'$creator'
      FROM public.event_passengers WHERE event_id='$event';
    INSERT INTO public.passage_passengers(passage_id,event_passenger_id)
    SELECT replace(id::text,'e4920000','e4930000')::uuid,id
      FROM public.event_passengers WHERE event_id='$event';
    INSERT INTO public.passenger_days(event_passenger_id,event_day_id)
    SELECT id,'$day' FROM public.event_passengers WHERE event_id='$event';
    INSERT INTO public.passenger_allocations(id,passenger_day_id,vehicle_id,position,status)
    SELECT replace(pd.event_passenger_id::text,'e4920000','e4940000')::uuid,
      pd.id,'$bus',right(pd.event_passenger_id::text,12)::integer,'ACTIVE'
      FROM public.passenger_days pd WHERE pd.event_day_id='$day';
    INSERT INTO public.check_ins(event_day_id,passenger_allocation_id,passenger_id,vehicle_id,trip_direction,outcome,performed_by,checked_in_at)
    SELECT pd.event_day_id,a.id,pd.event_passenger_id,a.vehicle_id,
      d.direction::public.trip_direction,
      CASE WHEN d.direction='OUTBOUND' THEN 'ATTENDED' ELSE 'ABSENT' END::public.check_in_outcome,
      '$creator','2026-01-01T12:00:00Z'::timestamptz
      FROM public.passenger_allocations a JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
      CROSS JOIN (VALUES ('OUTBOUND'),('RETURN')) d(direction)
      WHERE pd.event_day_id='$day' AND a.status='ACTIVE';
    COMMIT;
  """);
  final links=<_LocalLink>[];
  final clients=<SupabaseClient>[];
  final storages=<_MemoryPkceStorage>[];
  final containers=<ProviderContainer>[];
  final users=<String>{};
  final random=Random.secure();
  try {
    for(var i=0;i<5;i++) {
      final link=await _LocalLink.start();
      links.add(link);
      final storage=_MemoryPkceStorage();
      storages.add(storage);
      final client=SupabaseClient(link.url,key,authOptions:AuthClientOptions(
        authFlowType:AuthFlowType.pkce,pkceAsyncStorage:storage,
      ));
      clients.add(client);
      final password=List.generate(40,(_)=>random.nextInt(16).toRadixString(16)).join();
      final email='r44-pilot-${DateTime.now().microsecondsSinceEpoch}-$i@example.test';
      await client.auth.signUp(email:email,password:password);
      if(client.auth.currentSession==null) {
        await client.auth.signInWithPassword(email:email,password:password);
      }
      final user=client.auth.currentUser!.id;
      expect(RegExp(r'^[0-9a-f-]{36}, seeded only after all existing live
 // regressions. Real authenticated SDK read, not an owner REST request.
Future<void> _verifyPassengerPagination(String key) async {
  const event = 'e4410000-0000-4000-8000-000000000001';
  const day = 'e4410000-0000-4000-8000-000000000002';
  const passage = 'e4410000-0000-4000-8000-000000000003';
  String passengerId(int n) =>
      'e4430000-0000-4000-8000-${n.toString().padLeft(12, '0')}';
  final storage = _MemoryPkceStorage();
  final client = SupabaseClient(_url, key, authOptions: AuthClientOptions(
    authFlowType: AuthFlowType.pkce, pkceAsyncStorage: storage,
  ));
  try {
    final random = Random.secure();
    final password = List.generate(40, (_) => random.nextInt(16).toRadixString(16)).join();
    final email = 'r41-reader-${DateTime.now().microsecondsSinceEpoch}@example.test';
    await client.auth.signUp(email: email, password: password);
    if (client.auth.currentSession == null) {
      await client.auth.signInWithPassword(email: email, password: password);
    }
    final user = client.auth.currentUser!.id;
    expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(user), isTrue);
    await _sql("""
      BEGIN;
      INSERT INTO public.profiles(id,email,full_name)
      SELECT id,email,'R41 synthetic reader' FROM auth.users WHERE id='$user'
      ON CONFLICT (id) DO NOTHING;
      INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
      VALUES ('$_congregation','$user','ADMIN','ACTIVE');
      INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,status,created_by)
      VALUES ('$event','$_congregation','R41 synthetic pagination','REGIONAL_CONVENTION',
        '2027-08-01','2027-08-01',10000,'OPEN','$user');
      INSERT INTO public.event_days(id,event_id,event_date,label,sequence_order)
      VALUES ('$day','$event','2027-08-01','R41 day',1);
      INSERT INTO public.people(id,congregation_id,full_name,normalized_name)
      SELECT ('e4420000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
        '$_congregation','R41 Synthetic ' || n,'r41 synthetic ' || n
      FROM generate_series(1,1206) AS n;
      INSERT INTO public.event_passengers(id,event_id,person_id,full_name_snapshot,category)
      SELECT ('e4430000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
        '$event',('e4420000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
        'R41 Synthetic ' || n,'ADULT'
      FROM generate_series(1,1206) AS n;
      INSERT INTO public.passages(id,event_id,buyer_person_id,buyer_name_snapshot,created_by)
      VALUES ('$passage','$event','e4420000-0000-4000-8000-000000000001','R41 synthetic buyer','$user');
      INSERT INTO public.passage_passengers(passage_id,event_passenger_id)
      SELECT '$passage',id FROM public.event_passengers WHERE event_id='$event';
      INSERT INTO public.passenger_days(event_passenger_id,event_day_id)
      SELECT id,'$day' FROM public.event_passengers WHERE event_id='$event';
      UPDATE public.event_passengers SET status='CANCELLED'
      WHERE id='${passengerId(1206)}';
      COMMIT;
    """);
    final count = await _sql("SELECT count(*) FROM public.event_passengers "
        "WHERE event_id='$event' AND status <> 'CANCELLED'");
    expect(count, '1205');
    final capped = await client.from('event_passengers').select('id')
        .eq('event_id', event).neq('status', 'CANCELLED').order('id');
    expect(capped, hasLength(1000)); // positive control: actual API row cap
    final stamp = SupabaseRealtimeHub.sessionStamp(client.auth.currentSession)!;
    var current = true;
    final scope = OperationalReadScope(client: client,
      environmentId: _congregation, userId: user, stamp: stamp,
      generation: 1, owner: Object(), isCurrent: () => current &&
        SupabaseRealtimeHub.sessionStamp(client.auth.currentSession) == stamp);
    final repo = SupabasePassengersRepository(client, readScope: () => scope);
    final rows = await repo.listPassengers(event);
    expect(rows.map((p) => p.id), List.generate(1205, (i) => passengerId(i + 1)));
    stdout.writeln('R41 root_ids=1205 api_cap=1000');
    final sample = await client.from('event_passengers')
        .select('passage_passengers(passage_id), passenger_days(event_day_id)')
        .eq('id', passengerId(1)).single();
    final link = sample['passage_passengers'];
    final shape = link is Map ? 'object' : link is List ? 'array' : link == null ? 'null' : 'other';
    stdout.writeln('R41 passage_embedding_shape=$shape');
    final eventMatches = rows.where((p) => p.eventId == event).length;
    final passageMatches = rows.where((p) => p.passageId == passage).length;
    final dayMatches = rows.where((p) => p.dayIds.length == 1 && p.dayIds.single == day).length;
    final categoryMatches = rows.where((p) => p.category == PassengerCategory.adult).length;
    stdout.writeln('R41 event_matches=$eventMatches passage_matches=$passageMatches day_matches=$dayMatches category_matches=$categoryMatches');
    expect(eventMatches, 1205);
    expect(passageMatches, 1205);
    expect(dayMatches, 1205);
    expect(categoryMatches, 1205);
    await expectLater(repo.listPassengers(_otherEvent), throwsStateError);
    current = false;
    await expectLater(repo.listPassengers(event), throwsStateError);
    stdout.writeln('PASS: R4.1 live passenger pagination 1205 of 1205, API cap 1000, links and scope preserved');

    // Preserve R4.1 and its immutable links. New event, new passenger rows,
    // new passages and new links; reuse only the synthetic people.
    const financialEvent = 'e4460000-0000-4000-8000-000000000001';
    const financialDay = 'e4460000-0000-4000-8000-000000000002';
    await _sql("""
      BEGIN;
      INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,status,created_by)
      VALUES ('$financialEvent','$_congregation','R42 synthetic summaries','REGIONAL_CONVENTION',
        '2027-08-01','2027-08-01',10000,'OPEN','$user');
      INSERT INTO public.event_days(id,event_id,event_date,label,sequence_order)
      VALUES ('$financialDay','$financialEvent','2027-08-01','R42 day',1);
      INSERT INTO public.event_passengers(id,event_id,person_id,full_name_snapshot,category)
      SELECT replace(ep.id::text,'e4430000','e4470000')::uuid,
        '$financialEvent',ep.person_id,ep.full_name_snapshot,'ADULT'
      FROM public.event_passengers ep WHERE ep.event_id='$event'
        AND ep.status <> 'CANCELLED';
      INSERT INTO public.passages(id,event_id,buyer_person_id,buyer_name_snapshot,created_by)
      SELECT replace(ep.id::text,'e4470000','e4450000')::uuid,
        '$financialEvent',ep.person_id,'R42 synthetic buyer','$user'
      FROM public.event_passengers ep WHERE ep.event_id='$financialEvent';
      INSERT INTO public.passage_passengers(passage_id,event_passenger_id)
      SELECT replace(ep.id::text,'e4470000','e4450000')::uuid,ep.id
      FROM public.event_passengers ep WHERE ep.event_id='$financialEvent';
      INSERT INTO public.passenger_days(event_passenger_id,event_day_id)
      SELECT ep.id,'$financialDay'
      FROM public.event_passengers ep WHERE ep.event_id='$financialEvent';
      COMMIT;
    """);
    expect(await _sql("SELECT count(*) FROM public.passage_passengers "
        "WHERE passage_id='$passage'"), '1206');
    stdout.writeln('R42 fixture separate_event=true original_links=1206');
    final lastPassage = passengerId(1205).replaceFirst('e4430000', 'e4450000');
    final receipt = await client.rpc('record_payment', params: {
      'p_passage_id': lastPassage, 'p_amount_cents': 6000,
      'p_payment_method': 'PIX', 'p_payment_date': '2026-12-04',
      'p_allocations_known': false, 'p_payer_name_snapshot': 'R42 synthetic payer',
    });
    expect(receipt is Map && receipt['success'] == true, isTrue);
    final financialScope = OperationalReadScope(client: client,
      environmentId: _congregation, userId: user, stamp: stamp,
      generation: 2, owner: Object(), isCurrent: () =>
        SupabaseRealtimeHub.sessionStamp(client.auth.currentSession) == stamp);
    final cappedSummary = await client.from('passage_financial_summary')
        .select('passage_id').eq('event_id', financialEvent)
        .neq('passage_status', 'CANCELLED').order('passage_id');
    expect(cappedSummary, hasLength(1000));
    final totals = await loadSupabaseFinancialTotals(financialScope, financialEvent);
    final uncapped = await _sql("SELECT count(*) || ':' || sum(total_expected_cents) "
        "|| ':' || sum(total_paid_cents) FROM public.passage_financial_summary "
        "WHERE event_id='$financialEvent' AND passage_status <> 'CANCELLED'");
    final expected = uncapped.split(':').map(int.parse).toList();
    expect(expected.first, 1205);
    expect(expected[1], 12050000);
    expect(expected[2], 6000);
    expect(totals.length, 1205);
    expect(totals.map((r) => r.passageId), List.generate(1205,
        (i) => passengerId(i + 1).replaceFirst('e4430000', 'e4450000')));
    expect(totals.every((r) => r.expectedCents == 10000 &&
        r.paidCents == (r.passageId == lastPassage ? 6000 : 0)), isTrue);
    expect(totals.fold<int>(0, (s, r) => s + r.expectedCents), expected[1]);
    expect(totals.fold<int>(0, (s, r) => s + r.paidCents), expected[2]);
    expect(totals.singleWhere((r) => r.passageId == lastPassage).paidCents, 6000);
    await expectLater(loadSupabaseFinancialTotals(financialScope, _otherEvent), throwsStateError);
    stdout.writeln('R42 summaries=${totals.length} api_cap=1000 expected_cents=${expected[1]} paid_cents=${expected[2]}');
    stdout.writeln('PASS: R4.2A live paginated financial summaries 1205, exact server cents and scope preserved');

    // R4.2-B candidate: real authenticated graph reads, without switching UI.
    final big = (await loadSupabasePassageGraph(financialScope, event)).single;
    expect(big.id, passage);
    expect(big.passengerIds.toSet().length, 1206);
    expect(big.passengerIds.toSet(), List.generate(1206, (i) => passengerId(i + 1)).toSet());
    expect(big.paidCents, 0);
    // Existing R42 receipt remains unknown; add an allocated active payment
    // and a voided payment only after R42A's independent assertion.
    final target = passengerId(1205).replaceFirst('e4430000', 'e4470000');
    Future<String> pay(int cents) async {
      final result = await client.rpc('record_payment', params: {
        'p_passage_id': lastPassage, 'p_amount_cents': cents,
        'p_payment_method': 'CASH', 'p_payment_date': '2026-12-04',
        'p_allocations_known': true,
        'p_allocations': [{'passenger_id': target,
          'event_day_id': financialDay, 'amount_cents': cents}],
      });
      expect(result is Map && result['success'] == true, isTrue);
      return result['payment_id'] as String;
    }
    final active = await pay(1000);
    final voided = await pay(2000);
    final reversed = await client.rpc('void_payment', params: {
      'p_payment_id': voided, 'p_reason': 'R42B synthetic reversal',
    });
    expect(reversed is Map && reversed['success'] == true, isTrue);
    final graph = await loadSupabasePassageGraph(financialScope, financialEvent);
    expect(graph.map((g) => g.id), List.generate(1205,
        (i) => passengerId(i + 1).replaceFirst('e4430000', 'e4450000')));
    expect(graph.every((g) => g.passengerIds.single ==
        g.id.replaceFirst('e4450000', 'e4470000')), isTrue);
    final group = graph.singleWhere((g) => g.id == lastPassage);
    expect(group.paidCents, 7000);
    expect(group.paymentRecords.length, 2);
    expect(group.paymentRecords.singleWhere((p) => p.id == active).allocatedCents, 1000);
    expect(group.paymentRecords.singleWhere((p) => p.id != active).hasUnknownAllocations, isTrue);
    expect(group.voidedPaymentRecords.single.id, voided);
    expect(group.voidedPaymentRecords.single.allocatedCents, 2000);
    final graphTotals = await loadSupabaseFinancialTotals(financialScope, financialEvent);
    final graphById = {for (final g in graph) g.id: g};
    expect(graphTotals.length, 1205);
    expect(graphTotals.every((t) => graphById[t.passageId]?.paidCents == t.paidCents &&
        t.expectedCents == 10000), isTrue);
    await expectLater(loadSupabasePassageGraph(financialScope, _otherEvent), throwsStateError);
    stdout.writeln('PASS: R4.2B candidate graph 1205 passages, 1206 links, exact active and voided cents, allocations and scope');

    // Real volume: seed only the disposable R41 passage after prior gates.
    // All financial triggers remain enabled. 1205 active travelers, 1205
    // payments and 1205 destinations on the first payment.
    String volumePaymentId(int n) =>
        'e44e0000-0000-4000-8000-${n.toString().padLeft(12, '0')}';
    final firstVolumePayment = volumePaymentId(1);
    final lastVolumePayment = volumePaymentId(1205);
    await _sql("""
      BEGIN;
      INSERT INTO public.payments(id,passage_id,amount_cents,payment_method,
        registered_by,payment_date,allocations_known,payer_name_snapshot)
      SELECT ('e44e0000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
        '$passage',CASE WHEN n=1 THEN 1205 ELSE 1 END,'PIX',
        '$user','2026-12-04',n=1,'R42B volume synthetic payer'
      FROM generate_series(1,1205) AS n;
      INSERT INTO public.payment_allocations(payment_id,passenger_day_id,
        amount_cents,passenger_name_snapshot,event_date_snapshot,created_by)
      SELECT '$firstVolumePayment',pd.id,1,ep.full_name_snapshot,
        ed.event_date,'$user'
      FROM public.event_passengers ep
      JOIN public.passenger_days pd ON pd.event_passenger_id=ep.id
      JOIN public.event_days ed ON ed.id=pd.event_day_id
      WHERE ep.event_id='$event' AND ep.status='ACTIVE' AND ed.id='$day';
      COMMIT;
    """);
    final volumeReversal = await client.rpc('void_payment', params: {
      'p_payment_id': lastVolumePayment, 'p_reason': 'R42B volume synthetic reversal',
    });
    expect(volumeReversal is Map && volumeReversal['success'] == true, isTrue);
    final cappedPayments = await client.from('payments').select('id')
        .eq('passage_id', passage).order('id');
    final cappedAllocations = await client.from('payment_allocations').select('id')
        .eq('payment_id', firstVolumePayment).order('id');
    expect(cappedPayments, hasLength(1000));
    expect(cappedAllocations, hasLength(1000));
    final volume = (await loadSupabasePassageGraph(financialScope, event)).single;
    expect(volume.paymentRecords.length, 1204);
    expect(volume.voidedPaymentRecords.single.id, lastVolumePayment);
    expect(volume.voidedPaymentRecords.single.amountCents, 1);
    expect(volume.paidCents, 2408);
    expect(volume.paymentRecords.map((p) => p.id).toSet(),
        List.generate(1204, (i) => volumePaymentId(i + 1)).toSet());
    final allocated = volume.paymentRecords.singleWhere((p) => p.id == firstVolumePayment);
    expect(allocated.allocatedCents, 1205);
    expect(allocated.allocations!.length, 1205);
    expect(allocated.allocations!.map((a) => a.passengerId).toSet(),
        List.generate(1205, (i) => passengerId(i + 1)).toSet());
    expect(allocated.allocations!.every((a) => a.dayId == day && a.amountCents == 1), isTrue);
    expect(await _sql("SELECT count(*) || ':' || sum(amount_cents) "
        "FROM public.payments WHERE passage_id='$passage' AND status='ACTIVE'"), '1204:2408');
    expect(await _sql("SELECT count(*) || ':' || sum(amount_cents) "
        "FROM public.payment_allocations WHERE payment_id='$firstVolumePayment'"), '1205:1205');
    stdout.writeln('PASS: R4.2B real volume 1205 payments, 1205 allocations, caps 1000, active 2408 and void 1');

    // Deterministic overlapping read/write with a second authenticated account.
    // Hold the first payment page locally after the HTTP response; the writer
    // commits an actual reversal before the reader continues its graph.
    final writerStorage = _MemoryPkceStorage();
    final writer = SupabaseClient(_url, key, authOptions: AuthClientOptions(
      authFlowType: AuthFlowType.pkce, pkceAsyncStorage: writerStorage,
    ));
    try {
      final writerPassword = List.generate(40, (_) => random.nextInt(16).toRadixString(16)).join();
      final writerEmail = 'r42b-writer-${DateTime.now().microsecondsSinceEpoch}@example.test';
      await writer.auth.signUp(email: writerEmail, password: writerPassword);
      if (writer.auth.currentSession == null) {
        await writer.auth.signInWithPassword(email: writerEmail, password: writerPassword);
      }
      final writerId = writer.auth.currentUser!.id;
      expect(writerId, isNot(user));
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(writerId), isTrue);
      await _sql("""
        BEGIN;
        INSERT INTO public.profiles(id,email,full_name)
        SELECT id,email,'R42B synthetic writer' FROM auth.users WHERE id='$writerId'
        ON CONFLICT (id) DO NOTHING;
        INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
        VALUES ('$_congregation','$writerId','ADMIN','ACTIVE');
        COMMIT;
      """);
      final page = supabasePassageGraphPage(financialScope, event);
      var wrote = false;
      final mixed = await readPassageGraph(
        eventId: event, checkScope: financialScope.check,
        readPage: (part, parents, cursor, limit) async {
          final data = await page(part, parents, cursor, limit);
          if (!wrote && part == PassageGraphPart.payments && cursor == null) {
            expect(data.any((r) => r['id'] == firstVolumePayment && r['status'] == 'ACTIVE'), isTrue);
            final change = await writer.rpc('void_payment', params: {
              'p_payment_id': firstVolumePayment, 'p_reason': 'R42B concurrent synthetic reversal',
            });
            expect(change is Map && change['success'] == true, isTrue);
            wrote = true;
          }
          return data;
        },
      );
      expect(wrote, isTrue);
      expect(mixed.single.paidCents, 2408);
      final latest = await loadSupabaseFinancialTotals(financialScope, event);
      expect(latest.single.paidCents, 1203);
      expect(() => requirePassageGraphPaidParity(mixed, latest), throwsFormatException);
      final recovered = (await loadSupabasePassageGraph(financialScope, event)).single;
      expect(recovered.paidCents, 1203);
      expect(recovered.paymentRecords.length, 1203);
      expect(recovered.voidedPaymentRecords.length, 2);
      expect(recovered.voidedPaymentRecords.singleWhere(
          (p) => p.id == firstVolumePayment).allocatedCents, 1205);
      stdout.writeln('PASS: R4.2B concurrent reversal mixed paid total rejected and fresh graph recovered');

      // R4.2B-3: change the destination of an existing legacy receipt
      // without changing its amount. Mutate only after the first graph and
      // summary have been read, through the second authenticated account.
      final reconciledPayment = volumePaymentId(2);
      final stablePage = supabasePassageGraphPage(financialScope, event);
      var reconciled = false;
      await expectLater(readVerifiedPassageGraph(
        eventId: event,
        checkScope: financialScope.check,
        validateAuthority: () => financialScope.requireFinance(event),
        readPage: stablePage,
        loadTotals: () async {
          final before = await loadSupabaseFinancialTotals(financialScope, event);
          expect(before.single.paidCents, 1203);
          final change = await writer.rpc('reconcile_payment_allocations', params: {
            'p_payment_id': reconciledPayment,
            'p_allocations': [{'passenger_id': passengerId(1),
              'event_day_id': day, 'amount_cents': 1}],
          });
          expect(change is Map && change['success'] == true, isTrue);
          final after = await loadSupabaseFinancialTotals(financialScope, event);
          expect(after.single.paidCents, 1203);
          reconciled = true;
          return before;
        },
      ), throwsFormatException);
      expect(reconciled, isTrue);
      final sameTotal = (await loadSupabasePassageGraph(financialScope, event)).single;
      expect(sameTotal.paidCents, 1203);
      final destination = sameTotal.paymentRecords.singleWhere(
          (p) => p.id == reconciledPayment).allocations!.single;
      expect(destination.passengerId, passengerId(1));
      expect(destination.dayId, day);
      expect(destination.amountCents, 1);
      stdout.writeln('PASS: R4.2B same-total reconciliation rejected and exact destination recovered');

      // Keep the original SDK session; revoke only financial authority
      // in the disposable fixture. No new privileges or JWT replacement.
      var revoked = false;
      try {
        await expectLater(readVerifiedPassageGraph(
          eventId: event,
          checkScope: financialScope.check,
          validateAuthority: () => financialScope.requireFinance(event),
          readPage: stablePage,
          loadTotals: () async {
            final before = await loadSupabaseFinancialTotals(financialScope, event);
            await _sql("UPDATE public.congregation_members SET role='MEMBER' "
                "WHERE congregation_id='$_congregation' AND user_id='$user'");
            revoked = true;
            return before;
          },
        ), throwsStateError);
        expect(revoked, isTrue);
        expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession), stamp);
        expect(await client.from('payments').select('id')
            .eq('id', reconciledPayment), isEmpty);
        await expectLater(loadSupabasePassageGraph(financialScope, event),
            throwsStateError);
        stdout.writeln('PASS: R4.2B financial authority revoked between scans with original session, no graph published');
      } finally {
        await _sql("UPDATE public.congregation_members SET role='ADMIN' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'");
      }
      final authorizedAgain = (await loadSupabasePassageGraph(financialScope, event)).single;
      expect(authorizedAgain.paidCents, 1203);
      stdout.writeln('PASS: R4.2B fresh authorized graph recovered after fixture grant restoration');
      final paginatedRepo = SupabasePassagesRepository(client,
          readScope: () => financialScope);
      final repoList = await paginatedRepo.listPassages(financialEvent);
      expect(repoList.map((g) => g.id), List.generate(1205,
          (i) => passengerId(i + 1).replaceFirst('e4430000', 'e4450000')));
      final repoPaid = repoList.singleWhere((g) => g.id == lastPassage);
      expect(repoPaid.paidCents, 7000);
      expect(repoPaid.voidedPaymentRecords.single.id, voided);
      expect(repoPaid.paymentRecords.singleWhere((p) => p.id == active).allocatedCents, 1000);
      await expectLater(paginatedRepo.listPassages(_otherEvent), throwsStateError);
      final absentScope = SupabasePassagesRepository(client);
      await expectLater(absentScope.listPassages(event), throwsStateError);
      stdout.writeln('PASS: R4.2B scoped repository list 1205 passages, exact history and denied foreign and missing scopes');

      final detail = (await paginatedRepo.getPassage(passage))!;
      expect(detail.passengerIds.toSet(), List.generate(1206, (i) => passengerId(i + 1)).toSet());
      expect(detail.paymentRecords.length, 1203);
      expect(detail.voidedPaymentRecords.length, 2);
      expect(detail.paidCents, 1203);
      final historical = detail.voidedPaymentRecords.singleWhere(
          (p) => p.id == firstVolumePayment);
      expect(historical.allocations!.length, 1205);
      expect(historical.allocatedCents, 1205);
      expect(historical.allocations!.map((a) => a.passengerId).toSet(),
          List.generate(1205, (i) => passengerId(i + 1)).toSet());
      expect(historical.allocations!.every((a) => a.dayId == day && a.amountCents == 1), isTrue);
      final lastDetail = (await paginatedRepo.getPassage(lastPassage))!;
      expect(lastDetail.paidCents, 7000);
      expect(lastDetail.voidedPaymentRecords.single.id, voided);
      expect(lastDetail.paymentRecords.singleWhere((p) => p.id == active).allocatedCents, 1000);
      stdout.writeln('PASS: R4.2B targeted repository detail 1206 links, 1205 payments and historical allocations preserved');

      // Preserve the cancelled-root getter contract and voided history.
      const cancelledId = 'e44f0000-0000-4000-8000-000000000001';
      const cancelledPayment = 'e44f0000-0000-4000-8000-000000000002';
      await _sql("""
        BEGIN;
        INSERT INTO public.passages(id,event_id,buyer_person_id,buyer_name_snapshot,created_by,registration_date)
        VALUES ('$cancelledId','$financialEvent','e4420000-0000-4000-8000-000000000001',
          'R42B cancelled synthetic buyer','$user','2026-12-04');
        INSERT INTO public.payments(id,passage_id,amount_cents,payment_method,
          registered_by,payment_date,allocations_known)
        VALUES ('$cancelledPayment','$cancelledId',1,'PIX','$user','2026-12-04',false);
        COMMIT;
      """);
      final cancellationReversal = await writer.rpc('void_payment', params: {
        'p_payment_id': cancelledPayment, 'p_reason': 'R42B cancelled synthetic history',
      });
      expect(cancellationReversal is Map && cancellationReversal['success'] == true, isTrue);
      await _sql("UPDATE public.passages SET status='CANCELLED' WHERE id='$cancelledId'");
      final cancelled = (await paginatedRepo.getPassage(cancelledId))!;
      expect(cancelled.paidCents, 0);
      expect(cancelled.voidedPaymentRecords.single.id, cancelledPayment);
      expect(cancelled.voidedPaymentRecords.single.amountCents, 1);
      expect(cancelled.registrationDate, CivilDate.parse('2026-12-04'));
      final stillActive = await paginatedRepo.listPassages(financialEvent);
      expect(stillActive.length, 1205);
      expect(stillActive.any((g) => g.id == cancelledId), isFalse);
      expect(await paginatedRepo.getPassage('e44f0000-0000-4000-8000-000000000099'), isNull);
      await expectLater(absentScope.getPassage(passage), throwsStateError);

      await _sql("INSERT INTO public.congregation_members(congregation_id,user_id,role,status) "
          "VALUES ('$_otherCongregation','$user','ADMIN','ACTIVE') "
          "ON CONFLICT (congregation_id,user_id) DO NOTHING");
      final otherScope = OperationalReadScope(client: client,
          environmentId: _otherCongregation, userId: user, stamp: stamp,
          generation: 3, owner: Object(), isCurrent: () =>
              SupabaseRealtimeHub.sessionStamp(client.auth.currentSession) == stamp);
      final otherRepo = SupabasePassagesRepository(client, readScope: () => otherScope);
      expect(await client.from('passages').select('id').eq('id', passage).maybeSingle(), isNotNull);
      expect(await otherRepo.getPassage(passage), isNull);
      try {
        await _sql("UPDATE public.congregation_members SET role='MEMBER' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'");
        expect(await paginatedRepo.getPassage(passage), isNull);
        expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession), stamp);
      } finally {
        await _sql("UPDATE public.congregation_members SET role='ADMIN' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'");
      }
      stdout.writeln('PASS: R4.2B targeted cancelled history, missing scope, foreign selected environment and revoked role');

      // After the replay has already read all payment pages, reverse a
      // payment before the final authoritative summary. No CDC is needed.
      final latePage = supabasePassageGraphPage(financialScope, financialEvent,
          passageId: lastPassage);
      var summaryReads = 0;
      var lateReversal = false;
      await expectLater(readVerifiedPassageGraph(
        eventId: financialEvent, passageId: lastPassage,
        checkScope: financialScope.check,
        validateAuthority: () => financialScope.requireFinance(financialEvent),
        readPage: (part, parents, cursor, limit) async {
          final rows = await latePage(part, parents, cursor, limit);
          if (!lateReversal && summaryReads == 1 &&
              part == PassageGraphPart.allocations && rows.isEmpty) {
            final response = await writer.rpc('void_payment', params: {
              'p_payment_id': active, 'p_reason': 'R42 late synthetic reversal',
            });
            expect(response is Map && response['success'] == true, isTrue);
            lateReversal = true;
          }
          return rows;
        },
        loadTotals: () async {
          summaryReads++;
          final totals = await loadSupabaseFinancialTotals(financialScope, financialEvent);
          final total = totals.singleWhere((r) => r.passageId == lastPassage);
          expect(total.paidCents, summaryReads == 1 ? 7000 : 6000);
          return [total];
        },
      ), throwsFormatException);
      expect(lateReversal, isTrue);
      expect(summaryReads, 2);
      final lateRecovered = (await paginatedRepo.getPassage(lastPassage))!;
      expect(lateRecovered.paidCents, 6000);
      expect(lateRecovered.voidedPaymentRecords.map((r) => r.id).toSet(),
          {active, voided});
      expect(lateRecovered.voidedPaymentRecords.singleWhere(
          (r) => r.id == active).allocatedCents, 1000);
      stdout.writeln('PASS: R4.2 final summary rejects late reversal 7000 to 6000 without CDC and preserves destinations');

      // C2-A: disposable server snapshot candidate, not selected by the app.
      Future<Map<String, dynamic>?> snapshot(String eventId, {String? root,
          String environment = _congregation, int limit = 5000}) async {
        final raw = await client.rpc('r42c2_ci_financial_snapshot', params: {
          'p_environment_id': environment, 'p_event_id': eventId,
          'p_passage_id': root, 'p_row_limit': limit,
        }).timeout(const Duration(seconds: 10));
        return raw == null ? null : Map<String, dynamic>.from(raw as Map);
      }
      List<Map<String, dynamic>> relation(Map<String, dynamic> data, String key) =>
          (data[key] as List).map((r) => Map<String, dynamic>.from(r as Map)).toList();
      Future<List<PassageGroup>> decode(Map<String, dynamic> data,
          String eventId, {String? root}) async =>
          (await decodeTransactionalFinancialSnapshot(data,
              environmentId: financialScope.environmentId, eventId: eventId,
              passageId: root, checkScope: financialScope.check)).groups;
      final bigSnapshot = (await snapshot(event, root: passage))!;
      final atomicDetail = (await decode(bigSnapshot, event, root: passage)).single;
      expect(atomicDetail.passengerIds.toSet(), detail.passengerIds.toSet());
      expect(atomicDetail.paymentRecords.map((p) => p.id).toSet(),
          detail.paymentRecords.map((p) => p.id).toSet());
      expect(atomicDetail.voidedPaymentRecords.map((p) => p.id).toSet(),
          {firstVolumePayment, lastVolumePayment});
      expect(atomicDetail.paidCents, 1203);
      final atomicHistory = atomicDetail.voidedPaymentRecords.singleWhere(
          (p) => p.id == firstVolumePayment);
      expect(atomicHistory.allocations!.length, 1205);
      expect(atomicHistory.allocations!.map((a) => a.passengerId).toSet(),
          historical.allocations!.map((a) => a.passengerId).toSet());
      expect(atomicHistory.allocations!.every((a) => a.dayId == day && a.amountCents == 1), isTrue);
      expect(relation(bigSnapshot, 'links').length, 1206);
      expect(relation(bigSnapshot, 'payments').length, 1205);
      expect(relation(bigSnapshot, 'passengers').length, 1206);
      final actualDays = int.parse(await _sql("SELECT count(*) FROM public.passenger_days pd "
          "JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id "
          "WHERE ep.event_id='$event'"));
      expect(actualDays, greaterThan(1000));
      expect(relation(bigSnapshot, 'passenger_days').length, actualDays);
      final listSnapshot = (await snapshot(financialEvent))!;
      final atomicList = await decode(listSnapshot, financialEvent);
      expect(atomicList.map((g) => g.id), repoList.map((g) => g.id));
      expect(atomicList.singleWhere((g) => g.id == lastPassage).paidCents, 6000);
      expect(relation(listSnapshot, 'totals').length, 1205);
      final cancelSnapshot = (await snapshot(financialEvent, root: cancelledId))!;
      expect((await decode(cancelSnapshot, financialEvent, root: cancelledId))
          .single.voidedPaymentRecords.single.id, cancelledPayment);
      for (final request in [(event, passage), (financialEvent, null)]) {
        await expectLater(snapshot(request.$1, root: request.$2, limit: 1000),
            throwsA(isA<PostgrestException>().having((e) => e.code, 'code', '54000')));
      }
      expect(await snapshot(event, root: passage, environment: _otherCongregation), isNull);
      expect(await snapshot(financialEvent, root: 'e44f0000-0000-4000-8000-000000000099'), isNull);
      try {
        await _sql("UPDATE public.congregation_members SET role='MEMBER' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'");
        expect(await snapshot(event, root: passage), isNull);
        expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession), stamp);
      } finally {
        await _sql("UPDATE public.congregation_members SET role='ADMIN' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'");
      }
      final anonClient = SupabaseClient(_url, key, authOptions: AuthClientOptions(
          authFlowType: AuthFlowType.pkce, pkceAsyncStorage: _MemoryPkceStorage()));
      try {
        await expectLater(anonClient.rpc('r42c2_ci_financial_snapshot', params: {
          'p_environment_id': _congregation, 'p_event_id': event,
          'p_passage_id': passage,
        }), throwsA(isA<PostgrestException>()));
      } finally {
        await anonClient.dispose();
      }
      stdout.writeln('PASS: R4.2-C2A atomic candidate volume, cancelled history, overflow and authorization');

      // Real concurrency with a deterministic advisory-lock barrier.
      // Only the diagnostic wrapper holds a lock; the candidate is read-only.
      final legacyId = receipt['payment_id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(legacyId), isTrue);
      await _sql("UPDATE public.payments SET notes='R42C2 baseline' WHERE id='$legacyId'");
      final baseline = (await snapshot(financialEvent, root: lastPassage))!;
      final holder = await Process.start('psql', [
        '-XAtq', '-w', '-h', '127.0.0.1', '-p', '54322', '-U', 'postgres',
        '-d', 'postgres', '-v', 'ON_ERROR_STOP=1',
      ], environment: {'PGPASSWORD': 'postgres'});
      final output = StreamIterator(holder.stdout.transform(utf8.decoder)
          .transform(const LineSplitter()));
      final stderrDone = holder.stderr.drain<void>();
      late final Future<Object?> pending;
      try {
        holder.stdin.writeln("SELECT pg_advisory_lock(4242, 20261209); SELECT 'R42C2_LOCK_HELD';");
        await holder.stdin.flush();
        var held = false;
        for (var i = 0; i < 3; i++) {
          if (!await output.moveNext().timeout(const Duration(seconds: 3))) break;
          if (output.current == 'R42C2_LOCK_HELD') { held = true; break; }
        }
        expect(held, isTrue);
        pending = client.rpc('r42c2_ci_snapshot_barrier', params: {
          'p_environment_id': _congregation, 'p_event_id': financialEvent,
          'p_passage_id': lastPassage,
        }).timeout(const Duration(seconds: 12)).then<Object?>(
            (value) => value, onError: (Object error, StackTrace _) => error);
        final deadline = Stopwatch()..start();
        var blocked = false;
        while (deadline.elapsed < const Duration(seconds: 4)) {
          if (await _sql("SELECT count(*) FROM pg_catalog.pg_locks "
              "WHERE locktype='advisory' AND classid=4242 AND objid=20261209 "
              "AND objsubid=2 AND NOT granted") == '1') {
            blocked = true; break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 40));
        }
        expect(blocked, isTrue);
        // Two separate commits A->B->A, while the original snapshot is held.
        await _sql("UPDATE public.payments SET notes='R42C2 transient' WHERE id='$legacyId'");
        final mid = (await snapshot(financialEvent, root: lastPassage))!;
        expect(relation(mid, 'payments').singleWhere((p) => p['id'] == legacyId)['notes'],
            'R42C2 transient');
        await _sql("UPDATE public.payments SET notes='R42C2 baseline' WHERE id='$legacyId'");
        final added = await writer.rpc('record_payment', params: {
          'p_passage_id': lastPassage, 'p_amount_cents': 1,
          'p_payment_method': 'PIX', 'p_payment_date': '2026-12-04',
          'p_allocations_known': false, 'p_payer_name_snapshot': 'R42C2 synthetic payer',
        });
        expect(added is Map && added['success'] == true, isTrue);
      } finally {
        // Releasing the session lock does not change any financial row.
        try {
          await holder.stdin.close();
          await holder.exitCode.timeout(const Duration(seconds: 5));
        } finally {
          holder.kill();
          await output.cancel();
          await stderrDone;
        }
      }
      final observed = await pending;
      expect(observed is Map, isTrue);
      final barrier = observed as Map;
      expect(barrier['before'], baseline);
      expect(barrier['after'], baseline);
      final fresh = (await snapshot(financialEvent, root: lastPassage))!;
      expect((await decode(fresh, financialEvent, root: lastPassage)).single.paidCents, 6001);
      expect(relation(fresh, 'payments').singleWhere((p) => p['id'] == legacyId)['notes'],
          'R42C2 baseline');
      expect(relation(fresh, 'payments').length, relation(baseline, 'payments').length + 1);
      stdout.writeln('PASS: R4.2-C2A fixed snapshot across committed ABA and new payment, fresh snapshot exact');

      // C2B.1: the STABLE RPC can finish with its original authority
      // snapshot even after revocation commits. The existing operational
      // lease must validate in a new request before publishing decoded data.
      final guardedLease = OperationalReadLease(financialScope,
          eventId: financialEvent, financial: true);
      var decodedBeforeValidation = false;
      Future<List<PassageGroup>> guardedRead(
          Future<Map<String, dynamic>?> Function() load) =>
          guardedLease.read(() async {
            final data = await load();
            if (data == null) throw StateError('Snapshot indisponivel.');
            final groups = await decode(data, financialEvent, root: lastPassage);
            decodedBeforeValidation = true;
            return groups;
          }).timeout(const Duration(seconds: 20));

      var stalePayloadReceived = false;
      var published = false;
      Future<Object?>? guardedPending;
      final revocationHolder = await Process.start('psql', [
        '-XAtq', '-w', '-h', '127.0.0.1', '-p', '54322', '-U', 'postgres',
        '-d', 'postgres', '-v', 'ON_ERROR_STOP=1',
      ], environment: {'PGPASSWORD': 'postgres'});
      final revocationOutput = StreamIterator(revocationHolder.stdout
          .transform(utf8.decoder).transform(const LineSplitter()));
      final revocationStderr = revocationHolder.stderr.drain<void>();
      try {
        try {
          revocationHolder.stdin.writeln(
              "SELECT pg_advisory_lock(4242, 20261209); SELECT 'R42C2B_LOCK_HELD';");
          await revocationHolder.stdin.flush();
          var held = false;
          for (var i = 0; i < 3; i++) {
            if (!await revocationOutput.moveNext()
                .timeout(const Duration(seconds: 3))) break;
            if (revocationOutput.current == 'R42C2B_LOCK_HELD') {
              held = true;
              break;
            }
          }
          expect(held, isTrue);
          guardedPending = guardedRead(() async {
            final raw = await client.rpc('r42c2_ci_snapshot_barrier', params: {
              'p_environment_id': _congregation, 'p_event_id': financialEvent,
              'p_passage_id': lastPassage,
            }).timeout(const Duration(seconds: 12));
            expect(raw is Map, isTrue);
            final stale = raw as Map;
            expect(stale['before'], fresh);
            expect(stale['after'], fresh);
            stalePayloadReceived = true;
            return Map<String, dynamic>.from(stale['after'] as Map);
          }).then<Object?>((value) {
            published = true;
            return value;
          }, onError: (Object error, StackTrace _) => error);

          final deadline = Stopwatch()..start();
          var blocked = false;
          while (deadline.elapsed < const Duration(seconds: 4)) {
            if (await _sql("SELECT count(*) FROM pg_catalog.pg_locks "
                "WHERE locktype='advisory' AND classid=4242 AND objid=20261209 "
                "AND objsubid=2 AND NOT granted") == '1') {
              blocked = true;
              break;
            }
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
          expect(blocked, isTrue);
          await _sql("UPDATE public.congregation_members SET role='MEMBER' "
              "WHERE congregation_id='$_congregation' AND user_id='$user'");
          expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession), stamp);
          await expectLater(financialScope.requireFinance(financialEvent),
              throwsStateError);
          expect(await snapshot(financialEvent, root: lastPassage), isNull);
        } finally {
          try {
            await revocationHolder.stdin.close();
            await revocationHolder.exitCode.timeout(const Duration(seconds: 5));
          } finally {
            revocationHolder.kill();
            await revocationOutput.cancel();
            await revocationStderr;
          }
        }
        expect(guardedPending, isNotNull);
        expect(await guardedPending, isA<StateError>());
        expect(stalePayloadReceived, isTrue);
        expect(decodedBeforeValidation, isTrue);
        expect(published, isFalse);
        expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession), stamp);
      } finally {
        guardedLease.dispose();
        // Dispose before restoring authority, even on assertion failure or
        // timeout. A late underlying request cannot pass the disposed lease.
        if (guardedPending != null) await guardedPending;
        await _sql("UPDATE public.congregation_members SET role='ADMIN' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'");
      }
      final sharedRecovered = await readAuthorizedFinancialSnapshot(
          financialScope, financialEvent, passageId: lastPassage,
          load: () => snapshot(financialEvent, root: lastPassage));
      expect(sharedRecovered.groups.single.paidCents, 6001);
      expect(sharedRecovered.totals.single.paidCents, 6001);
      expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession), stamp);
      stdout.writeln('PASS: R4.2-C2B shared reader recovered graph and totals from one authorized snapshot');
      stdout.writeln('PASS: R4.2-C2B revoked during snapshot, stale payload denied by lease, fresh authorized read recovered');

      // C2B.3: independent disposable paged transport, not app routing.
      Future<dynamic> openPaged(String eventId, {String? root,
          String environment = _congregation}) async {
        final timer = Stopwatch()..start();
        final mode = root == null ? 'event' : 'targeted';
        try {
          final result = await client.rpc('sct_financial_snapshot_open', params: {
            'p_environment_id': environment, 'p_event_id': eventId, 'p_passage_id': root,
          }).timeout(const Duration(seconds: 20));
          stdout.writeln('R42C2B_OPEN mode=$mode outcome=${result == null ? 'denied' : 'response'} elapsed_ms=${timer.elapsedMilliseconds}');
          return result;
        } catch (error) {
          stdout.writeln('R42C2B_OPEN mode=$mode outcome=error ${_safeError(error)} elapsed_ms=${timer.elapsedMilliseconds}');
          rethrow;
        } finally {
          timer.stop();
        }
      }
      Future<dynamic> readPaged(SupabaseClient source, String sid, int after,
          {String environment = _congregation, String eventId = financialEvent}) =>
          source.rpc('sct_financial_snapshot_read', params: {
            'p_snapshot_id': sid, 'p_environment_id': environment,
            'p_event_id': eventId, 'p_after': after,
          }).timeout(const Duration(seconds: 10));
      Future<dynamic> closePaged(String sid, {String eventId = financialEvent}) =>
          client.rpc('sct_financial_snapshot_close', params: {
        'p_snapshot_id': sid, 'p_environment_id': _congregation, 'p_event_id': eventId,
      }).timeout(const Duration(seconds: 10));
      Future<void> awaitPurged(String id) async {
        expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(id), isTrue);
        final deadline = DateTime.now().add(const Duration(seconds: 15));
        do {
          final remaining = await _sql("SELECT count(*) FROM sct_financial_snapshot_private.snapshots WHERE id='$id'");
          if (remaining == '0') {
            expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.rows WHERE snapshot_id='$id'"), '0');
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 250));
        } while (DateTime.now().isBefore(deadline));
        fail('Disposable automatic snapshot purge did not complete');
      }
      // Direct SQL cannot bypass the fixed RPCs even in the private schema.
      for (final relationName in ['snapshots', 'rows', 'authority_generation', 'environment_generation']) {
        await expectLater(_sql("BEGIN; SET LOCAL ROLE authenticated; "
            "SELECT count(*) FROM sct_financial_snapshot_private.$relationName; ROLLBACK;"),
            throwsA(isA<_FixtureSqlFailure>().having((e) => e.state, 'state', '42501')));
      }
      await expectLater(_sql("BEGIN; SET LOCAL ROLE authenticated; "
          "DELETE FROM sct_financial_snapshot_private.rows; ROLLBACK;"),
          throwsA(isA<_FixtureSqlFailure>().having((e) => e.state, 'state', '42501')));
      await expectLater(_sql("BEGIN; SET LOCAL ROLE authenticated; "
          "SELECT sct_financial_snapshot_private.purge_stale(); ROLLBACK;"),
          throwsA(isA<_FixtureSqlFailure>().having((e) => e.state, 'state', '42501')));
      stdout.writeln('PASS: R4.2-C2B private staging direct authenticated SQL denied and fixed RPC ACLs installed');
      expect(await openPaged(financialEvent, environment: _otherCongregation), isNull);
      final manifest = Map<String, dynamic>.from(await openPaged(financialEvent) as Map);
      final sid = manifest['id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(sid), isTrue);
      expect(manifest['environment_id'], _congregation);
      expect(manifest['event_id'], financialEvent);
      expect(manifest['passage_id'], isNull);
      // Use the actual signed session identity only in a disposable SQL
      // fixture. Repeatable read must not defeat fresh authority checks.
      final releaseClaims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(
          client.auth.currentSession!.accessToken.split('.')[1])))) as Map;
      final releaseSession = releaseClaims['session_id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(releaseSession),isTrue);
      for (final isolation in ['REPEATABLE READ','SERIALIZABLE']) {
        final denied = await _sql("BEGIN ISOLATION LEVEL $isolation; SET LOCAL ROLE authenticated; "
          "SET LOCAL request.jwt.claim.sub='$user'; "
          "SET LOCAL request.jwt.claims='{\"sub\":\"$user\",\"role\":\"authenticated\",\"session_id\":\"$releaseSession\"}'; "
          "SELECT (public.sct_financial_snapshot_open('$_congregation','$financialEvent','$lastPassage') IS NULL)::int "
          "|| ':' || (public.sct_financial_snapshot_read('$sid','$_congregation','$financialEvent',0) IS NULL)::int "
          "|| ':' || (NOT public.sct_financial_snapshot_close('$sid','$_congregation','$financialEvent'))::int; ROLLBACK;");
        expect(denied,'1:1:1');
      }
      expect(await readPaged(client,sid,0),isNotNull);
      stdout.writeln('PASS: R4.2 release stable RPC contract denies non-read-committed sessions and preserves valid snapshot');
      final counts = Map<String, dynamic>.from(manifest['counts'] as Map);
      final rowCount = manifest['count'] as int;
      final verifier = FinancialSnapshotPageVerifier(manifest,
          environmentId: _congregation, eventId: financialEvent);
      expect(rowCount, greaterThan(5000));
      expect(counts['passages'], 1205);
      expect(counts['totals'], 1205);
      expect(await readPaged(writer, sid, 0), isNull);
      expect(await readPaged(client, sid, 0, environment: _otherCongregation), isNull);
      expect(await readPaged(client, sid, 0, eventId: _otherEvent), isNull);
      var authorityChanged = false;
      try {
        final first = Map<String, dynamic>.from(await readPaged(client, sid, 0) as Map);
        expect(first['count'], 100);
        expect(first['last'], 100);
        expect(await readPaged(client, sid, 0), first);
        final altered = '${first['payload']} ';
        expect(() => verifier.accept({...first, 'payload': altered}), throwsFormatException);
        expect(() => verifier.accept({...first, 'payload': altered,
          'sha256': sha256.convert(utf8.encode(altered)).toString()}), throwsFormatException);
        expect(() => verifier.accept({...first, 'after': 100}), throwsFormatException);
        expect(() => verifier.accept({...first, 'count': 99}), throwsFormatException);
        // Commit a new payment after capture, before the remaining pages.
        final changed = await writer.rpc('record_payment', params: {
          'p_passage_id': lastPassage, 'p_amount_cents': 1,
          'p_payment_method': 'PIX', 'p_payment_date': '2026-12-04',
          'p_allocations_known': false, 'p_payer_name_snapshot': 'R42 paged synthetic',
        });
        expect(changed is Map && changed['success'] == true, isTrue);
        final reconstructed = <String, dynamic>{
          for (final kind in counts.keys) if (kind != 'event') kind: <Map<String, dynamic>>[],
        };
        final observed = <String, int>{for (final kind in counts.keys) kind: 0};
        final identities = <String>{};
        var cursor = 0;
        while (cursor < rowCount) {
          final page = Map<String, dynamic>.from(await readPaged(client, sid, cursor) as Map);
          expect(page['id'], sid);
          expect(page['after'], cursor);
          final entries = verifier.accept(page);
          expect(entries, isNotEmpty);
          expect(entries.length, lessThanOrEqualTo(100));
          expect(page['count'], entries.length);
          for (final raw in entries) {
            final entry = Map<String, dynamic>.from(raw as Map);
            expect(entry['ordinal'], ++cursor);
            final kind = entry['kind'] as String;
            expect(observed.containsKey(kind), isTrue);
            expect(identities.add('$kind:${entry['row_id']}'), isTrue);
            observed[kind] = observed[kind]! + 1;
            final body = Map<String, dynamic>.from(entry['body'] as Map);
            expect(body[kind == 'totals' ? 'passage_id' : 'id'], entry['row_id']);
            if (kind == 'event') {
              reconstructed[kind] = body;
            } else {
              (reconstructed[kind] as List<Map<String, dynamic>>).add(body);
            }
          }
          expect(page['last'], cursor);
        }
        expect(cursor, rowCount);
        expect(observed, counts);
        final end = Map<String, dynamic>.from(await readPaged(client, sid, cursor) as Map);
        expect(end['count'], 0);
        expect(end['last'], cursor);
        expect(verifier.finished, isFalse);
        expect(verifier.accept(end), isEmpty);
        expect(verifier.finished, isTrue);
        expect(() => verifier.accept(end), throwsFormatException);
        stdout.writeln('PASS: R4.2-C2B consumer SHA256 manifest commitments, tampering and terminal page verified');
        final consistent = await decodeTransactionalFinancialSnapshot(reconstructed,
            environmentId: _congregation, eventId: financialEvent, checkScope: financialScope.check);
        expect(consistent.groups.singleWhere((g) => g.id == lastPassage).paidCents, 6001);
        expect(consistent.totals.singleWhere((t) => t.passageId == lastPassage).paidCents, 6001);
        expect((await snapshot(financialEvent, root: lastPassage))!['totals'].single['total_paid_cents'], 6002);
        await _sql("UPDATE public.congregation_members SET role='MEMBER' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'");
        authorityChanged = true;
        try {
          expect(await readPaged(client, sid, 0), isNull);
          expect(await openPaged(financialEvent), isNull);
          expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession), stamp);
        } finally {
          await _sql("UPDATE public.congregation_members SET role='ADMIN' "
              "WHERE congregation_id='$_congregation' AND user_id='$user'");
        }
      } finally {
        expect(await closePaged(sid), !authorityChanged);
      }
      expect(await readPaged(client, sid, 0), isNull);
      await awaitPurged(sid);
      // No reader sees the intermediate denied authority. Rollback must
      // preserve the lease; committed revoke/regrant must not revive it.
      final aba = Map<String, dynamic>.from(await openPaged(financialEvent, root: lastPassage) as Map);
      final abaSid = aba['id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(abaSid), isTrue);
      final beforeGeneration = int.parse(await _sql("SELECT generation FROM sct_financial_snapshot_private.environment_generation WHERE environment_id='$_congregation'"));
      await _sql("BEGIN; UPDATE public.congregation_members SET role='MEMBER' "
          "WHERE congregation_id='$_congregation' AND user_id='$user'; ROLLBACK;");
      expect(await _sql("SELECT generation FROM sct_financial_snapshot_private.environment_generation WHERE environment_id='$_congregation'"), '$beforeGeneration');
      expect(await readPaged(client, abaSid, 0), isNotNull);
      await _sql("UPDATE public.congregation_members SET role='MEMBER' "
          "WHERE congregation_id='$_congregation' AND user_id='$user'");
      await _sql("UPDATE public.congregation_members SET role='ADMIN' "
          "WHERE congregation_id='$_congregation' AND user_id='$user'");
      expect(int.parse(await _sql("SELECT generation FROM sct_financial_snapshot_private.environment_generation WHERE environment_id='$_congregation'")),
          greaterThanOrEqualTo(beforeGeneration + 2));
      await financialScope.requireFinance(financialEvent);
      expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession), stamp);
      expect(await readPaged(client, abaSid, 0), isNull);
      expect(await closePaged(abaSid), isFalse);
      await awaitPurged(abaSid);
      stdout.writeln('PASS: R4.2-C2B durable committed revoke regrant denies stale snapshot while rolled-back authority preserves it');
      final expiring = Map<String, dynamic>.from(await openPaged(financialEvent, root: lastPassage) as Map);
      final expiryId = expiring['id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(expiryId), isTrue);
      // Fixture-only expiry. Native pg_cron, not the test or an authenticated
      // request, must purge the rows and free the capacity slot.
      final expiredSlot = int.parse(await _sql("SELECT capacity_slot FROM sct_financial_snapshot_private.snapshots WHERE id='$expiryId'"));
      expect(expiredSlot,inInclusiveRange(1,8));
      await _sql("UPDATE sct_financial_snapshot_private.snapshots SET expires_at=clock_timestamp()-interval '1 second' WHERE id='$expiryId'");
      expect(await readPaged(client, expiryId, 0), isNull);
      await awaitPurged(expiryId);
      expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.snapshots WHERE capacity_slot=$expiredSlot"),'0');
      final freshAfterExpiry = Map<String,dynamic>.from(await openPaged(financialEvent,root:lastPassage) as Map);
      final freshAfterExpiryId = freshAfterExpiry['id'] as String;
      expect(freshAfterExpiryId,isNot(expiryId));
      expect(await readPaged(client,freshAfterExpiryId,0),isNotNull);
      expect(await closePaged(freshAfterExpiryId),isTrue);
      stdout.writeln('PASS: R4.2-C2I expired snapshot releases slot through independent maintenance and fresh read succeeds');
      stdout.writeln('PASS: R4.2-C2B automatic disposable cleanup cascades expired and authority-invalidated snapshots');
      stdout.writeln('PASS: R4.2-C2B paged snapshot manifest, committed change, isolation, expiry and cleanup verified');

      // C2B.3 volume: extend the earlier disposable R41 event only after
      // its existing assertions passed. Keep every financial trigger active.
      // 4000 new payments, four with 1205 destinations each, and the two
      // historical voided receipts remain intact.
      String extraPaymentId(int n) =>
          'e4500000-0000-4000-8000-${n.toString().padLeft(12, '0')}';
      await _sql("""
        BEGIN;
        INSERT INTO public.payments(id,passage_id,amount_cents,payment_method,
          registered_by,payment_date,allocations_known,payer_name_snapshot)
        SELECT ('e4500000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
          '$passage',CASE WHEN n<=4 THEN 1205 ELSE 1 END,'PIX',
          '$user','2026-12-04',n<=4,'R42C2B volume synthetic payer'
        FROM generate_series(1,4000) AS n;
        INSERT INTO public.payment_allocations(payment_id,passenger_day_id,
          amount_cents,passenger_name_snapshot,event_date_snapshot,created_by)
        SELECT ('e4500000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
          pd.id,1,ep.full_name_snapshot,ed.event_date,'$user'
        FROM generate_series(1,4) AS n
        CROSS JOIN public.event_passengers ep
        JOIN public.passenger_days pd ON pd.event_passenger_id=ep.id
        JOIN public.event_days ed ON ed.id=pd.event_day_id
        WHERE ep.event_id='$event' AND ep.status='ACTIVE' AND ed.id='$day';
        COMMIT;
      """);
      // Independent owner-side oracle over real source rows, not the staging
      // tables or manifest. Only synthetic fixture IDs enter this comparison.
      final paymentIds = (jsonDecode(await _sql("SELECT jsonb_agg(id ORDER BY id) "
          "FROM public.payments WHERE passage_id='$passage'")) as List).cast<String>();
      final allocationIds = (jsonDecode(await _sql("SELECT jsonb_agg(a.id ORDER BY a.id) "
          "FROM public.payment_allocations a JOIN public.payments p ON p.id=a.payment_id "
          "WHERE p.passage_id='$passage'")) as List).cast<String>();
      expect(paymentIds.length, 5205);
      expect(allocationIds.length, 6026);
      expect(await _sql("SELECT sum(amount_cents) FROM public.payments "
          "WHERE passage_id='$passage' AND status='ACTIVE'"), '10019');
      await expectLater(snapshot(event, root: passage),
          throwsA(isA<PostgrestException>().having((e) => e.code, 'code', '54000')));
      // The existing independent security-invoker summary remains the
      // reference for the new set-based snapshot totals. Owner fixture is
      // quiescent during comparison; never derive this oracle from staging.
      Future<List<dynamic>> summaryOracle(String eid, {String? root}) async {
        final filter = root == null ? "passage_status<>'CANCELLED'" : "passage_id='$root'";
        return jsonDecode(await _sql("SELECT COALESCE(jsonb_agg(jsonb_build_array("
            "passage_id,total_expected_cents,total_paid_cents) ORDER BY passage_id),'[]'::jsonb) "
            "FROM public.passage_financial_summary WHERE event_id='$eid' AND $filter")) as List;
      }
      List<List<dynamic>> snapshotTotalsOracle(TransactionalFinancialRead value) =>
          value.totals.map((t) => <dynamic>[t.passageId,t.expectedCents,t.paidCents]).toList();
      // Owner-only aggregate measurement; never emit payload or IDs.
      Future<void> measureStaging(String id, String scenario, int expectedRows) async {
        expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(id),isTrue);
        final raw = await _sql("SELECT count(*)||':'||COALESCE(sum(octet_length(body::text)),0)||':'||"
            "COALESCE(max(octet_length(body::text)),0)||':'||"
            "(pg_total_relation_size('sct_financial_snapshot_private.rows')+"
            "pg_total_relation_size('sct_financial_snapshot_private.snapshots')+"
            "pg_total_relation_size('sct_financial_snapshot_private.capacity_slots')) "
            "FROM sct_financial_snapshot_private.rows WHERE snapshot_id='$id'");
        final counts = raw.split(':').map(int.parse).toList();
        expect(counts,hasLength(4));
        expect(counts[0],expectedRows);
        expect(counts[1],inInclusiveRange(1,33554432));
        expect(counts[2],inInclusiveRange(1,65536));
        expect(counts[3],greaterThan(0));
        stdout.writeln('R42C2M_STORAGE scenario=$scenario rows=${counts[0]} '
            'body_bytes=${counts[1]} max_row_bytes=${counts[2]} relation_bytes=${counts[3]}');
      }
      final expectedVolumeTotals = await summaryOracle(event, root: passage);
      final volumeManifest = Map<String, dynamic>.from(
          await openPaged(event, root: passage) as Map);
      final volumeSid = volumeManifest['id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(volumeSid), isTrue);
      try {
        final volumeVerifier = FinancialSnapshotPageVerifier(volumeManifest,
            environmentId: _congregation, eventId: event, passageId: passage);
        final volumeCounts = Map<String, dynamic>.from(volumeManifest['counts'] as Map);
        expect(volumeCounts['payments'], paymentIds.length);
        expect(volumeCounts['allocations'], allocationIds.length);
        expect(volumeCounts['passages'], 1);
        expect(volumeCounts['links'], 1206);
        expect(volumeCounts['passengers'], 1206);
        expect(volumeCounts['passenger_days'], actualDays);
        expect(volumeCounts['totals'], 1);
        final volumeData = <String, dynamic>{
          for (final kind in volumeCounts.keys)
            if (kind != 'event') kind: <Map<String, dynamic>>[],
        };
        final volumeObserved = <String, int>{for (final kind in volumeCounts.keys) kind: 0};
        final seen = <String>{};
        var volumeCursor = 0;
        final timer = Stopwatch()..start();
        while (volumeCursor < volumeVerifier.rowCount) {
          final response = Map<String, dynamic>.from(
              await readPaged(client, volumeSid, volumeCursor, eventId: event) as Map);
          final entries = volumeVerifier.accept(response);
          expect(entries, isNotEmpty);
          for (final raw in entries) {
            final entry = Map<String, dynamic>.from(raw as Map);
            expect(entry['ordinal'], ++volumeCursor);
            final kind = entry['kind'] as String;
            expect(seen.add('$kind:${entry['row_id']}'), isTrue);
            volumeObserved[kind] = volumeObserved[kind]! + 1;
            final body = Map<String, dynamic>.from(entry['body'] as Map);
            if (kind == 'event') {
              volumeData[kind] = body;
            } else {
              (volumeData[kind] as List<Map<String, dynamic>>).add(body);
            }
          }
          expect(response['last'], volumeCursor);
        }
        final terminal = Map<String, dynamic>.from(
            await readPaged(client, volumeSid, volumeCursor, eventId: event) as Map);
        expect(volumeVerifier.accept(terminal), isEmpty);
        expect(volumeVerifier.finished, isTrue);
        expect(volumeObserved, volumeCounts);
        expect(relation(volumeData, 'payments').map((r) => r['id']).toList(), paymentIds);
        expect(relation(volumeData, 'allocations').map((r) => r['id']).toList(), allocationIds);
        final volumeRead = await decodeTransactionalFinancialSnapshot(volumeData,
            environmentId: _congregation, eventId: event, passageId: passage,
            checkScope: financialScope.check);
        final volumeGroup = volumeRead.groups.single;
        expect(volumeGroup.paidCents, 10019);
        expect(volumeRead.totals.single.paidCents, 10019);
        expect(snapshotTotalsOracle(volumeRead), expectedVolumeTotals);
        expect(volumeGroup.paymentRecords.length, 5203);
        expect(volumeGroup.voidedPaymentRecords.map((p) => p.id).toSet(),
            {firstVolumePayment, lastVolumePayment});
        expect(volumeGroup.voidedPaymentRecords.singleWhere(
            (p) => p.id == firstVolumePayment).allocatedCents, 1205);
        final expectedDestinations = List.generate(1205, (i) => passengerId(i + 1)).toSet();
        for (var n = 1; n <= 4; n++) {
          final p = volumeGroup.paymentRecords.singleWhere((p) => p.id == extraPaymentId(n));
          expect(p.allocatedCents, 1205);
          expect(p.allocations!.length, 1205);
          expect(p.allocations!.map((a) => a.passengerId).toSet(), expectedDestinations);
          expect(p.allocations!.every((a) => a.dayId == day && a.amountCents == 1), isTrue);
        }
        await financialScope.requireFinance(event);
        timer.stop();
        stdout.writeln('R42C2B_VOLUME payments=5205 allocations=6026 '
            'rows=$volumeCursor pages=${(volumeCursor + 99) ~/ 100} '
            'read_decode_ms=${timer.elapsedMilliseconds}');
        await measureStaging(volumeSid,'payment_volume',volumeCursor);
      } finally {
        expect(await closePaged(volumeSid, eventId: event), isTrue);
      }
      expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.rows WHERE snapshot_id='$volumeSid'"), '0');
      expect(await readPaged(client, volumeSid, 0, eventId: event), isNull);
      stdout.writeln('PASS: R4.2-C2B real per-relation volume 5205 payments 6026 allocations exact identities cents history and cleanup');

      // Extend the separate financial event, not the already verified R41
      // passage. All 5001 active roots have exactly one traveler and day.
      await _sql("""
        BEGIN;
        INSERT INTO public.people(id,congregation_id,full_name,normalized_name)
        SELECT ('e4510000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
          '$_congregation','R42C2B root synthetic ' || n,'r42c2b root synthetic ' || n
        FROM generate_series(1206,5001) AS n;
        INSERT INTO public.event_passengers(id,event_id,person_id,full_name_snapshot,category)
        SELECT ('e4470000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
          '$financialEvent',('e4510000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
          'R42C2B root synthetic ' || n,'ADULT'
        FROM generate_series(1206,5001) AS n;
        INSERT INTO public.passages(id,event_id,buyer_person_id,buyer_name_snapshot,created_by)
        SELECT ('e4450000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
          '$financialEvent',('e4510000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
          'R42C2B root synthetic buyer','$user'
        FROM generate_series(1206,5001) AS n;
        INSERT INTO public.passage_passengers(passage_id,event_passenger_id)
        SELECT replace(ep.id::text,'e4470000','e4450000')::uuid,ep.id
        FROM public.event_passengers ep WHERE ep.event_id='$financialEvent'
          AND ep.id >= 'e4470000-0000-4000-8000-000000001206';
        INSERT INTO public.passenger_days(event_passenger_id,event_day_id)
        SELECT ep.id,'$financialDay'
        FROM public.event_passengers ep WHERE ep.event_id='$financialEvent'
          AND ep.id >= 'e4470000-0000-4000-8000-000000001206';
        COMMIT;
      """);
      final rootOracle = <String, List<String>>{};
      final rootQueries = <String, String>{
        'passages': "SELECT p.id FROM public.passages p WHERE p.event_id='$financialEvent' AND p.status<>'CANCELLED'",
        'links': "SELECT l.id FROM public.passage_passengers l JOIN public.passages p ON p.id=l.passage_id WHERE p.event_id='$financialEvent' AND p.status<>'CANCELLED'",
        'passengers': "SELECT l.event_passenger_id AS id FROM public.passage_passengers l JOIN public.passages p ON p.id=l.passage_id WHERE p.event_id='$financialEvent' AND p.status<>'CANCELLED'",
        'passenger_days': "SELECT d.id FROM public.passenger_days d JOIN public.passage_passengers l ON l.event_passenger_id=d.event_passenger_id JOIN public.passages p ON p.id=l.passage_id WHERE p.event_id='$financialEvent' AND p.status<>'CANCELLED'",
        'totals': "SELECT passage_id AS id FROM public.passage_financial_summary WHERE event_id='$financialEvent' AND passage_status<>'CANCELLED'",
      };
      for (final entry in rootQueries.entries) {
        final ids = (jsonDecode(await _sql(
            "SELECT jsonb_agg(id ORDER BY id) FROM (${entry.value}) q")) as List).cast<String>();
        expect(ids.length, 5001);
        expect(ids.toSet().length, 5001);
        rootOracle[entry.key] = ids;
      }
      // An over-limit event must be rejected before the expensive C2A
      // projection, not by a statement cancellation. Unauthorized contexts
      // must still return null rather than disclose that the limit is exceeded.
      expect(await snapshot(financialEvent, environment: _otherCongregation), isNull);
      final rootOverflowClock = Stopwatch()..start();
      try {
        await snapshot(financialEvent);
        fail('R42C2A expected root overflow rejection');
      } on PostgrestException catch (error) {
        stdout.writeln('R42C2A_ROOT_OVERFLOW ${_safeError(error)} elapsed_ms=${rootOverflowClock.elapsedMilliseconds}');
        expect(error.code, '54000');
        expect(error.message, 'R42C2_SNAPSHOT_ROW_LIMIT');
        expect(error.details, 'R42C2_ROOT_LIMIT');
      } finally {
        rootOverflowClock.stop();
      }
      stdout.writeln('PASS: R4.2-C2A early root overflow 5001 rejected under original RLS before financial projection');
      await financialScope.requireFinance(financialEvent);
      final expectedRootTotals = await summaryOracle(financialEvent);
      expect(expectedRootTotals.length,5001);
      // Compare both the normal API path (original predicate) and the private
      // executor role (set predicate) to the original independent oracle.
      // Owner-side oracle uses original parent authorization functions with
      // the exact JWT subject, but does not derive expected IDs from staging.
      Future<void> verifySourcePolicyParity(SupabaseClient source, String uid) async {
        expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(uid),isTrue);
        for (final entry in <String,String>{
          'passage_passengers': "SELECT l.id FROM public.passage_passengers l JOIN public.passages p ON p.id=l.passage_id "
              "WHERE p.event_id='$financialEvent' AND (public.is_event_coordinator(p.event_id) "
              "OR public.has_event_permission(p.event_id,'view_financial_data'))",
          'passenger_days': "SELECT d.id FROM public.passenger_days d JOIN public.event_passengers ep ON ep.id=d.event_passenger_id "
              "WHERE ep.event_id='$financialEvent' AND public.is_event_member(ep.event_id)",
        }.entries) {
          final expected = (jsonDecode(await _sql("BEGIN; SET LOCAL request.jwt.claim.sub='$uid'; "
              "SET LOCAL request.jwt.claims='{\"sub\":\"$uid\",\"role\":\"authenticated\"}'; "
              "SELECT COALESCE(jsonb_agg(id ORDER BY id),'[]'::jsonb) FROM (${entry.value}) q; ROLLBACK;")) as List).cast<String>();
          // Check every independently known fixture ID, including forbidden
          // IDs, via real authenticated API requests. Bound the encoded URL
          // as well as the row count: 200 UUIDs can exceed gateway request
          // line limits after escaping. Use the graph reader's 100-ID batch
          // size; no fixture reduction, timeout change or privilege bypass.
          final fixtureIds = rootOracle[entry.key=='passage_passengers'?'links':'passenger_days']!;
          final actual = <String>[];
          final apiClock = Stopwatch()..start();
          const apiBatchSize = 100;
          for (var offset=0; offset<fixtureIds.length; offset+=apiBatchSize) {
            final end = offset+apiBatchSize<fixtureIds.length?offset+apiBatchSize:fixtureIds.length;
            final batch = fixtureIds.sublist(offset,end);
            expect(batch.every((id) => RegExp(r'^[0-9a-f-]{36}$').hasMatch(id)),isTrue);
            // Conservative bound includes encoded quotes and separators and
            // fixed path/query overhead; no raw URL or ID enters the logs.
            final encodedBound = batch.length*45+512;
            expect(encodedBound,lessThan(8192));
            try {
              final rows = await source.from(entry.key).select('id')
                  .inFilter('id',batch).order('id')
                  .timeout(const Duration(seconds: 8));
              expect(rows.length,lessThanOrEqualTo(batch.length));
              final batchSet = batch.toSet();
              expect(rows.every((row) => batchSet.contains(row['id'])),isTrue);
              actual.addAll(rows.map((r)=>r['id'] as String));
            } catch (error) {
              stdout.writeln('R42C2B_POLICY_API_FAILURE relation=${entry.key} offset=$offset batch=${batch.length} encoded_bound=$encodedBound ${_safeError(error)}');
              rethrow;
            }
          }
          actual.sort();
          apiClock.stop();
          final fixtureSet = fixtureIds.toSet();
          final expectedIds = expected.where(fixtureSet.contains).toList();
          expect(actual,expectedIds);
          // Direct role simulation is confined to disposable owner-side CI.
          // Query child IDs directly (no parent JOIN hiding unauthorized rows).
          // The executor is non-login, non-bypass and unreachable from API roles.
          final executorClock = Stopwatch()..start();
          final executorIds = <String>[];
          for (var offset=0; offset<fixtureIds.length; offset+=1000) {
            final end = offset+1000<fixtureIds.length?offset+1000:fixtureIds.length;
            final batch = fixtureIds.sublist(offset,end);
            expect(batch.every((id) => RegExp(r'^[0-9a-f-]{36}$').hasMatch(id)),isTrue);
            final literals = batch.map((id) => "'$id'::uuid").join(',');
            final rows = await _sql("BEGIN; SET LOCAL ROLE sct_financial_snapshot_executor; "
                "SET LOCAL statement_timeout='8s'; SET LOCAL request.jwt.claim.sub='$uid'; "
                "SET LOCAL request.jwt.claims='{\"sub\":\"$uid\",\"role\":\"authenticated\"}'; "
                "SELECT COALESCE(jsonb_agg(id ORDER BY id),'[]'::jsonb) FROM public.${entry.key} "
                "WHERE id = ANY (ARRAY[$literals]); ROLLBACK;");
            executorIds.addAll((jsonDecode(rows) as List).cast<String>());
          }
          executorClock.stop();
          executorIds.sort();
          expect(executorIds,expectedIds);
          stdout.writeln('R42C2B_POLICY relation=${entry.key} rows=${expectedIds.length} '
              'api_ms=${apiClock.elapsedMilliseconds} executor_ms=${executorClock.elapsedMilliseconds}');
        }
      }
      await verifySourcePolicyParity(client,user);
      // The same signed JWT must lose access on real membership revocation.
      await _sql("UPDATE public.congregation_members SET role='MEMBER' "
          "WHERE congregation_id='$_congregation' AND user_id='$user'");
      try {
        await verifySourcePolicyParity(client,user);
      } finally {
        await _sql("UPDATE public.congregation_members SET role='ADMIN' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'");
      }
      await financialScope.requireFinance(financialEvent);
      stdout.writeln('PASS: R4.2-C2B optimized source SELECT exact identity parity original predicates authorized and revoked');
      // Diagnose the real source access paths under the same non-bypass
      // executor role. Only fixed relation labels, timings and plan node
      // counts leave the disposable database; never emit raw EXPLAIN output.
      for (final entry in <String,String>{
        'roots': "SELECT p.id FROM public.passages p WHERE p.event_id='$financialEvent' AND p.status<>'CANCELLED'",
        'links': "SELECT l.id FROM public.passage_passengers l JOIN public.passages p ON p.id=l.passage_id WHERE p.event_id='$financialEvent' AND p.status<>'CANCELLED'",
        'passengers': "SELECT ep.id FROM public.event_passengers ep JOIN public.passage_passengers l ON l.event_passenger_id=ep.id JOIN public.passages p ON p.id=l.passage_id WHERE p.event_id='$financialEvent' AND ep.event_id='$financialEvent' AND p.status<>'CANCELLED'",
        'days': "SELECT d.id FROM public.passenger_days d JOIN public.event_passengers ep ON ep.id=d.event_passenger_id WHERE ep.event_id='$financialEvent'",
      }.entries) {
        final timer = Stopwatch()..start();
        try {
          final raw = await _sql("BEGIN; SET LOCAL ROLE sct_financial_snapshot_executor; "
              "SET LOCAL statement_timeout='8s'; SET LOCAL request.jwt.claim.sub='$user'; "
              "SET LOCAL request.jwt.claims='{\"sub\":\"$user\",\"role\":\"authenticated\"}'; "
              "EXPLAIN (ANALYZE, FORMAT JSON, TIMING OFF) ${entry.value}; ROLLBACK;");
          final result = (jsonDecode(raw) as List).single as Map;
          final jit = result['JIT'] as Map?;
          final jitTiming = jit?['Timing'] as Map?;
          final jitTotal = (jitTiming?['Total'] as num?) ?? 0;
          stdout.writeln('R42C2M_SOURCE_JIT relation=${entry.key} functions=${jit?['Functions'] ?? 0} total_ms=$jitTotal');
          var hashed = 0;
          var nested = 0;
          void inspect(Map node) {
            if ((node['Filter']?.toString() ?? '').contains('hashed SubPlan')) hashed++;
            if (node['Node Type'] == 'Nested Loop') nested++;
            for (final child in (node['Plans'] as List? ?? const [])) {
              inspect(child as Map);
            }
          }
          inspect(result['Plan'] as Map);
          stdout.writeln('R42C2B_SOURCE_PLAN relation=${entry.key} elapsed_ms=${timer.elapsedMilliseconds} execution_ms=${result['Execution Time']} hashed_filters=$hashed nested_loops=$nested');
        } catch (error) {
          // A diagnostic failure must not replace the mandatory full snapshot
          // gate. Keep the safe category and attempt the real capture below.
          final category = error is _FixtureSqlFailure ? error.state : _safeError(error);
          stdout.writeln('R42C2B_SOURCE_PLAN relation=${entry.key} outcome=error category=$category elapsed_ms=${timer.elapsedMilliseconds}');
        } finally {
          timer.stop();
        }
      }
      // Plan-only comparison of the exact versioned INSERT, including source
      // and staging RLS, with the real scope and isolated executor. No raw
      // EXPLAIN, query, IDs or JWT in logs. No execution of the prepared INSERT.
      final releaseSql = File('supabase/migrations/20261209192737_r42_financial_snapshot.sql').readAsStringSync();
      final startCapture = releaseSql.indexOf('  WITH ctx AS MATERIALIZED (');
      final endCapture = releaseSql.indexOf('FROM records ORDER BY k,id LIMIT 100001;', startCapture);
      expect(startCapture,greaterThanOrEqualTo(0));
      expect(endCapture,greaterThan(startCapture));
      final captureSql = releaseSql.substring(startCapture,
          endCapture + 'FROM records ORDER BY k,id LIMIT 100001;'.length)
          .replaceAll(RegExp(r'\bp_environment_id\b'),r'$1')
          .replaceAll(RegExp(r'\bp_event_id\b'),r'$2')
          .replaceAll(RegExp(r'\bp_passage_id\b'),r'$3')
          .replaceAll(RegExp(r'\bv_id\b'),r'$4');
      final jitSettings = await _sql("SELECT pg_catalog.current_setting('jit')||':'||"
          "pg_catalog.pg_jit_available()::text||':'||pg_catalog.current_setting('jit_above_cost')");
      expect(RegExp(r'^(on|off):(true|false):-?[0-9]+([.][0-9]+)?$').hasMatch(jitSettings),isTrue);
      stdout.writeln('R42C2M_JIT_SETTINGS configured:available:threshold=$jitSettings');
      for (final mode in ['force_generic_plan','force_custom_plan']) {
        for (final profile in ['baseline','disabled']) {
        final jitOverride = profile=='disabled' ? "SET LOCAL jit=off; " : '';
        final planJson = await _sql("BEGIN; SET LOCAL ROLE sct_financial_snapshot_executor; "
            "SET LOCAL statement_timeout='8s'; SET LOCAL plan_cache_mode='$mode'; $jitOverride"
            "SET LOCAL request.jwt.claim.sub='$user'; "
            "SET LOCAL request.jwt.claims='{\"sub\":\"$user\",\"role\":\"authenticated\"}'; "
            "PREPARE r42_capture(uuid,uuid,uuid,uuid) AS $captureSql "
            "EXPLAIN (FORMAT JSON) EXECUTE r42_capture('$_congregation','$financialEvent',"
            "NULL,'00000000-0000-4000-8000-000000000001'); ROLLBACK;");
        final planDocument = (jsonDecode(planJson) as List).single as Map;
        final plan = planDocument['Plan'] as Map;
        final jit = planDocument['JIT'] as Map?;
        final jitFunctions = (jit?['Functions'] as num?) ?? 0;
        if (profile=='disabled') expect(jitFunctions,0);
        var nested = 0;
        var hashes = 0;
        var nodes = 0;
        void walk(Map node) {
          nodes++;
          if (node['Node Type']=='Nested Loop') nested++;
          if (node['Node Type']=='Hash Join') hashes++;
          for (final child in (node['Plans'] as List? ?? const [])) {
            walk(child as Map);
          }
        }
        walk(plan);
        expect(nodes,greaterThan(0));
        final cost = plan['Total Cost'] as num;
        stdout.writeln('R42C2M_PLAN mode=$mode profile=$profile nodes=$nodes nested_loops=$nested hash_joins=$hashes cost=$cost jit_functions=$jitFunctions');
        }
      }
      Future<dynamic> openRootWithFailureDiagnostics() async {
        try {
          return await openPaged(financialEvent);
        } on PostgrestException catch (error) {
          if (error.code == '57014') {
            // Diagnose only after the real mandatory RPC has already failed.
            // Run the exact source projection without the staging INSERT, under
            // the same executor/subject and the unchanged 8s statement budget.
            // This is not a retry, fallback, or replacement acceptance gate.
            try {
              const insert = 'INSERT INTO sct_financial_snapshot_private.rows(snapshot_id,ordinal,kind,row_id,body)';
              expect(captureSql.split(insert).length,2);
              final projection = captureSql.replaceFirst(insert,'');
              final raw = await _sql("BEGIN; SET LOCAL ROLE sct_financial_snapshot_executor; "
                  "SET LOCAL statement_timeout='8s'; SET LOCAL request.jwt.claim.sub='$user'; "
                  "SET LOCAL request.jwt.claims='{\"sub\":\"$user\",\"role\":\"authenticated\"}'; "
                  "PREPARE r42_projection(uuid,uuid,uuid,uuid) AS $projection "
                  "EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON, TIMING OFF) EXECUTE r42_projection("
                  "'$_congregation','$financialEvent',NULL,'00000000-0000-4000-8000-000000000001'); ROLLBACK;");
              final document = (jsonDecode(raw) as List).single as Map;
              final plan = document['Plan'] as Map;
              final rows = plan['Actual Rows'] as num;
              final ms = document['Execution Time'] as num;
              final hits = (plan['Shared Hit Blocks'] as num?) ?? 0;
              final reads = (plan['Shared Read Blocks'] as num?) ?? 0;
              final tempReads = (plan['Temp Read Blocks'] as num?) ?? 0;
              final tempWrites = (plan['Temp Written Blocks'] as num?) ?? 0;
              stdout.writeln('R42C2N_PROJECTION_DIAGNOSTIC rows=$rows execution_ms=$ms shared_hits=$hits shared_reads=$reads temp_reads=$tempReads temp_writes=$tempWrites');
            } catch (diagnosticError) {
              final category = diagnosticError is _FixtureSqlFailure
                  ? diagnosticError.state : _safeError(diagnosticError);
              stdout.writeln('R42C2N_PROJECTION_DIAGNOSTIC outcome=error category=$category');
            }
          }
          rethrow;
        }
      }
      final rootManifest = Map<String, dynamic>.from(await openRootWithFailureDiagnostics() as Map);
      final rootSid = rootManifest['id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(rootSid), isTrue);
      try {
        final rootVerifier = FinancialSnapshotPageVerifier(rootManifest,
            environmentId: _congregation, eventId: financialEvent);
        final rootCounts = Map<String, dynamic>.from(rootManifest['counts'] as Map);
        for (final kind in rootOracle.keys) {
          expect(rootCounts[kind], 5001);
        }
        final rootData = <String, dynamic>{
          for (final kind in rootCounts.keys)
            if (kind != 'event') kind: <Map<String, dynamic>>[],
        };
        final rootObserved = <String, int>{for (final kind in rootCounts.keys) kind: 0};
        final rootSeen = <String>{};
        var rootCursor = 0;
        final rootTimer = Stopwatch()..start();
        while (rootCursor < rootVerifier.rowCount) {
          final response = Map<String, dynamic>.from(
              await readPaged(client, rootSid, rootCursor) as Map);
          final entries = rootVerifier.accept(response);
          expect(entries, isNotEmpty);
          for (final raw in entries) {
            final entry = Map<String, dynamic>.from(raw as Map);
            expect(entry['ordinal'], ++rootCursor);
            final kind = entry['kind'] as String;
            expect(rootSeen.add('$kind:${entry['row_id']}'), isTrue);
            rootObserved[kind] = rootObserved[kind]! + 1;
            final body = Map<String, dynamic>.from(entry['body'] as Map);
            if (kind == 'event') {
              rootData[kind] = body;
            } else {
              (rootData[kind] as List<Map<String, dynamic>>).add(body);
            }
          }
          expect(response['last'], rootCursor);
        }
        expect(rootVerifier.accept(Map<String, dynamic>.from(
            await readPaged(client, rootSid, rootCursor) as Map)), isEmpty);
        expect(rootVerifier.finished, isTrue);
        expect(rootObserved, rootCounts);
        for (final entry in rootOracle.entries) {
          final idKey = entry.key == 'totals' ? 'passage_id' : 'id';
          expect(relation(rootData, entry.key).map((r) => r[idKey]).toList(), entry.value);
        }
        final rootRead = await decodeTransactionalFinancialSnapshot(rootData,
            environmentId: _congregation, eventId: financialEvent,
            checkScope: financialScope.check);
        expect(rootRead.groups.map((g) => g.id).toList(), rootOracle['passages']);
        expect(rootRead.groups.every((g) => g.passengerIds.length == 1), isTrue);
        expect(rootRead.totals.map((t) => t.passageId).toList(), rootOracle['totals']);
        expect(snapshotTotalsOracle(rootRead), expectedRootTotals);
        expect(rootRead.totals.every((t) => t.expectedCents == 10000), isTrue);
        expect(rootRead.totals.fold<int>(0, (sum, t) => sum + t.expectedCents), 50010000);
        expect(rootRead.totals.fold<int>(0, (sum, t) => sum + t.paidCents), 6002);
        expect(rootRead.groups.singleWhere((g) => g.id == lastPassage).paidCents, 6002);
        await financialScope.requireFinance(financialEvent);
        rootTimer.stop();
        stdout.writeln('R42C2B_ROOT_VOLUME passages=5001 links=5001 passengers=5001 days=5001 totals=5001 '
            'rows=$rootCursor pages=${(rootCursor + 99) ~/ 100} '
            'read_decode_ms=${rootTimer.elapsedMilliseconds}');
        await measureStaging(rootSid,'root_volume',rootCursor);

        // Actual second Auth session of the same user, not a forged claim.
        // It has the same financial authority but may not read the first lease.
        final secondStorage = _MemoryPkceStorage();
        final secondClient = SupabaseClient(_url, key, authOptions: AuthClientOptions(
          authFlowType: AuthFlowType.pkce, pkceAsyncStorage: secondStorage,
        ));
        try {
          await secondClient.auth.signInWithPassword(email: email, password: password);
          expect(secondClient.auth.currentUser!.id, user);
          final secondStamp = SupabaseRealtimeHub.sessionStamp(secondClient.auth.currentSession)!;
          expect(secondStamp, isNot(stamp));
          final secondScope = OperationalReadScope(client: secondClient,
              environmentId: _congregation, userId: user, stamp: secondStamp,
              generation: 1, owner: Object(), isCurrent: () =>
                SupabaseRealtimeHub.sessionStamp(secondClient.auth.currentSession) == secondStamp);
          await secondScope.requireFinance(financialEvent);
          expect(await readPaged(secondClient, rootSid, 0), isNull);
          final secondClose = await secondClient.rpc('sct_financial_snapshot_close', params: {
            'p_snapshot_id': rootSid, 'p_environment_id': _congregation,
            'p_event_id': financialEvent,
          }).timeout(const Duration(seconds: 10));
          expect(secondClose, isFalse);
          expect(await readPaged(client, rootSid, 0), isNotNull);
          final otherManifest = Map<String, dynamic>.from(await secondClient.rpc(
              'sct_financial_snapshot_open', params: {
                'p_environment_id': _congregation, 'p_event_id': financialEvent,
                'p_passage_id': lastPassage,
              }).timeout(const Duration(seconds: 20)) as Map);
          final otherSid = otherManifest['id'] as String;
          expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(otherSid), isTrue);
          expect(otherSid, isNot(rootSid));
          try {
            expect(await readPaged(client, otherSid, 0), isNull);
            expect(await readPaged(secondClient, otherSid, 0), isNotNull);
          } finally {
            expect(await secondClient.rpc('sct_financial_snapshot_close', params: {
              'p_snapshot_id': otherSid, 'p_environment_id': _congregation,
              'p_event_id': financialEvent,
            }).timeout(const Duration(seconds: 10)), isTrue);
          }
          expect(await readPaged(secondClient, otherSid, 0), isNull);
          expect(await readPaged(client, rootSid, 0), isNotNull);
          final revokedManifest = Map<String, dynamic>.from(await secondClient.rpc(
              'sct_financial_snapshot_open', params: {
                'p_environment_id': _congregation, 'p_event_id': financialEvent,
                'p_passage_id': lastPassage,
              }).timeout(const Duration(seconds: 20)) as Map);
          final revokedSid = revokedManifest['id'] as String;
          expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(revokedSid), isTrue);
          final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(
              secondClient.auth.currentSession!.accessToken.split('.')[1])))) as Map;
          final authSid = claims['session_id'] as String;
          expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(authSid), isTrue);
          expect(await readPaged(secondClient, revokedSid, 0), isNotNull);
          // Delete exactly the disposable Auth session, leaving the SDK's
          // signed access token unchanged. Never log the token or claims.
          expect(await _sql("DELETE FROM auth.sessions WHERE id='$authSid' AND user_id='$user' RETURNING id"), authSid);
          expect(SupabaseRealtimeHub.sessionStamp(secondClient.auth.currentSession), secondStamp);
          expect(await readPaged(secondClient, revokedSid, 0), isNull);
          expect(await secondClient.rpc('sct_financial_snapshot_open', params: {
            'p_environment_id': _congregation, 'p_event_id': financialEvent,
            'p_passage_id': lastPassage,
          }).timeout(const Duration(seconds: 20)), isNull);
          expect(await secondClient.rpc('sct_financial_snapshot_close', params: {
            'p_snapshot_id': revokedSid, 'p_environment_id': _congregation,
            'p_event_id': financialEvent,
          }).timeout(const Duration(seconds: 10)), isFalse);
          await awaitPurged(revokedSid);
          expect(await readPaged(client, rootSid, 0), isNotNull);
          stdout.writeln('PASS: R4.2-C2B deleted Auth session denies stale signed token open read close and automatic purge');
        } finally {
          await secondClient.dispose();
          secondStorage.clear();
        }
        stdout.writeln('PASS: R4.2-C2B same-account independent real Auth sessions deny foreign snapshot read and close');
      } finally {
        expect(await closePaged(rootSid), isTrue);
      }
      expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.rows WHERE snapshot_id='$rootSid'"), '0');
      expect(await readPaged(client, rootSid, 0), isNull);
      stdout.writeln('PASS: R4.2-C2B real root volume 5001 passages links passengers days totals exact identities cents and cleanup');

      // Two independently authorized environments and two real concurrent
      // transactions. An uncommitted revocation holds the first epoch row;
      // a different environment must commit while that transaction is open.
      await _sql("INSERT INTO public.congregation_members(congregation_id,user_id,role,status) "
          "VALUES ('$_otherCongregation','$writerId','ADMIN','ACTIVE')");
      final scopedA = Map<String, dynamic>.from(await openPaged(financialEvent, root: lastPassage) as Map);
      final scopedAId = scopedA['id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(scopedAId), isTrue);
      Future<String> openOtherEnvironment() async {
        final m = Map<String, dynamic>.from(await writer.rpc('sct_financial_snapshot_open', params: {
          'p_environment_id': _otherCongregation, 'p_event_id': _otherEvent,
          'p_passage_id': null,
        }).timeout(const Duration(seconds: 20)) as Map);
        final id = m['id'] as String;
        expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(id), isTrue);
        return id;
      }
      Future<dynamic> readOtherEnvironment(String id) => readPaged(writer,id,0,
          environment: _otherCongregation,eventId: _otherEvent);
      final scopedBId = await openOtherEnvironment();
      expect(await readPaged(client, scopedAId, 0), isNotNull);
      expect(await readOtherEnvironment(scopedBId), isNotNull);
      final globalBefore = await _sql("SELECT generation FROM sct_financial_snapshot_private.authority_generation");
      final aBefore = int.parse(await _sql("SELECT generation FROM sct_financial_snapshot_private.environment_generation "
          "WHERE environment_id='$_congregation'"));
      final bBefore = int.parse(await _sql("SELECT generation FROM sct_financial_snapshot_private.environment_generation "
          "WHERE environment_id='$_otherCongregation'"));
      final transaction = await Process.start('psql',
          ['-XAtq','-w','-h','127.0.0.1','-p','54322','-U','postgres','-d','postgres',
            '-v','ON_ERROR_STOP=1'],
          environment: {'PGPASSWORD':'postgres'});
      final txOutput = StreamIterator(transaction.stdout.transform(utf8.decoder).transform(const LineSplitter()));
      final txErrors = transaction.stderr.drain<void>();
      String? recoveredB;
      var committedA = false;
      try {
        transaction.stdin.writeln("BEGIN; UPDATE public.congregation_members SET role='MEMBER' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'; SELECT 'R42C2B_TX_READY';");
        await transaction.stdin.flush();
        expect(await txOutput.moveNext().timeout(const Duration(seconds: 10)), isTrue);
        expect(txOutput.current, 'R42C2B_TX_READY');
        // Independent committed B changes must complete while A holds its
        // epoch row. A short lock timeout is a positive non-contention gate,
        // not a relaxation of any API or statement timeout.
        await _sql("BEGIN; SET LOCAL lock_timeout='2s'; "
            "UPDATE public.congregation_members SET role='MEMBER' WHERE congregation_id='$_otherCongregation' AND user_id='$writerId'; "
            "UPDATE public.congregation_members SET role='ADMIN' WHERE congregation_id='$_otherCongregation' AND user_id='$writerId'; COMMIT;");
        expect(await _sql("SELECT generation FROM sct_financial_snapshot_private.authority_generation"), globalBefore);
        expect(await _sql("SELECT generation FROM sct_financial_snapshot_private.environment_generation WHERE environment_id='$_congregation'"), '$aBefore');
        expect(int.parse(await _sql("SELECT generation FROM sct_financial_snapshot_private.environment_generation WHERE environment_id='$_otherCongregation'")), bBefore+2);
        expect(await readPaged(client, scopedAId, 0), isNotNull);
        expect(await readOtherEnvironment(scopedBId), isNull);
        await awaitPurged(scopedBId);
        recoveredB = await openOtherEnvironment();
        expect(await readOtherEnvironment(recoveredB), isNotNull);
        transaction.stdin.writeln("COMMIT; SELECT 'R42C2B_TX_COMMITTED';");
        await transaction.stdin.flush();
        expect(await txOutput.moveNext().timeout(const Duration(seconds: 10)), isTrue);
        expect(txOutput.current, 'R42C2B_TX_COMMITTED');
        committedA = true;
        expect(await readPaged(client, scopedAId, 0), isNull);
        expect(await readOtherEnvironment(recoveredB), isNotNull);
        await _sql("UPDATE public.congregation_members SET role='ADMIN' WHERE congregation_id='$_congregation' AND user_id='$user'");
        expect(await readPaged(client, scopedAId, 0), isNull);
        expect(await readOtherEnvironment(recoveredB), isNotNull);
        await awaitPurged(scopedAId);
        expect(await _sql("SELECT generation FROM sct_financial_snapshot_private.authority_generation"), globalBefore);
        final recoveredA = Map<String,dynamic>.from(await openPaged(financialEvent,root:lastPassage) as Map);
        final recoveredAId = recoveredA['id'] as String;
        expect(await readPaged(client,recoveredAId,0),isNotNull);
        expect(await closePaged(recoveredAId),isTrue);
        stdout.writeln('PASS: R4.2-C2B independent environment epochs concurrent commit no cross invalidation durable ABA recovery');
      } finally {
        // Disconnect rolls back any unfinished transaction. No process leaks.
        await transaction.stdin.close();
        await txOutput.cancel();
        await txErrors;
        expect(await transaction.exitCode.timeout(const Duration(seconds: 10)),0);
        if (committedA) {
          await _sql("UPDATE public.congregation_members SET role='ADMIN' WHERE congregation_id='$_congregation' AND user_id='$user'");
        }
        if (recoveredB != null) {
          expect(await writer.rpc('sct_financial_snapshot_close',params:{
            'p_snapshot_id':recoveredB,'p_environment_id':_otherCongregation,'p_event_id':_otherEvent,
          }).timeout(const Duration(seconds: 10)),isTrue);
        }
      }



      // C2H: reserve seven capacity rows in an independent owner transaction.
      // Two genuine authenticated clients contend for the last row; only one
      // may commit, regardless of which arrives first. No global capture lock.
      expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.snapshots"),'0');
      await expectLater(_sql("BEGIN; SET LOCAL ROLE authenticated; "
          "SELECT count(*) FROM sct_financial_snapshot_private.capacity_slots; ROLLBACK;"),
          throwsA(isA<_FixtureSqlFailure>().having((e) => e.state,'state','42501')));
      final capacityTx = await Process.start('psql',
          ['-XAtq','-w','-h','127.0.0.1','-p','54322','-U','postgres','-d','postgres',
            '-v','ON_ERROR_STOP=1'],
          environment: {'PGPASSWORD':'postgres'});
      final capacityOutput = StreamIterator(capacityTx.stdout.transform(utf8.decoder).transform(const LineSplitter()));
      final capacityErrors = capacityTx.stderr.drain<void>();
      String? capacityA;
      String? capacityB;
      Future<String?> reserveA() async {
        try {
          final response = await openPaged(financialEvent,root:lastPassage);
          expect(response,isA<Map>());
          final id = (response as Map)['id'] as String;
          expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(id),isTrue);
          return capacityA = id;
        } on PostgrestException catch (error) {
          expect(error.code,'54000');
          expect(error.message,'R42_CAPACITY_BUSY');
          return null;
        }
      }
      Future<String?> reserveB() async {
        try {
          return capacityB = await openOtherEnvironment();
        } on PostgrestException catch (error) {
          expect(error.code,'54000');
          expect(error.message,'R42_CAPACITY_BUSY');
          return null;
        }
      }
      Future<void> closeCapacityA() async {
        final id = capacityA;
        if (id != null) {
          expect(await closePaged(id),isTrue);
          capacityA = null;
        }
      }
      Future<void> closeCapacityB() async {
        final id = capacityB;
        if (id != null) {
          expect(await writer.rpc('sct_financial_snapshot_close',params:{
            'p_snapshot_id':id,'p_environment_id':_otherCongregation,'p_event_id':_otherEvent,
          }).timeout(const Duration(seconds:10)),isTrue);
          capacityB = null;
        }
      }
      try {
        capacityTx.stdin.writeln("BEGIN; SELECT slot FROM sct_financial_snapshot_private.capacity_slots "
            "WHERE slot<=7 ORDER BY slot FOR UPDATE; SELECT 'R42_CAPACITY_READY';");
        await capacityTx.stdin.flush();
        for (var n=1;n<=7;n++) {
          expect(await capacityOutput.moveNext().timeout(const Duration(seconds:10)),isTrue);
          expect(capacityOutput.current,'$n');
        }
        expect(await capacityOutput.moveNext().timeout(const Duration(seconds:10)),isTrue);
        expect(capacityOutput.current,'R42_CAPACITY_READY');
        final results = await Future.wait([reserveA(),reserveB()]);
        expect(results.whereType<String>(),hasLength(1));
        expect(await _sql("SELECT count(*)||':'||min(capacity_slot) FROM sct_financial_snapshot_private.snapshots"),'1:8');
        if (capacityA != null) {
          expect(await readPaged(client,capacityA!,0),isNotNull);
          await closeCapacityA();
          expect(await reserveB(),isNotNull);
        } else {
          expect(await readOtherEnvironment(capacityB!),isNotNull);
          await closeCapacityB();
          expect(await reserveA(),isNotNull);
        }
        expect(await _sql("SELECT count(*)||':'||min(capacity_slot) FROM sct_financial_snapshot_private.snapshots"),'1:8');
        await closeCapacityA();
        await closeCapacityB();
        expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.snapshots"),'0');
        capacityTx.stdin.writeln("ROLLBACK; SELECT 'R42_CAPACITY_RELEASED';");
        await capacityTx.stdin.flush();
        expect(await capacityOutput.moveNext().timeout(const Duration(seconds:10)),isTrue);
        expect(capacityOutput.current,'R42_CAPACITY_RELEASED');
        final recovered = await Future.wait([reserveA(),reserveB()]);
        expect(recovered.whereType<String>(),hasLength(2));
        expect(await _sql("SELECT count(*)||':'||count(DISTINCT capacity_slot) FROM sct_financial_snapshot_private.snapshots"),'2:2');
        await closeCapacityA();
        await closeCapacityB();
        expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.rows"),'0');
        stdout.writeln('PASS: R4.2-C2H global capacity last-slot race bounded denial slot reuse independent concurrent recovery and private ACL');
      } finally {
        await capacityTx.stdin.close();
        await capacityOutput.cancel();
        await capacityErrors;
        expect(await capacityTx.exitCode.timeout(const Duration(seconds:10)),0);
        await closeCapacityA();
        await closeCapacityB();
      }

      // Exercise the actual repository/provider paths using only a
      // disposable transport injection. Application default stays disabled.
      var adapterOpens = 0;
      final adapter = PagedFinancialSnapshotReader(
        open: (scope, eid, root) async {
          adapterOpens++;
          return await scope.client.rpc('sct_financial_snapshot_open', params: {
            'p_environment_id': scope.environmentId, 'p_event_id': eid, 'p_passage_id': root,
          });
        },
        readPage: (scope, eid, id, after) async => await scope.client.rpc(
            'sct_financial_snapshot_read', params: {
              'p_snapshot_id': id, 'p_environment_id': scope.environmentId,
              'p_event_id': eid, 'p_after': after,
            }),
        close: (scope, eid, id) async => await scope.client.rpc(
            'sct_financial_snapshot_close', params: {
              'p_snapshot_id': id, 'p_environment_id': scope.environmentId, 'p_event_id': eid,
            }),
      );
      final integratedRepo = SupabasePassagesRepository(client,
          readScope: () => financialScope, snapshotLoader: adapter.load);
      final integratedDetail = (await integratedRepo.getPassage(passage))!;
      expect(integratedDetail.paymentRecords.length, 5203);
      expect(integratedDetail.voidedPaymentRecords.length, 2);
      expect(integratedDetail.paidCents, 10019);
      final cancelledSnapshot = await adapter.load(financialScope,financialEvent,passageId:cancelledId);
      expect(snapshotTotalsOracle(cancelledSnapshot),await summaryOracle(financialEvent,root:cancelledId));
      final integratedCancelled = (await integratedRepo.getPassage(cancelledId))!;
      expect(integratedCancelled.paidCents, 0);
      expect(integratedCancelled.voidedPaymentRecords.single.id, cancelledPayment);
      final beforeDenied = adapterOpens;
      expect(await integratedRepo.getPassage('e4520000-0000-4000-8000-000000000001'), isNull);
      expect(adapterOpens, beforeDenied);
      await expectLater(integratedRepo.listPassages(_otherEvent), throwsStateError);
      final integratedList = await integratedRepo.listPassages(event);
      expect(integratedList.single.id, passage);
      expect(integratedList.single.paidCents, 10019);
      stdout.writeln('PASS: R4.2-C2B set-based snapshot totals exact independent summary parity all roots targeted and cancelled');
      final deniedRepo = SupabasePassagesRepository(client,
          readScope: () => financialScope,
          snapshotLoader: (_, __, {String? passageId}) async {
            throw StateError('Synthetic transport denial');
          });
      await expectLater(deniedRepo.listPassages(event), throwsStateError);
      final container = ProviderContainer(overrides: [
        backendModeProvider.overrideWithValue(BackendMode.supabase),
        supabaseClientProvider.overrideWithValue(client),
        operationalReadScopeProvider.overrideWithValue(financialScope),
        financialSnapshotLoaderProvider.overrideWithValue(adapter.load),
      ]);
      final graphProvider = eventPassagesProvider(event);
      final totalsProvider = eventFinancialTotalsProvider(event);
      final sharedProvider = eventTransactionalFinancialSnapshotProvider(event);
      final graphSub = container.listen(graphProvider, (_, __) {});
      final totalsSub = container.listen(totalsProvider, (_, __) {});
      final sharedSub = container.listen(sharedProvider, (_, __) {});
      try {
        await container.read(sharedProvider.future).timeout(const Duration(seconds: 25));
        await container.read(graphProvider.future).timeout(const Duration(seconds: 25));
        await container.read(totalsProvider.future).timeout(const Duration(seconds: 25));
        // Compare one observed revision: a Realtime rejoin may have
        // invalidated the initial response before the projections settled.
        await _until(() {
          final shared = withoutObsoleteOperationalData(container.read(sharedProvider)).valueOrNull;
          return shared != null &&
              identical(withoutObsoleteOperationalData(container.read(graphProvider)).valueOrNull, shared.groups) &&
              identical(withoutObsoleteOperationalData(container.read(totalsProvider)).valueOrNull, shared.totals);
        });
        final shared = container.read(sharedProvider).requireValue;
        expect(shared.groups.single.id, passage);
        expect(shared.totals.single.passageId, passage);
        expect(shared.totals.single.paidCents, 10019);
        stdout.writeln('PASS: R4.2-C2B injected paged repository list targeted cancelled detail and shared provider exact graph totals no fallback');
      } finally {
        graphSub.close();
        totalsSub.close();
        sharedSub.close();
        container.dispose();
      }

      // C2G: the approved C2C scenario now uses the application's actual
      // release selection provider, not an injected loader. Preserve every
      // prior large-volume and security fixture, with default-off checked.
      const dashEvent = 'e4590000-0000-4000-8000-000000000001';
      const dashDay = 'e4590000-0000-4000-8000-000000000002';
      const dashPassage = 'e4590000-0000-4000-8000-000000000003';
      await _sql("""
        BEGIN;
        INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,status,created_by)
        VALUES ('$dashEvent','$_congregation','R42C2C synthetic Dashboard','REGIONAL_CONVENTION',
          '2027-08-01','2027-08-01',10000,'OPEN','$user');
        INSERT INTO public.event_days(id,event_id,event_date,label,sequence_order)
        VALUES ('$dashDay','$dashEvent','2027-08-01','R42C2C day',1);
        INSERT INTO public.event_passengers(id,event_id,person_id,full_name_snapshot,category)
        VALUES ('e4590000-0000-4000-8000-000000000004','$dashEvent',
          'e4420000-0000-4000-8000-000000000001','R42C2C synthetic adult','ADULT'),
          ('e4590000-0000-4000-8000-000000000005','$dashEvent',
          'e4420000-0000-4000-8000-000000000002','R42C2C synthetic adult two','ADULT');
        INSERT INTO public.passages(id,event_id,buyer_person_id,buyer_name_snapshot,created_by)
        VALUES ('$dashPassage','$dashEvent','e4420000-0000-4000-8000-000000000001','R42C2C synthetic buyer','$user');
        INSERT INTO public.passage_passengers(passage_id,event_passenger_id)
        SELECT '$dashPassage',id FROM public.event_passengers WHERE event_id='$dashEvent';
        INSERT INTO public.passenger_days(event_passenger_id,event_day_id)
        SELECT id,'$dashDay' FROM public.event_passengers WHERE event_id='$dashEvent';
        COMMIT;
      """);
      Future<String> dashboardPayment(int cents, String method) async {
        final response = await writer.rpc('record_payment', params: {
          'p_passage_id': dashPassage, 'p_amount_cents': cents,
          'p_payment_method': method, 'p_payment_date': '2026-12-04',
          'p_allocations_known': false,
          'p_payer_name_snapshot': 'R42C2C synthetic payer',
        });
        expect(response is Map && response['success'] == true,isTrue);
        final id = response['payment_id'] as String;
        expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(id),isTrue);
        return id;
      }
      final dashPix = await dashboardPayment(1000,'PIX');
      final defaultContainer = ProviderContainer(overrides: [
        backendModeProvider.overrideWithValue(BackendMode.supabase),
        supabaseClientProvider.overrideWithValue(client),
        operationalReadScopeProvider.overrideWithValue(financialScope),
      ]);
      try {
        expect(defaultContainer.read(financialSnapshotEnabledProvider),isFalse);
        expect(defaultContainer.read(financialSnapshotLoaderProvider),isNull);
      } finally {
        defaultContainer.dispose();
      }
      final dashContainer = ProviderContainer(overrides: [
        backendModeProvider.overrideWithValue(BackendMode.supabase),
        supabaseClientProvider.overrideWithValue(client),
        operationalReadScopeProvider.overrideWithValue(financialScope),
        financialSnapshotEnabledProvider.overrideWithValue(true),
      ]);
      final selectedLoader = dashContainer.read(financialSnapshotLoaderProvider);
      expect(selectedLoader,isNotNull);
      expect(identical(selectedLoader,dashContainer.read(financialSnapshotLoaderProvider)),isTrue);
      final dashGraph = eventPassagesProvider(dashEvent);
      final dashTotals = eventFinancialTotalsProvider(dashEvent);
      final dashShared = eventTransactionalFinancialSnapshotProvider(dashEvent);
      final dashDetail = eventDetailProvider(dashEvent);
      final dashDays = eventDaysProvider(dashEvent);
      final dashPassengers = eventPassengersProvider(dashEvent);
      final dashVehicles = eventVehiclesProvider(dashEvent);
      final dashAllocations = eventAllocationsProvider(dashEvent);
      final subscriptions = [
        dashContainer.listen(dashGraph, (_, __) {}),
        dashContainer.listen(dashTotals, (_, __) {}),
        dashContainer.listen(dashShared, (_, __) {}),
        dashContainer.listen(dashDetail, (_, __) {}),
        dashContainer.listen(dashDays, (_, __) {}),
        dashContainer.listen(dashPassengers, (_, __) {}),
        dashContainer.listen(dashVehicles, (_, __) {}),
        dashContainer.listen(dashAllocations, (_, __) {}),
      ];
      final dashHub = SupabaseRealtimeHub(client);
      final dashSignals = StreamIterator(dashHub.watchTables(['payments'],eventId:dashEvent));
      bool coherentDashboard(int paid) {
        final shared = withoutObsoleteOperationalData(dashContainer.read(dashShared)).valueOrNull;
        final groups = withoutObsoleteOperationalData(dashContainer.read(dashGraph)).valueOrNull;
        final sums = withoutObsoleteOperationalData(dashContainer.read(dashTotals)).valueOrNull;
        return shared != null && groups != null && sums != null &&
          identical(groups,shared.groups) && identical(sums,shared.totals) &&
          groups.length == 1 && sums.length == 1 &&
          groups.single.id == dashPassage && groups.single.paidCents == paid &&
          sums.single.passageId == dashPassage && sums.single.expectedCents == 20000 &&
          sums.single.paidCents == paid;
      }
      OverviewSnapshot dashboardProjection({List<RemotePassageTotals>? sums}) =>
        OverviewSnapshot.fromData(
          event: withoutObsoleteOperationalData(dashContainer.read(dashDetail)).requireValue!,
          days: withoutObsoleteOperationalData(dashContainer.read(dashDays)).requireValue,
          passengers: withoutObsoleteOperationalData(dashContainer.read(dashPassengers)).requireValue,
          vehicles: withoutObsoleteOperationalData(dashContainer.read(dashVehicles)).requireValue,
          allocations: withoutObsoleteOperationalData(dashContainer.read(dashAllocations)).requireValue,
          passages: withoutObsoleteOperationalData(dashContainer.read(dashGraph)).requireValue,
          serverTotals: sums ?? withoutObsoleteOperationalData(dashContainer.read(dashTotals)).requireValue,
        );
      Future<void> verifyDashboard(int pix, int cash) async {
        await _until(() => coherentDashboard(pix+cash));
        final projection = dashboardProjection();
        expect(projection.finance.expectedCents,20000);
        expect(projection.finance.paidCents,pix+cash);
        expect(projection.byMethod.pixCents,pix);
        expect(projection.byMethod.cashCents,cash);
        expect(projection.byMethod.unknownCents,0);
        final shared = dashContainer.read(dashShared).requireValue;
        expect(snapshotTotalsOracle(shared),await summaryOracle(dashEvent));
        expect(await _sql("SELECT COALESCE(sum(amount_cents) FILTER (WHERE payment_method='PIX'),0) "
            "|| ':' || COALESCE(sum(amount_cents) FILTER (WHERE payment_method='CASH'),0) "
            "FROM public.payments WHERE passage_id='$dashPassage' AND status='ACTIVE'"),'$pix:$cash');
      }
      try {
        expect(await dashSignals.moveNext().timeout(const Duration(seconds: 30)),isTrue);
        await Future.wait<void>([
          dashContainer.read(dashDetail.future).then((_) {}),
          dashContainer.read(dashDays.future).then((_) {}),
          dashContainer.read(dashPassengers.future).then((_) {}),
          dashContainer.read(dashVehicles.future).then((_) {}),
          dashContainer.read(dashAllocations.future).then((_) {}),
        ]);
        await verifyDashboard(1000,0);
        final oldTotals = dashContainer.read(dashTotals).requireValue;
        final initialRevision = dashContainer.read(dashShared).requireValue;
        final paymentSignal = dashSignals.moveNext();
        final cashId = await dashboardPayment(2000,'CASH');
        expect(await paymentSignal.timeout(const Duration(seconds: 20)),isTrue);
        await verifyDashboard(1000,2000);
        final paymentRevision = dashContainer.read(dashShared).requireValue;
        expect(identical(paymentRevision.groups,initialRevision.groups),isFalse);
        expect(identical(paymentRevision.totals,initialRevision.totals),isFalse);
        expect(() => dashboardProjection(sums:oldTotals),throwsFormatException);
        final reversalSignal = dashSignals.moveNext();
        final reversal = await writer.rpc('void_payment',params:{
          'p_payment_id':cashId,'p_reason':'R42C2C synthetic Dashboard reversal',
        });
        expect(reversal is Map && reversal['success'] == true,isTrue);
        expect(await reversalSignal.timeout(const Duration(seconds: 20)),isTrue);
        await verifyDashboard(1000,0);
        final reversalRevision = dashContainer.read(dashShared).requireValue;
        expect(identical(reversalRevision.groups,paymentRevision.groups),isFalse);
        expect(identical(reversalRevision.totals,paymentRevision.totals),isFalse);
        final group = dashContainer.read(dashGraph).requireValue.single;
        expect(group.paymentRecords.single.id,dashPix);
        expect(group.voidedPaymentRecords.single.id,cashId);
        expect(group.voidedPaymentRecords.single.amountCents,2000);
        expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession),stamp);
        // Actual repository provider must use the same selected adapter.
        final releaseRepo = dashContainer.read(passagesRepositoryProvider);
        expect(releaseRepo,isA<SupabasePassagesRepository>());
        expect(identical((releaseRepo as SupabasePassagesRepository).snapshotLoader,selectedLoader),isTrue);
        final detail = await releaseRepo.getPassage(dashPassage);
        expect(detail?.id,dashPassage);
        expect(detail?.paidCents,1000);
        expect(detail?.voidedPaymentRecords.single.id,cashId);
        await expectLater(releaseRepo.listPassages(_otherEvent),throwsStateError);
        stdout.writeln('PASS: R4.2-C2C live private CDC payment and reversal shared providers Dashboard exact cents methods and mixed revision denial');
        stdout.writeln('PASS: R4.2-C2G default-off actual release selection shared adapter targeted detail CDC Dashboard exact revisions and foreign scope denial');
      } finally {
        await dashSignals.cancel();
        await dashHub.dispose();
        for (final subscription in subscriptions) {
          subscription.close();
        }
        dashContainer.dispose();
      }







    } finally {
      await writer.dispose();
      writerStorage.clear();
    }



  } finally {
    await client.dispose();
    storage.clear();
  }
}

void main() {
  initializeRealNetworkTestBinding();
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
      step('r24_operational_dependencies');
      await _verifyOperationalDependencies(client, key);
      step('r24_verified');
      step('r33_notification_sync');
      await _verifyNotificationSync(key, email, password);
      step('r33_verified');
      step('r41_passenger_pagination');
      await _verifyPassengerPagination(key);
      step('r41_verified');
      step('r43_catalog_pagination');
      await _verifyCatalogPagination(key,id);
      step('r43_catalog_verified');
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
  }, timeout: const Timeout(Duration(minutes: 15)));
}
).hasMatch(user),isTrue);
      expect(users.add(user),isTrue);
      await _sql("BEGIN; INSERT INTO public.profiles(id,email,full_name) "
        "SELECT id,email,'R44 synthetic reader' FROM auth.users WHERE id='$user' "
        "ON CONFLICT (id) DO NOTHING; INSERT INTO public.congregation_members"
        "(congregation_id,user_id,role,status) VALUES ('$_congregation','$user','ADMIN','ACTIVE'); COMMIT;");
      final stamp=SupabaseRealtimeHub.sessionStamp(client.auth.currentSession)!;
      final scope=OperationalReadScope(client:client,environmentId:_congregation,
        userId:user,stamp:stamp,generation:1,owner:Object(),
        isCurrent:()=>SupabaseRealtimeHub.sessionStamp(client.auth.currentSession)==stamp);
      containers.add(ProviderContainer(overrides:[
        backendModeProvider.overrideWithValue(BackendMode.supabase),
        supabaseClientProvider.overrideWithValue(client),
        operationalReadScopeProvider.overrideWithValue(scope),
      ]));
    }
    expect(users,hasLength(5));
    final pilot=eventOperationalCheckInProvider(event);
    final expectedIds=jsonDecode(await _sql("SELECT jsonb_agg(id ORDER BY id) "
        "FROM public.event_passengers WHERE event_id='$event'")) as List;
    final beforeUp=links.map((l)=>l.upstreamBytes).toList();
    final beforeDown=links.map((l)=>l.downstreamBytes).toList();
    final beforeConnections=links.map((l)=>l.connections).toList();
    final rssBefore=ProcessInfo.currentRss;
    final clocks=List.generate(5,(_)=>Stopwatch()..start());
    final subscriptions=[for(final c in containers) c.listen(pilot,(_,__){})];
    try {
      final latencies=await Future.wait(List.generate(5,(i) async {
        final c=containers[i];
        await _until((){
          final value=c.read(pilot);
          if(value.hasError) throw StateError('R44 pilot provider failed');
          return value.hasValue;
        });
        clocks[i].stop();
        final snapshot=c.read(pilot).requireValue;
        expect(snapshot.passengers.map((p)=>p.id).toList()..sort(),expectedIds);
        expect(snapshot.allocations,hasLength(100));
        expect(snapshot.records,hasLength(200));
        expect(snapshot.occupancy(bus,day).occupiedSeats,100);
        expect(snapshot.records.where((r)=>r.direction=='OUTBOUND'&&r.isAttended),hasLength(100));
        expect(snapshot.records.where((r)=>r.direction=='RETURN'&&r.isAbsent),hasLength(100));
        return clocks[i].elapsedMilliseconds;
      }));
      final rssReady=ProcessInfo.currentRss;
      final initialUp=List.generate(5,(i)=>links[i].upstreamBytes-beforeUp[i]);
      final initialDown=List.generate(5,(i)=>links[i].downstreamBytes-beforeDown[i]);
      final initialConnections=List.generate(5,(i)=>links[i].connections-beforeConnections[i]);
      expect(initialUp.every((n)=>n>0),isTrue);
      expect(initialDown.every((n)=>n>0),isTrue);
      stdout.writeln('R44A_PILOT users=5 passengers=100 initial_ms=$latencies '
        'tcp_up_bytes=$initialUp tcp_down_bytes=$initialDown new_connections=$initialConnections '
        'rss_before=$rssBefore rss_ready=$rssReady');
      final cdcClock=Stopwatch()..start();
      await _sql("UPDATE public.vehicles SET name='R44 pilot CDC' WHERE id='$bus'");
      await Future.wait(containers.map((c)=>_until((){
        final value=c.read(pilot);
        if(value.hasError) throw StateError('R44 pilot CDC failed');
        return value.valueOrNull?.vehicleById(bus)?.name=='R44 pilot CDC';
      })));
      cdcClock.stop();
      for(final c in containers) {
        expect(c.read(pilot).requireValue.occupancy(bus,day).occupiedSeats,100);
      }
      stdout.writeln('R44A_PILOT_CDC users=5 all_visible_ms=${cdcClock.elapsedMilliseconds}');
      stdout.writeln('PASS: R4.4A five distinct authenticated users pilot 100 passengers exact identities occupancy and CDC metrics');
    } finally {
      for(final subscription in subscriptions) { subscription.close(); }
    }
    // Retire the pilot consumers before measuring the larger fixture.
    for(final c in containers) { c.dispose(); }
    containers.clear();
    final marginClient=clients.first;
    final marginLink=links.first;
    final stamp=SupabaseRealtimeHub.sessionStamp(marginClient.auth.currentSession)!;
    final marginScope=OperationalReadScope(client:marginClient,environmentId:_congregation,
      userId:marginClient.auth.currentUser!.id,stamp:stamp,generation:2,owner:Object(),
      isCurrent:()=>SupabaseRealtimeHub.sessionStamp(marginClient.auth.currentSession)==stamp);
    final marginContainer=ProviderContainer(overrides:[
      backendModeProvider.overrideWithValue(BackendMode.supabase),
      supabaseClientProvider.overrideWithValue(marginClient),
      operationalReadScopeProvider.overrideWithValue(marginScope),
    ]);
    containers.add(marginContainer);
    final margin=eventOperationalCheckInProvider(marginEvent);
    final marginUp=marginLink.upstreamBytes,marginDown=marginLink.downstreamBytes;
    final marginRss=ProcessInfo.currentRss;
    final marginClock=Stopwatch()..start();
    final subscription=marginContainer.listen(margin,(_,__){});
    try {
      await _until((){
        final value=marginContainer.read(margin);
        if(value.hasError) throw StateError('R44 margin provider failed');
        return value.hasValue;
      });
      marginClock.stop();
      final result=marginContainer.read(margin).requireValue;
      final ids=jsonDecode(await _sql("SELECT jsonb_agg(id ORDER BY id) FROM public.event_passengers "
        "WHERE event_id='$marginEvent' AND status<>'CANCELLED'")) as List;
      expect(result.passengers.map((p)=>p.id).toList()..sort(),ids);
      expect(result.passengers,hasLength(1207));
      expect(result.allocations,hasLength(1208));
      expect(result.records,hasLength(2407));
      expect(result.passengerById(marginPassenger)?.name,'R43E CDC passenger');
      expect(result.occupancy(marginBus,marginDay).occupiedSeats+
        result.occupancy(transferBus,marginDay).occupiedSeats,1204);
      final up=marginLink.upstreamBytes-marginUp,down=marginLink.downstreamBytes-marginDown;
      expect(up>0&&down>0,isTrue);
      stdout.writeln('R44A_MARGIN users=1 passengers=1207 histories=1208 checkins=2407 '
        'initial_ms=${marginClock.elapsedMilliseconds} tcp_up_bytes=$up tcp_down_bytes=$down '
        'rss_before=$marginRss rss_ready=${ProcessInfo.currentRss}');
      stdout.writeln('PASS: R4.4A authenticated synthetic margin complete operational volume and transport metrics');
    } finally { subscription.close(); }
  } finally {
    for(final c in containers) { c.dispose(); }
    for(final client in clients) { await client.dispose(); }
    for(final storage in storages) { storage.clear(); }
    for(final link in links) { await link.dispose(); }
  }
}

 // R4.1: a separate synthetic event, seeded only after all existing live
 // regressions. Real authenticated SDK read, not an owner REST request.
Future<void> _verifyPassengerPagination(String key) async {
  const event = 'e4410000-0000-4000-8000-000000000001';
  const day = 'e4410000-0000-4000-8000-000000000002';
  const passage = 'e4410000-0000-4000-8000-000000000003';
  String passengerId(int n) =>
      'e4430000-0000-4000-8000-${n.toString().padLeft(12, '0')}';
  final storage = _MemoryPkceStorage();
  final client = SupabaseClient(_url, key, authOptions: AuthClientOptions(
    authFlowType: AuthFlowType.pkce, pkceAsyncStorage: storage,
  ));
  try {
    final random = Random.secure();
    final password = List.generate(40, (_) => random.nextInt(16).toRadixString(16)).join();
    final email = 'r41-reader-${DateTime.now().microsecondsSinceEpoch}@example.test';
    await client.auth.signUp(email: email, password: password);
    if (client.auth.currentSession == null) {
      await client.auth.signInWithPassword(email: email, password: password);
    }
    final user = client.auth.currentUser!.id;
    expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(user), isTrue);
    await _sql("""
      BEGIN;
      INSERT INTO public.profiles(id,email,full_name)
      SELECT id,email,'R41 synthetic reader' FROM auth.users WHERE id='$user'
      ON CONFLICT (id) DO NOTHING;
      INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
      VALUES ('$_congregation','$user','ADMIN','ACTIVE');
      INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,status,created_by)
      VALUES ('$event','$_congregation','R41 synthetic pagination','REGIONAL_CONVENTION',
        '2027-08-01','2027-08-01',10000,'OPEN','$user');
      INSERT INTO public.event_days(id,event_id,event_date,label,sequence_order)
      VALUES ('$day','$event','2027-08-01','R41 day',1);
      INSERT INTO public.people(id,congregation_id,full_name,normalized_name)
      SELECT ('e4420000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
        '$_congregation','R41 Synthetic ' || n,'r41 synthetic ' || n
      FROM generate_series(1,1206) AS n;
      INSERT INTO public.event_passengers(id,event_id,person_id,full_name_snapshot,category)
      SELECT ('e4430000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
        '$event',('e4420000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
        'R41 Synthetic ' || n,'ADULT'
      FROM generate_series(1,1206) AS n;
      INSERT INTO public.passages(id,event_id,buyer_person_id,buyer_name_snapshot,created_by)
      VALUES ('$passage','$event','e4420000-0000-4000-8000-000000000001','R41 synthetic buyer','$user');
      INSERT INTO public.passage_passengers(passage_id,event_passenger_id)
      SELECT '$passage',id FROM public.event_passengers WHERE event_id='$event';
      INSERT INTO public.passenger_days(event_passenger_id,event_day_id)
      SELECT id,'$day' FROM public.event_passengers WHERE event_id='$event';
      UPDATE public.event_passengers SET status='CANCELLED'
      WHERE id='${passengerId(1206)}';
      COMMIT;
    """);
    final count = await _sql("SELECT count(*) FROM public.event_passengers "
        "WHERE event_id='$event' AND status <> 'CANCELLED'");
    expect(count, '1205');
    final capped = await client.from('event_passengers').select('id')
        .eq('event_id', event).neq('status', 'CANCELLED').order('id');
    expect(capped, hasLength(1000)); // positive control: actual API row cap
    final stamp = SupabaseRealtimeHub.sessionStamp(client.auth.currentSession)!;
    var current = true;
    final scope = OperationalReadScope(client: client,
      environmentId: _congregation, userId: user, stamp: stamp,
      generation: 1, owner: Object(), isCurrent: () => current &&
        SupabaseRealtimeHub.sessionStamp(client.auth.currentSession) == stamp);
    final repo = SupabasePassengersRepository(client, readScope: () => scope);
    final rows = await repo.listPassengers(event);
    expect(rows.map((p) => p.id), List.generate(1205, (i) => passengerId(i + 1)));
    stdout.writeln('R41 root_ids=1205 api_cap=1000');
    final sample = await client.from('event_passengers')
        .select('passage_passengers(passage_id), passenger_days(event_day_id)')
        .eq('id', passengerId(1)).single();
    final link = sample['passage_passengers'];
    final shape = link is Map ? 'object' : link is List ? 'array' : link == null ? 'null' : 'other';
    stdout.writeln('R41 passage_embedding_shape=$shape');
    final eventMatches = rows.where((p) => p.eventId == event).length;
    final passageMatches = rows.where((p) => p.passageId == passage).length;
    final dayMatches = rows.where((p) => p.dayIds.length == 1 && p.dayIds.single == day).length;
    final categoryMatches = rows.where((p) => p.category == PassengerCategory.adult).length;
    stdout.writeln('R41 event_matches=$eventMatches passage_matches=$passageMatches day_matches=$dayMatches category_matches=$categoryMatches');
    expect(eventMatches, 1205);
    expect(passageMatches, 1205);
    expect(dayMatches, 1205);
    expect(categoryMatches, 1205);
    await expectLater(repo.listPassengers(_otherEvent), throwsStateError);
    current = false;
    await expectLater(repo.listPassengers(event), throwsStateError);
    stdout.writeln('PASS: R4.1 live passenger pagination 1205 of 1205, API cap 1000, links and scope preserved');

    // Preserve R4.1 and its immutable links. New event, new passenger rows,
    // new passages and new links; reuse only the synthetic people.
    const financialEvent = 'e4460000-0000-4000-8000-000000000001';
    const financialDay = 'e4460000-0000-4000-8000-000000000002';
    await _sql("""
      BEGIN;
      INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,status,created_by)
      VALUES ('$financialEvent','$_congregation','R42 synthetic summaries','REGIONAL_CONVENTION',
        '2027-08-01','2027-08-01',10000,'OPEN','$user');
      INSERT INTO public.event_days(id,event_id,event_date,label,sequence_order)
      VALUES ('$financialDay','$financialEvent','2027-08-01','R42 day',1);
      INSERT INTO public.event_passengers(id,event_id,person_id,full_name_snapshot,category)
      SELECT replace(ep.id::text,'e4430000','e4470000')::uuid,
        '$financialEvent',ep.person_id,ep.full_name_snapshot,'ADULT'
      FROM public.event_passengers ep WHERE ep.event_id='$event'
        AND ep.status <> 'CANCELLED';
      INSERT INTO public.passages(id,event_id,buyer_person_id,buyer_name_snapshot,created_by)
      SELECT replace(ep.id::text,'e4470000','e4450000')::uuid,
        '$financialEvent',ep.person_id,'R42 synthetic buyer','$user'
      FROM public.event_passengers ep WHERE ep.event_id='$financialEvent';
      INSERT INTO public.passage_passengers(passage_id,event_passenger_id)
      SELECT replace(ep.id::text,'e4470000','e4450000')::uuid,ep.id
      FROM public.event_passengers ep WHERE ep.event_id='$financialEvent';
      INSERT INTO public.passenger_days(event_passenger_id,event_day_id)
      SELECT ep.id,'$financialDay'
      FROM public.event_passengers ep WHERE ep.event_id='$financialEvent';
      COMMIT;
    """);
    expect(await _sql("SELECT count(*) FROM public.passage_passengers "
        "WHERE passage_id='$passage'"), '1206');
    stdout.writeln('R42 fixture separate_event=true original_links=1206');
    final lastPassage = passengerId(1205).replaceFirst('e4430000', 'e4450000');
    final receipt = await client.rpc('record_payment', params: {
      'p_passage_id': lastPassage, 'p_amount_cents': 6000,
      'p_payment_method': 'PIX', 'p_payment_date': '2026-12-04',
      'p_allocations_known': false, 'p_payer_name_snapshot': 'R42 synthetic payer',
    });
    expect(receipt is Map && receipt['success'] == true, isTrue);
    final financialScope = OperationalReadScope(client: client,
      environmentId: _congregation, userId: user, stamp: stamp,
      generation: 2, owner: Object(), isCurrent: () =>
        SupabaseRealtimeHub.sessionStamp(client.auth.currentSession) == stamp);
    final cappedSummary = await client.from('passage_financial_summary')
        .select('passage_id').eq('event_id', financialEvent)
        .neq('passage_status', 'CANCELLED').order('passage_id');
    expect(cappedSummary, hasLength(1000));
    final totals = await loadSupabaseFinancialTotals(financialScope, financialEvent);
    final uncapped = await _sql("SELECT count(*) || ':' || sum(total_expected_cents) "
        "|| ':' || sum(total_paid_cents) FROM public.passage_financial_summary "
        "WHERE event_id='$financialEvent' AND passage_status <> 'CANCELLED'");
    final expected = uncapped.split(':').map(int.parse).toList();
    expect(expected.first, 1205);
    expect(expected[1], 12050000);
    expect(expected[2], 6000);
    expect(totals.length, 1205);
    expect(totals.map((r) => r.passageId), List.generate(1205,
        (i) => passengerId(i + 1).replaceFirst('e4430000', 'e4450000')));
    expect(totals.every((r) => r.expectedCents == 10000 &&
        r.paidCents == (r.passageId == lastPassage ? 6000 : 0)), isTrue);
    expect(totals.fold<int>(0, (s, r) => s + r.expectedCents), expected[1]);
    expect(totals.fold<int>(0, (s, r) => s + r.paidCents), expected[2]);
    expect(totals.singleWhere((r) => r.passageId == lastPassage).paidCents, 6000);
    await expectLater(loadSupabaseFinancialTotals(financialScope, _otherEvent), throwsStateError);
    stdout.writeln('R42 summaries=${totals.length} api_cap=1000 expected_cents=${expected[1]} paid_cents=${expected[2]}');
    stdout.writeln('PASS: R4.2A live paginated financial summaries 1205, exact server cents and scope preserved');

    // R4.2-B candidate: real authenticated graph reads, without switching UI.
    final big = (await loadSupabasePassageGraph(financialScope, event)).single;
    expect(big.id, passage);
    expect(big.passengerIds.toSet().length, 1206);
    expect(big.passengerIds.toSet(), List.generate(1206, (i) => passengerId(i + 1)).toSet());
    expect(big.paidCents, 0);
    // Existing R42 receipt remains unknown; add an allocated active payment
    // and a voided payment only after R42A's independent assertion.
    final target = passengerId(1205).replaceFirst('e4430000', 'e4470000');
    Future<String> pay(int cents) async {
      final result = await client.rpc('record_payment', params: {
        'p_passage_id': lastPassage, 'p_amount_cents': cents,
        'p_payment_method': 'CASH', 'p_payment_date': '2026-12-04',
        'p_allocations_known': true,
        'p_allocations': [{'passenger_id': target,
          'event_day_id': financialDay, 'amount_cents': cents}],
      });
      expect(result is Map && result['success'] == true, isTrue);
      return result['payment_id'] as String;
    }
    final active = await pay(1000);
    final voided = await pay(2000);
    final reversed = await client.rpc('void_payment', params: {
      'p_payment_id': voided, 'p_reason': 'R42B synthetic reversal',
    });
    expect(reversed is Map && reversed['success'] == true, isTrue);
    final graph = await loadSupabasePassageGraph(financialScope, financialEvent);
    expect(graph.map((g) => g.id), List.generate(1205,
        (i) => passengerId(i + 1).replaceFirst('e4430000', 'e4450000')));
    expect(graph.every((g) => g.passengerIds.single ==
        g.id.replaceFirst('e4450000', 'e4470000')), isTrue);
    final group = graph.singleWhere((g) => g.id == lastPassage);
    expect(group.paidCents, 7000);
    expect(group.paymentRecords.length, 2);
    expect(group.paymentRecords.singleWhere((p) => p.id == active).allocatedCents, 1000);
    expect(group.paymentRecords.singleWhere((p) => p.id != active).hasUnknownAllocations, isTrue);
    expect(group.voidedPaymentRecords.single.id, voided);
    expect(group.voidedPaymentRecords.single.allocatedCents, 2000);
    final graphTotals = await loadSupabaseFinancialTotals(financialScope, financialEvent);
    final graphById = {for (final g in graph) g.id: g};
    expect(graphTotals.length, 1205);
    expect(graphTotals.every((t) => graphById[t.passageId]?.paidCents == t.paidCents &&
        t.expectedCents == 10000), isTrue);
    await expectLater(loadSupabasePassageGraph(financialScope, _otherEvent), throwsStateError);
    stdout.writeln('PASS: R4.2B candidate graph 1205 passages, 1206 links, exact active and voided cents, allocations and scope');

    // Real volume: seed only the disposable R41 passage after prior gates.
    // All financial triggers remain enabled. 1205 active travelers, 1205
    // payments and 1205 destinations on the first payment.
    String volumePaymentId(int n) =>
        'e44e0000-0000-4000-8000-${n.toString().padLeft(12, '0')}';
    final firstVolumePayment = volumePaymentId(1);
    final lastVolumePayment = volumePaymentId(1205);
    await _sql("""
      BEGIN;
      INSERT INTO public.payments(id,passage_id,amount_cents,payment_method,
        registered_by,payment_date,allocations_known,payer_name_snapshot)
      SELECT ('e44e0000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
        '$passage',CASE WHEN n=1 THEN 1205 ELSE 1 END,'PIX',
        '$user','2026-12-04',n=1,'R42B volume synthetic payer'
      FROM generate_series(1,1205) AS n;
      INSERT INTO public.payment_allocations(payment_id,passenger_day_id,
        amount_cents,passenger_name_snapshot,event_date_snapshot,created_by)
      SELECT '$firstVolumePayment',pd.id,1,ep.full_name_snapshot,
        ed.event_date,'$user'
      FROM public.event_passengers ep
      JOIN public.passenger_days pd ON pd.event_passenger_id=ep.id
      JOIN public.event_days ed ON ed.id=pd.event_day_id
      WHERE ep.event_id='$event' AND ep.status='ACTIVE' AND ed.id='$day';
      COMMIT;
    """);
    final volumeReversal = await client.rpc('void_payment', params: {
      'p_payment_id': lastVolumePayment, 'p_reason': 'R42B volume synthetic reversal',
    });
    expect(volumeReversal is Map && volumeReversal['success'] == true, isTrue);
    final cappedPayments = await client.from('payments').select('id')
        .eq('passage_id', passage).order('id');
    final cappedAllocations = await client.from('payment_allocations').select('id')
        .eq('payment_id', firstVolumePayment).order('id');
    expect(cappedPayments, hasLength(1000));
    expect(cappedAllocations, hasLength(1000));
    final volume = (await loadSupabasePassageGraph(financialScope, event)).single;
    expect(volume.paymentRecords.length, 1204);
    expect(volume.voidedPaymentRecords.single.id, lastVolumePayment);
    expect(volume.voidedPaymentRecords.single.amountCents, 1);
    expect(volume.paidCents, 2408);
    expect(volume.paymentRecords.map((p) => p.id).toSet(),
        List.generate(1204, (i) => volumePaymentId(i + 1)).toSet());
    final allocated = volume.paymentRecords.singleWhere((p) => p.id == firstVolumePayment);
    expect(allocated.allocatedCents, 1205);
    expect(allocated.allocations!.length, 1205);
    expect(allocated.allocations!.map((a) => a.passengerId).toSet(),
        List.generate(1205, (i) => passengerId(i + 1)).toSet());
    expect(allocated.allocations!.every((a) => a.dayId == day && a.amountCents == 1), isTrue);
    expect(await _sql("SELECT count(*) || ':' || sum(amount_cents) "
        "FROM public.payments WHERE passage_id='$passage' AND status='ACTIVE'"), '1204:2408');
    expect(await _sql("SELECT count(*) || ':' || sum(amount_cents) "
        "FROM public.payment_allocations WHERE payment_id='$firstVolumePayment'"), '1205:1205');
    stdout.writeln('PASS: R4.2B real volume 1205 payments, 1205 allocations, caps 1000, active 2408 and void 1');

    // Deterministic overlapping read/write with a second authenticated account.
    // Hold the first payment page locally after the HTTP response; the writer
    // commits an actual reversal before the reader continues its graph.
    final writerStorage = _MemoryPkceStorage();
    final writer = SupabaseClient(_url, key, authOptions: AuthClientOptions(
      authFlowType: AuthFlowType.pkce, pkceAsyncStorage: writerStorage,
    ));
    try {
      final writerPassword = List.generate(40, (_) => random.nextInt(16).toRadixString(16)).join();
      final writerEmail = 'r42b-writer-${DateTime.now().microsecondsSinceEpoch}@example.test';
      await writer.auth.signUp(email: writerEmail, password: writerPassword);
      if (writer.auth.currentSession == null) {
        await writer.auth.signInWithPassword(email: writerEmail, password: writerPassword);
      }
      final writerId = writer.auth.currentUser!.id;
      expect(writerId, isNot(user));
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(writerId), isTrue);
      await _sql("""
        BEGIN;
        INSERT INTO public.profiles(id,email,full_name)
        SELECT id,email,'R42B synthetic writer' FROM auth.users WHERE id='$writerId'
        ON CONFLICT (id) DO NOTHING;
        INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
        VALUES ('$_congregation','$writerId','ADMIN','ACTIVE');
        COMMIT;
      """);
      final page = supabasePassageGraphPage(financialScope, event);
      var wrote = false;
      final mixed = await readPassageGraph(
        eventId: event, checkScope: financialScope.check,
        readPage: (part, parents, cursor, limit) async {
          final data = await page(part, parents, cursor, limit);
          if (!wrote && part == PassageGraphPart.payments && cursor == null) {
            expect(data.any((r) => r['id'] == firstVolumePayment && r['status'] == 'ACTIVE'), isTrue);
            final change = await writer.rpc('void_payment', params: {
              'p_payment_id': firstVolumePayment, 'p_reason': 'R42B concurrent synthetic reversal',
            });
            expect(change is Map && change['success'] == true, isTrue);
            wrote = true;
          }
          return data;
        },
      );
      expect(wrote, isTrue);
      expect(mixed.single.paidCents, 2408);
      final latest = await loadSupabaseFinancialTotals(financialScope, event);
      expect(latest.single.paidCents, 1203);
      expect(() => requirePassageGraphPaidParity(mixed, latest), throwsFormatException);
      final recovered = (await loadSupabasePassageGraph(financialScope, event)).single;
      expect(recovered.paidCents, 1203);
      expect(recovered.paymentRecords.length, 1203);
      expect(recovered.voidedPaymentRecords.length, 2);
      expect(recovered.voidedPaymentRecords.singleWhere(
          (p) => p.id == firstVolumePayment).allocatedCents, 1205);
      stdout.writeln('PASS: R4.2B concurrent reversal mixed paid total rejected and fresh graph recovered');

      // R4.2B-3: change the destination of an existing legacy receipt
      // without changing its amount. Mutate only after the first graph and
      // summary have been read, through the second authenticated account.
      final reconciledPayment = volumePaymentId(2);
      final stablePage = supabasePassageGraphPage(financialScope, event);
      var reconciled = false;
      await expectLater(readVerifiedPassageGraph(
        eventId: event,
        checkScope: financialScope.check,
        validateAuthority: () => financialScope.requireFinance(event),
        readPage: stablePage,
        loadTotals: () async {
          final before = await loadSupabaseFinancialTotals(financialScope, event);
          expect(before.single.paidCents, 1203);
          final change = await writer.rpc('reconcile_payment_allocations', params: {
            'p_payment_id': reconciledPayment,
            'p_allocations': [{'passenger_id': passengerId(1),
              'event_day_id': day, 'amount_cents': 1}],
          });
          expect(change is Map && change['success'] == true, isTrue);
          final after = await loadSupabaseFinancialTotals(financialScope, event);
          expect(after.single.paidCents, 1203);
          reconciled = true;
          return before;
        },
      ), throwsFormatException);
      expect(reconciled, isTrue);
      final sameTotal = (await loadSupabasePassageGraph(financialScope, event)).single;
      expect(sameTotal.paidCents, 1203);
      final destination = sameTotal.paymentRecords.singleWhere(
          (p) => p.id == reconciledPayment).allocations!.single;
      expect(destination.passengerId, passengerId(1));
      expect(destination.dayId, day);
      expect(destination.amountCents, 1);
      stdout.writeln('PASS: R4.2B same-total reconciliation rejected and exact destination recovered');

      // Keep the original SDK session; revoke only financial authority
      // in the disposable fixture. No new privileges or JWT replacement.
      var revoked = false;
      try {
        await expectLater(readVerifiedPassageGraph(
          eventId: event,
          checkScope: financialScope.check,
          validateAuthority: () => financialScope.requireFinance(event),
          readPage: stablePage,
          loadTotals: () async {
            final before = await loadSupabaseFinancialTotals(financialScope, event);
            await _sql("UPDATE public.congregation_members SET role='MEMBER' "
                "WHERE congregation_id='$_congregation' AND user_id='$user'");
            revoked = true;
            return before;
          },
        ), throwsStateError);
        expect(revoked, isTrue);
        expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession), stamp);
        expect(await client.from('payments').select('id')
            .eq('id', reconciledPayment), isEmpty);
        await expectLater(loadSupabasePassageGraph(financialScope, event),
            throwsStateError);
        stdout.writeln('PASS: R4.2B financial authority revoked between scans with original session, no graph published');
      } finally {
        await _sql("UPDATE public.congregation_members SET role='ADMIN' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'");
      }
      final authorizedAgain = (await loadSupabasePassageGraph(financialScope, event)).single;
      expect(authorizedAgain.paidCents, 1203);
      stdout.writeln('PASS: R4.2B fresh authorized graph recovered after fixture grant restoration');
      final paginatedRepo = SupabasePassagesRepository(client,
          readScope: () => financialScope);
      final repoList = await paginatedRepo.listPassages(financialEvent);
      expect(repoList.map((g) => g.id), List.generate(1205,
          (i) => passengerId(i + 1).replaceFirst('e4430000', 'e4450000')));
      final repoPaid = repoList.singleWhere((g) => g.id == lastPassage);
      expect(repoPaid.paidCents, 7000);
      expect(repoPaid.voidedPaymentRecords.single.id, voided);
      expect(repoPaid.paymentRecords.singleWhere((p) => p.id == active).allocatedCents, 1000);
      await expectLater(paginatedRepo.listPassages(_otherEvent), throwsStateError);
      final absentScope = SupabasePassagesRepository(client);
      await expectLater(absentScope.listPassages(event), throwsStateError);
      stdout.writeln('PASS: R4.2B scoped repository list 1205 passages, exact history and denied foreign and missing scopes');

      final detail = (await paginatedRepo.getPassage(passage))!;
      expect(detail.passengerIds.toSet(), List.generate(1206, (i) => passengerId(i + 1)).toSet());
      expect(detail.paymentRecords.length, 1203);
      expect(detail.voidedPaymentRecords.length, 2);
      expect(detail.paidCents, 1203);
      final historical = detail.voidedPaymentRecords.singleWhere(
          (p) => p.id == firstVolumePayment);
      expect(historical.allocations!.length, 1205);
      expect(historical.allocatedCents, 1205);
      expect(historical.allocations!.map((a) => a.passengerId).toSet(),
          List.generate(1205, (i) => passengerId(i + 1)).toSet());
      expect(historical.allocations!.every((a) => a.dayId == day && a.amountCents == 1), isTrue);
      final lastDetail = (await paginatedRepo.getPassage(lastPassage))!;
      expect(lastDetail.paidCents, 7000);
      expect(lastDetail.voidedPaymentRecords.single.id, voided);
      expect(lastDetail.paymentRecords.singleWhere((p) => p.id == active).allocatedCents, 1000);
      stdout.writeln('PASS: R4.2B targeted repository detail 1206 links, 1205 payments and historical allocations preserved');

      // Preserve the cancelled-root getter contract and voided history.
      const cancelledId = 'e44f0000-0000-4000-8000-000000000001';
      const cancelledPayment = 'e44f0000-0000-4000-8000-000000000002';
      await _sql("""
        BEGIN;
        INSERT INTO public.passages(id,event_id,buyer_person_id,buyer_name_snapshot,created_by,registration_date)
        VALUES ('$cancelledId','$financialEvent','e4420000-0000-4000-8000-000000000001',
          'R42B cancelled synthetic buyer','$user','2026-12-04');
        INSERT INTO public.payments(id,passage_id,amount_cents,payment_method,
          registered_by,payment_date,allocations_known)
        VALUES ('$cancelledPayment','$cancelledId',1,'PIX','$user','2026-12-04',false);
        COMMIT;
      """);
      final cancellationReversal = await writer.rpc('void_payment', params: {
        'p_payment_id': cancelledPayment, 'p_reason': 'R42B cancelled synthetic history',
      });
      expect(cancellationReversal is Map && cancellationReversal['success'] == true, isTrue);
      await _sql("UPDATE public.passages SET status='CANCELLED' WHERE id='$cancelledId'");
      final cancelled = (await paginatedRepo.getPassage(cancelledId))!;
      expect(cancelled.paidCents, 0);
      expect(cancelled.voidedPaymentRecords.single.id, cancelledPayment);
      expect(cancelled.voidedPaymentRecords.single.amountCents, 1);
      expect(cancelled.registrationDate, CivilDate.parse('2026-12-04'));
      final stillActive = await paginatedRepo.listPassages(financialEvent);
      expect(stillActive.length, 1205);
      expect(stillActive.any((g) => g.id == cancelledId), isFalse);
      expect(await paginatedRepo.getPassage('e44f0000-0000-4000-8000-000000000099'), isNull);
      await expectLater(absentScope.getPassage(passage), throwsStateError);

      await _sql("INSERT INTO public.congregation_members(congregation_id,user_id,role,status) "
          "VALUES ('$_otherCongregation','$user','ADMIN','ACTIVE') "
          "ON CONFLICT (congregation_id,user_id) DO NOTHING");
      final otherScope = OperationalReadScope(client: client,
          environmentId: _otherCongregation, userId: user, stamp: stamp,
          generation: 3, owner: Object(), isCurrent: () =>
              SupabaseRealtimeHub.sessionStamp(client.auth.currentSession) == stamp);
      final otherRepo = SupabasePassagesRepository(client, readScope: () => otherScope);
      expect(await client.from('passages').select('id').eq('id', passage).maybeSingle(), isNotNull);
      expect(await otherRepo.getPassage(passage), isNull);
      try {
        await _sql("UPDATE public.congregation_members SET role='MEMBER' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'");
        expect(await paginatedRepo.getPassage(passage), isNull);
        expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession), stamp);
      } finally {
        await _sql("UPDATE public.congregation_members SET role='ADMIN' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'");
      }
      stdout.writeln('PASS: R4.2B targeted cancelled history, missing scope, foreign selected environment and revoked role');

      // After the replay has already read all payment pages, reverse a
      // payment before the final authoritative summary. No CDC is needed.
      final latePage = supabasePassageGraphPage(financialScope, financialEvent,
          passageId: lastPassage);
      var summaryReads = 0;
      var lateReversal = false;
      await expectLater(readVerifiedPassageGraph(
        eventId: financialEvent, passageId: lastPassage,
        checkScope: financialScope.check,
        validateAuthority: () => financialScope.requireFinance(financialEvent),
        readPage: (part, parents, cursor, limit) async {
          final rows = await latePage(part, parents, cursor, limit);
          if (!lateReversal && summaryReads == 1 &&
              part == PassageGraphPart.allocations && rows.isEmpty) {
            final response = await writer.rpc('void_payment', params: {
              'p_payment_id': active, 'p_reason': 'R42 late synthetic reversal',
            });
            expect(response is Map && response['success'] == true, isTrue);
            lateReversal = true;
          }
          return rows;
        },
        loadTotals: () async {
          summaryReads++;
          final totals = await loadSupabaseFinancialTotals(financialScope, financialEvent);
          final total = totals.singleWhere((r) => r.passageId == lastPassage);
          expect(total.paidCents, summaryReads == 1 ? 7000 : 6000);
          return [total];
        },
      ), throwsFormatException);
      expect(lateReversal, isTrue);
      expect(summaryReads, 2);
      final lateRecovered = (await paginatedRepo.getPassage(lastPassage))!;
      expect(lateRecovered.paidCents, 6000);
      expect(lateRecovered.voidedPaymentRecords.map((r) => r.id).toSet(),
          {active, voided});
      expect(lateRecovered.voidedPaymentRecords.singleWhere(
          (r) => r.id == active).allocatedCents, 1000);
      stdout.writeln('PASS: R4.2 final summary rejects late reversal 7000 to 6000 without CDC and preserves destinations');

      // C2-A: disposable server snapshot candidate, not selected by the app.
      Future<Map<String, dynamic>?> snapshot(String eventId, {String? root,
          String environment = _congregation, int limit = 5000}) async {
        final raw = await client.rpc('r42c2_ci_financial_snapshot', params: {
          'p_environment_id': environment, 'p_event_id': eventId,
          'p_passage_id': root, 'p_row_limit': limit,
        }).timeout(const Duration(seconds: 10));
        return raw == null ? null : Map<String, dynamic>.from(raw as Map);
      }
      List<Map<String, dynamic>> relation(Map<String, dynamic> data, String key) =>
          (data[key] as List).map((r) => Map<String, dynamic>.from(r as Map)).toList();
      Future<List<PassageGroup>> decode(Map<String, dynamic> data,
          String eventId, {String? root}) async =>
          (await decodeTransactionalFinancialSnapshot(data,
              environmentId: financialScope.environmentId, eventId: eventId,
              passageId: root, checkScope: financialScope.check)).groups;
      final bigSnapshot = (await snapshot(event, root: passage))!;
      final atomicDetail = (await decode(bigSnapshot, event, root: passage)).single;
      expect(atomicDetail.passengerIds.toSet(), detail.passengerIds.toSet());
      expect(atomicDetail.paymentRecords.map((p) => p.id).toSet(),
          detail.paymentRecords.map((p) => p.id).toSet());
      expect(atomicDetail.voidedPaymentRecords.map((p) => p.id).toSet(),
          {firstVolumePayment, lastVolumePayment});
      expect(atomicDetail.paidCents, 1203);
      final atomicHistory = atomicDetail.voidedPaymentRecords.singleWhere(
          (p) => p.id == firstVolumePayment);
      expect(atomicHistory.allocations!.length, 1205);
      expect(atomicHistory.allocations!.map((a) => a.passengerId).toSet(),
          historical.allocations!.map((a) => a.passengerId).toSet());
      expect(atomicHistory.allocations!.every((a) => a.dayId == day && a.amountCents == 1), isTrue);
      expect(relation(bigSnapshot, 'links').length, 1206);
      expect(relation(bigSnapshot, 'payments').length, 1205);
      expect(relation(bigSnapshot, 'passengers').length, 1206);
      final actualDays = int.parse(await _sql("SELECT count(*) FROM public.passenger_days pd "
          "JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id "
          "WHERE ep.event_id='$event'"));
      expect(actualDays, greaterThan(1000));
      expect(relation(bigSnapshot, 'passenger_days').length, actualDays);
      final listSnapshot = (await snapshot(financialEvent))!;
      final atomicList = await decode(listSnapshot, financialEvent);
      expect(atomicList.map((g) => g.id), repoList.map((g) => g.id));
      expect(atomicList.singleWhere((g) => g.id == lastPassage).paidCents, 6000);
      expect(relation(listSnapshot, 'totals').length, 1205);
      final cancelSnapshot = (await snapshot(financialEvent, root: cancelledId))!;
      expect((await decode(cancelSnapshot, financialEvent, root: cancelledId))
          .single.voidedPaymentRecords.single.id, cancelledPayment);
      for (final request in [(event, passage), (financialEvent, null)]) {
        await expectLater(snapshot(request.$1, root: request.$2, limit: 1000),
            throwsA(isA<PostgrestException>().having((e) => e.code, 'code', '54000')));
      }
      expect(await snapshot(event, root: passage, environment: _otherCongregation), isNull);
      expect(await snapshot(financialEvent, root: 'e44f0000-0000-4000-8000-000000000099'), isNull);
      try {
        await _sql("UPDATE public.congregation_members SET role='MEMBER' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'");
        expect(await snapshot(event, root: passage), isNull);
        expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession), stamp);
      } finally {
        await _sql("UPDATE public.congregation_members SET role='ADMIN' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'");
      }
      final anonClient = SupabaseClient(_url, key, authOptions: AuthClientOptions(
          authFlowType: AuthFlowType.pkce, pkceAsyncStorage: _MemoryPkceStorage()));
      try {
        await expectLater(anonClient.rpc('r42c2_ci_financial_snapshot', params: {
          'p_environment_id': _congregation, 'p_event_id': event,
          'p_passage_id': passage,
        }), throwsA(isA<PostgrestException>()));
      } finally {
        await anonClient.dispose();
      }
      stdout.writeln('PASS: R4.2-C2A atomic candidate volume, cancelled history, overflow and authorization');

      // Real concurrency with a deterministic advisory-lock barrier.
      // Only the diagnostic wrapper holds a lock; the candidate is read-only.
      final legacyId = receipt['payment_id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(legacyId), isTrue);
      await _sql("UPDATE public.payments SET notes='R42C2 baseline' WHERE id='$legacyId'");
      final baseline = (await snapshot(financialEvent, root: lastPassage))!;
      final holder = await Process.start('psql', [
        '-XAtq', '-w', '-h', '127.0.0.1', '-p', '54322', '-U', 'postgres',
        '-d', 'postgres', '-v', 'ON_ERROR_STOP=1',
      ], environment: {'PGPASSWORD': 'postgres'});
      final output = StreamIterator(holder.stdout.transform(utf8.decoder)
          .transform(const LineSplitter()));
      final stderrDone = holder.stderr.drain<void>();
      late final Future<Object?> pending;
      try {
        holder.stdin.writeln("SELECT pg_advisory_lock(4242, 20261209); SELECT 'R42C2_LOCK_HELD';");
        await holder.stdin.flush();
        var held = false;
        for (var i = 0; i < 3; i++) {
          if (!await output.moveNext().timeout(const Duration(seconds: 3))) break;
          if (output.current == 'R42C2_LOCK_HELD') { held = true; break; }
        }
        expect(held, isTrue);
        pending = client.rpc('r42c2_ci_snapshot_barrier', params: {
          'p_environment_id': _congregation, 'p_event_id': financialEvent,
          'p_passage_id': lastPassage,
        }).timeout(const Duration(seconds: 12)).then<Object?>(
            (value) => value, onError: (Object error, StackTrace _) => error);
        final deadline = Stopwatch()..start();
        var blocked = false;
        while (deadline.elapsed < const Duration(seconds: 4)) {
          if (await _sql("SELECT count(*) FROM pg_catalog.pg_locks "
              "WHERE locktype='advisory' AND classid=4242 AND objid=20261209 "
              "AND objsubid=2 AND NOT granted") == '1') {
            blocked = true; break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 40));
        }
        expect(blocked, isTrue);
        // Two separate commits A->B->A, while the original snapshot is held.
        await _sql("UPDATE public.payments SET notes='R42C2 transient' WHERE id='$legacyId'");
        final mid = (await snapshot(financialEvent, root: lastPassage))!;
        expect(relation(mid, 'payments').singleWhere((p) => p['id'] == legacyId)['notes'],
            'R42C2 transient');
        await _sql("UPDATE public.payments SET notes='R42C2 baseline' WHERE id='$legacyId'");
        final added = await writer.rpc('record_payment', params: {
          'p_passage_id': lastPassage, 'p_amount_cents': 1,
          'p_payment_method': 'PIX', 'p_payment_date': '2026-12-04',
          'p_allocations_known': false, 'p_payer_name_snapshot': 'R42C2 synthetic payer',
        });
        expect(added is Map && added['success'] == true, isTrue);
      } finally {
        // Releasing the session lock does not change any financial row.
        try {
          await holder.stdin.close();
          await holder.exitCode.timeout(const Duration(seconds: 5));
        } finally {
          holder.kill();
          await output.cancel();
          await stderrDone;
        }
      }
      final observed = await pending;
      expect(observed is Map, isTrue);
      final barrier = observed as Map;
      expect(barrier['before'], baseline);
      expect(barrier['after'], baseline);
      final fresh = (await snapshot(financialEvent, root: lastPassage))!;
      expect((await decode(fresh, financialEvent, root: lastPassage)).single.paidCents, 6001);
      expect(relation(fresh, 'payments').singleWhere((p) => p['id'] == legacyId)['notes'],
          'R42C2 baseline');
      expect(relation(fresh, 'payments').length, relation(baseline, 'payments').length + 1);
      stdout.writeln('PASS: R4.2-C2A fixed snapshot across committed ABA and new payment, fresh snapshot exact');

      // C2B.1: the STABLE RPC can finish with its original authority
      // snapshot even after revocation commits. The existing operational
      // lease must validate in a new request before publishing decoded data.
      final guardedLease = OperationalReadLease(financialScope,
          eventId: financialEvent, financial: true);
      var decodedBeforeValidation = false;
      Future<List<PassageGroup>> guardedRead(
          Future<Map<String, dynamic>?> Function() load) =>
          guardedLease.read(() async {
            final data = await load();
            if (data == null) throw StateError('Snapshot indisponivel.');
            final groups = await decode(data, financialEvent, root: lastPassage);
            decodedBeforeValidation = true;
            return groups;
          }).timeout(const Duration(seconds: 20));

      var stalePayloadReceived = false;
      var published = false;
      Future<Object?>? guardedPending;
      final revocationHolder = await Process.start('psql', [
        '-XAtq', '-w', '-h', '127.0.0.1', '-p', '54322', '-U', 'postgres',
        '-d', 'postgres', '-v', 'ON_ERROR_STOP=1',
      ], environment: {'PGPASSWORD': 'postgres'});
      final revocationOutput = StreamIterator(revocationHolder.stdout
          .transform(utf8.decoder).transform(const LineSplitter()));
      final revocationStderr = revocationHolder.stderr.drain<void>();
      try {
        try {
          revocationHolder.stdin.writeln(
              "SELECT pg_advisory_lock(4242, 20261209); SELECT 'R42C2B_LOCK_HELD';");
          await revocationHolder.stdin.flush();
          var held = false;
          for (var i = 0; i < 3; i++) {
            if (!await revocationOutput.moveNext()
                .timeout(const Duration(seconds: 3))) break;
            if (revocationOutput.current == 'R42C2B_LOCK_HELD') {
              held = true;
              break;
            }
          }
          expect(held, isTrue);
          guardedPending = guardedRead(() async {
            final raw = await client.rpc('r42c2_ci_snapshot_barrier', params: {
              'p_environment_id': _congregation, 'p_event_id': financialEvent,
              'p_passage_id': lastPassage,
            }).timeout(const Duration(seconds: 12));
            expect(raw is Map, isTrue);
            final stale = raw as Map;
            expect(stale['before'], fresh);
            expect(stale['after'], fresh);
            stalePayloadReceived = true;
            return Map<String, dynamic>.from(stale['after'] as Map);
          }).then<Object?>((value) {
            published = true;
            return value;
          }, onError: (Object error, StackTrace _) => error);

          final deadline = Stopwatch()..start();
          var blocked = false;
          while (deadline.elapsed < const Duration(seconds: 4)) {
            if (await _sql("SELECT count(*) FROM pg_catalog.pg_locks "
                "WHERE locktype='advisory' AND classid=4242 AND objid=20261209 "
                "AND objsubid=2 AND NOT granted") == '1') {
              blocked = true;
              break;
            }
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
          expect(blocked, isTrue);
          await _sql("UPDATE public.congregation_members SET role='MEMBER' "
              "WHERE congregation_id='$_congregation' AND user_id='$user'");
          expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession), stamp);
          await expectLater(financialScope.requireFinance(financialEvent),
              throwsStateError);
          expect(await snapshot(financialEvent, root: lastPassage), isNull);
        } finally {
          try {
            await revocationHolder.stdin.close();
            await revocationHolder.exitCode.timeout(const Duration(seconds: 5));
          } finally {
            revocationHolder.kill();
            await revocationOutput.cancel();
            await revocationStderr;
          }
        }
        expect(guardedPending, isNotNull);
        expect(await guardedPending, isA<StateError>());
        expect(stalePayloadReceived, isTrue);
        expect(decodedBeforeValidation, isTrue);
        expect(published, isFalse);
        expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession), stamp);
      } finally {
        guardedLease.dispose();
        // Dispose before restoring authority, even on assertion failure or
        // timeout. A late underlying request cannot pass the disposed lease.
        if (guardedPending != null) await guardedPending;
        await _sql("UPDATE public.congregation_members SET role='ADMIN' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'");
      }
      final sharedRecovered = await readAuthorizedFinancialSnapshot(
          financialScope, financialEvent, passageId: lastPassage,
          load: () => snapshot(financialEvent, root: lastPassage));
      expect(sharedRecovered.groups.single.paidCents, 6001);
      expect(sharedRecovered.totals.single.paidCents, 6001);
      expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession), stamp);
      stdout.writeln('PASS: R4.2-C2B shared reader recovered graph and totals from one authorized snapshot');
      stdout.writeln('PASS: R4.2-C2B revoked during snapshot, stale payload denied by lease, fresh authorized read recovered');

      // C2B.3: independent disposable paged transport, not app routing.
      Future<dynamic> openPaged(String eventId, {String? root,
          String environment = _congregation}) async {
        final timer = Stopwatch()..start();
        final mode = root == null ? 'event' : 'targeted';
        try {
          final result = await client.rpc('sct_financial_snapshot_open', params: {
            'p_environment_id': environment, 'p_event_id': eventId, 'p_passage_id': root,
          }).timeout(const Duration(seconds: 20));
          stdout.writeln('R42C2B_OPEN mode=$mode outcome=${result == null ? 'denied' : 'response'} elapsed_ms=${timer.elapsedMilliseconds}');
          return result;
        } catch (error) {
          stdout.writeln('R42C2B_OPEN mode=$mode outcome=error ${_safeError(error)} elapsed_ms=${timer.elapsedMilliseconds}');
          rethrow;
        } finally {
          timer.stop();
        }
      }
      Future<dynamic> readPaged(SupabaseClient source, String sid, int after,
          {String environment = _congregation, String eventId = financialEvent}) =>
          source.rpc('sct_financial_snapshot_read', params: {
            'p_snapshot_id': sid, 'p_environment_id': environment,
            'p_event_id': eventId, 'p_after': after,
          }).timeout(const Duration(seconds: 10));
      Future<dynamic> closePaged(String sid, {String eventId = financialEvent}) =>
          client.rpc('sct_financial_snapshot_close', params: {
        'p_snapshot_id': sid, 'p_environment_id': _congregation, 'p_event_id': eventId,
      }).timeout(const Duration(seconds: 10));
      Future<void> awaitPurged(String id) async {
        expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(id), isTrue);
        final deadline = DateTime.now().add(const Duration(seconds: 15));
        do {
          final remaining = await _sql("SELECT count(*) FROM sct_financial_snapshot_private.snapshots WHERE id='$id'");
          if (remaining == '0') {
            expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.rows WHERE snapshot_id='$id'"), '0');
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 250));
        } while (DateTime.now().isBefore(deadline));
        fail('Disposable automatic snapshot purge did not complete');
      }
      // Direct SQL cannot bypass the fixed RPCs even in the private schema.
      for (final relationName in ['snapshots', 'rows', 'authority_generation', 'environment_generation']) {
        await expectLater(_sql("BEGIN; SET LOCAL ROLE authenticated; "
            "SELECT count(*) FROM sct_financial_snapshot_private.$relationName; ROLLBACK;"),
            throwsA(isA<_FixtureSqlFailure>().having((e) => e.state, 'state', '42501')));
      }
      await expectLater(_sql("BEGIN; SET LOCAL ROLE authenticated; "
          "DELETE FROM sct_financial_snapshot_private.rows; ROLLBACK;"),
          throwsA(isA<_FixtureSqlFailure>().having((e) => e.state, 'state', '42501')));
      await expectLater(_sql("BEGIN; SET LOCAL ROLE authenticated; "
          "SELECT sct_financial_snapshot_private.purge_stale(); ROLLBACK;"),
          throwsA(isA<_FixtureSqlFailure>().having((e) => e.state, 'state', '42501')));
      stdout.writeln('PASS: R4.2-C2B private staging direct authenticated SQL denied and fixed RPC ACLs installed');
      expect(await openPaged(financialEvent, environment: _otherCongregation), isNull);
      final manifest = Map<String, dynamic>.from(await openPaged(financialEvent) as Map);
      final sid = manifest['id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(sid), isTrue);
      expect(manifest['environment_id'], _congregation);
      expect(manifest['event_id'], financialEvent);
      expect(manifest['passage_id'], isNull);
      // Use the actual signed session identity only in a disposable SQL
      // fixture. Repeatable read must not defeat fresh authority checks.
      final releaseClaims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(
          client.auth.currentSession!.accessToken.split('.')[1])))) as Map;
      final releaseSession = releaseClaims['session_id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(releaseSession),isTrue);
      for (final isolation in ['REPEATABLE READ','SERIALIZABLE']) {
        final denied = await _sql("BEGIN ISOLATION LEVEL $isolation; SET LOCAL ROLE authenticated; "
          "SET LOCAL request.jwt.claim.sub='$user'; "
          "SET LOCAL request.jwt.claims='{\"sub\":\"$user\",\"role\":\"authenticated\",\"session_id\":\"$releaseSession\"}'; "
          "SELECT (public.sct_financial_snapshot_open('$_congregation','$financialEvent','$lastPassage') IS NULL)::int "
          "|| ':' || (public.sct_financial_snapshot_read('$sid','$_congregation','$financialEvent',0) IS NULL)::int "
          "|| ':' || (NOT public.sct_financial_snapshot_close('$sid','$_congregation','$financialEvent'))::int; ROLLBACK;");
        expect(denied,'1:1:1');
      }
      expect(await readPaged(client,sid,0),isNotNull);
      stdout.writeln('PASS: R4.2 release stable RPC contract denies non-read-committed sessions and preserves valid snapshot');
      final counts = Map<String, dynamic>.from(manifest['counts'] as Map);
      final rowCount = manifest['count'] as int;
      final verifier = FinancialSnapshotPageVerifier(manifest,
          environmentId: _congregation, eventId: financialEvent);
      expect(rowCount, greaterThan(5000));
      expect(counts['passages'], 1205);
      expect(counts['totals'], 1205);
      expect(await readPaged(writer, sid, 0), isNull);
      expect(await readPaged(client, sid, 0, environment: _otherCongregation), isNull);
      expect(await readPaged(client, sid, 0, eventId: _otherEvent), isNull);
      var authorityChanged = false;
      try {
        final first = Map<String, dynamic>.from(await readPaged(client, sid, 0) as Map);
        expect(first['count'], 100);
        expect(first['last'], 100);
        expect(await readPaged(client, sid, 0), first);
        final altered = '${first['payload']} ';
        expect(() => verifier.accept({...first, 'payload': altered}), throwsFormatException);
        expect(() => verifier.accept({...first, 'payload': altered,
          'sha256': sha256.convert(utf8.encode(altered)).toString()}), throwsFormatException);
        expect(() => verifier.accept({...first, 'after': 100}), throwsFormatException);
        expect(() => verifier.accept({...first, 'count': 99}), throwsFormatException);
        // Commit a new payment after capture, before the remaining pages.
        final changed = await writer.rpc('record_payment', params: {
          'p_passage_id': lastPassage, 'p_amount_cents': 1,
          'p_payment_method': 'PIX', 'p_payment_date': '2026-12-04',
          'p_allocations_known': false, 'p_payer_name_snapshot': 'R42 paged synthetic',
        });
        expect(changed is Map && changed['success'] == true, isTrue);
        final reconstructed = <String, dynamic>{
          for (final kind in counts.keys) if (kind != 'event') kind: <Map<String, dynamic>>[],
        };
        final observed = <String, int>{for (final kind in counts.keys) kind: 0};
        final identities = <String>{};
        var cursor = 0;
        while (cursor < rowCount) {
          final page = Map<String, dynamic>.from(await readPaged(client, sid, cursor) as Map);
          expect(page['id'], sid);
          expect(page['after'], cursor);
          final entries = verifier.accept(page);
          expect(entries, isNotEmpty);
          expect(entries.length, lessThanOrEqualTo(100));
          expect(page['count'], entries.length);
          for (final raw in entries) {
            final entry = Map<String, dynamic>.from(raw as Map);
            expect(entry['ordinal'], ++cursor);
            final kind = entry['kind'] as String;
            expect(observed.containsKey(kind), isTrue);
            expect(identities.add('$kind:${entry['row_id']}'), isTrue);
            observed[kind] = observed[kind]! + 1;
            final body = Map<String, dynamic>.from(entry['body'] as Map);
            expect(body[kind == 'totals' ? 'passage_id' : 'id'], entry['row_id']);
            if (kind == 'event') {
              reconstructed[kind] = body;
            } else {
              (reconstructed[kind] as List<Map<String, dynamic>>).add(body);
            }
          }
          expect(page['last'], cursor);
        }
        expect(cursor, rowCount);
        expect(observed, counts);
        final end = Map<String, dynamic>.from(await readPaged(client, sid, cursor) as Map);
        expect(end['count'], 0);
        expect(end['last'], cursor);
        expect(verifier.finished, isFalse);
        expect(verifier.accept(end), isEmpty);
        expect(verifier.finished, isTrue);
        expect(() => verifier.accept(end), throwsFormatException);
        stdout.writeln('PASS: R4.2-C2B consumer SHA256 manifest commitments, tampering and terminal page verified');
        final consistent = await decodeTransactionalFinancialSnapshot(reconstructed,
            environmentId: _congregation, eventId: financialEvent, checkScope: financialScope.check);
        expect(consistent.groups.singleWhere((g) => g.id == lastPassage).paidCents, 6001);
        expect(consistent.totals.singleWhere((t) => t.passageId == lastPassage).paidCents, 6001);
        expect((await snapshot(financialEvent, root: lastPassage))!['totals'].single['total_paid_cents'], 6002);
        await _sql("UPDATE public.congregation_members SET role='MEMBER' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'");
        authorityChanged = true;
        try {
          expect(await readPaged(client, sid, 0), isNull);
          expect(await openPaged(financialEvent), isNull);
          expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession), stamp);
        } finally {
          await _sql("UPDATE public.congregation_members SET role='ADMIN' "
              "WHERE congregation_id='$_congregation' AND user_id='$user'");
        }
      } finally {
        expect(await closePaged(sid), !authorityChanged);
      }
      expect(await readPaged(client, sid, 0), isNull);
      await awaitPurged(sid);
      // No reader sees the intermediate denied authority. Rollback must
      // preserve the lease; committed revoke/regrant must not revive it.
      final aba = Map<String, dynamic>.from(await openPaged(financialEvent, root: lastPassage) as Map);
      final abaSid = aba['id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(abaSid), isTrue);
      final beforeGeneration = int.parse(await _sql("SELECT generation FROM sct_financial_snapshot_private.environment_generation WHERE environment_id='$_congregation'"));
      await _sql("BEGIN; UPDATE public.congregation_members SET role='MEMBER' "
          "WHERE congregation_id='$_congregation' AND user_id='$user'; ROLLBACK;");
      expect(await _sql("SELECT generation FROM sct_financial_snapshot_private.environment_generation WHERE environment_id='$_congregation'"), '$beforeGeneration');
      expect(await readPaged(client, abaSid, 0), isNotNull);
      await _sql("UPDATE public.congregation_members SET role='MEMBER' "
          "WHERE congregation_id='$_congregation' AND user_id='$user'");
      await _sql("UPDATE public.congregation_members SET role='ADMIN' "
          "WHERE congregation_id='$_congregation' AND user_id='$user'");
      expect(int.parse(await _sql("SELECT generation FROM sct_financial_snapshot_private.environment_generation WHERE environment_id='$_congregation'")),
          greaterThanOrEqualTo(beforeGeneration + 2));
      await financialScope.requireFinance(financialEvent);
      expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession), stamp);
      expect(await readPaged(client, abaSid, 0), isNull);
      expect(await closePaged(abaSid), isFalse);
      await awaitPurged(abaSid);
      stdout.writeln('PASS: R4.2-C2B durable committed revoke regrant denies stale snapshot while rolled-back authority preserves it');
      final expiring = Map<String, dynamic>.from(await openPaged(financialEvent, root: lastPassage) as Map);
      final expiryId = expiring['id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(expiryId), isTrue);
      // Fixture-only expiry. Native pg_cron, not the test or an authenticated
      // request, must purge the rows and free the capacity slot.
      final expiredSlot = int.parse(await _sql("SELECT capacity_slot FROM sct_financial_snapshot_private.snapshots WHERE id='$expiryId'"));
      expect(expiredSlot,inInclusiveRange(1,8));
      await _sql("UPDATE sct_financial_snapshot_private.snapshots SET expires_at=clock_timestamp()-interval '1 second' WHERE id='$expiryId'");
      expect(await readPaged(client, expiryId, 0), isNull);
      await awaitPurged(expiryId);
      expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.snapshots WHERE capacity_slot=$expiredSlot"),'0');
      final freshAfterExpiry = Map<String,dynamic>.from(await openPaged(financialEvent,root:lastPassage) as Map);
      final freshAfterExpiryId = freshAfterExpiry['id'] as String;
      expect(freshAfterExpiryId,isNot(expiryId));
      expect(await readPaged(client,freshAfterExpiryId,0),isNotNull);
      expect(await closePaged(freshAfterExpiryId),isTrue);
      stdout.writeln('PASS: R4.2-C2I expired snapshot releases slot through independent maintenance and fresh read succeeds');
      stdout.writeln('PASS: R4.2-C2B automatic disposable cleanup cascades expired and authority-invalidated snapshots');
      stdout.writeln('PASS: R4.2-C2B paged snapshot manifest, committed change, isolation, expiry and cleanup verified');

      // C2B.3 volume: extend the earlier disposable R41 event only after
      // its existing assertions passed. Keep every financial trigger active.
      // 4000 new payments, four with 1205 destinations each, and the two
      // historical voided receipts remain intact.
      String extraPaymentId(int n) =>
          'e4500000-0000-4000-8000-${n.toString().padLeft(12, '0')}';
      await _sql("""
        BEGIN;
        INSERT INTO public.payments(id,passage_id,amount_cents,payment_method,
          registered_by,payment_date,allocations_known,payer_name_snapshot)
        SELECT ('e4500000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
          '$passage',CASE WHEN n<=4 THEN 1205 ELSE 1 END,'PIX',
          '$user','2026-12-04',n<=4,'R42C2B volume synthetic payer'
        FROM generate_series(1,4000) AS n;
        INSERT INTO public.payment_allocations(payment_id,passenger_day_id,
          amount_cents,passenger_name_snapshot,event_date_snapshot,created_by)
        SELECT ('e4500000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
          pd.id,1,ep.full_name_snapshot,ed.event_date,'$user'
        FROM generate_series(1,4) AS n
        CROSS JOIN public.event_passengers ep
        JOIN public.passenger_days pd ON pd.event_passenger_id=ep.id
        JOIN public.event_days ed ON ed.id=pd.event_day_id
        WHERE ep.event_id='$event' AND ep.status='ACTIVE' AND ed.id='$day';
        COMMIT;
      """);
      // Independent owner-side oracle over real source rows, not the staging
      // tables or manifest. Only synthetic fixture IDs enter this comparison.
      final paymentIds = (jsonDecode(await _sql("SELECT jsonb_agg(id ORDER BY id) "
          "FROM public.payments WHERE passage_id='$passage'")) as List).cast<String>();
      final allocationIds = (jsonDecode(await _sql("SELECT jsonb_agg(a.id ORDER BY a.id) "
          "FROM public.payment_allocations a JOIN public.payments p ON p.id=a.payment_id "
          "WHERE p.passage_id='$passage'")) as List).cast<String>();
      expect(paymentIds.length, 5205);
      expect(allocationIds.length, 6026);
      expect(await _sql("SELECT sum(amount_cents) FROM public.payments "
          "WHERE passage_id='$passage' AND status='ACTIVE'"), '10019');
      await expectLater(snapshot(event, root: passage),
          throwsA(isA<PostgrestException>().having((e) => e.code, 'code', '54000')));
      // The existing independent security-invoker summary remains the
      // reference for the new set-based snapshot totals. Owner fixture is
      // quiescent during comparison; never derive this oracle from staging.
      Future<List<dynamic>> summaryOracle(String eid, {String? root}) async {
        final filter = root == null ? "passage_status<>'CANCELLED'" : "passage_id='$root'";
        return jsonDecode(await _sql("SELECT COALESCE(jsonb_agg(jsonb_build_array("
            "passage_id,total_expected_cents,total_paid_cents) ORDER BY passage_id),'[]'::jsonb) "
            "FROM public.passage_financial_summary WHERE event_id='$eid' AND $filter")) as List;
      }
      List<List<dynamic>> snapshotTotalsOracle(TransactionalFinancialRead value) =>
          value.totals.map((t) => <dynamic>[t.passageId,t.expectedCents,t.paidCents]).toList();
      // Owner-only aggregate measurement; never emit payload or IDs.
      Future<void> measureStaging(String id, String scenario, int expectedRows) async {
        expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(id),isTrue);
        final raw = await _sql("SELECT count(*)||':'||COALESCE(sum(octet_length(body::text)),0)||':'||"
            "COALESCE(max(octet_length(body::text)),0)||':'||"
            "(pg_total_relation_size('sct_financial_snapshot_private.rows')+"
            "pg_total_relation_size('sct_financial_snapshot_private.snapshots')+"
            "pg_total_relation_size('sct_financial_snapshot_private.capacity_slots')) "
            "FROM sct_financial_snapshot_private.rows WHERE snapshot_id='$id'");
        final counts = raw.split(':').map(int.parse).toList();
        expect(counts,hasLength(4));
        expect(counts[0],expectedRows);
        expect(counts[1],inInclusiveRange(1,33554432));
        expect(counts[2],inInclusiveRange(1,65536));
        expect(counts[3],greaterThan(0));
        stdout.writeln('R42C2M_STORAGE scenario=$scenario rows=${counts[0]} '
            'body_bytes=${counts[1]} max_row_bytes=${counts[2]} relation_bytes=${counts[3]}');
      }
      final expectedVolumeTotals = await summaryOracle(event, root: passage);
      final volumeManifest = Map<String, dynamic>.from(
          await openPaged(event, root: passage) as Map);
      final volumeSid = volumeManifest['id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(volumeSid), isTrue);
      try {
        final volumeVerifier = FinancialSnapshotPageVerifier(volumeManifest,
            environmentId: _congregation, eventId: event, passageId: passage);
        final volumeCounts = Map<String, dynamic>.from(volumeManifest['counts'] as Map);
        expect(volumeCounts['payments'], paymentIds.length);
        expect(volumeCounts['allocations'], allocationIds.length);
        expect(volumeCounts['passages'], 1);
        expect(volumeCounts['links'], 1206);
        expect(volumeCounts['passengers'], 1206);
        expect(volumeCounts['passenger_days'], actualDays);
        expect(volumeCounts['totals'], 1);
        final volumeData = <String, dynamic>{
          for (final kind in volumeCounts.keys)
            if (kind != 'event') kind: <Map<String, dynamic>>[],
        };
        final volumeObserved = <String, int>{for (final kind in volumeCounts.keys) kind: 0};
        final seen = <String>{};
        var volumeCursor = 0;
        final timer = Stopwatch()..start();
        while (volumeCursor < volumeVerifier.rowCount) {
          final response = Map<String, dynamic>.from(
              await readPaged(client, volumeSid, volumeCursor, eventId: event) as Map);
          final entries = volumeVerifier.accept(response);
          expect(entries, isNotEmpty);
          for (final raw in entries) {
            final entry = Map<String, dynamic>.from(raw as Map);
            expect(entry['ordinal'], ++volumeCursor);
            final kind = entry['kind'] as String;
            expect(seen.add('$kind:${entry['row_id']}'), isTrue);
            volumeObserved[kind] = volumeObserved[kind]! + 1;
            final body = Map<String, dynamic>.from(entry['body'] as Map);
            if (kind == 'event') {
              volumeData[kind] = body;
            } else {
              (volumeData[kind] as List<Map<String, dynamic>>).add(body);
            }
          }
          expect(response['last'], volumeCursor);
        }
        final terminal = Map<String, dynamic>.from(
            await readPaged(client, volumeSid, volumeCursor, eventId: event) as Map);
        expect(volumeVerifier.accept(terminal), isEmpty);
        expect(volumeVerifier.finished, isTrue);
        expect(volumeObserved, volumeCounts);
        expect(relation(volumeData, 'payments').map((r) => r['id']).toList(), paymentIds);
        expect(relation(volumeData, 'allocations').map((r) => r['id']).toList(), allocationIds);
        final volumeRead = await decodeTransactionalFinancialSnapshot(volumeData,
            environmentId: _congregation, eventId: event, passageId: passage,
            checkScope: financialScope.check);
        final volumeGroup = volumeRead.groups.single;
        expect(volumeGroup.paidCents, 10019);
        expect(volumeRead.totals.single.paidCents, 10019);
        expect(snapshotTotalsOracle(volumeRead), expectedVolumeTotals);
        expect(volumeGroup.paymentRecords.length, 5203);
        expect(volumeGroup.voidedPaymentRecords.map((p) => p.id).toSet(),
            {firstVolumePayment, lastVolumePayment});
        expect(volumeGroup.voidedPaymentRecords.singleWhere(
            (p) => p.id == firstVolumePayment).allocatedCents, 1205);
        final expectedDestinations = List.generate(1205, (i) => passengerId(i + 1)).toSet();
        for (var n = 1; n <= 4; n++) {
          final p = volumeGroup.paymentRecords.singleWhere((p) => p.id == extraPaymentId(n));
          expect(p.allocatedCents, 1205);
          expect(p.allocations!.length, 1205);
          expect(p.allocations!.map((a) => a.passengerId).toSet(), expectedDestinations);
          expect(p.allocations!.every((a) => a.dayId == day && a.amountCents == 1), isTrue);
        }
        await financialScope.requireFinance(event);
        timer.stop();
        stdout.writeln('R42C2B_VOLUME payments=5205 allocations=6026 '
            'rows=$volumeCursor pages=${(volumeCursor + 99) ~/ 100} '
            'read_decode_ms=${timer.elapsedMilliseconds}');
        await measureStaging(volumeSid,'payment_volume',volumeCursor);
      } finally {
        expect(await closePaged(volumeSid, eventId: event), isTrue);
      }
      expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.rows WHERE snapshot_id='$volumeSid'"), '0');
      expect(await readPaged(client, volumeSid, 0, eventId: event), isNull);
      stdout.writeln('PASS: R4.2-C2B real per-relation volume 5205 payments 6026 allocations exact identities cents history and cleanup');

      // Extend the separate financial event, not the already verified R41
      // passage. All 5001 active roots have exactly one traveler and day.
      await _sql("""
        BEGIN;
        INSERT INTO public.people(id,congregation_id,full_name,normalized_name)
        SELECT ('e4510000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
          '$_congregation','R42C2B root synthetic ' || n,'r42c2b root synthetic ' || n
        FROM generate_series(1206,5001) AS n;
        INSERT INTO public.event_passengers(id,event_id,person_id,full_name_snapshot,category)
        SELECT ('e4470000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
          '$financialEvent',('e4510000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
          'R42C2B root synthetic ' || n,'ADULT'
        FROM generate_series(1206,5001) AS n;
        INSERT INTO public.passages(id,event_id,buyer_person_id,buyer_name_snapshot,created_by)
        SELECT ('e4450000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
          '$financialEvent',('e4510000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
          'R42C2B root synthetic buyer','$user'
        FROM generate_series(1206,5001) AS n;
        INSERT INTO public.passage_passengers(passage_id,event_passenger_id)
        SELECT replace(ep.id::text,'e4470000','e4450000')::uuid,ep.id
        FROM public.event_passengers ep WHERE ep.event_id='$financialEvent'
          AND ep.id >= 'e4470000-0000-4000-8000-000000001206';
        INSERT INTO public.passenger_days(event_passenger_id,event_day_id)
        SELECT ep.id,'$financialDay'
        FROM public.event_passengers ep WHERE ep.event_id='$financialEvent'
          AND ep.id >= 'e4470000-0000-4000-8000-000000001206';
        COMMIT;
      """);
      final rootOracle = <String, List<String>>{};
      final rootQueries = <String, String>{
        'passages': "SELECT p.id FROM public.passages p WHERE p.event_id='$financialEvent' AND p.status<>'CANCELLED'",
        'links': "SELECT l.id FROM public.passage_passengers l JOIN public.passages p ON p.id=l.passage_id WHERE p.event_id='$financialEvent' AND p.status<>'CANCELLED'",
        'passengers': "SELECT l.event_passenger_id AS id FROM public.passage_passengers l JOIN public.passages p ON p.id=l.passage_id WHERE p.event_id='$financialEvent' AND p.status<>'CANCELLED'",
        'passenger_days': "SELECT d.id FROM public.passenger_days d JOIN public.passage_passengers l ON l.event_passenger_id=d.event_passenger_id JOIN public.passages p ON p.id=l.passage_id WHERE p.event_id='$financialEvent' AND p.status<>'CANCELLED'",
        'totals': "SELECT passage_id AS id FROM public.passage_financial_summary WHERE event_id='$financialEvent' AND passage_status<>'CANCELLED'",
      };
      for (final entry in rootQueries.entries) {
        final ids = (jsonDecode(await _sql(
            "SELECT jsonb_agg(id ORDER BY id) FROM (${entry.value}) q")) as List).cast<String>();
        expect(ids.length, 5001);
        expect(ids.toSet().length, 5001);
        rootOracle[entry.key] = ids;
      }
      // An over-limit event must be rejected before the expensive C2A
      // projection, not by a statement cancellation. Unauthorized contexts
      // must still return null rather than disclose that the limit is exceeded.
      expect(await snapshot(financialEvent, environment: _otherCongregation), isNull);
      final rootOverflowClock = Stopwatch()..start();
      try {
        await snapshot(financialEvent);
        fail('R42C2A expected root overflow rejection');
      } on PostgrestException catch (error) {
        stdout.writeln('R42C2A_ROOT_OVERFLOW ${_safeError(error)} elapsed_ms=${rootOverflowClock.elapsedMilliseconds}');
        expect(error.code, '54000');
        expect(error.message, 'R42C2_SNAPSHOT_ROW_LIMIT');
        expect(error.details, 'R42C2_ROOT_LIMIT');
      } finally {
        rootOverflowClock.stop();
      }
      stdout.writeln('PASS: R4.2-C2A early root overflow 5001 rejected under original RLS before financial projection');
      await financialScope.requireFinance(financialEvent);
      final expectedRootTotals = await summaryOracle(financialEvent);
      expect(expectedRootTotals.length,5001);
      // Compare both the normal API path (original predicate) and the private
      // executor role (set predicate) to the original independent oracle.
      // Owner-side oracle uses original parent authorization functions with
      // the exact JWT subject, but does not derive expected IDs from staging.
      Future<void> verifySourcePolicyParity(SupabaseClient source, String uid) async {
        expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(uid),isTrue);
        for (final entry in <String,String>{
          'passage_passengers': "SELECT l.id FROM public.passage_passengers l JOIN public.passages p ON p.id=l.passage_id "
              "WHERE p.event_id='$financialEvent' AND (public.is_event_coordinator(p.event_id) "
              "OR public.has_event_permission(p.event_id,'view_financial_data'))",
          'passenger_days': "SELECT d.id FROM public.passenger_days d JOIN public.event_passengers ep ON ep.id=d.event_passenger_id "
              "WHERE ep.event_id='$financialEvent' AND public.is_event_member(ep.event_id)",
        }.entries) {
          final expected = (jsonDecode(await _sql("BEGIN; SET LOCAL request.jwt.claim.sub='$uid'; "
              "SET LOCAL request.jwt.claims='{\"sub\":\"$uid\",\"role\":\"authenticated\"}'; "
              "SELECT COALESCE(jsonb_agg(id ORDER BY id),'[]'::jsonb) FROM (${entry.value}) q; ROLLBACK;")) as List).cast<String>();
          // Check every independently known fixture ID, including forbidden
          // IDs, via real authenticated API requests. Bound the encoded URL
          // as well as the row count: 200 UUIDs can exceed gateway request
          // line limits after escaping. Use the graph reader's 100-ID batch
          // size; no fixture reduction, timeout change or privilege bypass.
          final fixtureIds = rootOracle[entry.key=='passage_passengers'?'links':'passenger_days']!;
          final actual = <String>[];
          final apiClock = Stopwatch()..start();
          const apiBatchSize = 100;
          for (var offset=0; offset<fixtureIds.length; offset+=apiBatchSize) {
            final end = offset+apiBatchSize<fixtureIds.length?offset+apiBatchSize:fixtureIds.length;
            final batch = fixtureIds.sublist(offset,end);
            expect(batch.every((id) => RegExp(r'^[0-9a-f-]{36}$').hasMatch(id)),isTrue);
            // Conservative bound includes encoded quotes and separators and
            // fixed path/query overhead; no raw URL or ID enters the logs.
            final encodedBound = batch.length*45+512;
            expect(encodedBound,lessThan(8192));
            try {
              final rows = await source.from(entry.key).select('id')
                  .inFilter('id',batch).order('id')
                  .timeout(const Duration(seconds: 8));
              expect(rows.length,lessThanOrEqualTo(batch.length));
              final batchSet = batch.toSet();
              expect(rows.every((row) => batchSet.contains(row['id'])),isTrue);
              actual.addAll(rows.map((r)=>r['id'] as String));
            } catch (error) {
              stdout.writeln('R42C2B_POLICY_API_FAILURE relation=${entry.key} offset=$offset batch=${batch.length} encoded_bound=$encodedBound ${_safeError(error)}');
              rethrow;
            }
          }
          actual.sort();
          apiClock.stop();
          final fixtureSet = fixtureIds.toSet();
          final expectedIds = expected.where(fixtureSet.contains).toList();
          expect(actual,expectedIds);
          // Direct role simulation is confined to disposable owner-side CI.
          // Query child IDs directly (no parent JOIN hiding unauthorized rows).
          // The executor is non-login, non-bypass and unreachable from API roles.
          final executorClock = Stopwatch()..start();
          final executorIds = <String>[];
          for (var offset=0; offset<fixtureIds.length; offset+=1000) {
            final end = offset+1000<fixtureIds.length?offset+1000:fixtureIds.length;
            final batch = fixtureIds.sublist(offset,end);
            expect(batch.every((id) => RegExp(r'^[0-9a-f-]{36}$').hasMatch(id)),isTrue);
            final literals = batch.map((id) => "'$id'::uuid").join(',');
            final rows = await _sql("BEGIN; SET LOCAL ROLE sct_financial_snapshot_executor; "
                "SET LOCAL statement_timeout='8s'; SET LOCAL request.jwt.claim.sub='$uid'; "
                "SET LOCAL request.jwt.claims='{\"sub\":\"$uid\",\"role\":\"authenticated\"}'; "
                "SELECT COALESCE(jsonb_agg(id ORDER BY id),'[]'::jsonb) FROM public.${entry.key} "
                "WHERE id = ANY (ARRAY[$literals]); ROLLBACK;");
            executorIds.addAll((jsonDecode(rows) as List).cast<String>());
          }
          executorClock.stop();
          executorIds.sort();
          expect(executorIds,expectedIds);
          stdout.writeln('R42C2B_POLICY relation=${entry.key} rows=${expectedIds.length} '
              'api_ms=${apiClock.elapsedMilliseconds} executor_ms=${executorClock.elapsedMilliseconds}');
        }
      }
      await verifySourcePolicyParity(client,user);
      // The same signed JWT must lose access on real membership revocation.
      await _sql("UPDATE public.congregation_members SET role='MEMBER' "
          "WHERE congregation_id='$_congregation' AND user_id='$user'");
      try {
        await verifySourcePolicyParity(client,user);
      } finally {
        await _sql("UPDATE public.congregation_members SET role='ADMIN' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'");
      }
      await financialScope.requireFinance(financialEvent);
      stdout.writeln('PASS: R4.2-C2B optimized source SELECT exact identity parity original predicates authorized and revoked');
      // Diagnose the real source access paths under the same non-bypass
      // executor role. Only fixed relation labels, timings and plan node
      // counts leave the disposable database; never emit raw EXPLAIN output.
      for (final entry in <String,String>{
        'roots': "SELECT p.id FROM public.passages p WHERE p.event_id='$financialEvent' AND p.status<>'CANCELLED'",
        'links': "SELECT l.id FROM public.passage_passengers l JOIN public.passages p ON p.id=l.passage_id WHERE p.event_id='$financialEvent' AND p.status<>'CANCELLED'",
        'passengers': "SELECT ep.id FROM public.event_passengers ep JOIN public.passage_passengers l ON l.event_passenger_id=ep.id JOIN public.passages p ON p.id=l.passage_id WHERE p.event_id='$financialEvent' AND ep.event_id='$financialEvent' AND p.status<>'CANCELLED'",
        'days': "SELECT d.id FROM public.passenger_days d JOIN public.event_passengers ep ON ep.id=d.event_passenger_id WHERE ep.event_id='$financialEvent'",
      }.entries) {
        final timer = Stopwatch()..start();
        try {
          final raw = await _sql("BEGIN; SET LOCAL ROLE sct_financial_snapshot_executor; "
              "SET LOCAL statement_timeout='8s'; SET LOCAL request.jwt.claim.sub='$user'; "
              "SET LOCAL request.jwt.claims='{\"sub\":\"$user\",\"role\":\"authenticated\"}'; "
              "EXPLAIN (ANALYZE, FORMAT JSON, TIMING OFF) ${entry.value}; ROLLBACK;");
          final result = (jsonDecode(raw) as List).single as Map;
          final jit = result['JIT'] as Map?;
          final jitTiming = jit?['Timing'] as Map?;
          final jitTotal = (jitTiming?['Total'] as num?) ?? 0;
          stdout.writeln('R42C2M_SOURCE_JIT relation=${entry.key} functions=${jit?['Functions'] ?? 0} total_ms=$jitTotal');
          var hashed = 0;
          var nested = 0;
          void inspect(Map node) {
            if ((node['Filter']?.toString() ?? '').contains('hashed SubPlan')) hashed++;
            if (node['Node Type'] == 'Nested Loop') nested++;
            for (final child in (node['Plans'] as List? ?? const [])) {
              inspect(child as Map);
            }
          }
          inspect(result['Plan'] as Map);
          stdout.writeln('R42C2B_SOURCE_PLAN relation=${entry.key} elapsed_ms=${timer.elapsedMilliseconds} execution_ms=${result['Execution Time']} hashed_filters=$hashed nested_loops=$nested');
        } catch (error) {
          // A diagnostic failure must not replace the mandatory full snapshot
          // gate. Keep the safe category and attempt the real capture below.
          final category = error is _FixtureSqlFailure ? error.state : _safeError(error);
          stdout.writeln('R42C2B_SOURCE_PLAN relation=${entry.key} outcome=error category=$category elapsed_ms=${timer.elapsedMilliseconds}');
        } finally {
          timer.stop();
        }
      }
      // Plan-only comparison of the exact versioned INSERT, including source
      // and staging RLS, with the real scope and isolated executor. No raw
      // EXPLAIN, query, IDs or JWT in logs. No execution of the prepared INSERT.
      final releaseSql = File('supabase/migrations/20261209192737_r42_financial_snapshot.sql').readAsStringSync();
      final startCapture = releaseSql.indexOf('  WITH ctx AS MATERIALIZED (');
      final endCapture = releaseSql.indexOf('FROM records ORDER BY k,id LIMIT 100001;', startCapture);
      expect(startCapture,greaterThanOrEqualTo(0));
      expect(endCapture,greaterThan(startCapture));
      final captureSql = releaseSql.substring(startCapture,
          endCapture + 'FROM records ORDER BY k,id LIMIT 100001;'.length)
          .replaceAll(RegExp(r'\bp_environment_id\b'),r'$1')
          .replaceAll(RegExp(r'\bp_event_id\b'),r'$2')
          .replaceAll(RegExp(r'\bp_passage_id\b'),r'$3')
          .replaceAll(RegExp(r'\bv_id\b'),r'$4');
      final jitSettings = await _sql("SELECT pg_catalog.current_setting('jit')||':'||"
          "pg_catalog.pg_jit_available()::text||':'||pg_catalog.current_setting('jit_above_cost')");
      expect(RegExp(r'^(on|off):(true|false):-?[0-9]+([.][0-9]+)?$').hasMatch(jitSettings),isTrue);
      stdout.writeln('R42C2M_JIT_SETTINGS configured:available:threshold=$jitSettings');
      for (final mode in ['force_generic_plan','force_custom_plan']) {
        for (final profile in ['baseline','disabled']) {
        final jitOverride = profile=='disabled' ? "SET LOCAL jit=off; " : '';
        final planJson = await _sql("BEGIN; SET LOCAL ROLE sct_financial_snapshot_executor; "
            "SET LOCAL statement_timeout='8s'; SET LOCAL plan_cache_mode='$mode'; $jitOverride"
            "SET LOCAL request.jwt.claim.sub='$user'; "
            "SET LOCAL request.jwt.claims='{\"sub\":\"$user\",\"role\":\"authenticated\"}'; "
            "PREPARE r42_capture(uuid,uuid,uuid,uuid) AS $captureSql "
            "EXPLAIN (FORMAT JSON) EXECUTE r42_capture('$_congregation','$financialEvent',"
            "NULL,'00000000-0000-4000-8000-000000000001'); ROLLBACK;");
        final planDocument = (jsonDecode(planJson) as List).single as Map;
        final plan = planDocument['Plan'] as Map;
        final jit = planDocument['JIT'] as Map?;
        final jitFunctions = (jit?['Functions'] as num?) ?? 0;
        if (profile=='disabled') expect(jitFunctions,0);
        var nested = 0;
        var hashes = 0;
        var nodes = 0;
        void walk(Map node) {
          nodes++;
          if (node['Node Type']=='Nested Loop') nested++;
          if (node['Node Type']=='Hash Join') hashes++;
          for (final child in (node['Plans'] as List? ?? const [])) {
            walk(child as Map);
          }
        }
        walk(plan);
        expect(nodes,greaterThan(0));
        final cost = plan['Total Cost'] as num;
        stdout.writeln('R42C2M_PLAN mode=$mode profile=$profile nodes=$nodes nested_loops=$nested hash_joins=$hashes cost=$cost jit_functions=$jitFunctions');
        }
      }
      Future<dynamic> openRootWithFailureDiagnostics() async {
        try {
          return await openPaged(financialEvent);
        } on PostgrestException catch (error) {
          if (error.code == '57014') {
            // Diagnose only after the real mandatory RPC has already failed.
            // Run the exact source projection without the staging INSERT, under
            // the same executor/subject and the unchanged 8s statement budget.
            // This is not a retry, fallback, or replacement acceptance gate.
            try {
              const insert = 'INSERT INTO sct_financial_snapshot_private.rows(snapshot_id,ordinal,kind,row_id,body)';
              expect(captureSql.split(insert).length,2);
              final projection = captureSql.replaceFirst(insert,'');
              final raw = await _sql("BEGIN; SET LOCAL ROLE sct_financial_snapshot_executor; "
                  "SET LOCAL statement_timeout='8s'; SET LOCAL request.jwt.claim.sub='$user'; "
                  "SET LOCAL request.jwt.claims='{\"sub\":\"$user\",\"role\":\"authenticated\"}'; "
                  "PREPARE r42_projection(uuid,uuid,uuid,uuid) AS $projection "
                  "EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON, TIMING OFF) EXECUTE r42_projection("
                  "'$_congregation','$financialEvent',NULL,'00000000-0000-4000-8000-000000000001'); ROLLBACK;");
              final document = (jsonDecode(raw) as List).single as Map;
              final plan = document['Plan'] as Map;
              final rows = plan['Actual Rows'] as num;
              final ms = document['Execution Time'] as num;
              final hits = (plan['Shared Hit Blocks'] as num?) ?? 0;
              final reads = (plan['Shared Read Blocks'] as num?) ?? 0;
              final tempReads = (plan['Temp Read Blocks'] as num?) ?? 0;
              final tempWrites = (plan['Temp Written Blocks'] as num?) ?? 0;
              stdout.writeln('R42C2N_PROJECTION_DIAGNOSTIC rows=$rows execution_ms=$ms shared_hits=$hits shared_reads=$reads temp_reads=$tempReads temp_writes=$tempWrites');
            } catch (diagnosticError) {
              final category = diagnosticError is _FixtureSqlFailure
                  ? diagnosticError.state : _safeError(diagnosticError);
              stdout.writeln('R42C2N_PROJECTION_DIAGNOSTIC outcome=error category=$category');
            }
          }
          rethrow;
        }
      }
      final rootManifest = Map<String, dynamic>.from(await openRootWithFailureDiagnostics() as Map);
      final rootSid = rootManifest['id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(rootSid), isTrue);
      try {
        final rootVerifier = FinancialSnapshotPageVerifier(rootManifest,
            environmentId: _congregation, eventId: financialEvent);
        final rootCounts = Map<String, dynamic>.from(rootManifest['counts'] as Map);
        for (final kind in rootOracle.keys) {
          expect(rootCounts[kind], 5001);
        }
        final rootData = <String, dynamic>{
          for (final kind in rootCounts.keys)
            if (kind != 'event') kind: <Map<String, dynamic>>[],
        };
        final rootObserved = <String, int>{for (final kind in rootCounts.keys) kind: 0};
        final rootSeen = <String>{};
        var rootCursor = 0;
        final rootTimer = Stopwatch()..start();
        while (rootCursor < rootVerifier.rowCount) {
          final response = Map<String, dynamic>.from(
              await readPaged(client, rootSid, rootCursor) as Map);
          final entries = rootVerifier.accept(response);
          expect(entries, isNotEmpty);
          for (final raw in entries) {
            final entry = Map<String, dynamic>.from(raw as Map);
            expect(entry['ordinal'], ++rootCursor);
            final kind = entry['kind'] as String;
            expect(rootSeen.add('$kind:${entry['row_id']}'), isTrue);
            rootObserved[kind] = rootObserved[kind]! + 1;
            final body = Map<String, dynamic>.from(entry['body'] as Map);
            if (kind == 'event') {
              rootData[kind] = body;
            } else {
              (rootData[kind] as List<Map<String, dynamic>>).add(body);
            }
          }
          expect(response['last'], rootCursor);
        }
        expect(rootVerifier.accept(Map<String, dynamic>.from(
            await readPaged(client, rootSid, rootCursor) as Map)), isEmpty);
        expect(rootVerifier.finished, isTrue);
        expect(rootObserved, rootCounts);
        for (final entry in rootOracle.entries) {
          final idKey = entry.key == 'totals' ? 'passage_id' : 'id';
          expect(relation(rootData, entry.key).map((r) => r[idKey]).toList(), entry.value);
        }
        final rootRead = await decodeTransactionalFinancialSnapshot(rootData,
            environmentId: _congregation, eventId: financialEvent,
            checkScope: financialScope.check);
        expect(rootRead.groups.map((g) => g.id).toList(), rootOracle['passages']);
        expect(rootRead.groups.every((g) => g.passengerIds.length == 1), isTrue);
        expect(rootRead.totals.map((t) => t.passageId).toList(), rootOracle['totals']);
        expect(snapshotTotalsOracle(rootRead), expectedRootTotals);
        expect(rootRead.totals.every((t) => t.expectedCents == 10000), isTrue);
        expect(rootRead.totals.fold<int>(0, (sum, t) => sum + t.expectedCents), 50010000);
        expect(rootRead.totals.fold<int>(0, (sum, t) => sum + t.paidCents), 6002);
        expect(rootRead.groups.singleWhere((g) => g.id == lastPassage).paidCents, 6002);
        await financialScope.requireFinance(financialEvent);
        rootTimer.stop();
        stdout.writeln('R42C2B_ROOT_VOLUME passages=5001 links=5001 passengers=5001 days=5001 totals=5001 '
            'rows=$rootCursor pages=${(rootCursor + 99) ~/ 100} '
            'read_decode_ms=${rootTimer.elapsedMilliseconds}');
        await measureStaging(rootSid,'root_volume',rootCursor);

        // Actual second Auth session of the same user, not a forged claim.
        // It has the same financial authority but may not read the first lease.
        final secondStorage = _MemoryPkceStorage();
        final secondClient = SupabaseClient(_url, key, authOptions: AuthClientOptions(
          authFlowType: AuthFlowType.pkce, pkceAsyncStorage: secondStorage,
        ));
        try {
          await secondClient.auth.signInWithPassword(email: email, password: password);
          expect(secondClient.auth.currentUser!.id, user);
          final secondStamp = SupabaseRealtimeHub.sessionStamp(secondClient.auth.currentSession)!;
          expect(secondStamp, isNot(stamp));
          final secondScope = OperationalReadScope(client: secondClient,
              environmentId: _congregation, userId: user, stamp: secondStamp,
              generation: 1, owner: Object(), isCurrent: () =>
                SupabaseRealtimeHub.sessionStamp(secondClient.auth.currentSession) == secondStamp);
          await secondScope.requireFinance(financialEvent);
          expect(await readPaged(secondClient, rootSid, 0), isNull);
          final secondClose = await secondClient.rpc('sct_financial_snapshot_close', params: {
            'p_snapshot_id': rootSid, 'p_environment_id': _congregation,
            'p_event_id': financialEvent,
          }).timeout(const Duration(seconds: 10));
          expect(secondClose, isFalse);
          expect(await readPaged(client, rootSid, 0), isNotNull);
          final otherManifest = Map<String, dynamic>.from(await secondClient.rpc(
              'sct_financial_snapshot_open', params: {
                'p_environment_id': _congregation, 'p_event_id': financialEvent,
                'p_passage_id': lastPassage,
              }).timeout(const Duration(seconds: 20)) as Map);
          final otherSid = otherManifest['id'] as String;
          expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(otherSid), isTrue);
          expect(otherSid, isNot(rootSid));
          try {
            expect(await readPaged(client, otherSid, 0), isNull);
            expect(await readPaged(secondClient, otherSid, 0), isNotNull);
          } finally {
            expect(await secondClient.rpc('sct_financial_snapshot_close', params: {
              'p_snapshot_id': otherSid, 'p_environment_id': _congregation,
              'p_event_id': financialEvent,
            }).timeout(const Duration(seconds: 10)), isTrue);
          }
          expect(await readPaged(secondClient, otherSid, 0), isNull);
          expect(await readPaged(client, rootSid, 0), isNotNull);
          final revokedManifest = Map<String, dynamic>.from(await secondClient.rpc(
              'sct_financial_snapshot_open', params: {
                'p_environment_id': _congregation, 'p_event_id': financialEvent,
                'p_passage_id': lastPassage,
              }).timeout(const Duration(seconds: 20)) as Map);
          final revokedSid = revokedManifest['id'] as String;
          expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(revokedSid), isTrue);
          final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(
              secondClient.auth.currentSession!.accessToken.split('.')[1])))) as Map;
          final authSid = claims['session_id'] as String;
          expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(authSid), isTrue);
          expect(await readPaged(secondClient, revokedSid, 0), isNotNull);
          // Delete exactly the disposable Auth session, leaving the SDK's
          // signed access token unchanged. Never log the token or claims.
          expect(await _sql("DELETE FROM auth.sessions WHERE id='$authSid' AND user_id='$user' RETURNING id"), authSid);
          expect(SupabaseRealtimeHub.sessionStamp(secondClient.auth.currentSession), secondStamp);
          expect(await readPaged(secondClient, revokedSid, 0), isNull);
          expect(await secondClient.rpc('sct_financial_snapshot_open', params: {
            'p_environment_id': _congregation, 'p_event_id': financialEvent,
            'p_passage_id': lastPassage,
          }).timeout(const Duration(seconds: 20)), isNull);
          expect(await secondClient.rpc('sct_financial_snapshot_close', params: {
            'p_snapshot_id': revokedSid, 'p_environment_id': _congregation,
            'p_event_id': financialEvent,
          }).timeout(const Duration(seconds: 10)), isFalse);
          await awaitPurged(revokedSid);
          expect(await readPaged(client, rootSid, 0), isNotNull);
          stdout.writeln('PASS: R4.2-C2B deleted Auth session denies stale signed token open read close and automatic purge');
        } finally {
          await secondClient.dispose();
          secondStorage.clear();
        }
        stdout.writeln('PASS: R4.2-C2B same-account independent real Auth sessions deny foreign snapshot read and close');
      } finally {
        expect(await closePaged(rootSid), isTrue);
      }
      expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.rows WHERE snapshot_id='$rootSid'"), '0');
      expect(await readPaged(client, rootSid, 0), isNull);
      stdout.writeln('PASS: R4.2-C2B real root volume 5001 passages links passengers days totals exact identities cents and cleanup');

      // Two independently authorized environments and two real concurrent
      // transactions. An uncommitted revocation holds the first epoch row;
      // a different environment must commit while that transaction is open.
      await _sql("INSERT INTO public.congregation_members(congregation_id,user_id,role,status) "
          "VALUES ('$_otherCongregation','$writerId','ADMIN','ACTIVE')");
      final scopedA = Map<String, dynamic>.from(await openPaged(financialEvent, root: lastPassage) as Map);
      final scopedAId = scopedA['id'] as String;
      expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(scopedAId), isTrue);
      Future<String> openOtherEnvironment() async {
        final m = Map<String, dynamic>.from(await writer.rpc('sct_financial_snapshot_open', params: {
          'p_environment_id': _otherCongregation, 'p_event_id': _otherEvent,
          'p_passage_id': null,
        }).timeout(const Duration(seconds: 20)) as Map);
        final id = m['id'] as String;
        expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(id), isTrue);
        return id;
      }
      Future<dynamic> readOtherEnvironment(String id) => readPaged(writer,id,0,
          environment: _otherCongregation,eventId: _otherEvent);
      final scopedBId = await openOtherEnvironment();
      expect(await readPaged(client, scopedAId, 0), isNotNull);
      expect(await readOtherEnvironment(scopedBId), isNotNull);
      final globalBefore = await _sql("SELECT generation FROM sct_financial_snapshot_private.authority_generation");
      final aBefore = int.parse(await _sql("SELECT generation FROM sct_financial_snapshot_private.environment_generation "
          "WHERE environment_id='$_congregation'"));
      final bBefore = int.parse(await _sql("SELECT generation FROM sct_financial_snapshot_private.environment_generation "
          "WHERE environment_id='$_otherCongregation'"));
      final transaction = await Process.start('psql',
          ['-XAtq','-w','-h','127.0.0.1','-p','54322','-U','postgres','-d','postgres',
            '-v','ON_ERROR_STOP=1'],
          environment: {'PGPASSWORD':'postgres'});
      final txOutput = StreamIterator(transaction.stdout.transform(utf8.decoder).transform(const LineSplitter()));
      final txErrors = transaction.stderr.drain<void>();
      String? recoveredB;
      var committedA = false;
      try {
        transaction.stdin.writeln("BEGIN; UPDATE public.congregation_members SET role='MEMBER' "
            "WHERE congregation_id='$_congregation' AND user_id='$user'; SELECT 'R42C2B_TX_READY';");
        await transaction.stdin.flush();
        expect(await txOutput.moveNext().timeout(const Duration(seconds: 10)), isTrue);
        expect(txOutput.current, 'R42C2B_TX_READY');
        // Independent committed B changes must complete while A holds its
        // epoch row. A short lock timeout is a positive non-contention gate,
        // not a relaxation of any API or statement timeout.
        await _sql("BEGIN; SET LOCAL lock_timeout='2s'; "
            "UPDATE public.congregation_members SET role='MEMBER' WHERE congregation_id='$_otherCongregation' AND user_id='$writerId'; "
            "UPDATE public.congregation_members SET role='ADMIN' WHERE congregation_id='$_otherCongregation' AND user_id='$writerId'; COMMIT;");
        expect(await _sql("SELECT generation FROM sct_financial_snapshot_private.authority_generation"), globalBefore);
        expect(await _sql("SELECT generation FROM sct_financial_snapshot_private.environment_generation WHERE environment_id='$_congregation'"), '$aBefore');
        expect(int.parse(await _sql("SELECT generation FROM sct_financial_snapshot_private.environment_generation WHERE environment_id='$_otherCongregation'")), bBefore+2);
        expect(await readPaged(client, scopedAId, 0), isNotNull);
        expect(await readOtherEnvironment(scopedBId), isNull);
        await awaitPurged(scopedBId);
        recoveredB = await openOtherEnvironment();
        expect(await readOtherEnvironment(recoveredB), isNotNull);
        transaction.stdin.writeln("COMMIT; SELECT 'R42C2B_TX_COMMITTED';");
        await transaction.stdin.flush();
        expect(await txOutput.moveNext().timeout(const Duration(seconds: 10)), isTrue);
        expect(txOutput.current, 'R42C2B_TX_COMMITTED');
        committedA = true;
        expect(await readPaged(client, scopedAId, 0), isNull);
        expect(await readOtherEnvironment(recoveredB), isNotNull);
        await _sql("UPDATE public.congregation_members SET role='ADMIN' WHERE congregation_id='$_congregation' AND user_id='$user'");
        expect(await readPaged(client, scopedAId, 0), isNull);
        expect(await readOtherEnvironment(recoveredB), isNotNull);
        await awaitPurged(scopedAId);
        expect(await _sql("SELECT generation FROM sct_financial_snapshot_private.authority_generation"), globalBefore);
        final recoveredA = Map<String,dynamic>.from(await openPaged(financialEvent,root:lastPassage) as Map);
        final recoveredAId = recoveredA['id'] as String;
        expect(await readPaged(client,recoveredAId,0),isNotNull);
        expect(await closePaged(recoveredAId),isTrue);
        stdout.writeln('PASS: R4.2-C2B independent environment epochs concurrent commit no cross invalidation durable ABA recovery');
      } finally {
        // Disconnect rolls back any unfinished transaction. No process leaks.
        await transaction.stdin.close();
        await txOutput.cancel();
        await txErrors;
        expect(await transaction.exitCode.timeout(const Duration(seconds: 10)),0);
        if (committedA) {
          await _sql("UPDATE public.congregation_members SET role='ADMIN' WHERE congregation_id='$_congregation' AND user_id='$user'");
        }
        if (recoveredB != null) {
          expect(await writer.rpc('sct_financial_snapshot_close',params:{
            'p_snapshot_id':recoveredB,'p_environment_id':_otherCongregation,'p_event_id':_otherEvent,
          }).timeout(const Duration(seconds: 10)),isTrue);
        }
      }



      // C2H: reserve seven capacity rows in an independent owner transaction.
      // Two genuine authenticated clients contend for the last row; only one
      // may commit, regardless of which arrives first. No global capture lock.
      expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.snapshots"),'0');
      await expectLater(_sql("BEGIN; SET LOCAL ROLE authenticated; "
          "SELECT count(*) FROM sct_financial_snapshot_private.capacity_slots; ROLLBACK;"),
          throwsA(isA<_FixtureSqlFailure>().having((e) => e.state,'state','42501')));
      final capacityTx = await Process.start('psql',
          ['-XAtq','-w','-h','127.0.0.1','-p','54322','-U','postgres','-d','postgres',
            '-v','ON_ERROR_STOP=1'],
          environment: {'PGPASSWORD':'postgres'});
      final capacityOutput = StreamIterator(capacityTx.stdout.transform(utf8.decoder).transform(const LineSplitter()));
      final capacityErrors = capacityTx.stderr.drain<void>();
      String? capacityA;
      String? capacityB;
      Future<String?> reserveA() async {
        try {
          final response = await openPaged(financialEvent,root:lastPassage);
          expect(response,isA<Map>());
          final id = (response as Map)['id'] as String;
          expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(id),isTrue);
          return capacityA = id;
        } on PostgrestException catch (error) {
          expect(error.code,'54000');
          expect(error.message,'R42_CAPACITY_BUSY');
          return null;
        }
      }
      Future<String?> reserveB() async {
        try {
          return capacityB = await openOtherEnvironment();
        } on PostgrestException catch (error) {
          expect(error.code,'54000');
          expect(error.message,'R42_CAPACITY_BUSY');
          return null;
        }
      }
      Future<void> closeCapacityA() async {
        final id = capacityA;
        if (id != null) {
          expect(await closePaged(id),isTrue);
          capacityA = null;
        }
      }
      Future<void> closeCapacityB() async {
        final id = capacityB;
        if (id != null) {
          expect(await writer.rpc('sct_financial_snapshot_close',params:{
            'p_snapshot_id':id,'p_environment_id':_otherCongregation,'p_event_id':_otherEvent,
          }).timeout(const Duration(seconds:10)),isTrue);
          capacityB = null;
        }
      }
      try {
        capacityTx.stdin.writeln("BEGIN; SELECT slot FROM sct_financial_snapshot_private.capacity_slots "
            "WHERE slot<=7 ORDER BY slot FOR UPDATE; SELECT 'R42_CAPACITY_READY';");
        await capacityTx.stdin.flush();
        for (var n=1;n<=7;n++) {
          expect(await capacityOutput.moveNext().timeout(const Duration(seconds:10)),isTrue);
          expect(capacityOutput.current,'$n');
        }
        expect(await capacityOutput.moveNext().timeout(const Duration(seconds:10)),isTrue);
        expect(capacityOutput.current,'R42_CAPACITY_READY');
        final results = await Future.wait([reserveA(),reserveB()]);
        expect(results.whereType<String>(),hasLength(1));
        expect(await _sql("SELECT count(*)||':'||min(capacity_slot) FROM sct_financial_snapshot_private.snapshots"),'1:8');
        if (capacityA != null) {
          expect(await readPaged(client,capacityA!,0),isNotNull);
          await closeCapacityA();
          expect(await reserveB(),isNotNull);
        } else {
          expect(await readOtherEnvironment(capacityB!),isNotNull);
          await closeCapacityB();
          expect(await reserveA(),isNotNull);
        }
        expect(await _sql("SELECT count(*)||':'||min(capacity_slot) FROM sct_financial_snapshot_private.snapshots"),'1:8');
        await closeCapacityA();
        await closeCapacityB();
        expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.snapshots"),'0');
        capacityTx.stdin.writeln("ROLLBACK; SELECT 'R42_CAPACITY_RELEASED';");
        await capacityTx.stdin.flush();
        expect(await capacityOutput.moveNext().timeout(const Duration(seconds:10)),isTrue);
        expect(capacityOutput.current,'R42_CAPACITY_RELEASED');
        final recovered = await Future.wait([reserveA(),reserveB()]);
        expect(recovered.whereType<String>(),hasLength(2));
        expect(await _sql("SELECT count(*)||':'||count(DISTINCT capacity_slot) FROM sct_financial_snapshot_private.snapshots"),'2:2');
        await closeCapacityA();
        await closeCapacityB();
        expect(await _sql("SELECT count(*) FROM sct_financial_snapshot_private.rows"),'0');
        stdout.writeln('PASS: R4.2-C2H global capacity last-slot race bounded denial slot reuse independent concurrent recovery and private ACL');
      } finally {
        await capacityTx.stdin.close();
        await capacityOutput.cancel();
        await capacityErrors;
        expect(await capacityTx.exitCode.timeout(const Duration(seconds:10)),0);
        await closeCapacityA();
        await closeCapacityB();
      }

      // Exercise the actual repository/provider paths using only a
      // disposable transport injection. Application default stays disabled.
      var adapterOpens = 0;
      final adapter = PagedFinancialSnapshotReader(
        open: (scope, eid, root) async {
          adapterOpens++;
          return await scope.client.rpc('sct_financial_snapshot_open', params: {
            'p_environment_id': scope.environmentId, 'p_event_id': eid, 'p_passage_id': root,
          });
        },
        readPage: (scope, eid, id, after) async => await scope.client.rpc(
            'sct_financial_snapshot_read', params: {
              'p_snapshot_id': id, 'p_environment_id': scope.environmentId,
              'p_event_id': eid, 'p_after': after,
            }),
        close: (scope, eid, id) async => await scope.client.rpc(
            'sct_financial_snapshot_close', params: {
              'p_snapshot_id': id, 'p_environment_id': scope.environmentId, 'p_event_id': eid,
            }),
      );
      final integratedRepo = SupabasePassagesRepository(client,
          readScope: () => financialScope, snapshotLoader: adapter.load);
      final integratedDetail = (await integratedRepo.getPassage(passage))!;
      expect(integratedDetail.paymentRecords.length, 5203);
      expect(integratedDetail.voidedPaymentRecords.length, 2);
      expect(integratedDetail.paidCents, 10019);
      final cancelledSnapshot = await adapter.load(financialScope,financialEvent,passageId:cancelledId);
      expect(snapshotTotalsOracle(cancelledSnapshot),await summaryOracle(financialEvent,root:cancelledId));
      final integratedCancelled = (await integratedRepo.getPassage(cancelledId))!;
      expect(integratedCancelled.paidCents, 0);
      expect(integratedCancelled.voidedPaymentRecords.single.id, cancelledPayment);
      final beforeDenied = adapterOpens;
      expect(await integratedRepo.getPassage('e4520000-0000-4000-8000-000000000001'), isNull);
      expect(adapterOpens, beforeDenied);
      await expectLater(integratedRepo.listPassages(_otherEvent), throwsStateError);
      final integratedList = await integratedRepo.listPassages(event);
      expect(integratedList.single.id, passage);
      expect(integratedList.single.paidCents, 10019);
      stdout.writeln('PASS: R4.2-C2B set-based snapshot totals exact independent summary parity all roots targeted and cancelled');
      final deniedRepo = SupabasePassagesRepository(client,
          readScope: () => financialScope,
          snapshotLoader: (_, __, {String? passageId}) async {
            throw StateError('Synthetic transport denial');
          });
      await expectLater(deniedRepo.listPassages(event), throwsStateError);
      final container = ProviderContainer(overrides: [
        backendModeProvider.overrideWithValue(BackendMode.supabase),
        supabaseClientProvider.overrideWithValue(client),
        operationalReadScopeProvider.overrideWithValue(financialScope),
        financialSnapshotLoaderProvider.overrideWithValue(adapter.load),
      ]);
      final graphProvider = eventPassagesProvider(event);
      final totalsProvider = eventFinancialTotalsProvider(event);
      final sharedProvider = eventTransactionalFinancialSnapshotProvider(event);
      final graphSub = container.listen(graphProvider, (_, __) {});
      final totalsSub = container.listen(totalsProvider, (_, __) {});
      final sharedSub = container.listen(sharedProvider, (_, __) {});
      try {
        await container.read(sharedProvider.future).timeout(const Duration(seconds: 25));
        await container.read(graphProvider.future).timeout(const Duration(seconds: 25));
        await container.read(totalsProvider.future).timeout(const Duration(seconds: 25));
        // Compare one observed revision: a Realtime rejoin may have
        // invalidated the initial response before the projections settled.
        await _until(() {
          final shared = withoutObsoleteOperationalData(container.read(sharedProvider)).valueOrNull;
          return shared != null &&
              identical(withoutObsoleteOperationalData(container.read(graphProvider)).valueOrNull, shared.groups) &&
              identical(withoutObsoleteOperationalData(container.read(totalsProvider)).valueOrNull, shared.totals);
        });
        final shared = container.read(sharedProvider).requireValue;
        expect(shared.groups.single.id, passage);
        expect(shared.totals.single.passageId, passage);
        expect(shared.totals.single.paidCents, 10019);
        stdout.writeln('PASS: R4.2-C2B injected paged repository list targeted cancelled detail and shared provider exact graph totals no fallback');
      } finally {
        graphSub.close();
        totalsSub.close();
        sharedSub.close();
        container.dispose();
      }

      // C2G: the approved C2C scenario now uses the application's actual
      // release selection provider, not an injected loader. Preserve every
      // prior large-volume and security fixture, with default-off checked.
      const dashEvent = 'e4590000-0000-4000-8000-000000000001';
      const dashDay = 'e4590000-0000-4000-8000-000000000002';
      const dashPassage = 'e4590000-0000-4000-8000-000000000003';
      await _sql("""
        BEGIN;
        INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,status,created_by)
        VALUES ('$dashEvent','$_congregation','R42C2C synthetic Dashboard','REGIONAL_CONVENTION',
          '2027-08-01','2027-08-01',10000,'OPEN','$user');
        INSERT INTO public.event_days(id,event_id,event_date,label,sequence_order)
        VALUES ('$dashDay','$dashEvent','2027-08-01','R42C2C day',1);
        INSERT INTO public.event_passengers(id,event_id,person_id,full_name_snapshot,category)
        VALUES ('e4590000-0000-4000-8000-000000000004','$dashEvent',
          'e4420000-0000-4000-8000-000000000001','R42C2C synthetic adult','ADULT'),
          ('e4590000-0000-4000-8000-000000000005','$dashEvent',
          'e4420000-0000-4000-8000-000000000002','R42C2C synthetic adult two','ADULT');
        INSERT INTO public.passages(id,event_id,buyer_person_id,buyer_name_snapshot,created_by)
        VALUES ('$dashPassage','$dashEvent','e4420000-0000-4000-8000-000000000001','R42C2C synthetic buyer','$user');
        INSERT INTO public.passage_passengers(passage_id,event_passenger_id)
        SELECT '$dashPassage',id FROM public.event_passengers WHERE event_id='$dashEvent';
        INSERT INTO public.passenger_days(event_passenger_id,event_day_id)
        SELECT id,'$dashDay' FROM public.event_passengers WHERE event_id='$dashEvent';
        COMMIT;
      """);
      Future<String> dashboardPayment(int cents, String method) async {
        final response = await writer.rpc('record_payment', params: {
          'p_passage_id': dashPassage, 'p_amount_cents': cents,
          'p_payment_method': method, 'p_payment_date': '2026-12-04',
          'p_allocations_known': false,
          'p_payer_name_snapshot': 'R42C2C synthetic payer',
        });
        expect(response is Map && response['success'] == true,isTrue);
        final id = response['payment_id'] as String;
        expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(id),isTrue);
        return id;
      }
      final dashPix = await dashboardPayment(1000,'PIX');
      final defaultContainer = ProviderContainer(overrides: [
        backendModeProvider.overrideWithValue(BackendMode.supabase),
        supabaseClientProvider.overrideWithValue(client),
        operationalReadScopeProvider.overrideWithValue(financialScope),
      ]);
      try {
        expect(defaultContainer.read(financialSnapshotEnabledProvider),isFalse);
        expect(defaultContainer.read(financialSnapshotLoaderProvider),isNull);
      } finally {
        defaultContainer.dispose();
      }
      final dashContainer = ProviderContainer(overrides: [
        backendModeProvider.overrideWithValue(BackendMode.supabase),
        supabaseClientProvider.overrideWithValue(client),
        operationalReadScopeProvider.overrideWithValue(financialScope),
        financialSnapshotEnabledProvider.overrideWithValue(true),
      ]);
      final selectedLoader = dashContainer.read(financialSnapshotLoaderProvider);
      expect(selectedLoader,isNotNull);
      expect(identical(selectedLoader,dashContainer.read(financialSnapshotLoaderProvider)),isTrue);
      final dashGraph = eventPassagesProvider(dashEvent);
      final dashTotals = eventFinancialTotalsProvider(dashEvent);
      final dashShared = eventTransactionalFinancialSnapshotProvider(dashEvent);
      final dashDetail = eventDetailProvider(dashEvent);
      final dashDays = eventDaysProvider(dashEvent);
      final dashPassengers = eventPassengersProvider(dashEvent);
      final dashVehicles = eventVehiclesProvider(dashEvent);
      final dashAllocations = eventAllocationsProvider(dashEvent);
      final subscriptions = [
        dashContainer.listen(dashGraph, (_, __) {}),
        dashContainer.listen(dashTotals, (_, __) {}),
        dashContainer.listen(dashShared, (_, __) {}),
        dashContainer.listen(dashDetail, (_, __) {}),
        dashContainer.listen(dashDays, (_, __) {}),
        dashContainer.listen(dashPassengers, (_, __) {}),
        dashContainer.listen(dashVehicles, (_, __) {}),
        dashContainer.listen(dashAllocations, (_, __) {}),
      ];
      final dashHub = SupabaseRealtimeHub(client);
      final dashSignals = StreamIterator(dashHub.watchTables(['payments'],eventId:dashEvent));
      bool coherentDashboard(int paid) {
        final shared = withoutObsoleteOperationalData(dashContainer.read(dashShared)).valueOrNull;
        final groups = withoutObsoleteOperationalData(dashContainer.read(dashGraph)).valueOrNull;
        final sums = withoutObsoleteOperationalData(dashContainer.read(dashTotals)).valueOrNull;
        return shared != null && groups != null && sums != null &&
          identical(groups,shared.groups) && identical(sums,shared.totals) &&
          groups.length == 1 && sums.length == 1 &&
          groups.single.id == dashPassage && groups.single.paidCents == paid &&
          sums.single.passageId == dashPassage && sums.single.expectedCents == 20000 &&
          sums.single.paidCents == paid;
      }
      OverviewSnapshot dashboardProjection({List<RemotePassageTotals>? sums}) =>
        OverviewSnapshot.fromData(
          event: withoutObsoleteOperationalData(dashContainer.read(dashDetail)).requireValue!,
          days: withoutObsoleteOperationalData(dashContainer.read(dashDays)).requireValue,
          passengers: withoutObsoleteOperationalData(dashContainer.read(dashPassengers)).requireValue,
          vehicles: withoutObsoleteOperationalData(dashContainer.read(dashVehicles)).requireValue,
          allocations: withoutObsoleteOperationalData(dashContainer.read(dashAllocations)).requireValue,
          passages: withoutObsoleteOperationalData(dashContainer.read(dashGraph)).requireValue,
          serverTotals: sums ?? withoutObsoleteOperationalData(dashContainer.read(dashTotals)).requireValue,
        );
      Future<void> verifyDashboard(int pix, int cash) async {
        await _until(() => coherentDashboard(pix+cash));
        final projection = dashboardProjection();
        expect(projection.finance.expectedCents,20000);
        expect(projection.finance.paidCents,pix+cash);
        expect(projection.byMethod.pixCents,pix);
        expect(projection.byMethod.cashCents,cash);
        expect(projection.byMethod.unknownCents,0);
        final shared = dashContainer.read(dashShared).requireValue;
        expect(snapshotTotalsOracle(shared),await summaryOracle(dashEvent));
        expect(await _sql("SELECT COALESCE(sum(amount_cents) FILTER (WHERE payment_method='PIX'),0) "
            "|| ':' || COALESCE(sum(amount_cents) FILTER (WHERE payment_method='CASH'),0) "
            "FROM public.payments WHERE passage_id='$dashPassage' AND status='ACTIVE'"),'$pix:$cash');
      }
      try {
        expect(await dashSignals.moveNext().timeout(const Duration(seconds: 30)),isTrue);
        await Future.wait<void>([
          dashContainer.read(dashDetail.future).then((_) {}),
          dashContainer.read(dashDays.future).then((_) {}),
          dashContainer.read(dashPassengers.future).then((_) {}),
          dashContainer.read(dashVehicles.future).then((_) {}),
          dashContainer.read(dashAllocations.future).then((_) {}),
        ]);
        await verifyDashboard(1000,0);
        final oldTotals = dashContainer.read(dashTotals).requireValue;
        final initialRevision = dashContainer.read(dashShared).requireValue;
        final paymentSignal = dashSignals.moveNext();
        final cashId = await dashboardPayment(2000,'CASH');
        expect(await paymentSignal.timeout(const Duration(seconds: 20)),isTrue);
        await verifyDashboard(1000,2000);
        final paymentRevision = dashContainer.read(dashShared).requireValue;
        expect(identical(paymentRevision.groups,initialRevision.groups),isFalse);
        expect(identical(paymentRevision.totals,initialRevision.totals),isFalse);
        expect(() => dashboardProjection(sums:oldTotals),throwsFormatException);
        final reversalSignal = dashSignals.moveNext();
        final reversal = await writer.rpc('void_payment',params:{
          'p_payment_id':cashId,'p_reason':'R42C2C synthetic Dashboard reversal',
        });
        expect(reversal is Map && reversal['success'] == true,isTrue);
        expect(await reversalSignal.timeout(const Duration(seconds: 20)),isTrue);
        await verifyDashboard(1000,0);
        final reversalRevision = dashContainer.read(dashShared).requireValue;
        expect(identical(reversalRevision.groups,paymentRevision.groups),isFalse);
        expect(identical(reversalRevision.totals,paymentRevision.totals),isFalse);
        final group = dashContainer.read(dashGraph).requireValue.single;
        expect(group.paymentRecords.single.id,dashPix);
        expect(group.voidedPaymentRecords.single.id,cashId);
        expect(group.voidedPaymentRecords.single.amountCents,2000);
        expect(SupabaseRealtimeHub.sessionStamp(client.auth.currentSession),stamp);
        // Actual repository provider must use the same selected adapter.
        final releaseRepo = dashContainer.read(passagesRepositoryProvider);
        expect(releaseRepo,isA<SupabasePassagesRepository>());
        expect(identical((releaseRepo as SupabasePassagesRepository).snapshotLoader,selectedLoader),isTrue);
        final detail = await releaseRepo.getPassage(dashPassage);
        expect(detail?.id,dashPassage);
        expect(detail?.paidCents,1000);
        expect(detail?.voidedPaymentRecords.single.id,cashId);
        await expectLater(releaseRepo.listPassages(_otherEvent),throwsStateError);
        stdout.writeln('PASS: R4.2-C2C live private CDC payment and reversal shared providers Dashboard exact cents methods and mixed revision denial');
        stdout.writeln('PASS: R4.2-C2G default-off actual release selection shared adapter targeted detail CDC Dashboard exact revisions and foreign scope denial');
      } finally {
        await dashSignals.cancel();
        await dashHub.dispose();
        for (final subscription in subscriptions) {
          subscription.close();
        }
        dashContainer.dispose();
      }







    } finally {
      await writer.dispose();
      writerStorage.clear();
    }



  } finally {
    await client.dispose();
    storage.clear();
  }
}

void main() {
  initializeRealNetworkTestBinding();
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
      step('r24_operational_dependencies');
      await _verifyOperationalDependencies(client, key);
      step('r24_verified');
      step('r33_notification_sync');
      await _verifyNotificationSync(key, email, password);
      step('r33_verified');
      step('r41_passenger_pagination');
      await _verifyPassengerPagination(key);
      step('r41_verified');
      step('r43_catalog_pagination');
      await _verifyCatalogPagination(key,id);
      step('r43_catalog_verified');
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
  }, timeout: const Timeout(Duration(minutes: 15)));
}
