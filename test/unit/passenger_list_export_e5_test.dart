import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_colo_group_colors.dart';
import 'package:transport_logistics/features/event/export/passenger_list_docx_generator.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_builder.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_projector.dart';
import 'package:transport_logistics/features/event/export/passenger_list_pdf_generator.dart';
import 'package:transport_logistics/features/event/export/passenger_list_projection_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore signedStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Coord E5', role: UserRole.coordinator);
    return store;
  }

  ({
    LocalAppStore store,
    String eventId,
    String dayId,
    String vehicleId,
    String joaoId,
    String carlosId,
    String anaId,
    String pedroId,
    String mariaId,
    String luciaId,
    String minorId,
  })
  seedClean() {
    final store = signedStore();
    const fare = 3150;
    final created = store.createEvent(
      theme: 'E5 export',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 12, 12),
      end: DateTime(2026, 12, 12),
      dailyFareCents: fare,
    );
    expect(created.ok, isTrue);
    final eventId = created.message;
    final dayId = store.daysForEvent(eventId).single.id;
    expect(
      store
          .addVehicle(
            eventId: eventId,
            name: 'Ônibus E5',
            type: VehicleType.bus,
            physicalCapacity: 40,
            localCapacity: 40,
            stops: const [
              VehicleStop(id: 's1', name: 'Praça Central', sequence: 1),
              VehicleStop(id: 's2', name: 'Terminal Norte', sequence: 2),
              VehicleStop(id: 's3', name: 'Bairro Sul', sequence: 3),
            ],
          )
          .ok,
      isTrue,
    );
    final vehicleId = store.vehiclesForEvent(eventId).single.id;

    final passage = store.createPassage(
      eventId: eventId,
      buyerName: 'Família E5',
      paidCents: fare * 4,
      method: PaymentMethod.pix,
      confirmBypass: true,
      registrationDate: CivilDate.parse('2026-11-20'),
      paymentDate: CivilDate.parse('2026-11-20'),
      payerNameSnapshot: 'Família E5',
      paymentAllocations: [
        for (var i = 0; i < 4; i++)
          PaymentAllocationSpec(
            passengerDraftIndex: i,
            dayId: dayId,
            amountCents: fare,
          ),
      ],
      passengers: [
        PassengerDraft(
          name: 'João Responsável',
          category: PassengerCategory.adult,
          documentType: 'CPF',
          documentNumber: '111.111.111-11',
          dayIds: [dayId],
        ),
        PassengerDraft(
          name: 'Carlos Tutor',
          category: PassengerCategory.adult,
          documentType: 'RG',
          documentNumber: '22.222.222-2',
          dayIds: [dayId],
        ),
        PassengerDraft(
          name: 'Lúcia Sem Vínculo',
          category: PassengerCategory.adult,
          documentType: 'CPF',
          documentNumber: '333.333.333-33',
          dayIds: [dayId],
        ),
        PassengerDraft(
          name: 'Miguel Menor',
          category: PassengerCategory.minor,
          responsibleName: 'Tutor Menor',
          documentType: 'Certidão',
          documentNumber: 'MENOR-1',
          dayIds: [dayId],
        ),
      ],
    );
    expect(passage.ok, isTrue, reason: passage.message);
    final passageId = store.passagesForEvent(eventId).single.id;
    String idOf(String name) =>
        store.passengersForEvent(eventId).firstWhere((p) => p.name == name).id;

    final joaoId = idOf('João Responsável');
    final carlosId = idOf('Carlos Tutor');
    final luciaId = idOf('Lúcia Sem Vínculo');
    final minorId = idOf('Miguel Menor');

    String addColo(String name, String responsibleId, String doc) {
      final r = store.addPassenger(
        passageId: passageId,
        newPassenger: PassengerDraft(
          name: name,
          category: PassengerCategory.colo,
          birthDate: DateTime(2024, 1, 1),
          documentType: 'Certidão',
          documentNumber: doc,
          responsiblePassengerId: responsibleId,
          dayIds: [dayId],
        ),
      );
      expect(r.ok, isTrue, reason: r.message);
      return r.message;
    }

    final anaId = addColo('Ana COLO', joaoId, 'COLO-ANA');
    final pedroId = addColo('Pedro COLO', joaoId, 'COLO-PEDRO');
    final mariaId = addColo('Maria COLO', carlosId, 'COLO-MARIA');

    final stopByName = {
      'João Responsável': 's2',
      'Carlos Tutor': 's1',
      'Lúcia Sem Vínculo': 's3',
      'Miguel Menor': 's1',
      'Ana COLO': 's3',
      'Pedro COLO': 's1',
      'Maria COLO': 's2',
    };

    for (final p in store.passengersForEvent(eventId)) {
      expect(
        store
            .allocate(
              passengerId: p.id,
              vehicleId: vehicleId,
              dayId: dayId,
              stopId: stopByName[p.name],
            )
            .ok,
        isTrue,
        reason: p.name,
      );
    }

    return (
      store: store,
      eventId: eventId,
      dayId: dayId,
      vehicleId: vehicleId,
      joaoId: joaoId,
      carlosId: carlosId,
      anaId: anaId,
      pedroId: pedroId,
      mariaId: mariaId,
      luciaId: luciaId,
      minorId: minorId,
    );
  }

  group('E5 — cores determinísticas', () {
    test('mesma composição → mesmas cores; chaves ordenadas', () {
      final a = PassengerListColoGroupColors.assign(['r-b', 'r-a']);
      final b = PassengerListColoGroupColors.assign(['r-a', 'r-b']);
      expect(a['r-a'], b['r-a']);
      expect(a['r-b'], b['r-b']);
      expect(a['r-a'], isNot(equals(a['r-b'])));
      expect(a['r-a'], PassengerListColoGroupColors.palette[0]);
      expect(a['r-b'], PassengerListColoGroupColors.palette[1]);
    });

    test('excede paleta sem colisão silenciosa', () {
      final ids = [for (var i = 0; i < 20; i++) 'resp-$i'];
      final map = PassengerListColoGroupColors.assign(ids);
      expect(map.values.toSet(), hasLength(20));
    });
  });

  group('E5 — observações', () {
    test('COLO e responsável textual; MENOR sem rótulo COLO', () {
      expect(
        PassengerListPdfGenerator.formatObservations(
          isMinor: false,
          isStudent: false,
          needsResponsible: true,
          responsibleName: 'João',
          isColo: true,
        ),
        'Colo | Responsável: João',
      );
      expect(
        PassengerListDocxGenerator.formatObservations(
          isMinor: false,
          isStudent: false,
          needsResponsible: false,
          responsibleName: null,
          linkedColoNames: const ['Ana', 'Pedro'],
        ),
        'Responsável pelos Colos: Ana, Pedro',
      );
      expect(
        PassengerListPdfGenerator.formatObservations(
          isMinor: true,
          isStudent: false,
          needsResponsible: true,
          responsibleName: 'Tutor',
        ),
        'Menor | Responsável: Tutor',
      );
    });
  });

  group('E5 — projeção e vínculos', () {
    test('1–10) grupos, textos, MENOR sem destaque, sem vínculo sem cor', () {
      final s = seedClean();
      final prepared = PassengerListExportBuilder.prepare(
        store: s.store,
        vehicleId: s.vehicleId,
        dayId: s.dayId,
        sortMode: PassengerListSortMode.alphabetical,
      );
      expect(prepared.hasMissingPassengers, isFalse);
      expect(
        prepared.issues.any(
          (i) =>
              i.kind ==
              PassengerListExportIssueKind.inconsistentColoResponsibleLink,
        ),
        isFalse,
      );
      // Assentos (sem Colo) + Colos à parte.
      expect(prepared.data.header.passengerCount, 4);
      expect(prepared.data.header.coloCount, 3);
      expect(
        prepared.data.header.passengerQuantityLabel,
        '4 (+3 colos)',
      );

      final full = PassengerListExportProjector.projectFull(prepared);
      expect(full, isA<FullPassengerListProjectionSuccess>());
      final rows = (full as FullPassengerListProjectionSuccess).data.rows;

      FullPassengerListExportRow byName(String name) =>
          rows.firstWhere((r) => r.fullName == name);

      final joao = byName('João Responsável');
      final ana = byName('Ana COLO');
      final pedro = byName('Pedro COLO');
      final carlos = byName('Carlos Tutor');
      final maria = byName('Maria COLO');
      final lucia = byName('Lúcia Sem Vínculo');
      final minor = byName('Miguel Menor');

      expect(ana.isColo, isTrue);
      expect(pedro.isColo, isTrue);
      expect(maria.isColo, isTrue);
      expect(ana.responsibleName, 'João Responsável');
      expect(pedro.responsibleName, 'João Responsável');
      expect(maria.responsibleName, 'Carlos Tutor');

      expect(joao.linkedColoNames, ['Ana COLO', 'Pedro COLO']);
      expect(carlos.linkedColoNames, ['Maria COLO']);

      expect(ana.groupFillArgb, isNotNull);
      expect(ana.groupFillArgb, pedro.groupFillArgb);
      expect(ana.groupFillArgb, joao.groupFillArgb);
      expect(maria.groupFillArgb, carlos.groupFillArgb);
      expect(ana.groupFillArgb, isNot(equals(maria.groupFillArgb)));

      expect(lucia.groupFillArgb, isNull);
      expect(lucia.isColo, isFalse);
      expect(minor.isColo, isFalse);
      expect(minor.groupFillArgb, isNull);
      expect(minor.isMinor, isTrue);
    });

    test('11–14) ordenações preservam vínculos e cores', () {
      final s = seedClean();
      final alpha = PassengerListExportBuilder.prepare(
        store: s.store,
        vehicleId: s.vehicleId,
        dayId: s.dayId,
        sortMode: PassengerListSortMode.alphabetical,
      );
      final byStop = PassengerListExportBuilder.prepare(
        store: s.store,
        vehicleId: s.vehicleId,
        dayId: s.dayId,
        sortMode: PassengerListSortMode.byStop,
      );

      Map<String, int?> colorsOf(PassengerListExportResult r) => {
        for (final p in r.data.passengers)
          if (p.fullName != null) p.fullName!: p.groupFillArgb,
      };
      expect(colorsOf(alpha), colorsOf(byStop));

      final alphaNames = alpha.data.passengers.map((p) => p.fullName).toList();
      final stopNames = byStop.data.passengers.map((p) => p.fullName).toList();
      expect(alphaNames, isNot(equals(stopNames)));

      final alphaIdx = {
        for (var i = 0; i < alpha.data.passengers.length; i++)
          alpha.data.passengers[i].fullName!: i,
      };
      expect(
        (alphaIdx['Ana COLO']! - alphaIdx['João Responsável']!).abs(),
        greaterThan(1),
      );
    });

    test('4–5) vínculo inconsistente bloqueia exportação', () async {
      final s = seedClean();
      await s.store.flushPersist();
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('sct_local_state_v3');
      expect(raw, isNotNull);
      final map = jsonDecode(raw!) as Map<String, dynamic>;
      final passengers = (map['passengers'] as List)
          .cast<Map<String, dynamic>>();
      final ana = passengers.firstWhere((p) => p['id'] == s.anaId);
      ana['responsiblePassengerId'] = 'id-inexistente';
      SharedPreferences.setMockInitialValues({
        'sct_local_state_v3': jsonEncode(map),
      });
      final restored = LocalAppStore();
      await restored.hydrate();
      restored.signIn(name: 'Coord E5', role: UserRole.coordinator);

      final prepared = PassengerListExportBuilder.prepare(
        store: restored,
        vehicleId: s.vehicleId,
        dayId: s.dayId,
        sortMode: PassengerListSortMode.alphabetical,
      );
      expect(
        prepared.issues.any(
          (i) =>
              i.kind ==
              PassengerListExportIssueKind.inconsistentColoResponsibleLink,
        ),
        isTrue,
      );
      expect(
        PassengerListExportProjector.projectFull(prepared),
        isA<FullPassengerListProjectionBlocked>(),
      );
      expect(
        PassengerListExportProjector.projectSimple(prepared),
        isA<SimplePassengerListProjectionBlocked>(),
      );
    });

    test('15) nome atualizado do responsável reflete na exportação', () {
      final s = seedClean();
      final passage = s.store.passagesForEvent(s.eventId).single;
      final drafts = s.store
          .passengersForEvent(s.eventId)
          .where((p) => p.passageId == passage.id)
          .map(
            (p) => PassengerDraft(
              id: p.id,
              name: p.id == s.joaoId ? 'João Atualizado' : p.name,
              category: p.category,
              birthDate: p.birthDate,
              documentType: p.documentType,
              documentNumber: p.documentNumber,
              responsibleName: p.responsibleName,
              responsiblePassengerId: p.responsiblePassengerId,
              dayIds: p.dayIds,
            ),
          )
          .toList();
      expect(
        s.store
            .updatePassage(
              passageId: passage.id,
              eventId: s.eventId,
              buyerName: passage.buyerName,
              method: PaymentMethod.pix,
              passengers: drafts,
            )
            .ok,
        isTrue,
      );
      final prepared = PassengerListExportBuilder.prepare(
        store: s.store,
        vehicleId: s.vehicleId,
        dayId: s.dayId,
        sortMode: PassengerListSortMode.alphabetical,
      );
      final ana = prepared.data.passengers.firstWhere(
        (p) => p.passengerId == s.anaId,
      );
      expect(ana.responsibleName, 'João Atualizado');
    });
  });

  group('E5 — PDF/DOCX', () {
    test('16–26) PDF completo/simplificado com COLO e privacidade', () async {
      final s = seedClean();
      final prepared = PassengerListExportBuilder.prepare(
        store: s.store,
        vehicleId: s.vehicleId,
        dayId: s.dayId,
        sortMode: PassengerListSortMode.alphabetical,
      );
      final fullProj =
          PassengerListExportProjector.projectFull(prepared)
              as FullPassengerListProjectionSuccess;
      final simpleProj =
          PassengerListExportProjector.projectSimple(prepared)
              as SimplePassengerListProjectionSuccess;

      final fullPdf = await PassengerListPdfGenerator.generateFull(
        fullProj.data,
      );
      final simplePdf = await PassengerListPdfGenerator.generateSimple(
        simpleProj.data,
      );
      expect(fullPdf, isNotEmpty);
      expect(simplePdf, isNotEmpty);

      final audit = simpleProj.data
          .privacyAuditValues()
          .map((e) => '$e')
          .join('|');
      expect(audit.contains('111.111.111-11'), isFalse);
      expect(audit.contains('COLO-ANA'), isFalse);
      expect(audit.contains('MENOR-1'), isFalse);

      final anaFull = fullProj.data.rows.firstWhere(
        (r) => r.isColo && r.fullName == 'Ana COLO',
      );
      expect(anaFull.documentNumber, 'COLO-ANA');
      expect(anaFull.groupFillArgb, isNotNull);
    });

    test('27–35) DOCX sombreamento, bordas e privacidade simple', () async {
      final s = seedClean();
      final prepared = PassengerListExportBuilder.prepare(
        store: s.store,
        vehicleId: s.vehicleId,
        dayId: s.dayId,
        sortMode: PassengerListSortMode.byStop,
      );
      final fullProj =
          PassengerListExportProjector.projectFull(prepared)
              as FullPassengerListProjectionSuccess;
      final simpleProj =
          PassengerListExportProjector.projectSimple(prepared)
              as SimplePassengerListProjectionSuccess;

      final fullDocx = await PassengerListDocxGenerator.generateFull(
        fullProj.data,
      );
      final simpleDocx = await PassengerListDocxGenerator.generateSimple(
        simpleProj.data,
      );

      final fullXml = _docxDocumentXml(fullDocx);
      final simpleAll = _docxAllXml(simpleDocx);

      expect(fullXml.contains('insideV'), isTrue);
      expect(fullXml.contains('insideH'), isTrue);
      expect(fullXml.contains('tblHeader'), isTrue);
      expect(fullXml.contains('cantSplit'), isTrue);
      expect(fullXml.contains('COLO'), isTrue);
      expect(fullXml.contains('Responsável: João Responsável'), isTrue);

      final joaoColor = fullProj.data.rows
          .firstWhere((r) => r.fullName == 'João Responsável')
          .groupFillArgb!;
      final hex = PassengerListColoGroupColors.toDocxHex(joaoColor);
      expect(fullXml.contains('w:fill="$hex"'), isTrue);

      expect(simpleAll.contains('COLO'), isTrue);
      expect(simpleAll.toLowerCase().contains('cpf'), isFalse);
      expect(simpleAll.contains('111.111.111-11'), isFalse);
      expect(simpleAll.contains('COLO-ANA'), isFalse);
      expect(simpleAll.contains('22.222.222-2'), isFalse);
    });
  });
}

String _docxDocumentXml(List<int> bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final file = archive.findFile('word/document.xml');
  expect(file, isNotNull);
  return utf8.decode(file!.content as List<int>);
}

String _docxAllXml(List<int> bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final buf = StringBuffer();
  for (final f in archive.files) {
    if (!f.isFile) continue;
    if (!f.name.endsWith('.xml') && !f.name.endsWith('.rels')) continue;
    buf.write(utf8.decode(f.content as List<int>));
  }
  return buf.toString();
}
