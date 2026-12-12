part of 'realtime_private_r21_live_test.dart';

// R5.2: actual identity controller, Supabase repositories and providers.
// SQL only creates minimal event preconditions and reads independent oracles.
class _R5Actor {
  _R5Actor(String key, this.email, this.password)
      : storage = _MemoryPkceStorage() {
    client = SupabaseClient(_url, key, httpClient: financialBoundary, authOptions: AuthClientOptions(
      authFlowType: AuthFlowType.pkce, pkceAsyncStorage: storage,
      autoRefreshToken: false,
    ));
    container = ProviderContainer(overrides: [
      authModeProvider.overrideWithValue(AuthMode.supabase),
      backendModeProvider.overrideWithValue(BackendMode.supabase),
      supabaseClientProvider.overrideWithValue(client),
    ]);
  }

  final String email, password;
  final _MemoryPkceStorage storage;
  final financialBoundary = _R54WriteBoundary();
  late final SupabaseClient client;
  late final ProviderContainer container;
  bool closed = false;
  bool _closeStarted = false;

  IdentitySessionController get identity => container.read(identitySessionControllerProvider);
  String get id => _r5Uuid(client.auth.currentUser!.id);
  String get jwt => client.auth.currentSession!.accessToken;
  OperationalReadScope? get scope => container.read(operationalReadScopeProvider);
  AccessAssignmentsRepository get assignments => container.read(accessAssignmentsRepositoryProvider);
  EventEffectiveAccess access(String event) => container.read(eventEffectiveAccessProvider(event));

  Future<void> start({bool signup = true}) async {
    final controller = identity;
    await _until(() => !controller.session.restoring);
    if (signup) {
      expect((await controller.signUp(fullName: 'R5 synthetic account',
        email: email, password: password)).ok, isTrue, reason: 'R5 signup');
    }
    if (client.auth.currentSession == null) {
      expect((await controller.signInWithPassword(email: email, password: password)).ok,
          isTrue, reason: 'R5 password login');
    }
    await _until(() => controller.account != null &&
        controller.account?.id == client.auth.currentUser?.id && !controller.session.restoring);
    expect(client.auth.currentSession != null, isTrue);
  }

  void watch(String event) {
    container.listen(operationalReadScopeProvider, (_, __) {});
    container.listen(eventEffectiveAccessProvider(event), (_, __) {});
  }

  Future<void> select(String env) async {
    expect((await identity.selectEnvironment(env)).ok, isTrue);
    await _until(() => scope?.environmentId == env && scope!.isCurrent());
  }

  Future<void> reconcile() => container.read(authorizationHydrationProvider.notifier).reconcile();

  Future<void> close() async {
    if (closed) return;
    if (_closeStarted) throw StateError('R5 actor cleanup did not complete');
    _closeStarted = true;
    try {
      await identity.signOut();
      expect(client.auth.currentSession == null, isTrue, reason: 'R5 logout cleanup');
    } finally {
      try {
        container.dispose();
        await _awaitChannelCount(client, 0);
      } finally {
        try {
          await client.dispose();
        } finally {
          financialBoundary.close();
          storage.clear();
        }
      }
    }
    closed = true;
  }
}

String _r5Uuid(String value) {
  if (!RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
      .hasMatch(value)) throw StateError('R5 invalid fixture UUID');
  return value;
}

Future<void> _r5Denied(Future<dynamic> Function() action, String message) async {
  var denied = false;
  try {
    await action();
  } on PostgrestException catch (error) {
    denied = error.code == 'P0001' && error.message == message;
  }
  expect(denied, isTrue, reason: 'R5 exact server denial: $message');
}

Future<bool> _r5Allowed(_R5Actor actor, String event, String permission) async =>
    await actor.client.rpc('has_event_permission', params: {
      'p_event_id': event, 'p_permission': permission,
    }) == true;

typedef _R5Invite = ({String invitationId, String token, String expiresAt, String email});

Future<void> _verifyR5IdentityJourney(String key) async {
  if (Platform.environment['SCT_R5_INTEGRATED'] != '1' ||
      Platform.environment['SCT_BETA_INAPP_ONLY'] != '1') {
    throw StateError('R5 isolated Beta CI context required');
  }
  final suffix = List.generate(16, (_) => Random.secure().nextInt(16).toRadixString(16)).join();
  final actors = <_R5Actor>[];
  var stage = 'precondition';
  String? cleanupFailure;
  String? pushBaseline;
  Future<_R5Actor> account(String label) async {
    final password = List.generate(40, (_) => Random.secure().nextInt(16).toRadixString(16)).join();
    final actor = _R5Actor(key, 'r52-$label-$suffix@example.test', password);
    actors.add(actor);
    await actor.start();
    expect(actor.identity.session.memberships.isEmpty, isTrue);
    return actor;
  }

  Future<String> environment(_R5Actor actor, String label) async {
    final result = await actor.identity.createEnvironment(
      name: 'R5 $label $suffix', city: 'Salvador', state: 'BA');
    expect(result.ok, isTrue, reason: 'R5 environment creation');
    final id = _r5Uuid(result.message), uid = actor.id;
    await _until(() => actor.identity.session.selectedEnvironment?.environmentId == id);
    expect(await _sql("SELECT count(*) FROM public.congregation_members WHERE congregation_id='$id' AND user_id='$uid' AND role='ADMIN' AND status='ACTIVE'"), '1');
    return id;
  }

  Future<_R5Invite> invite(_R5Actor issuer, _R5Actor target) async {
    final result = await issuer.identity.createInvitation(email: target.email);
    expect(result.ok, isTrue, reason: 'R5 real invitation creation');
    final parsed = parseInvitationCreatePayload(result.message);
    expect(parsed != null, isTrue, reason: 'R5 one-shot invite payload');
    final invitation = parsed!;
    _r5Uuid(invitation.invitationId);
    expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(invitation.token), isTrue);
    return invitation;
  }

  Future<void> accept(_R5Actor target, _R5Invite invitation, String env) async {
    final uid = target.id, iid = invitation.invitationId;
    await target.identity.setPendingInvite(PendingInviteContext(
      invitationId: iid, token: invitation.token));
    expect((await target.identity.acceptPendingInvite()).ok, isTrue, reason: 'R5 invitation controller');
    await _until(() => target.identity.session.selectedEnvironment?.environmentId == env &&
        target.identity.pendingInvite == null);
    expect(await _sql("SELECT count(*) FROM public.congregation_members WHERE congregation_id='$env' AND user_id='$uid' AND role='MEMBER' AND status='ACTIVE'"), '1');
    expect(await _sql("SELECT count(*) FROM public.invitations WHERE id='$iid' AND status='ACCEPTED' AND accepted_at IS NOT NULL"), '1');
    expect(await _sql("SELECT count(*) FROM public.access_assignments WHERE congregation_id='$env' AND user_id='$uid' AND revoked_at IS NULL"), '0');
  }

  Future<dynamic> acceptRpc(_R5Actor target, String id, String token) async =>
      await target.client.rpc('accept_environment_invitation', params: {
        'p_invitation_id': id, 'p_token': token,
      });

  Future<String> assign(_R5Actor issuer, _R5Actor target, String env, String event,
      EventAccessRole role, {List<String> vehicles = const [],
        Map<SctPermission, bool> permissions = const {},
        bool checkIn = false, bool checkOut = false}) async {
    final result = await issuer.assignments.assign(congregationId: env,
      userId: target.id, role: role, scopeKind: AssignmentScopeKind.specificEvent,
      eventIds: [event], permissions: permissions, vehicleIds: vehicles,
      checkInAuthorized: checkIn, checkOutAuthorized: checkOut);
    expect(result.ok, isTrue, reason: 'R5 authenticated delegated assignment');
    return _r5Uuid(result.message);
  }

  Future<dynamic> patch(_R5Actor actor, String event, bool value) async =>
      await actor.client.rpc('patch_event_checkin_settings', params: {
        'p_event_id': event, 'p_captain_checkin_enabled': value,
      });
  Future<String> eventRow(String event) =>
      _sql("SELECT to_jsonb(e)::text FROM public.events e WHERE id='$event'");
  Future<String> uuid() async => _r5Uuid(await _sql('SELECT gen_random_uuid()'));
  Future<String> pushCounts() => _sql(
      "SELECT (SELECT count(*) FROM sct_push_private.outbox)::text || ':' || "
      "(SELECT count(*) FROM sct_push_private.jobs)::text");

  try {
    await _betaAssertFailClosedState();
    final beforePush = await pushCounts();
    pushBaseline = beforePush;
    stage = 'j01_accounts';
    final admin = await account('admin');
    final external = await account('external');
    final coordinator = await account('coordinator');
    final helper = await account('helper');
    final captain = await account('captain');
    final assistant = await account('assistant');
    final member = await account('member');
    expect(actors.map((a) => a.id).toSet().length, 7);
    expect(actors.map((a) => SupabaseRealtimeHub.sessionStamp(a.client.auth.currentSession)).toSet().length, 7);
    final envA = await environment(admin, 'A');
    final envB = await environment(external, 'B');
    expect(envA == envB, isFalse);
    stage = 'j01_invitation';
    final invitation = await invite(admin, coordinator);
    final iid = invitation.invitationId, token = invitation.token;
    final externalId = external.id, coordinatorId = coordinator.id;
    final pendingBefore = await _sql("SELECT to_jsonb(i)::text FROM public.invitations i WHERE id='$iid'");
    // Compare SHA-256 locally; never pass the one-shot token through SQL argv.
    final hash = sha256.convert(utf8.encode(token)).toString();
    expect(await _sql("SELECT count(*) FROM public.invitations WHERE id='$iid' AND token_hash='$hash' AND status='PENDING'"), '1');
    await _r5Denied(() => acceptRpc(external, iid, token), 'EMAIL_MISMATCH');
    final wrongToken = (token.startsWith('0') ? '1' : '0') + token.substring(1);
    await _r5Denied(() => acceptRpc(coordinator, iid, wrongToken), 'INVALID_INVITATION_TOKEN');
    expect((await _sql("SELECT to_jsonb(i)::text FROM public.invitations i WHERE id='$iid'")) == pendingBefore, isTrue);
    expect(await _sql("SELECT count(*) FROM public.congregation_members WHERE congregation_id='$envA' AND user_id IN ('$externalId','$coordinatorId')"), '0');
    await accept(coordinator, invitation, envA);
    await _r5Denied(() => acceptRpc(coordinator, iid, token), 'INVITATION_ALREADY_ACCEPTED');
    for (final actor in [helper, captain, assistant, member]) {
      await accept(actor, await invite(admin, actor), envA);
    }
    await accept(helper, await invite(external, helper), envB);
    expect(await _sql("SELECT count(*) FROM public.congregation_members WHERE congregation_id='$envA' AND status='ACTIVE'"), '6');
    expect(await _sql("SELECT count(*) FROM public.congregation_members WHERE congregation_id='$envB' AND status='ACTIVE'"), '2');

    // R5.3 will prove business creation. These are minimal fixture preconditions.
    stage = 'j01_fixture';
    final event = await uuid(), unassigned = await uuid(), foreign = await uuid();
    final bus = await uuid(), otherBus = await uuid();
    final adminId = admin.id;
    await _sql("""
      INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,minimum_paying_age,status,created_by,captain_checkin_enabled,helper_checkin_enabled)
      VALUES
        ('$event','$envA','R5 journey','REGIONAL_CONVENTION','2027-07-10','2027-07-11',10000,6,'OPEN','$adminId',false,true),
        ('$unassigned','$envA','R5 unassigned','REGIONAL_CONVENTION','2027-07-10','2027-07-11',10000,6,'OPEN','$adminId',false,true),
        ('$foreign','$envB','R5 foreign','REGIONAL_CONVENTION','2027-07-10','2027-07-11',10000,6,'OPEN','$externalId',false,true);
      INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
      VALUES ('$bus','$event','R5 bus A','BUS',40,40,'ACTIVE'),
             ('$otherBus','$event','R5 bus B','BUS',40,40,'ACTIVE');
    """);
    await coordinator.select(envA);
    await helper.select(envA);
    for (final actor in actors) {
      actor.watch(event);
    }
    await _until(() => coordinator.access(event).isReady && coordinator.scope != null);
    expect(coordinator.access(event).canManageEvent, isFalse);
    expect(await _r5Allowed(coordinator, event, 'manage_event'), isFalse);
    final rowBefore = await eventRow(event);
    await _r5Denied(() => patch(coordinator, event, true), 'PERMISSION_DENIED');
    expect((await eventRow(event)) == rowBefore, isTrue);
    expect(await _r5Allowed(member, event, 'view_passenger_lists'), isFalse);
    expect(await _r5Allowed(external, event, 'manage_event'), isFalse);
    expect(await _r5Allowed(external, foreign, 'manage_event'), isTrue);
    stdout.writeln('PASS: R5 J01 live signup environment invitation identity MEMBER and negative mutation');

    stage = 'j02_delegation';
    final coordinatorJwt = coordinator.jwt, helperJwt = helper.jwt;
    final memberScope = coordinator.scope!;
    final coordinatorAssignment = await assign(admin, coordinator, envA, event, EventAccessRole.coordinator);
    await coordinator.reconcile();
    await _until(() => coordinator.access(event).canManageEvent && coordinator.scope != null);
    expect(coordinator.jwt == coordinatorJwt, isTrue);
    expect(memberScope.isCurrent(), isFalse);
    expect(await _r5Allowed(coordinator, unassigned, 'manage_event'), isFalse);
    expect(await _r5Allowed(coordinator, foreign, 'manage_event'), isFalse);
    expect((await patch(coordinator, event, true) as Map)['success'], isTrue);
    expect(await _sql("SELECT captain_checkin_enabled::int FROM public.events WHERE id='$event'"), '1');

    final helperAssignment = await assign(coordinator, helper, envA, event,
        EventAccessRole.coordinatorHelper, permissions: {SctPermission.registerPassages: true});
    await assign(coordinator, captain, envA, event, EventAccessRole.busCaptain, vehicles: [bus]);
    await assign(coordinator, assistant, envA, event, EventAccessRole.captainHelper,
        vehicles: [bus], checkIn: true, checkOut: false);
    await helper.reconcile();
    await captain.reconcile();
    await assistant.reconcile();
    await _until(() => helper.access(event).canRegisterPassages && helper.scope != null &&
        captain.access(event).hasEventAccess && assistant.access(event).hasEventAccess);
    expect(helper.access(event).canViewFinancialData, isTrue);
    expect(helper.access(event).canViewReceipts, isTrue);
    expect(helper.access(event).canManagePayments, isFalse);
    expect(await _r5Allowed(helper, event, 'register_passages'), isTrue);
    expect(await _r5Allowed(helper, event, 'manage_payments'), isFalse);
    for (final actor in [captain, assistant]) {
      expect(actor.access(event).canAccessVehicle(bus), isTrue);
      expect(actor.access(event).canAccessVehicle(otherBus), isFalse);
      expect(actor.access(event).canViewFinancialData, isFalse);
      expect(await _r5Allowed(actor, event, 'view_financial_data'), isFalse);
    }
    expect(assistant.access(event).can(SctPermission.performCheckIn, vehicleId: bus), isTrue);
    expect(assistant.access(event).can(SctPermission.performCheckOut, vehicleId: bus), isFalse);
    final oldHelper = helper.scope!;
    expect((await coordinator.assignments.setPermission(assignmentId: helperAssignment,
      permission: SctPermission.registerPassages, granted: false)).ok, isTrue);
    await helper.reconcile();
    await _until(() => helper.access(event).isReady && !helper.access(event).canRegisterPassages &&
        helper.scope != null);
    expect(helper.jwt == helperJwt, isTrue);
    expect(oldHelper.isCurrent(), isFalse);
    expect(await _r5Allowed(helper, event, 'register_passages'), isFalse);
    expect(helper.access(event).canViewFinancialData, isTrue);
    final beforeHelperDeny = await eventRow(event);
    await _r5Denied(() => patch(helper, event, false), 'PERMISSION_DENIED');
    expect((await eventRow(event)) == beforeHelperDeny, isTrue);

    final activeCoordinator = coordinator.scope!;
    expect((await admin.assignments.revoke(coordinatorAssignment)).ok, isTrue);
    await coordinator.reconcile();
    await _until(() => coordinator.access(event).isReady && !coordinator.access(event).canManageEvent);
    expect(coordinator.jwt == coordinatorJwt, isTrue);
    expect(activeCoordinator.isCurrent(), isFalse);
    expect(await _r5Allowed(coordinator, event, 'manage_event'), isFalse);
    final beforeDenied = await eventRow(event);
    await _r5Denied(() => patch(coordinator, event, false), 'PERMISSION_DENIED');
    expect((await eventRow(event)) == beforeDenied, isTrue);
    await assign(admin, coordinator, envA, event, EventAccessRole.coordinator);
    await coordinator.reconcile();
    await _until(() => coordinator.access(event).canManageEvent && coordinator.scope != null);
    expect(coordinator.jwt == coordinatorJwt, isTrue);
    expect(activeCoordinator.isCurrent(), isFalse);
    expect((await patch(coordinator, event, false) as Map)['success'], isTrue);
    expect(await _sql("SELECT captain_checkin_enabled::int FROM public.events WHERE id='$event'"), '0');
    stdout.writeln('PASS: R5 J02 real delegation same JWT revocation denial exact row and authorized recovery');

    stage = 'j02_environment';
    final original = helper.scope!;
    final repo = helper.container.read(eventsRepositoryProvider);
    expect((await repo.getEvent(event))?.id, event);
    expect(await repo.getEvent(foreign), isNull);
    final lease = OperationalReadLease(original, eventId: event);
    final started = Completer<void>(), delayed = Completer<int>();
    final oldRead = lease.read(() { started.complete(); return delayed.future; });
    final denied = expectLater(oldRead, throwsStateError);
    try {
      await started.future.timeout(const Duration(seconds: 10));
      await helper.select(envB);
      expect(helper.jwt == helperJwt, isTrue);
      expect(original.isCurrent(), isFalse);
      expect(await repo.getEvent(event), isNull);
      expect((await repo.getEvent(foreign))?.id, foreign);
      expect(await _r5Allowed(helper, foreign, 'manage_event'), isFalse);
      final scopeB = helper.scope!;
      delayed.complete(1);
      await denied;
      await helper.select(envA);
      expect(scopeB.isCurrent(), isFalse);
      expect(original.isCurrent(), isFalse);
      expect(helper.jwt == helperJwt, isTrue);
      expect((await repo.getEvent(event))?.id, event);
      expect(await repo.getEvent(foreign), isNull);
    } finally {
      if (!delayed.isCompleted) delayed.complete(1);
      lease.dispose();
      await denied;
    }

    stage = 'j01_relogin';
    final beforeLogout = helper.scope!;
    final stamp = SupabaseRealtimeHub.sessionStamp(helper.client.auth.currentSession);
    await helper.identity.signOut();
    expect(helper.client.auth.currentSession == null, isTrue);
    await _until(() => helper.scope == null && helper.identity.account == null);
    expect(beforeLogout.isCurrent(), isFalse);
    expect((await helper.identity.signInWithPassword(email: helper.email, password: helper.password)).ok, isTrue);
    await _until(() => helper.identity.account != null && !helper.identity.session.restoring);
    await helper.select(envA);
    await _until(() => helper.access(event).canViewFinancialData);
    expect(SupabaseRealtimeHub.sessionStamp(helper.client.auth.currentSession) != stamp, isTrue);
    expect(beforeLogout.isCurrent(), isFalse);
    expect((await repo.getEvent(event))?.id, event);
    expect(await repo.getEvent(foreign), isNull);
    expect(await _r5Allowed(external, foreign, 'manage_event'), isTrue);
    stdout.writeln('PASS: R5 J01 J02 live A-B-A selection stale lease rejection logout relogin and external isolation');

    stage = 'j03_j04_registration';
    await _verifyR5RegistrationJourney(admin: admin, coordinator: coordinator,
      helper: helper, captain: captain, assistant: assistant, member: member,
      external: external, envA: envA, envB: envB);

    stage = 'cleanup_fault';
    final scratch = _R5Actor(key, helper.email, helper.password);
    actors.add(scratch);
    var injected = false;
    OperationalReadScope? scratchScope;
    try {
      try {
        await scratch.start(signup: false);
        await scratch.select(envA);
        scratchScope = scratch.scope!;
        throw StateError('R5_J02_CLEANUP_FAULT');
      } finally {
        await scratch.close();
      }
    } on StateError catch (error) {
      injected = error.message == 'R5_J02_CLEANUP_FAULT';
    }
    expect(injected, isTrue);
    expect(scratchScope != null && !scratchScope.isCurrent(), isTrue);
    expect(scratch.closed, isTrue);
    await _betaAssertFailClosedState();
    expect(await pushCounts(), beforePush, reason: 'R5 creates no Push outbox/jobs');
    stdout.writeln('PASS: R5 J02 injected authenticated cleanup fault retired scope and zero Push delta');
  } catch (error, stack) {
    final line = RegExp(r'r5_identity_journey\.dart:(\d+):\d+').firstMatch(stack.toString())?.group(1) ?? 'unavailable';
    fail('R5.2 failed stage=$stage category=${_safeError(error)} line=$line');
  } finally {
    for (final actor in actors.reversed) {
      try {
        await actor.close();
      } catch (error) {
        cleanupFailure ??= _safeError(error);
      }
    }
    await _betaAssertFailClosedState();
    if (pushBaseline != null) expect(await pushCounts(), pushBaseline, reason: 'R5 cleanup retains zero Push delta');
    if (cleanupFailure != null) fail('R5.2 cleanup failed category=$cleanupFailure');
  }
  stdout.writeln('PASS: R5.2 J01 J02 mandatory integrated identity journey and session cleanup verified');
}
