import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/core/config/auth_mode.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/config/supabase_client.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/identity_providers.dart';
import 'package:transport_logistics/data/identity_session_controller.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/repositories/local_invitations_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_access_assignments_repository.dart';
import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/sct_permission.dart';
import 'package:transport_logistics/domain/identity_models.dart';
import 'package:transport_logistics/domain/repositories/auth_repository.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';

const _a = EnvironmentMembership(environmentId: 'a', name: 'A',
    city: 'Salvador', state: 'BA', role: EnvironmentRole.member);
const _b = EnvironmentMembership(environmentId: 'b', name: 'B',
    city: 'Salvador', state: 'BA', role: EnvironmentRole.member);
const _user = AuthAccount(id: 'user', fullName: 'User', email: 'user@sct.test');
const _other = AuthAccount(id: 'other', fullName: 'Other', email: 'other@sct.test');

IdentitySession _session(EnvironmentMembership env, [AuthAccount user = _user]) =>
    IdentitySession(account: user, memberships: const [_a, _b],
        selectedEnvironment: env);

AccessAssignment _grant(String env, [String user = 'user']) => AccessAssignment(
    id: 'grant-$env-$user', congregationId: env, userId: user,
    role: EventAccessRole.coordinatorHelper,
    scopeKind: AssignmentScopeKind.specificEvent,
    eventIds: ['event-$env'],
    permissions: const {SctPermission.registerPassages: true});

class _NoNetworkClient extends Fake implements SupabaseClient {}

class _Memberships extends Fake implements AuthRepository {
  List<EnvironmentMembership> memberships = const [_a, _b];
  int reads = 0;
  @override
  Future<List<EnvironmentMembership>> listMyEnvironments() async {
    reads++;
    return memberships;
  }
}

class _Identity extends IdentitySessionController {
  _Identity(_Memberships auth, LocalAppStore store)
      : super(authRepository: auth,
          invitationsRepository: const LocalInvitationsRepository(),
          localStore: store);

  IdentitySession _value = _session(_a);
  @override
  IdentitySession get session => _value;
  @override
  AuthAccount? get account => _value.account;
  @override
  EnvironmentMembership? get environment => _value.selectedEnvironment;

  void change(IdentitySession value) {
    _value = value;
    notifyListeners();
  }
}

class _Assignments extends SupabaseAccessAssignmentsRepository {
  _Assignments(SupabaseClient client) : super(client);
  List<AccessAssignment> grants = [_grant('a')];
  final List<String> userReads = [];
  final List<String> eventReads = [];
  Completer<List<AccessAssignment>>? nextRead;
  bool failMembers = false;
  bool failAssignments = false;

  @override
  Future<List<AccessAssignment>> listForUser({
    required String congregationId, required String userId,
  }) async {
    userReads.add('$congregationId/$userId');
    final pending = nextRead;
    nextRead = null;
    if (pending != null) return pending.future;
    if (failAssignments) throw StateError('NETWORK_ERROR');
    return grants.where((a) =>
        a.congregationId == congregationId && a.userId == userId).toList();
  }

  @override
  Future<List<EnvironmentEventSummary>> listEventSummaries(String congregationId) async {
    eventReads.add(congregationId);
    return [EnvironmentEventSummary(id: 'event-$congregationId',
        title: 'Event', congregationId: congregationId)];
  }

  @override
  Future<List<EnvironmentVehicleSummary>> listVehicleSummaries({
    required String congregationId, String? eventId,
  }) async => [];

  @override
  Future<List<EnvironmentMemberSummary>> listMembers(String congregationId) async {
    if (failMembers) throw StateError('MEMBERSHIP_READ_FAILED');
    return [];
  }

  @override
  Future<List<AccessAssignment>> listForEnvironment(String congregationId) async =>
      grants.where((a) => a.congregationId == congregationId).toList();
}

class _Harness {
  final auth = _Memberships();
  final store = LocalAppStore(applyOperationalSeed: false);
  final client = _NoNetworkClient();
  late final identity = _Identity(auth, store);
  late final repo = _Assignments(client);
  late final container = ProviderContainer(overrides: [
    authModeProvider.overrideWithValue(AuthMode.supabase),
    backendModeProvider.overrideWithValue(BackendMode.supabase),
    supabaseClientProvider.overrideWithValue(client),
    authRepositoryProvider.overrideWithValue(auth),
    accessAssignmentsRepositoryProvider.overrideWithValue(repo),
    identitySessionControllerProvider.overrideWith((ref) => identity),
  ]);

  AuthorizationSnapshot get snapshot => container.read(authorizationHydrationProvider);
  AuthorizationHydrationNotifier get notifier =>
      container.read(authorizationHydrationProvider.notifier);
  EventEffectiveAccess access(String env) =>
      container.read(eventEffectiveAccessProvider('event-$env'));

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(UncontrolledProviderScope(container: container,
      child: MaterialApp(home: Consumer(builder: (context, ref, _) {
        final accessA = ref.watch(eventEffectiveAccessProvider('event-a'));
        final accessB = ref.watch(eventEffectiveAccessProvider('event-b'));
        return Scaffold(body: Column(children: [
          if (accessA.canRegisterPassages)
            ElevatedButton(onPressed: () {}, child: const Text('Cadastrar A')),
          if (accessB.canRegisterPassages)
            ElevatedButton(onPressed: () {}, child: const Text('Cadastrar B')),
          if (accessA.canViewFinancialData) const Text('Financeiro A'),
        ]));
      }))));
    await tester.pump();
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    store.dispose();
    await tester.pump();
  }
}

void main() {
  testWidgets('R1.1 periodic revocation removes action on an open screen', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    expect(find.text('Cadastrar A'), findsOneWidget);
    expect(find.text('Financeiro A'), findsOneWidget);
    // Revoke only the delegated permission, not mandatory financial read.
    h.repo.grants = [const AccessAssignment(id: 'grant-a-user',
      congregationId: 'a', userId: 'user', role: EventAccessRole.coordinatorHelper,
      scopeKind: AssignmentScopeKind.specificEvent, eventIds: ['event-a'])];
    await tester.pump(const Duration(seconds: 20));
    await tester.pump();
    expect(find.text('Cadastrar A'), findsNothing);
    expect(find.text('Financeiro A'), findsOneWidget);
    expect(h.snapshot.isReady, isTrue);
    h.repo.grants = [];
    await tester.pump(const Duration(seconds: 20));
    await tester.pump();
    expect(find.text('Financeiro A'), findsNothing);
    expect(h.access('a').hasEventAccess, isFalse);
    await h.close(tester);
  });

  testWidgets('R1.1 read errors and missing membership fail closed and recover', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    h.repo.failAssignments = true;
    await tester.pump(const Duration(seconds: 20));
    await tester.pump();
    expect(h.snapshot.hasError, isTrue);
    expect(h.snapshot.effectiveContext.hasValidSession, isFalse);
    expect(find.text('Cadastrar A'), findsNothing);
    h.repo.failAssignments = false;
    await tester.pump(const Duration(seconds: 20));
    await tester.pump();
    expect(find.text('Cadastrar A'), findsOneWidget);
    // Failure of a later query must also discard the old authorization.
    h.repo.failMembers = true;
    await tester.pump(const Duration(seconds: 20));
    await tester.pump();
    expect(h.snapshot.hasError, isTrue);
    expect(h.snapshot.assignments, isEmpty);
    expect(find.text('Financeiro A'), findsNothing);
    h.repo.failMembers = false;
    h.auth.memberships = const [_b];
    await tester.pump(const Duration(seconds: 20));
    await tester.pump();
    expect(h.snapshot.hasError, isTrue);
    expect(h.access('a').hasEventAccess, isFalse);
    h.auth.memberships = const [_a, _b];
    await tester.pump(const Duration(seconds: 20));
    await tester.pump();
    expect(find.text('Cadastrar A'), findsOneWidget);
    await h.close(tester);
  });

  testWidgets('R1.1 late response cannot restore previous environment or account', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final old = Completer<List<AccessAssignment>>();
    h.repo.nextRead = old;
    final pending = h.notifier.refresh();
    await tester.pump();
    expect(find.text('Cadastrar A'), findsNothing);
    h.repo.grants = [_grant('b', 'other')];
    h.identity.change(_session(_b, _other));
    await tester.pump();
    await tester.pump();
    expect(find.text('Cadastrar B'), findsOneWidget);
    expect(h.snapshot.context.userId, 'other');
    expect(h.snapshot.context.congregationId, 'b');
    final reads = h.repo.eventReads.length;
    old.complete([_grant('a')]);
    await pending;
    await tester.pump();
    expect(h.repo.eventReads.length, reads);
    expect(find.text('Cadastrar B'), findsOneWidget);
    expect(find.text('Cadastrar A'), findsNothing);
    await h.close(tester);
  });

  testWidgets('R1.1 logout cancels polling and ignores late success and failure', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final old = Completer<List<AccessAssignment>>();
    h.repo.nextRead = old;
    final pending = h.notifier.refresh();
    await tester.pump();
    h.identity.change(IdentitySession.empty);
    await tester.pump();
    expect(h.snapshot.loadState, AuthorizationLoadState.idle);
    expect(find.text('Cadastrar A'), findsNothing);
    old.complete([_grant('a')]);
    await pending;
    await tester.pump();
    expect(h.snapshot.loadState, AuthorizationLoadState.idle);
    final reads = h.auth.reads;
    await tester.pump(const Duration(seconds: 40));
    expect(h.auth.reads, reads);
    h.identity.change(_session(_b, _other));
    h.repo.grants = [_grant('b', 'other')];
    await tester.pump();
    await tester.pump();
    expect(find.text('Cadastrar B'), findsOneWidget);
    final failure = Completer<List<AccessAssignment>>();
    h.repo.nextRead = failure;
    final oldFailure = h.notifier.refresh();
    await tester.pump();
    h.repo.grants = [_grant('a')];
    h.identity.change(_session(_a));
    await tester.pump();
    await tester.pump();
    failure.completeError(StateError('late error'));
    await oldFailure;
    await tester.pump();
    expect(h.snapshot.isReady, isTrue);
    expect(find.text('Cadastrar A'), findsOneWidget);
    expect(find.text('Cadastrar B'), findsNothing);
    await h.close(tester);
  });

  testWidgets('R1.1 same user switching environments never retains previous grants', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final old = Completer<List<AccessAssignment>>();
    h.repo.nextRead = old;
    final pending = h.notifier.refresh();
    await tester.pump();
    h.repo.grants = [_grant('b')];
    h.identity.change(_session(_b));
    await tester.pump();
    await tester.pump();
    expect(h.snapshot.context.userId, 'user');
    expect(h.snapshot.context.congregationId, 'b');
    expect(find.text('Cadastrar B'), findsOneWidget);
    old.complete([_grant('a')]);
    await pending;
    await tester.pump();
    expect(find.text('Cadastrar A'), findsNothing);
    expect(find.text('Cadastrar B'), findsOneWidget);
    await h.close(tester);
  });

  testWidgets('R1.1 later assignment read wins when a grant is revoked mid-refresh', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final old = Completer<List<AccessAssignment>>();
    h.repo.nextRead = old;
    final pending = h.notifier.refresh();
    await tester.pump();
    h.repo.grants = [];
    old.complete([_grant('a')]);
    await pending;
    await tester.pump();
    expect(h.snapshot.isReady, isTrue);
    expect(h.snapshot.context.assignments, isEmpty);
    expect(find.text('Cadastrar A'), findsNothing);
    expect(find.text('Financeiro A'), findsNothing);
    await h.close(tester);
  });

  testWidgets('R1.1 timeout discards late result and next poll recovers', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final old = Completer<List<AccessAssignment>>();
    h.repo.nextRead = old;
    await tester.pump(const Duration(seconds: 20));
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
    expect(h.snapshot.hasError, isTrue);
    expect(find.text('Cadastrar A'), findsNothing);
    h.repo.grants = [];
    old.complete([_grant('a')]);
    await tester.pump();
    expect(h.snapshot.hasError, isTrue);
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
    expect(h.snapshot.isReady, isTrue);
    expect(find.text('Cadastrar A'), findsNothing);
    await h.close(tester);
  });
}
