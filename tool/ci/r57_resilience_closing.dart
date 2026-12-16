part of 'realtime_private_r21_live_test.dart';

// R5.7 / J10–J11: same authenticated event after J09 — in-app notifications,
// outage reconciliation without duplicate retry, Push fail-closed, archive and
// physical-delete guards with history preservation. No F4/Push arming.
Future<void> _verifyR57ResilienceClosing({
  required _R5Actor admin,
  required _R5Actor coordinator,
  required _R5Actor helper,
  required _R5Actor captain,
  required _R5Actor assistant,
  required _R5Actor member,
  required _R5Actor external,
  required TransportEvent event,
  required String passage,
  required Map<String, Passenger> pax,
  required List<EventDay> days,
  required List<Vehicle> vehicles,
}) async {
  final eid = _r5Uuid(event.id);
  final pid = _r5Uuid(passage);
  var stage = 'preconditions';

  Future<String> pushCounts() => _sql(
      "SELECT (SELECT count(*) FROM sct_push_private.outbox)::text || ':' || "
      "(SELECT count(*) FROM sct_push_private.jobs)::text");
  Future<String> finance() => _sql("""
    SELECT jsonb_build_object(
      'totals',(SELECT to_jsonb(s) FROM public.passage_financial_summary s
          WHERE s.passage_id='$pid'),
      'all',(SELECT jsonb_agg(to_jsonb(s) ORDER BY s.passage_id)
          FROM public.passage_financial_summary s WHERE s.event_id='$eid')
    )::text
  """);
  Future<String> persisted() => _sql("""
    SELECT coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.id),'[]'::jsonb)::text
    FROM public.passenger_allocations a
    JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
    JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
    WHERE ep.event_id='$eid'
  """);
  Future<String> receiptGraph() => _sql("""
    SELECT jsonb_build_object(
      'receipts',(SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY r.id),'[]'::jsonb)
        FROM public.payment_receipts r JOIN public.payments y ON y.id=r.payment_id
        JOIN public.passages p ON p.id=y.passage_id WHERE p.event_id='$eid'),
      'objects',(SELECT coalesce(jsonb_agg(to_jsonb(o) ORDER BY o.name),'[]'::jsonb)
        FROM storage.objects o WHERE o.bucket_id='payment-receipts'
          AND split_part(o.name,'/',1)='$eid')
    )::text
  """);
  Future<String> eventStatus() =>
      _sql("SELECT status::text FROM public.events WHERE id='$eid'");
  Future<String> eventTheme() =>
      _sql("SELECT theme FROM public.events WHERE id='$eid'");

  Future<NotificationSnapshot> loadNotifs(_R5Actor actor) async {
    final repo = actor.container.read(notificationsRepositoryProvider);
    expect(repo, isNotNull, reason: 'R57 notifications repository required');
    return repo!.load();
  }

  Future<void> waitUnreadAtLeast(_R5Actor actor, int minimum) async {
    final deadline = DateTime.now().add(const Duration(seconds: 40));
    while (true) {
      final snap = await loadNotifs(actor);
      if (snap.unreadCount >= minimum) return;
      if (DateTime.now().isAfter(deadline)) {
        throw TimeoutException('R57 notification unread barrier');
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  try {
    await _betaAssertFailClosedState();
    expect(admin.id, isNotEmpty);
    expect(pax['R5 guardian'], isNotNull);
    final beforePush = await pushCounts();
    final beforeFinance = await finance();
    final beforePersisted = await persisted();
    final beforeReceipts = await receiptGraph();
    expect((jsonDecode(beforeReceipts) as Map)['receipts'], isNotEmpty);
    expect(await eventStatus(), 'OPEN');

    stage = 'j10_notifications';
    final coordListen =
        coordinator.container.listen(notificationsRepositoryProvider, (_, __) {});
    final helperListen =
        helper.container.listen(notificationsRepositoryProvider, (_, __) {});
    final memberListen =
        member.container.listen(notificationsRepositoryProvider, (_, __) {});
    final externalListen =
        external.container.listen(notificationsRepositoryProvider, (_, __) {});
    try {
      final beforeCoord = await loadNotifs(coordinator);
      final beforeHelper = await loadNotifs(helper);

      final eventsRepo = coordinator.container.read(eventsRepositoryProvider);
      final themeMarker =
          'R57 J10 ${DateTime.now().toUtc().microsecondsSinceEpoch}';
      expect(
        (await eventsRepo.updateEvent(event.copyWith(theme: themeMarker))).ok,
        isTrue,
        reason: 'R57 authorized theme update',
      );
      expect(await eventTheme(), themeMarker);

      await waitUnreadAtLeast(coordinator, beforeCoord.unreadCount + 1);
      await waitUnreadAtLeast(helper, beforeHelper.unreadCount + 1);
      final afterCoord = await loadNotifs(coordinator);
      final afterHelper = await loadNotifs(helper);
      expect(afterCoord.total, greaterThanOrEqualTo(beforeCoord.total + 1));
      expect(afterHelper.total, greaterThanOrEqualTo(beforeHelper.total + 1));

      final coordNewest = afterCoord
          .page(limit: 50)
          .firstWhere((n) => n.isUnread && n.eventId == eid);
      final helperNewest = afterHelper
          .page(limit: 50)
          .firstWhere((n) => n.isUnread && n.eventId == eid);
      expect(coordNewest.id == helperNewest.id, isFalse,
          reason: 'each recipient owns a distinct notification row');

      final parallel = await Future.wait([
        coordinator.container
            .read(notificationsRepositoryProvider)!
            .markRead(coordNewest.id),
        helper.container
            .read(notificationsRepositoryProvider)!
            .markRead(helperNewest.id),
      ]);
      expect(parallel, [true, true]);
      final committedRead = (await loadNotifs(coordinator))
          .page(limit: 50)
          .firstWhere((n) => n.id == coordNewest.id)
          .readAt;
      expect(committedRead, isNotNull);
      expect(
        await coordinator.container
            .read(notificationsRepositoryProvider)!
            .markRead(coordNewest.id),
        isTrue,
        reason: 'idempotent mark-read',
      );
      expect(
        (await loadNotifs(coordinator))
            .page(limit: 50)
            .firstWhere((n) => n.id == coordNewest.id)
            .readAt,
        committedRead,
      );

      final memberAfter = await loadNotifs(member);
      final externalAfter = await loadNotifs(external);
      expect(
        memberAfter.page(limit: 200).any((n) => n.eventId == eid),
        isFalse,
        reason: 'member without event assignment must not see EVENT audience',
      );
      expect(
        externalAfter.page(limit: 200).any((n) => n.eventId == eid),
        isFalse,
        reason: 'external congregation must not see this event notice',
      );
      expect(
        await member.container
            .read(notificationsRepositoryProvider)!
            .markRead(coordNewest.id),
        isFalse,
      );
      expect(
        await external.container
            .read(notificationsRepositoryProvider)!
            .markRead(coordNewest.id),
        isFalse,
      );

      expect(await pushCounts(), beforePush);
      await _betaAssertFailClosedState();
      stdout.writeln(
        'PASS: R57 J10 in-app notification concurrent mark-read session isolation and Push fail-closed',
      );

      stage = 'j10_outage_reconcile';
      final themeBeforeFault = await eventTheme();
      final faultTheme =
          'R57 outage ${DateTime.now().toUtc().microsecondsSinceEpoch}';
      // Product path: EventsRepository.updateEvent maps transport faults to
      // StoreResult (communication failure). Prove commit + lost response via
      // the R54 boundary (exactly one successful upstream) then reconcile with
      // a read — never a second write/retry.
      coordinator.financialBoundary.arm(
        '/rest/v1/rpc/update_transport_event',
        beforeSend: false,
      );
      final lost =
          await eventsRepo.updateEvent(event.copyWith(theme: faultTheme));
      expect(lost.ok, isFalse,
          reason: 'lost committed response surfaces as StoreResult failure');
      expect(lost.message, 'Falha de comunicação com o servidor.');
      coordinator.financialBoundary.verifyAndDisarm(commits: 1);
      expect(await eventTheme(), faultTheme,
          reason: 'committed update survives lost response');
      expect(themeBeforeFault == faultTheme, isFalse);

      // Reconcile presentation to canonical SQL — no second write attempt.
      final refreshed = await eventsRepo.getEvent(eid);
      expect(refreshed, isNotNull);
      expect(refreshed!.theme, faultTheme);
      expect(await finance(), beforeFinance);
      expect(await persisted(), beforePersisted);
      expect(await pushCounts(), beforePush);
      await _betaAssertFailClosedState();
      stdout.writeln(
        'PASS: R57 J10 authorized mutation during outage reconciliation without duplicate retry',
      );
    } finally {
      coordListen.close();
      helperListen.close();
      memberListen.close();
      externalListen.close();
    }

    stage = 'j10_actual_realtime_recovery';
    // Independent authenticated observer of the same canonical event. Reuse
    // the real loopback TCP proxy from R2.3; coordinator keeps its own link.
    final link = await _LocalLink.start();
    final storage = _MemoryPkceStorage();
    final observer = SupabaseClient(link.url, await _localKey(),
      authOptions: AuthClientOptions(authFlowType: AuthFlowType.pkce,
        pkceAsyncStorage: storage, autoRefreshToken: false));
    final hub = SupabaseRealtimeHub(observer);
    StreamSubscription<void>? transport;
    StreamSubscription<String>? snapshots;
    var signals = 0, transportErrors = 0, readErrors = 0;
    final values = <String>[];
    try {
      await observer.auth.signInWithPassword(email: helper.email, password: helper.password);
      expect(observer.auth.currentUser?.id, helper.id);
      final stamp = SupabaseRealtimeHub.sessionStamp(observer.auth.currentSession);
      expect(stamp, isNotNull);
      transport = hub.watchTables(['events'], eventId: eid).listen(
        (_) => signals++, onError: (Object _) => transportErrors++);
      snapshots = hub.watchSnapshots<String>(['events'], () async {
        final row = await observer.from('events').select('theme').eq('id', eid).single();
        return row['theme'] as String;
      }, eventId: eid).listen(values.add, onError: (Object _) => readErrors++);
      final initial = await eventTheme();
      await _until(() => signals > 0 && values.isNotEmpty && values.last == initial);
      await _awaitChannelCount(observer, 2);
      link.cut();
      await _until(() => transportErrors > 0);
      final missed = 'R57 TCP missed ${DateTime.now().toUtc().microsecondsSinceEpoch}';
      final writer = coordinator.container.read(eventsRepositoryProvider);
      expect((await writer.updateEvent(event.copyWith(theme: missed))).ok, isTrue);
      expect(await eventTheme(), missed);
      await _until(() => readErrors > 0);
      expect(values.last, initial);
      expect(values, isNot(contains(missed)));
      final beforeReconnect = signals;
      link.restore();
      await _until(() => signals > beforeReconnect && values.contains(missed), seconds: 65);
      expect(SupabaseRealtimeHub.sessionStamp(observer.auth.currentSession) == stamp, isTrue);
      await _awaitChannelCount(observer, 2);
      final beforeUpdate = signals;
      final recovered = 'R57 TCP recovered ${DateTime.now().toUtc().microsecondsSinceEpoch}';
      expect((await writer.updateEvent(event.copyWith(theme: recovered))).ok, isTrue);
      expect(await eventTheme(), recovered);
      await _until(() => signals > beforeUpdate && values.contains(recovered));
      expect(await finance(), beforeFinance);
      expect(await persisted(), beforePersisted);
      expect(await receiptGraph(), beforeReceipts);
      expect(await pushCounts(), beforePush);
      await _betaAssertFailClosedState();
      await transport.cancel();
      transport = null;
      await snapshots.cancel();
      snapshots = null;
      await _awaitChannelCount(observer, 0);
    } finally {
      link.restore();
      try {
        await transport?.cancel();
        await snapshots?.cancel();
        await hub.dispose();
      } finally {
        try {
          await observer.dispose();
        } finally {
          await link.dispose();
          storage.clear();
        }
      }
    }
    stdout.writeln('PASS: R58 J10 canonical event actual TCP interruption authenticated reconciliation CDC and channel cleanup');

    stage = 'j11_archive';
    final eventsAdmin = admin.container.read(eventsRepositoryProvider);
    final eventsCoord = coordinator.container.read(eventsRepositoryProvider);
    final eventsHelper = helper.container.read(eventsRepositoryProvider);
    final eventsCaptain = captain.container.read(eventsRepositoryProvider);
    final eventsMember = member.container.read(eventsRepositoryProvider);
    final eventsExternal = external.container.read(eventsRepositoryProvider);

    for (final actorRepo in [
      (eventsHelper, 'helper'),
      (eventsCaptain, 'captain'),
      (eventsMember, 'member'),
      (eventsExternal, 'external'),
    ]) {
      final denied = await actorRepo.$1.deleteEvent(eid, confirmed: true);
      expect(denied.ok, isFalse, reason: '${actorRepo.$2} archive denied');
      expect(
        denied.errorCode == 'PERMISSION_DENIED' ||
            denied.message.toLowerCase().contains('permiss'),
        isTrue,
        reason: '${actorRepo.$2} must surface permission denial',
      );
    }
    expect(await eventStatus(), 'OPEN');
    expect(await finance(), beforeFinance);
    expect(await persisted(), beforePersisted);

    var physicalDenied = false;
    try {
      await coordinator.client.from('events').delete().eq('id', eid);
    } catch (_) {
      physicalDenied = true;
    }
    expect(physicalDenied, isTrue,
        reason: 'authenticated physical DELETE blocked');
    expect(await eventStatus(), 'OPEN');
    expect(await persisted(), beforePersisted);

    final impact = await eventsCoord.describeDeletionImpact(eid);
    expect(impact.hasFinancialRecords, isTrue);
    final confirm = await eventsCoord.deleteEvent(eid, confirmed: false);
    expect(confirm.needsConfirm, isTrue);

    expect((await eventsCoord.deleteEvent(eid, confirmed: true)).ok, isTrue);
    expect(await eventStatus(), 'ARCHIVED');
    expect(await eventsCoord.getEvent(eid), isNull);
    expect(
      (await eventsCoord.getEvent(eid, includeDeleted: true))?.isDeleted,
      isTrue,
    );
    expect(await finance(), beforeFinance,
        reason: 'archive preserves financial summary');
    expect(await persisted(), beforePersisted,
        reason: 'archive preserves allocation history');

    expect((await eventsAdmin.deleteEvent(eid, confirmed: true)).ok, isTrue,
        reason: 'idempotent archive');
    expect(await eventStatus(), 'ARCHIVED');
    expect(await receiptGraph(), beforeReceipts,
        reason: 'archive preserves exact receipt metadata and Storage object records');
    stdout.writeln('PASS: R58 J11 archive retains exact receipt metadata and Storage object records');

    stage = 'j11_historical_reads';
    // Same synthetic receipt whose bytes and identity were checked in J06.
    final rows = (jsonDecode(beforeReceipts) as Map)['receipts'] as List;
    final original = rows.singleWhere((r) => r['file_name'] == 'r54-synthetic.png');
    final receiptId = _r5Uuid(original['id'] as String);
    final paymentId = _r5Uuid(original['payment_id'] as String);
    final receiptPath = original['storage_path'] as String;
    final expectedBytes = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=');
    for (final actor in [coordinator, helper]) {
      stage = 'j11_historical_receipt_listing';
      final receipts = actor.container.read(receiptsRepositoryProvider) as RemoteReceiptAccess;
      final attachments = await receipts.listForPayment(paymentId);
      stage = 'j11_historical_receipt_selection';
      final listed = attachments.singleWhere((r) => r.id == receiptId);
      stage = 'j11_historical_receipt_content';
      expect(listed.storagePath, receiptPath);
      expect(await receipts.download(listed), expectedBytes);
    }
    stage = 'j11_historical_reads';
    for (final actor in [captain, assistant, member, external]) {
      expect(await actor.client.from('payment_receipts').select('id').eq('id',receiptId),isEmpty);
      var denied = false;
      try {
        await actor.client.storage.from(SupabaseReceiptsRepository.bucket).download(receiptPath);
      } on StorageException catch (error) {
        denied = ['400','401','403','404'].contains(error.statusCode.toString());
      }
      expect(denied,isTrue,reason:'historical receipt must remain private');
    }
    expect(await eventsExternal.getEvent(eid,includeDeleted:true),isNull);
    expect(await eventsCoord.getEvent(eid),isNull);
    final archived = (await eventsCoord.getEvent(eid,includeDeleted:true))!;
    expect(archived.isDeleted,isTrue);
    // Explicit historical repository reads, not the ordinary operational sheet
    // (which hides archived events). No new export permission is granted.
    final archivedDays = await eventsCoord.daysForEvent(eid);
    final archivedVehicles = await coordinator.container.read(vehiclesRepositoryProvider).listVehicles(eid);
    final archivedPassengers = await coordinator.container.read(passengersRepositoryProvider).listPassengers(eid);
    final archivedAllocations = await coordinator.container.read(allocationsRepositoryProvider).listForEvent(eid,activeOnly:false);
    expect(archivedAllocations,hasLength(13));
    expect(archivedAllocations.where((a)=>a.isActive),hasLength(5));
    final bus = archivedVehicles.singleWhere((v)=>v.name=='R5 bus');
    final day = archivedDays.singleWhere((d)=>d.id==days.last.id);
    // Refresh canonical grants, then request historical event metadata explicitly.
    // Operational hydration deliberately omits ARCHIVED events; never depend on
    // a pre-archive snapshot or turn on archived events in the operational UI.
    await coordinator.container.read(authorizationHydrationProvider.notifier).refresh();
    final operational = coordinator.access(eid);
    expect(operational.isReady,isTrue);
    expect(operational.canExportVehicleList(bus.id),isFalse);
    final ctx = operational.context;
    expect(ctx.userId,coordinator.id);
    final env = ctx.congregationId!;
    final history = await coordinator.client.rpc(
      'list_environment_event_summaries',
      params:{'p_congregation_id':env,'p_include_archived':true});
    expect((history as List).where((r)=>r['event_id']==eid),hasLength(1));
    final historicalVehicles = await coordinator.client.rpc(
      'list_environment_vehicle_summaries',
      params:{'p_congregation_id':env,'p_event_id':eid});
    expect((historicalVehicles as List).where((r)=>r['vehicle_id']==bus.id && r['event_id']==eid),hasLength(1));
    // Fresh ACL confirmation after the explicit reads; no synthetic grants.
    await coordinator.container.read(authorizationHydrationProvider.notifier).refresh();
    final latest = coordinator.access(eid);
    expect(latest.isReady,isTrue);
    expect(latest.context.userId,coordinator.id);
    expect(latest.context.congregationId,env);
    expect(latest.canExportVehicleList(bus.id),isFalse);
    final fresh = latest.context;
    final access = EventEffectiveAccess(
      eventId:eid,loadState:latest.loadState,isRemote:true,resolver:latest.resolver,
      context:AuthorizationContext(
        userId:fresh.userId,congregationId:fresh.congregationId,
        isEnvironmentAdmin:fresh.isEnvironmentAdmin,
        isCongregationMember:fresh.isCongregationMember,
        membershipActive:fresh.membershipActive,assignments:fresh.assignments,
        eventCongregationIds:{...fresh.eventCongregationIds,eid:env},
        vehicleEventIds:{...fresh.vehicleEventIds,bus.id:eid}));
    expect(access.canExportVehicleList(bus.id),isTrue);
    expect(access.canExportVehicleList('00000000-0000-4000-8000-000000000000'),isFalse);
    stdout.writeln('PASS: R612 J11 explicit archived metadata fresh ACL operational denial');
    final historicalExport = await PassengerListExportService.generateFromData(
      event:archived,eventId:eid,vehicle:bus,vehicleId:bus.id,days:archivedDays,
      dayId:day.id,dayLabel:day.label,
      allocations:archivedAllocations.where((a)=>a.isActive&&a.vehicleId==bus.id&&a.dayId==day.id).toList(),
      passengersById:{for(final p in archivedPassengers)p.id:p},
      options:const PassengerListExportOptions(kind:PassengerListExportKind.full,
        format:PassengerListExportFormat.docx,sortMode:PassengerListSortMode.alphabetical),
      authorizationContext:access.context,authorizedOverride:access.canExportVehicleList(bus.id));
    expect(historicalExport.result.status,PassengerListExportStatus.success);
    expect(historicalExport.document!.passengerCount,2);
    final archiveDoc = ZipDecoder().decodeBytes(historicalExport.document!.bytes).findFile('word/document.xml');
    expect(archiveDoc,isNotNull);
    final docText = utf8.decode(archiveDoc!.content as List<int>).replaceAll(RegExp(r'<[^>]+>'),'');
    for(final name in ['R5 above','R5 guardian','R5 under']){
      expect(docText,contains(name));
    }
    expect(await finance(),beforeFinance);
    expect(await persisted(),beforePersisted);
    stdout.writeln('PASS: R58 J11 historical receipt bytes ACL and authorized archived data export');

    expect(await pushCounts(), beforePush);
    await _betaAssertFailClosedState();
    stdout.writeln(
      'PASS: R57 J11 archive protected delete denial history preservation and cleanup',
    );
  } catch (error, stack) {
    final line = RegExp(r'r57_resilience_closing\.dart(?::|\s+)(\d+):\d+')
            .firstMatch(stack.toString())
            ?.group(1) ??
        'unavailable';
    stdout.writeln(
        'R57 failed stage=$stage category=${_safeError(error)} line=$line');
    rethrow;
  }
}
