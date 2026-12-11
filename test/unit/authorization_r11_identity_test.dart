import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:transport_logistics/data/identity_providers.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/data/identity_session_controller.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/repositories/local_invitations_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_auth_repository.dart';
import 'package:transport_logistics/data/device_revocation_journal.dart';
import 'package:transport_logistics/domain/identity_models.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/auth_repository.dart';

const _env = EnvironmentMembership(environmentId: 'a', name: 'A',
    city: 'Salvador', state: 'BA', role: EnvironmentRole.admin);
const _account = AuthAccount(id: 'a-user', fullName: 'A', email: 'a@sct.test');
const _old = IdentitySession(account: _account, memberships: [_env],
    selectedEnvironment: _env);
const _new = IdentitySession(
    account: AuthAccount(id: 'b-user', fullName: 'B', email: 'b@sct.test'));

class _ControlledAuth extends Fake implements AuthRepository {
  final changes = StreamController<IdentitySession>.broadcast(sync: true);
  Completer<IdentitySession>? nextRestore;
  Completer<void>? nextSignOut;
  Completer<void> restoreEntered = Completer<void>();

  @override
  Stream<IdentitySession> get identityChanges => changes.stream;

  @override
  Future<IdentitySession> restoreSession() async {
    if (!restoreEntered.isCompleted) restoreEntered.complete();
    final pending = nextRestore;
    nextRestore = null;
    return pending == null ? _old : await pending.future;
  }

  @override
  Future<StoreResult> selectEnvironment(String environmentId) async =>
      const StoreResult.ok();

  @override
  Future<void> signOut() async {
    final pending = nextSignOut;
    nextSignOut = null;
    if (pending != null) await pending.future;
  }
}

class _FakeUser extends Fake implements User {
  _FakeUser(this.id);
  @override
  final String id;
  @override
  String? get email => '$id@sct.test';
  @override
  Map<String, dynamic>? get userMetadata => null;
  @override
  String? get emailConfirmedAt => null;
}

class _FakeSession extends Fake implements Session {
  _FakeSession(this.accessToken, String userId) : user = _FakeUser(userId);
  @override
  final String accessToken;
  @override
  final User user;
}

class _FakeAuthClient extends Fake implements GoTrueClient {
  Session? session;
  int signOutCalls = 0;
  @override
  Session? get currentSession => session;
  @override
  User? get currentUser => session?.user;
  @override
  Future<void> signOut({dynamic scope}) async {
    signOutCalls++;
    session = null;
  }
}

class _Filter extends Fake implements PostgrestFilterBuilder<dynamic> {
  _Filter(this.future);
  final Future<dynamic> future;
  @override
  Future<U> then<U>(FutureOr<U> Function(dynamic) onValue, {Function? onError}) =>
      future.then(onValue, onError: onError);
}

class _Client extends Fake implements SupabaseClient {
  final fakeAuth = _FakeAuthClient();
  @override
  GoTrueClient get auth => fakeAuth;
  Completer<dynamic>? nextProfile;
  Completer<dynamic>? nextMemberships;
  final calls = <String>[];

  @override
  PostgrestFilterBuilder<T> rpc<T>(String fn,
      {Map<String, dynamic>? params, dynamic get = false}) {
    calls.add(fn);
    Future<dynamic> result;
    if (fn == 'ensure_profile_exists') {
      final pending = nextProfile;
      nextProfile = null;
      result = pending?.future ?? Future<dynamic>.value(null);
    } else if (fn == 'get_my_congregations') {
      final pending = nextMemberships;
      nextMemberships = null;
      result = pending?.future ?? Future<dynamic>.value(<dynamic>[]);
    } else {
      throw StateError('Unexpected RPC: $fn');
    }
    return _Filter(result) as PostgrestFilterBuilder<T>;
  }

  @override
  SupabaseQueryBuilder from(String table) =>
      throw StateError('Profile unavailable in this test');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('R2.7 provider retains identity controller across local store logout notification', () async {
    final auth = _ControlledAuth();
    final container = ProviderContainer(overrides: [
      authRepositoryProvider.overrideWithValue(auth),
      invitationsRepositoryProvider.overrideWithValue(const LocalInvitationsRepository()),
      localStoreProvider.overrideWith((ref) => LocalAppStore(applyOperationalSeed: false)),
    ]);
    addTearDown(() async {
      container.dispose();
      await auth.changes.close();
    });
    final listener = container.listen(identitySessionControllerProvider, (_, __) {});
    addTearDown(listener.close);
    final identity = container.read(identitySessionControllerProvider);
    await auth.restoreEntered.future;
    await Future<void>.delayed(Duration.zero);
    expect(identity.account?.id, _account.id);
    final pending = Completer<void>();
    auth.nextSignOut = pending;
    final logout = identity.signOut();
    expect(identity.account, isNull);
    expect(identical(container.read(identitySessionControllerProvider), identity), isTrue);
    auth.changes.add(_old);
    await Future<void>.delayed(Duration.zero);
    expect(identity.account, isNull);
    pending.complete();
    await logout;
    expect(container.read(identitySessionControllerProvider).account, isNull);
    expect(identical(container.read(identitySessionControllerProvider), identity), isTrue);
    await container.read(localStoreProvider).flushPersist();
  });

  test('R1.1 controller logout immediately closes authority and discards late restore', () async {
    final auth = _ControlledAuth();
    final store = LocalAppStore(applyOperationalSeed: false);
    final controller = IdentitySessionController(authRepository: auth,
        invitationsRepository: const LocalInvitationsRepository(), localStore: store);
    addTearDown(() async {
      controller.dispose();
      store.dispose();
      await auth.changes.close();
    });
    await controller.start();
    expect(controller.account?.id, 'a-user');
    final stale = Completer<IdentitySession>();
    auth.nextRestore = stale;
    auth.restoreEntered = Completer<void>();
    final selecting = controller.selectEnvironment('a');
    await auth.restoreEntered.future;
    final logout = Completer<void>();
    auth.nextSignOut = logout;
    final signingOut = controller.signOut();
    expect(controller.account, isNull);
    expect(controller.environment, isNull);
    auth.changes.add(_old);
    expect(controller.account, isNull);
    logout.complete();
    await signingOut;
    stale.complete(_old);
    await selecting;
    expect(controller.session.isAuthenticated, isFalse);
  });

  test('R1.1 controller never overwrites newer identity with delayed restoration', () async {
    final auth = _ControlledAuth();
    final store = LocalAppStore(applyOperationalSeed: false);
    final controller = IdentitySessionController(authRepository: auth,
        invitationsRepository: const LocalInvitationsRepository(), localStore: store);
    addTearDown(() async {
      controller.dispose();
      store.dispose();
      await auth.changes.close();
    });
    await controller.start();
    final stale = Completer<IdentitySession>();
    auth.nextRestore = stale;
    auth.restoreEntered = Completer<void>();
    final selecting = controller.selectEnvironment('a');
    await auth.restoreEntered.future;
    auth.changes.add(_new);
    stale.complete(_old);
    await selecting;
    expect(controller.account?.id, 'b-user');
    expect(controller.environment, isNull);
  });

  test('R1.1 SDK restore cannot resurrect identity after external logout', () async {
    final client = _Client();
    final repo = SupabaseAuthRepository(client);
    addTearDown(repo.dispose);
    client.fakeAuth.session = _FakeSession('old-token', 'a-user');
    final profile = Completer<dynamic>();
    client.nextProfile = profile;
    final stale = repo.restoreSession();
    expect(client.calls, ['ensure_profile_exists']);
    client.fakeAuth.session = null;
    expect((await repo.restoreSession()).isAuthenticated, isFalse);
    profile.complete(null);
    expect((await stale).isAuthenticated, isFalse);
    expect(repo.currentAccount, isNull);
    expect(repo.currentEnvironment, isNull);
    expect(client.calls, ['ensure_profile_exists']);
  });

  test('Beta in-app-only signOut skips journal retire and device close', () async {
    const sessionId = 'e3760000-0000-4000-8000-000000000099';
    final claims = base64Url.encode(utf8.encode(jsonEncode({'session_id': sessionId})));
    final client = _Client();
    final repo = SupabaseAuthRepository(client);
    addTearDown(repo.dispose);
    client.fakeAuth.session = _FakeSession('e30.$claims.synthetic', 'a-user');
    await repo.signOut();
    expect(client.calls, isEmpty);
    expect(client.fakeAuth.signOutCalls, 1);
    expect(await DeviceRevocationJournal.instance.isRetired(
      ('a-user', sessionId), failClosed: false), isFalse);
  });

  test('R3.6-B F1 restore reconciles only its own retired session', () async {
    const sessionId = 'e3620000-0000-4000-8000-000000000001';
    final claims = base64Url.encode(utf8.encode(jsonEncode({'session_id': sessionId})));
    final client = _Client();
    final repo = SupabaseAuthRepository(client);
    addTearDown(repo.dispose);
    await DeviceRevocationJournal.instance.retire(('a-user', sessionId));
    client.fakeAuth.session = _FakeSession('e30.$claims.synthetic', 'a-user');
    final profile = Completer<dynamic>();
    client.nextProfile = profile;
    final restoration = repo.restoreSession();
    expect(client.calls, ['ensure_profile_exists']);
    profile.complete(null);
    expect((await restoration).account?.id, 'a-user');
    expect(client.calls, ['ensure_profile_exists', 'close_notification_device_session', 'get_my_congregations']);
  });

  test('R3.6-B F1 external logout aborts retired session reconciliation', () async {
    const sessionId = 'e3620000-0000-4000-8000-000000000002';
    final claims = base64Url.encode(utf8.encode(jsonEncode({'session_id': sessionId})));
    final client = _Client();
    final repo = SupabaseAuthRepository(client);
    addTearDown(repo.dispose);
    await DeviceRevocationJournal.instance.retire(('a-user', sessionId));
    client.fakeAuth.session = _FakeSession('e30.$claims.synthetic', 'a-user');
    final profile = Completer<dynamic>();
    client.nextProfile = profile;
    final restoration = repo.restoreSession();
    expect(client.calls, ['ensure_profile_exists']);
    client.fakeAuth.session = null;
    expect((await repo.restoreSession()).isAuthenticated, isFalse);
    profile.complete(null);
    expect((await restoration).isAuthenticated, isFalse);
    expect(client.calls, ['ensure_profile_exists']);
  });

  test('R1.1 SDK membership response cannot overwrite a newer account', () async {
    final client = _Client();
    final repo = SupabaseAuthRepository(client);
    addTearDown(repo.dispose);
    client.fakeAuth.session = _FakeSession('old-token', 'a-user');
    final memberships = Completer<dynamic>();
    client.nextMemberships = memberships;
    final stale = repo.listMyEnvironments();
    final rejected = expectLater(stale, throwsA(isA<StateError>()));
    client.fakeAuth.session = _FakeSession('new-token', 'b-user');
    final current = await repo.restoreSession();
    expect(current.account?.id, 'b-user');
    memberships.complete([{'id': 'a', 'name': 'A', 'role': 'ADMIN'}]);
    await rejected;
    expect(repo.currentAccount?.id, 'b-user');
    expect(repo.currentEnvironment, isNull);
  });
}
