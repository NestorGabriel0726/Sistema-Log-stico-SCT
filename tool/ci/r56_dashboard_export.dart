part of 'realtime_private_r21_live_test.dart';

// R5.6 / J09: same authenticated event after J08 — live Dashboard consumers,
// M7 PDF/DOCX content vs independent SQL, export ACL and revocation-before-delivery.
Future<void> _verifyR56DashboardExport({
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
  final eid = _r5Uuid(event.id), pid = _r5Uuid(passage);
  final d1 = _r5Uuid(days.first.id), d2 = _r5Uuid(days.last.id);
  final bus = vehicles.singleWhere((v) => v.name == 'R5 bus');
  final car = vehicles.singleWhere((v) => v.name == 'R5 car');
  final busId = _r5Uuid(bus.id), carId = _r5Uuid(car.id);
  final env = _r5Uuid(coordinator.scope!.environmentId);
  var stage = 'preconditions';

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
  Future<dynamic> capacityOracle() => _sql("""
    SELECT jsonb_object_agg(vehicle_id::text||'|'||event_day_id::text,
      jsonb_build_array(active_allocations_count,total_people_count,colo_allocations_count,available_seats))::text
    FROM public.vehicle_daily_capacity_summary WHERE event_id='$eid'
  """).then(jsonDecode);
  Future<List<String>> activeNames(String vehicleId, String dayId) async {
    final raw = await _sql("""
      SELECT coalesce(jsonb_agg(ep.full_name_snapshot ORDER BY lower(ep.full_name_snapshot), ep.id),'[]'::jsonb)::text
      FROM public.passenger_allocations a
      JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
      JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
      WHERE ep.event_id='$eid' AND a.vehicle_id='$vehicleId' AND pd.event_day_id='$dayId'
        AND a.status='ACTIVE'
    """);
    return (jsonDecode(raw) as List).map((e) => e as String).toList();
  }

  // Same PDF literal extraction as passenger_list_pdf_m5 / m71 unit gates:
  // dart_pdf stores Tj/TJ chunks; naive latin1.contains misses split names.
  String unescapePdfLiteral(String s) => s
      .replaceAllMapped(RegExp(r'\\([0-7]{1,3})'), (m) {
        return String.fromCharCode(int.parse(m.group(1)!, radix: 8));
      })
      .replaceAll(r'\(', '(')
      .replaceAll(r'\)', ')')
      .replaceAll(r'\\', r'\');
  String pdfExtractedText(Uint8List bytes) {
    final asText = latin1.decode(bytes, allowInvalid: true);
    final buf = StringBuffer();
    for (final m in RegExp(
      r'\[\(([^\)]*)\)\]\s*TJ|\(([^\)]*)\)\s*Tj',
    ).allMatches(asText)) {
      final chunk = m.group(1) ?? m.group(2) ?? '';
      buf.write(unescapePdfLiteral(chunk));
      buf.write(' ');
    }
    buf.write(asText);
    return buf.toString();
  }
  bool pdfContains(Uint8List bytes, String needle) {
    final extracted = pdfExtractedText(bytes);
    if (extracted.contains(needle)) return true;
    final collapsed = extracted.replaceAll(RegExp(r'\s+'), ' ');
    if (collapsed.contains(needle)) return true;
    final escaped = needle.codeUnits.map((c) {
      if (c >= 32 && c <= 126 && c != 0x28 && c != 0x29 && c != 0x5C) {
        return String.fromCharCode(c);
      }
      return '\\${c.toRadixString(8).padLeft(3, '0')}';
    }).join();
    return extracted.contains(escaped);
  }
  String docxText(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final buf = StringBuffer();
    for (final f in archive.files) {
      if (!f.isFile) continue;
      if (!f.name.endsWith('.xml') && !f.name.endsWith('.rels')) continue;
      buf.write(utf8.decode(f.content as List<int>));
    }
    return buf.toString();
  }
  // Adjacent w:t runs can split a passenger name across XML nodes.
  String docxSearchable(String xml) => xml
      .replaceAll(RegExp(r'</w:t[^>]*>\s*<w:t[^>]*>'), '')
      .replaceAll(RegExp(r'<[^>]+>'), '');
  void assertNoFinance(String text, String label) {
    for (final needle in const [
      '98760', '74070', '12345', 'total_expected', 'total_paid',
      'R\$', 'centavos', 'pendingCents', 'expectedCents',
    ]) {
      expect(text.contains(needle), isFalse, reason: '$label must omit $needle');
    }
  }
  void assertContainsNamesInText(String text, List<String> names, String label) {
    for (final name in names) {
      expect(text.contains(name), isTrue, reason: '$label missing $name');
    }
  }
  void assertContainsNamesInPdf(
    Uint8List bytes,
    List<String> names,
    String label,
  ) {
    for (final name in names) {
      expect(pdfContains(bytes, name), isTrue, reason: '$label missing $name');
    }
  }

  try {
    await _betaAssertFailClosedState();
    expect(admin.id, isNotEmpty);
    expect(pax['R5 guardian'], isNotNull);
    final beforeFinance = await finance();
    final beforePersisted = await persisted();
    final expectedCapacity = await capacityOracle();
    expect(jsonDecode(beforePersisted) as List, hasLength(13));

    stage = 'dashboard_live';
    final allocProvider = eventAllocationsProvider(eid);
    final totalsProvider = eventFinancialTotalsProvider(eid);
    final passengersProvider = eventPassengersProvider(eid);
    final vehiclesProvider = eventVehiclesProvider(eid);
    final daysProvider = eventDaysProvider(eid);
    final passagesProvider = eventPassagesProvider(eid);
    final allocSub = coordinator.container.listen(allocProvider, (_, __) {});
    final totalsSub = coordinator.container.listen(totalsProvider, (_, __) {});
    final passengersSub = coordinator.container.listen(passengersProvider, (_, __) {});
    final vehiclesSub = coordinator.container.listen(vehiclesProvider, (_, __) {});
    final daysSub = coordinator.container.listen(daysProvider, (_, __) {});
    final passagesSub = coordinator.container.listen(passagesProvider, (_, __) {});
    try {
      await coordinator.container.read(allocProvider.future);
      await coordinator.container.read(totalsProvider.future);
      await coordinator.container.read(passengersProvider.future);
      await coordinator.container.read(vehiclesProvider.future);
      final liveDays = await coordinator.container.read(daysProvider.future);
      final livePassages = await coordinator.container.read(passagesProvider.future);
      await _until(() {
        final a = withoutObsoleteOperationalData(coordinator.container.read(allocProvider));
        final t = withoutObsoleteOperationalData(coordinator.container.read(totalsProvider));
        final p = withoutObsoleteOperationalData(coordinator.container.read(passengersProvider));
        final v = withoutObsoleteOperationalData(coordinator.container.read(vehiclesProvider));
        return a.hasValue && !a.hasError && t.hasValue && !t.hasError &&
            p.hasValue && !p.hasError && v.hasValue && !v.hasError &&
            a.requireValue.length == 13;
      });
      final liveAllocations =
          withoutObsoleteOperationalData(coordinator.container.read(allocProvider)).requireValue;
      final liveTotals =
          withoutObsoleteOperationalData(coordinator.container.read(totalsProvider)).requireValue;
      final livePassengers =
          withoutObsoleteOperationalData(coordinator.container.read(passengersProvider)).requireValue;
      final liveVehicles =
          withoutObsoleteOperationalData(coordinator.container.read(vehiclesProvider)).requireValue;
      expect(liveAllocations.where((a) => a.isActive), hasLength(5));
      expect(liveDays.map((d) => d.id).toSet(), {d1, d2});
      // J07 adds disposable race/substitution vehicles on the same event; the
      // canonical bus/car must remain, but the live catalog is not size-2.
      final liveVehicleIds = liveVehicles.map((v) => v.id).toSet();
      expect(liveVehicleIds, containsAll({busId, carId}));
      expect(liveVehicles.where((v) => v.id == busId || v.id == carId), hasLength(2));

      final dashboard = OverviewSnapshot.fromData(
        event: event,
        days: liveDays,
        passengers: livePassengers,
        vehicles: liveVehicles,
        allocations: liveAllocations,
        passages: livePassages,
        serverTotals: liveTotals,
      );
      expect(dashboard.finance.expectedCents, 98760);
      expect(dashboard.finance.paidCents, 98760);
      expect(dashboard.finance.pendingCents, 0);
      expect({
        for (final s in dashboard.stats)
          '${s.vehicleId}|${s.dayId}': [
            s.occupied,
            s.peopleTransported,
            s.coloCount,
            s.capacity - s.occupied,
          ],
      }, expectedCapacity);

      // Search / filters / history over the same live consumers (Dashboard tab
      // rules), not a parallel fixture.
      final searchable = PassengersQuery.uniqueById(livePassengers);
      expect(
        searchable.where((p) => PassengersQuery.matchesSearch(p, 'R5 guardian')),
        hasLength(1),
      );
      expect(
        searchable.where((p) => PassengersQuery.matchesSearch(p, 'no-such-r56')),
        isEmpty,
      );
      final passageById = {for (final g in livePassages) g.id: g};
      final passengersById = {for (final p in livePassengers) p.id: p};
      FinancialStatus? statusOf(String passageId) {
        final g = passageById[passageId];
        if (g == null) return null;
        return PassageFinancialCalculator.financialStatus(
          passage: g,
          event: event,
          passengerById: (id) => passengersById[id],
        );
      }
      final counts = PassengersQuery.countByFilter(
        passengers: searchable,
        event: event,
        financialStatusOfPassage: statusOf,
      );
      expect(counts.unpaid, 0);
      expect(counts.minor, searchable.where(PassengersQuery.matchesMinor).length);
      expect(counts.student, searchable.where(PassengersQuery.matchesStudent).length);
      expect(counts.colo, searchable.where(PassengersQuery.matchesColo).length);
      final captainScoped = PassengersQuery.forVehicleScope(
        passengers: searchable,
        allocations: liveAllocations,
        authorizedVehicleIds: {busId},
      );
      expect(captainScoped, isNotEmpty);
      expect(
        captainScoped.every((p) => liveAllocations.any(
              (a) => a.passengerId == p.id && a.vehicleId == busId,
            )),
        isTrue,
      );
      expect(liveAllocations.where((a) => !a.isActive), hasLength(8));
      expect(await finance(), beforeFinance);
      expect(await persisted(), beforePersisted);
      stdout.writeln(
        'PASS: R56 J09 Dashboard live providers capacity finance SQL parity same event',
      );

      stage = 'm7_documents';
      final busNames = await activeNames(busId, d2);
      final carNames = await activeNames(carId, d1);
      expect(busNames, isNotEmpty);
      expect(carNames, isNotEmpty);
      final day2 = liveDays.singleWhere((d) => d.id == d2);
      final day1 = liveDays.singleWhere((d) => d.id == d1);
      final busVehicle = liveVehicles.singleWhere((v) => v.id == busId);
      final carVehicle = liveVehicles.singleWhere((v) => v.id == carId);

      Future<PassengerListGeneratedDocument> generate({
        required _R5Actor actor,
        required Vehicle vehicle,
        required EventDay day,
        required PassengerListExportOptions options,
        bool? authorizedOverride,
      }) async {
        final access = actor.access(eid);
        final allowed = authorizedOverride ?? access.canExportVehicleList(vehicle.id);
        final schedule = vehicle.remoteDepartureFor(day.id);
        final generated = await PassengerListExportService.generateFromData(
          event: event,
          eventId: eid,
          vehicle: vehicle,
          vehicleId: vehicle.id,
          days: liveDays,
          dayId: day.id,
          dayLabel: day.label,
          allocations: liveAllocations
              .where((a) => a.vehicleId == vehicle.id && a.dayId == day.id)
              .toList(),
          passengersById: passengersById,
          options: options,
          departureMinutes: schedule?.departureMinutes,
          departureLabel: schedule?.departureLabel,
          authorizationContext: access.context,
          authorizedOverride: allowed,
        );
        expect(generated.result.status, PassengerListExportStatus.success,
            reason: 'R56 authorized export ${options.kind}/${options.format}');
        expect(generated.document, isNotNull);
        expect(generated.document!.passengerCount, greaterThan(0));
        return generated.document!;
      }

      final fullPdf = await generate(
        actor: coordinator,
        vehicle: busVehicle,
        day: day2,
        options: const PassengerListExportOptions(
          kind: PassengerListExportKind.full,
          format: PassengerListExportFormat.pdf,
          sortMode: PassengerListSortMode.alphabetical,
        ),
      );
      final simplePdf = await generate(
        actor: coordinator,
        vehicle: busVehicle,
        day: day2,
        options: const PassengerListExportOptions(
          kind: PassengerListExportKind.simple,
          format: PassengerListExportFormat.pdf,
          sortMode: PassengerListSortMode.byStop,
        ),
      );
      final fullDocx = await generate(
        actor: coordinator,
        vehicle: busVehicle,
        day: day2,
        options: const PassengerListExportOptions(
          kind: PassengerListExportKind.full,
          format: PassengerListExportFormat.docx,
          sortMode: PassengerListSortMode.alphabetical,
        ),
      );
      final simpleDocx = await generate(
        actor: coordinator,
        vehicle: busVehicle,
        day: day2,
        options: const PassengerListExportOptions(
          kind: PassengerListExportKind.simple,
          format: PassengerListExportFormat.docx,
          sortMode: PassengerListSortMode.byStop,
        ),
      );
      final carDocx = await generate(
        actor: captain,
        vehicle: carVehicle,
        day: day1,
        options: const PassengerListExportOptions(
          kind: PassengerListExportKind.full,
          format: PassengerListExportFormat.docx,
          sortMode: PassengerListSortMode.alphabetical,
        ),
      );

      expect(utf8.decode(fullPdf.bytes.take(5).toList()), '%PDF-');
      expect(fullDocx.fileName.toLowerCase(), contains('.docx'));
      expect(ZipDecoder().decodeBytes(fullDocx.bytes).findFile('word/document.xml'),
          isNotNull);

      final fullPdfText = pdfExtractedText(fullPdf.bytes);
      final simplePdfText = pdfExtractedText(simplePdf.bytes);
      final fullDocxXml = docxText(fullDocx.bytes);
      final simpleDocxXml = docxText(simpleDocx.bytes);
      final carDocxXml = docxText(carDocx.bytes);
      final fullDocxFlat = docxSearchable(fullDocxXml);
      final simpleDocxFlat = docxSearchable(simpleDocxXml);
      final carDocxFlat = docxSearchable(carDocxXml);

      assertContainsNamesInPdf(fullPdf.bytes, busNames, 'full PDF');
      assertContainsNamesInPdf(simplePdf.bytes, busNames, 'simple PDF');
      assertContainsNamesInText(fullDocxFlat, busNames, 'full DOCX');
      assertContainsNamesInText(simpleDocxFlat, busNames, 'simple DOCX');
      assertContainsNamesInText(carDocxFlat, carNames, 'captain other-vehicle DOCX');
      // Header passengerCount is seated seats (incl. paying Colo), not total
      // ACTIVE people — exempt Colo still appear in names/SQL but not here.
      int seatedFor(String vehicleId, String dayId) => livePassengers
          .where(
            (p) =>
                liveAllocations.any(
                  (a) =>
                      a.isActive &&
                      a.vehicleId == vehicleId &&
                      a.dayId == dayId &&
                      a.passengerId == p.id,
                ) &&
                p.occupiesSeatForEvent(event),
          )
          .length;
      final busSeated = seatedFor(busId, d2);
      final carSeated = seatedFor(carId, d1);
      // Independent SQL capacity view already compared with the Dashboard.
      // The export counter must agree with physical occupancy as well.
      expect(busSeated, expectedCapacity['$busId|$d2'][0]);
      expect(carSeated, expectedCapacity['$carId|$d1'][0]);
      expect(busSeated, lessThanOrEqualTo(busNames.length));
      expect(carSeated, lessThanOrEqualTo(carNames.length));
      for (final document in [fullPdf, simplePdf, fullDocx, simpleDocx]) {
        expect(document.passengerCount, busSeated,
            reason: 'bus export primary (seated) count must equal live seated rows');
      }
      expect(carDocx.passengerCount, carSeated,
          reason: 'car export primary (seated) rows must match live seated car/d1');
      // Bus passengers may appear on the car list only as responsibleName
      // (R5 guardian for R5 minor). That is not a vehicle-list leak.
      final carActivePassengers = livePassengers.where(
        (p) => liveAllocations.any(
          (a) =>
              a.isActive &&
              a.vehicleId == carId &&
              a.dayId == d1 &&
              a.passengerId == p.id,
        ),
      );
      final allowedBusNamesOnCar = <String>{
        for (final p in carActivePassengers)
          if ((p.responsibleName ?? '').trim().isNotEmpty)
            p.responsibleName!.trim(),
      };
      for (final name in busNames) {
        if (carNames.contains(name) || allowedBusNamesOnCar.contains(name)) {
          continue;
        }
        expect(
          carDocxFlat.contains(name),
          isFalse,
          reason: 'car export must not include bus passenger $name',
        );
      }
      expect(fullDocxFlat.contains(busVehicle.name), isTrue);
      // M7 puts the event-day label in the sanitized filename only — the
      // document header carries vehicle/stops/departure, not day.label.
      final dayFileToken = PassengerListExportFilename.sanitize(day2.label);
      expect(dayFileToken, isNotEmpty);
      expect(fullDocx.fileName.contains(dayFileToken), isTrue,
          reason: 'full DOCX filename must carry sanitized day label');
      expect(fullPdf.fileName.contains(dayFileToken), isTrue,
          reason: 'full PDF filename must carry sanitized day label');
      final busDeparture = busVehicle.remoteDepartureFor(d2)?.departureLabel;
      if (busDeparture != null && busDeparture.trim().isNotEmpty) {
        expect(
          fullDocxFlat.contains(busDeparture) ||
              pdfContains(fullPdf.bytes, busDeparture),
          isTrue,
          reason: 'header must carry bus/d2 departure $busDeparture',
        );
      }
      for (final stop in busVehicle.stops) {
        expect(
          fullDocxFlat.contains(stop.name) || pdfContains(fullPdf.bytes, stop.name),
          isTrue,
        );
      }
      // Alphabetical: names appear in SQL alpha order in full DOCX body.
      var cursor = 0;
      for (final name in busNames) {
        final at = fullDocxFlat.indexOf(name, cursor);
        expect(at, greaterThanOrEqualTo(0), reason: 'alpha order for $name');
        cursor = at + name.length;
      }
      // Verify primary cells rather than searching flattened text (a guardian
      // name can also appear in observations and in the header).
      // Full DOCX IDA/VOLTA cells embed nested 1×1 <w:tbl> with their own
      // <w:tr>; strip those first so outer passenger rows close correctly.
      List<List<String>> primaryRows(Uint8List bytes, {required int columns}) {
        final file = ZipDecoder().decodeBytes(bytes).findFile('word/document.xml');
        expect(file, isNotNull);
        var xml = utf8.decode(file!.content as List<int>);
        final nestedTbl = RegExp(
          r'<w:tbl\b[^>]*>(?:(?!<w:tbl\b).)*?</w:tbl>',
          dotAll: true,
        );
        while (true) {
          RegExpMatch? nested;
          for (final match in nestedTbl.allMatches(xml)) {
            if (!match.group(0)!.contains('Passageiro')) {
              nested = match;
              break;
            }
          }
          if (nested == null) break;
          xml = xml.replaceFirst(nested.group(0)!, '');
        }
        final rows = [
          for (final row in RegExp(r'<w:tr(?:\s[^>]*)?>(.*?)</w:tr>', dotAll: true).allMatches(xml))
            [
              for (final cell in RegExp(r'<w:tc(?:\s[^>]*)?>(.*?)</w:tc>', dotAll: true).allMatches(row.group(1)!))
                RegExp(r'<w:t(?:\s[^>]*)?>(.*?)</w:t>', dotAll: true)
                    .allMatches(cell.group(1)!).map((m) => m.group(1)!).join()
            ]
        ].where((row) => row.length == columns).toList();
        expect(rows, isNotEmpty, reason: 'passenger table with $columns columns');
        return rows;
      }
      final fullRows = primaryRows(fullDocx.bytes, columns: 7);
      final simpleRows = primaryRows(simpleDocx.bytes, columns: 4);
      expect(fullRows.first, ['Nº','Passageiro','Documento','Ponto de embarque','Observações','IDA','VOLTA']);
      expect(simpleRows.first, ['Nº','Passageiro','Ponto de embarque','Observações']);
      expect(fullRows.skip(1).map((row) => row[1]).toList(), busNames);
      final stopRows = jsonDecode(await _sql("""
        SELECT jsonb_agg(jsonb_build_array(ep.full_name_snapshot,a.stop_id) ORDER BY lower(ep.full_name_snapshot),ep.id)::text
        FROM public.passenger_allocations a
        JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
        JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
        WHERE ep.event_id='$eid' AND a.vehicle_id='$busId' AND pd.event_day_id='$d2' AND a.status='ACTIVE'
      """)) as List;
      final stopsById = {for (final stop in busVehicle.stops) stop.id: stop};
      final stopsByName = {
        for (final row in stopRows) row[0] as String: stopsById[row[1]]
      };
      expect(stopsByName.keys.toSet(), busNames.toSet());
      expect(stopsByName.values.every((stop) => stop != null), isTrue);
      final byStop = [...busNames]..sort((a,b) {
        final order = stopsByName[a]!.sequence.compareTo(stopsByName[b]!.sequence);
        return order == 0 ? a.toLowerCase().compareTo(b.toLowerCase()) : order;
      });
      expect(simpleRows.skip(1).map((row) => row[1]).toList(), byStop);
      for (var i = 1; i < fullRows.length; i++) {
        final row = fullRows[i];
        expect(row, hasLength(7));
        expect(row[0], i.toString().padLeft(2, '0'));
        expect(row[3], stopsByName[row[1]]!.name);
        final passenger = livePassengers.singleWhere((p) => p.name == row[1]);
        final number = passenger.documentNumber?.trim();
        if (number != null && number.isNotEmpty) {
          expect(row[2], contains(number));
          expect(pdfContains(fullPdf.bytes, number), isTrue);
          expect(simpleDocxFlat.contains(number), isFalse);
          expect(pdfContains(simplePdf.bytes, number), isFalse);
        }
        if (passenger.category == PassengerCategory.colo) {
          expect(row[4], contains('Colo'));
          expect(row[4], contains('R5 guardian'));
        }
      }
      for (var i = 1; i < simpleRows.length; i++) {
        final row = simpleRows[i];
        expect(row, hasLength(4));
        expect(row[0], i.toString().padLeft(2, '0'));
        expect(row[2], stopsByName[row[1]]!.name);
      }
      for (final text in [fullDocxFlat, simpleDocxFlat]) {
        expect(text, contains('R5 guardian'));
        expect(text, contains('R5 student'));
      }
      for (final pdf in [fullPdf, simplePdf]) {
        expect(pdfContains(pdf.bytes, 'R5 guardian'), isTrue);
        expect(pdfContains(pdf.bytes, 'R5 student'), isTrue);
      }
      stdout.writeln('PASS: R58 J09 M7 exact primary rows SQL occupancy stop order and private document projection');
      assertNoFinance(fullPdfText, 'full PDF');
      assertNoFinance(simplePdfText, 'simple PDF');
      assertNoFinance(fullDocxFlat, 'full DOCX');
      assertNoFinance(simpleDocxFlat, 'simple DOCX');
      assertNoFinance(carDocxFlat, 'car DOCX');
      expect(await finance(), beforeFinance);
      expect(await persisted(), beforePersisted);
      stdout.writeln(
        'PASS: R56 J09 M7 PDF DOCX complete simplified content vs SQL no finance',
      );

      stage = 'export_acl';
      expect(coordinator.access(eid).canExportVehicleList(busId), isTrue);
      expect(captain.access(eid).canExportLists, isTrue);
      expect(captain.access(eid).canAccessVehicle(carId), isFalse);
      expect(captain.access(eid).canExportVehicleList(carId), isTrue,
          reason: 'existing same-event captain export contract');
      expect(helper.access(eid).canExportLists, isFalse);
      expect(helper.access(eid).canExportVehicleList(busId), isFalse);
      expect(assistant.access(eid).hasEventAccess, isFalse);
      expect(assistant.access(eid).canExportVehicleList(busId), isFalse);
      expect(member.access(eid).canExportVehicleList(busId), isFalse);
      expect(external.access(eid).canExportVehicleList(busId), isFalse);

      for (final actor in [helper, assistant, member, external]) {
        final denied = await PassengerListExportService.generateFromData(
          event: event,
          eventId: eid,
          vehicle: busVehicle,
          vehicleId: busId,
          days: liveDays,
          dayId: d2,
          dayLabel: day2.label,
          allocations: liveAllocations
              .where((a) => a.vehicleId == busId && a.dayId == d2)
              .toList(),
          passengersById: passengersById,
          options: const PassengerListExportOptions(
            kind: PassengerListExportKind.simple,
            format: PassengerListExportFormat.pdf,
            sortMode: PassengerListSortMode.alphabetical,
          ),
          authorizationContext: actor.access(eid).context,
          authorizedOverride: actor.access(eid).canExportVehicleList(busId),
        );
        expect(denied.result.status, PassengerListExportStatus.unauthorized);
        expect(denied.document, isNull);
      }

      final captainJwt = captain.jwt;
      final delivered = await generate(
        actor: captain,
        vehicle: busVehicle,
        day: day2,
        options: const PassengerListExportOptions(
          kind: PassengerListExportKind.simple,
          format: PassengerListExportFormat.pdf,
          sortMode: PassengerListSortMode.alphabetical,
        ),
      );
      expect(delivered.bytes, isNotEmpty);

      final captainAssignment = (await coordinator.assignments.listForUser(
        congregationId: env,
        userId: captain.id,
      )).singleWhere((a) =>
          a.eventIds.contains(eid) && a.role == EventAccessRole.busCaptain);
      expect((await coordinator.assignments.revoke(captainAssignment.id)).ok, isTrue);
      await captain.reconcile();
      await _until(() =>
          captain.access(eid).isReady && !captain.access(eid).canExportVehicleList(busId));
      expect(captain.jwt == captainJwt, isTrue);

      final blocked = await PassengerListExportService.generateFromData(
        event: event,
        eventId: eid,
        vehicle: busVehicle,
        vehicleId: busId,
        days: liveDays,
        dayId: d2,
        dayLabel: day2.label,
        allocations: liveAllocations
            .where((a) => a.vehicleId == busId && a.dayId == d2)
            .toList(),
        passengersById: passengersById,
        options: const PassengerListExportOptions(
          kind: PassengerListExportKind.simple,
          format: PassengerListExportFormat.pdf,
          sortMode: PassengerListSortMode.alphabetical,
        ),
        authorizationContext: captain.access(eid).context,
        // Sheet ANDs live canExportVehicleList at delivery time.
        authorizedOverride: captain.access(eid).canExportVehicleList(busId),
      );
      expect(blocked.result.status, PassengerListExportStatus.unauthorized);
      expect(blocked.document, isNull);

      // Restore captain for R5.7 continuity on the same event.
      expect(
        (await coordinator.assignments.assign(
          congregationId: env,
          userId: captain.id,
          role: EventAccessRole.busCaptain,
          scopeKind: AssignmentScopeKind.specificEvent,
          eventIds: [eid],
          vehicleIds: [busId],
        )).ok,
        isTrue,
      );
      await captain.reconcile();
      await _until(() => captain.access(eid).canExportVehicleList(busId));
      expect(captain.jwt == captainJwt, isTrue);
      expect(await finance(), beforeFinance);
      expect(await persisted(), beforePersisted);
      expect(await capacityOracle(), expectedCapacity);
      await _betaAssertFailClosedState();
      stdout.writeln(
        'PASS: R56 J09 export ACL matrix captain other vehicle revocation before delivery',
      );
    } finally {
      passagesSub.close();
      daysSub.close();
      vehiclesSub.close();
      passengersSub.close();
      totalsSub.close();
      allocSub.close();
    }

    await _verifyR57ResilienceClosing(
      admin: admin,
      coordinator: coordinator,
      helper: helper,
      captain: captain,
      assistant: assistant,
      member: member,
      external: external,
      event: event,
      passage: passage,
      pax: pax,
      days: days,
      vehicles: vehicles,
    );
  } catch (error, stack) {
    final line = RegExp(r'r56_dashboard_export\.dart(?::|\s+)(\d+):\d+')
            .firstMatch(stack.toString())
            ?.group(1) ??
        'unavailable';
    stdout.writeln('R56 failed stage=$stage category=${_safeError(error)} line=$line');
    rethrow;
  }
}
