import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/check_in_vehicle_team.dart';
import 'package:transport_logistics/features/event/export/passenger_list_colo_group_colors.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_builder.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_options.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_projector.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_service.dart';
import 'package:transport_logistics/features/event/export/passenger_list_projection_models.dart';

({String documentXml, String headerXml}) _extractDocxXmls(Uint8List bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final docXml = archive.firstWhere((f) => f.name == 'word/document.xml');
  final headerXml = archive.firstWhere((f) => f.name == 'word/header1.xml');
  return (
    documentXml: utf8.decode(docXml.content as List<int>),
    headerXml: utf8.decode(headerXml.content as List<int>),
  );
}

String _pdfHeaderString(Uint8List bytes) => String.fromCharCodes(bytes.take(8));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  const eventId = 'ev-remote-1';
  const dayId = 'day-remote-1';
  const dayLabel = 'Sábado 15/08';
  const vehicleId = 'veh-remote-1';
  final event = TransportEvent(id: eventId, theme: 'Remote export', kind: EventKind.circuitAssembly,
    lifecycle: EventLifecycle.open, startDate: DateTime(2026, 8, 15),
    endDate: DateTime(2026, 8, 15), dailyFareCents: 0, minimumPayingAge: 6);

  const coordinatorCtx = AuthorizationContext(
    userId: 'user-coord-1',
    congregationId: 'cong-1',
    isCongregationMember: true,
    membershipActive: true,
    assignments: [
      AccessAssignment(
        id: 'assign-1',
        congregationId: 'cong-1',
        userId: 'user-coord-1',
        role: EventAccessRole.coordinator,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: [eventId],
      ),
    ],
    eventCongregationIds: {eventId: 'cong-1'},
    vehicleEventIds: {vehicleId: eventId},
  );

  const stopsUnordered = [
    VehicleStop(id: 'stop-2', name: 'Terminal Norte', sequence: 2),
    VehicleStop(id: 'stop-1', name: 'Praça Central', sequence: 1),
    VehicleStop(id: 'stop-3', name: 'Bairro Sul', sequence: 3),
  ];

  Vehicle buildRemoteVehicle({
    String id = vehicleId,
    String vehEventId = eventId,
    String? captainPassengerId,
    String? captainPersonId = 'person-cap-1',
    String? captainName = 'Fallback Capitão',
    String? helperPassengerId,
    String? helperPersonId = 'person-hlp-1',
    String? helperName = 'Fallback Ajudante',
  }) {
    return Vehicle(
      id: id,
      eventId: vehEventId,
      name: 'Ônibus Remoto 01',
      type: VehicleType.bus,
      physicalCapacity: 46,
      localCapacity: 42,
      stops: stopsUnordered,
      captainPassengerId: captainPassengerId,
      captainPersonId: captainPersonId,
      captainName: captainName,
      helperPassengerId: helperPassengerId,
      helperPersonId: helperPersonId,
      helperName: helperName,
    );
  }

  List<EventDay> buildDays() => [
    EventDay(
      id: dayId,
      eventId: eventId,
      date: DateTime(2026, 8, 15),
      label: dayLabel,
    ),
  ];

  ({Map<String, Passenger> passengersById, List<Allocation> allocations})
  buildRemoteFixture() {
    const captain = Passenger(
      id: 'ep-cap-1',
      personId: 'person-cap-1',
      eventId: eventId,
      passageId: 'psg-1',
      name: 'Bruno Capitão',
      documentType: 'CPF',
      documentNumber: '111.111.111-11',
      category: PassengerCategory.adult,
      dayIds: [dayId],
    );
    const helper = Passenger(
      id: 'ep-hlp-1',
      personId: 'person-hlp-1',
      eventId: eventId,
      passageId: 'psg-1',
      name: 'Camila Ajudante',
      documentType: 'RG',
      documentNumber: '22.222.222-2',
      category: PassengerCategory.adult,
      dayIds: [dayId],
    );
    final colo = Passenger(
      id: 'ep-colo-1',
      personId: 'person-colo-1',
      eventId: eventId,
      passageId: 'psg-1',
      name: 'Ana Colo',
      documentType: 'Certidão',
      documentNumber: 'CERT-001',
      birthDate: DateTime(2024, 8, 15),
      category: PassengerCategory.colo,
      responsiblePassengerId: 'ep-cap-1',
      dayIds: [dayId],
    );
    const minor = Passenger(
      id: 'ep-minor-1',
      personId: 'person-minor-1',
      eventId: eventId,
      passageId: 'psg-2',
      name: 'Diego Menor',
      documentType: 'RG',
      documentNumber: '44.444.444-4',
      category: PassengerCategory.minor,
      responsibleName: 'Paula Tutora',
      dayIds: [dayId],
    );
    const student = Passenger(
      id: 'ep-student-1',
      personId: 'person-student-1',
      eventId: eventId,
      passageId: 'psg-3',
      name: 'Elisa Estudante',
      documentType: 'CPF',
      documentNumber: '555.555.555-55',
      category: PassengerCategory.student,
      dayIds: [dayId],
    );
    const noStop = Passenger(
      id: 'ep-nostop-1',
      personId: 'person-nostop-1',
      eventId: eventId,
      passageId: 'psg-4',
      name: 'Zuleica Sem Parada',
      documentType: 'CPF',
      documentNumber: '666.666.666-66',
      category: PassengerCategory.adult,
      dayIds: [dayId],
    );
    const inactivePassenger = Passenger(
      id: 'ep-inactive-1',
      personId: 'person-inactive-1',
      eventId: eventId,
      passageId: 'psg-5',
      name: 'Inativo Removido',
      documentType: 'CPF',
      documentNumber: '999.999.999-99',
      category: PassengerCategory.adult,
      dayIds: [dayId],
    );

    final passengers = [
      captain,
      helper,
      colo,
      minor,
      student,
      noStop,
      inactivePassenger,
    ];
    final passengersById = {for (final p in passengers) p.id: p};

    const allocations = [
      Allocation(
        id: 'alloc-1',
        passengerId: 'ep-cap-1',
        vehicleId: vehicleId,
        dayId: dayId,
        position: 1,
        stopId: 'stop-2',
      ),
      Allocation(
        id: 'alloc-2',
        passengerId: 'ep-hlp-1',
        vehicleId: vehicleId,
        dayId: dayId,
        position: 2,
        stopId: 'stop-1',
      ),
      Allocation(
        id: 'alloc-3',
        passengerId: 'ep-colo-1',
        vehicleId: vehicleId,
        dayId: dayId,
        position: 3,
        stopId: 'stop-2',
      ),
      Allocation(
        id: 'alloc-4',
        passengerId: 'ep-minor-1',
        vehicleId: vehicleId,
        dayId: dayId,
        position: 4,
        stopId: 'stop-3',
      ),
      Allocation(
        id: 'alloc-5',
        passengerId: 'ep-student-1',
        vehicleId: vehicleId,
        dayId: dayId,
        position: 5,
        stopId: 'stop-1',
      ),
      Allocation(
        id: 'alloc-6',
        passengerId: 'ep-nostop-1',
        vehicleId: vehicleId,
        dayId: dayId,
        position: 6,
        stopId: null,
      ),
      Allocation(
        id: 'alloc-inactive',
        passengerId: 'ep-inactive-1',
        vehicleId: vehicleId,
        dayId: dayId,
        position: 7,
        status: AllocationStatus.desisted,
        stopId: 'stop-1',
      ),
      Allocation(
        id: 'alloc-other-day',
        passengerId: 'ep-inactive-1',
        vehicleId: vehicleId,
        dayId: 'day-other',
        position: 1,
        stopId: 'stop-1',
      ),
    ];

    return (passengersById: passengersById, allocations: allocations);
  }

  group('CheckInVehicleTeam — resolução remota por personId e fallback', () {
    test(
      'resolve Capitão e Ajudante por personId sem confundir com event_passengers.id',
      () {
        final vehicle = buildRemoteVehicle(
          captainPassengerId: null,
          captainPersonId: 'person-cap-1',
          captainName: 'Fallback Cap',
          helperPassengerId: null,
          helperPersonId: 'person-hlp-1',
          helperName: 'Fallback Hlp',
        );
        const wrongPassengerWithMatchingId = Passenger(
          id: 'person-cap-1',
          personId: 'person-other-999',
          eventId: eventId,
          passageId: 'psg-wrong',
          name: 'Passageiro Errado',
          dayIds: [dayId],
        );
        const realCaptain = Passenger(
          id: 'ep-cap-real',
          personId: 'person-cap-1',
          eventId: eventId,
          passageId: 'psg-real',
          name: 'Capitão Real Remoto',
          dayIds: [dayId],
        );
        const realHelper = Passenger(
          id: 'ep-hlp-real',
          personId: 'person-hlp-1',
          eventId: eventId,
          passageId: 'psg-real',
          name: 'Ajudante Real Remoto',
          dayIds: [dayId],
        );

        final byId = {
          wrongPassengerWithMatchingId.id: wrongPassengerWithMatchingId,
          realCaptain.id: realCaptain,
          realHelper.id: realHelper,
        };
        final byPersonId = {
          for (final p in byId.values)
            if (p.personId != null) p.personId!: p,
        };

        expect(
          CheckInVehicleTeam.captainDisplayName(
            vehicle: vehicle,
            passengerById: (id) => byId[id],
            passengerByPersonId: (pid) => byPersonId[pid],
          ),
          'Capitão Real Remoto',
        );
        expect(
          CheckInVehicleTeam.helperDisplayName(
            vehicle: vehicle,
            passengerById: (id) => byId[id],
            passengerByPersonId: (pid) => byPersonId[pid],
          ),
          'Ajudante Real Remoto',
        );
      },
    );

    test(
      'usa vehicle.captainName e vehicle.helperName como fallback quando personId não é encontrado',
      () {
        final vehicle = buildRemoteVehicle(
          captainPassengerId: null,
          captainPersonId: 'person-missing-cap',
          captainName: 'João Capitão Snapshot',
          helperPassengerId: null,
          helperPersonId: 'person-missing-hlp',
          helperName: 'Maria Ajudante Snapshot',
        );

        expect(
          CheckInVehicleTeam.captainDisplayName(
            vehicle: vehicle,
            passengerById: (_) => null,
            passengerByPersonId: (_) => null,
          ),
          'João Capitão Snapshot',
        );
        expect(
          CheckInVehicleTeam.helperDisplayName(
            vehicle: vehicle,
            passengerById: (_) => null,
            passengerByPersonId: (_) => null,
          ),
          'Maria Ajudante Snapshot',
        );
      },
    );

    test(
      'preserva resolução local por captainPassengerId e helperPassengerId',
      () {
        const localVehicle = Vehicle(
          id: 'bus-local',
          eventId: 'ev-local',
          name: 'Ônibus Local',
          physicalCapacity: 40,
          localCapacity: 40,
          captainPassengerId: 'p-local-cap',
          helperPassengerId: 'p-local-hlp',
        );
        const localCap = Passenger(
          id: 'p-local-cap',
          eventId: 'ev-local',
          passageId: 'psg-l1',
          name: 'Capitão Local',
          dayIds: ['d1'],
        );
        const localHlp = Passenger(
          id: 'p-local-hlp',
          eventId: 'ev-local',
          passageId: 'psg-l1',
          name: 'Ajudante Local',
          dayIds: ['d1'],
        );
        final map = {'p-local-cap': localCap, 'p-local-hlp': localHlp};

        expect(
          CheckInVehicleTeam.captainDisplayName(
            vehicle: localVehicle,
            passengerById: (id) => map[id],
          ),
          'Capitão Local',
        );
        expect(
          CheckInVehicleTeam.helperDisplayName(
            vehicle: localVehicle,
            passengerById: (id) => map[id],
          ),
          'Ajudante Local',
        );
      },
    );
  });

  group('PassengerListExportBuilder.prepareFromData — dados remotos', () {
    test(
      'preserva paradas ordenadas, equipe por personId, COLO/cores, MENOR, ESTUDANTE e horários nulos',
      () {
        final vehicle = buildRemoteVehicle();
        final fixture = buildRemoteFixture();

        final result = PassengerListExportBuilder.prepareFromData(
          event: event,
          vehicle: vehicle,
          vehicleId: vehicleId,
          dayId: dayId,
          allocations: fixture.allocations,
          passengersById: fixture.passengersById,
          sortMode: PassengerListSortMode.alphabetical,
          departureMinutes: null,
          departureLabel: null,
        );
        final data = result.data;

        expect(result.hasIssues, isFalse);
        expect(result.activeAllocationCount, 6);
        expect(data.header.vehicleName, 'Ônibus Remoto 01');
        expect(data.header.captainName, 'Bruno Capitão');
        expect(data.header.helperName, 'Camila Ajudante');
        expect(data.header.departureMinutes, isNull);
        expect(data.header.departureLabel, isNull);
        expect(data.header.passengerCount, 5);
        expect(data.header.coloCount, 1);
        expect(data.header.stopNames, [
          'Praça Central',
          'Terminal Norte',
          'Bairro Sul',
        ]);
        expect(data.vehicleStops.map((s) => s.name).toList(), [
          'Praça Central',
          'Terminal Norte',
          'Bairro Sul',
        ]);

        expect(data.passengers.map((r) => r.fullName).toList(), [
          'Ana Colo',
          'Bruno Capitão',
          'Camila Ajudante',
          'Diego Menor',
          'Elisa Estudante',
          'Zuleica Sem Parada',
        ]);

        // COLO + responsável + mesma cor de grupo.
        final coloRow = data.passengers.firstWhere(
          (r) => r.passengerId == 'ep-colo-1',
        );
        final respRow = data.passengers.firstWhere(
          (r) => r.passengerId == 'ep-cap-1',
        );
        expect(coloRow.isColo, isTrue);
        expect(coloRow.responsibleName, 'Bruno Capitão');
        expect(coloRow.groupFillArgb, isNotNull);
        expect(coloRow.groupFillArgb, respRow.groupFillArgb);
        expect(
          PassengerListColoGroupColors.palette,
          contains(coloRow.groupFillArgb),
        );
        expect(respRow.linkedColoNames, ['Ana Colo']);

        // MENOR e ESTUDANTE.
        final minorRow = data.passengers.firstWhere(
          (r) => r.passengerId == 'ep-minor-1',
        );
        final studentRow = data.passengers.firstWhere(
          (r) => r.passengerId == 'ep-student-1',
        );
        expect(minorRow.isMinor, isTrue);
        expect(minorRow.isStudent, isFalse);
        expect(minorRow.responsibleName, 'Paula Tutora');
        expect(studentRow.isStudent, isTrue);
        expect(studentRow.isMinor, isFalse);
      },
    );

    test(
      'ordenação por parada respeita sequence e mantém sem ponto ao final',
      () {
        final vehicle = buildRemoteVehicle();
        final fixture = buildRemoteFixture();

        final result = PassengerListExportBuilder.prepareFromData(
          event: event,
          vehicle: vehicle,
          vehicleId: vehicleId,
          dayId: dayId,
          allocations: fixture.allocations,
          passengersById: fixture.passengersById,
          sortMode: PassengerListSortMode.byStop,
          departureMinutes: null,
          departureLabel: null,
        );

        expect(result.data.passengers.map((r) => r.fullName).toList(), [
          'Camila Ajudante',
          'Elisa Estudante',
          'Ana Colo',
          'Bruno Capitão',
          'Diego Menor',
          'Zuleica Sem Parada',
        ]);
        expect(result.data.passengers.last.stopName, isNull);
        expect(result.data.passengers.last.hasUnresolvedStop, isTrue);
      },
    );

    test(
      'usa fallback de captainName/helperName quando equipe não está no mapa de passageiros',
      () {
        final vehicle = buildRemoteVehicle(
          captainPassengerId: null,
          captainPersonId: 'person-outside-1',
          captainName: 'Capitão Externo',
          helperPassengerId: null,
          helperPersonId: 'person-outside-2',
          helperName: 'Ajudante Externo',
        );
        final fixture = buildRemoteFixture();

        final result = PassengerListExportBuilder.prepareFromData(
          event: event,
          vehicle: vehicle,
          vehicleId: vehicleId,
          dayId: dayId,
          allocations: fixture.allocations,
          passengersById: fixture.passengersById,
          sortMode: PassengerListSortMode.alphabetical,
        );

        expect(result.data.header.captainName, 'Capitão Externo');
        expect(result.data.header.helperName, 'Ajudante Externo');
      },
    );
  });

  group('PassengerListExportService.generateFromData — PDF e DOCX remotos', () {
    test(
      'lista completa DOCX e PDF preservam IDA/VOLTA independentes, COLO, MENOR, ESTUDANTE e equipe',
      () async {
        final vehicle = buildRemoteVehicle();
        final fixture = buildRemoteFixture();
        final days = buildDays();

        final docxRes = await PassengerListExportService.generateFromData(
          event: event,
          eventId: eventId,
          vehicle: vehicle,
          vehicleId: vehicleId,
          days: days,
          dayId: dayId,
          dayLabel: dayLabel,
          allocations: fixture.allocations,
          passengersById: fixture.passengersById,
          options: const PassengerListExportOptions(
            kind: PassengerListExportKind.full,
            format: PassengerListExportFormat.docx,
            sortMode: PassengerListSortMode.byStop,
          ),
          departureMinutes: null,
          departureLabel: null,
          authorizationContext: coordinatorCtx,
        );

        expect(docxRes.result.isSuccess, isTrue);
        expect(docxRes.document, isNotNull);
        final docx = _extractDocxXmls(docxRes.document!.bytes);
        expect(docx.headerXml, contains('Ônibus Remoto 01'));
        expect(docx.headerXml, contains('Bruno Capitão'));
        expect(docx.headerXml, contains('Camila Ajudante'));
        expect(docx.headerXml, contains('Praça Central'));
        expect(docx.headerXml, contains('Terminal Norte'));
        expect(docx.headerXml, contains('Bairro Sul'));
        expect(docx.headerXml, isNot(contains('Saída:')));
        expect(docx.documentXml, contains('Bruno Capitão'));
        expect(docx.documentXml, contains('Camila Ajudante'));
        expect(docx.documentXml, contains('IDA'));
        expect(docx.documentXml, contains('VOLTA'));
        expect(docx.documentXml, contains('Colo'));
        expect(docx.documentXml, contains('Responsável pelos Colos: Ana Colo'));
        expect(docx.documentXml, contains('Menor'));
        expect(docx.documentXml, contains('Estudante'));
        expect(docx.documentXml, contains('111.111.111-11'));
        expect(
          docx.documentXml,
          contains(
            PassengerListColoGroupColors.toDocxHex(
              PassengerListColoGroupColors.palette.first,
            ),
          ),
        );

        final pdfRes = await PassengerListExportService.generateFromData(
          event: event,
          eventId: eventId,
          vehicle: vehicle,
          vehicleId: vehicleId,
          days: days,
          dayId: dayId,
          dayLabel: dayLabel,
          allocations: fixture.allocations,
          passengersById: fixture.passengersById,
          options: const PassengerListExportOptions(
            kind: PassengerListExportKind.full,
            format: PassengerListExportFormat.pdf,
            sortMode: PassengerListSortMode.alphabetical,
          ),
          departureMinutes: null,
          departureLabel: null,
          authorizationContext: coordinatorCtx,
        );

        expect(pdfRes.result.isSuccess, isTrue);
        expect(pdfRes.document, isNotNull);
        expect(_pdfHeaderString(pdfRes.document!.bytes), startsWith('%PDF-'));
        expect(pdfRes.document!.bytes.length, greaterThan(500));

        // Projeção confirma colunas manuais independentes de IDA e VOLTA.
        final built = PassengerListExportBuilder.prepareFromData(
          event: event,
          vehicle: vehicle,
          vehicleId: vehicleId,
          dayId: dayId,
          allocations: fixture.allocations,
          passengersById: fixture.passengersById,
          sortMode: PassengerListSortMode.alphabetical,
        );
        final fullProj = PassengerListExportProjector.projectFull(built);
        expect(fullProj, isA<FullPassengerListProjectionSuccess>());
        final proj = (fullProj as FullPassengerListProjectionSuccess).data;
        expect(proj.blankManualMarkColumns, [
          PrintedBoardingMarkColumn.outbound,
          PrintedBoardingMarkColumn.returnTrip,
        ]);
      },
    );

    test(
      'lista simplificada DOCX e PDF omitem documentos pessoais e colunas de check-in',
      () async {
        final vehicle = buildRemoteVehicle();
        final fixture = buildRemoteFixture();
        final days = buildDays();

        final docxRes = await PassengerListExportService.generateFromData(
          event: event,
          eventId: eventId,
          vehicle: vehicle,
          vehicleId: vehicleId,
          days: days,
          dayId: dayId,
          dayLabel: dayLabel,
          allocations: fixture.allocations,
          passengersById: fixture.passengersById,
          options: const PassengerListExportOptions(
            kind: PassengerListExportKind.simple,
            format: PassengerListExportFormat.docx,
            sortMode: PassengerListSortMode.alphabetical,
          ),
          departureMinutes: null,
          departureLabel: null,
          authorizationContext: coordinatorCtx,
        );

        expect(docxRes.result.isSuccess, isTrue);
        final docx = _extractDocxXmls(docxRes.document!.bytes);
        final xml = docx.documentXml;
        expect(xml, contains('Bruno Capitão'));
        expect(xml, contains('Elisa Estudante'));
        expect(xml, isNot(contains('111.111.111-11')));
        expect(xml, isNot(contains('22.222.222-2')));
        expect(xml, isNot(contains('555.555.555-55')));
        expect(xml, isNot(contains('IDA')));
        expect(xml, isNot(contains('VOLTA')));

        final pdfRes = await PassengerListExportService.generateFromData(
          event: event,
          eventId: eventId,
          vehicle: vehicle,
          vehicleId: vehicleId,
          days: days,
          dayId: dayId,
          dayLabel: dayLabel,
          allocations: fixture.allocations,
          passengersById: fixture.passengersById,
          options: const PassengerListExportOptions(
            kind: PassengerListExportKind.simple,
            format: PassengerListExportFormat.pdf,
            sortMode: PassengerListSortMode.alphabetical,
          ),
          departureMinutes: null,
          departureLabel: null,
          authorizationContext: coordinatorCtx,
        );

        expect(pdfRes.result.isSuccess, isTrue);
        expect(_pdfHeaderString(pdfRes.document!.bytes), startsWith('%PDF-'));
      },
    );

    test(
      'bloqueia exportação sem autorização ou quando veículo não pertence ao evento',
      () async {
        final vehicle = buildRemoteVehicle();
        final fixture = buildRemoteFixture();
        final days = buildDays();

        const unauthorizedCtx = AuthorizationContext(
          userId: 'user-other',
          congregationId: 'cong-1',
          isCongregationMember: true,
          membershipActive: true,
          assignments: [],
          eventCongregationIds: {eventId: 'cong-1'},
          vehicleEventIds: {vehicleId: eventId},
        );

        final denied = await PassengerListExportService.generateFromData(
          event: event,
          eventId: eventId,
          vehicle: vehicle,
          vehicleId: vehicleId,
          days: days,
          dayId: dayId,
          dayLabel: dayLabel,
          allocations: fixture.allocations,
          passengersById: fixture.passengersById,
          options: const PassengerListExportOptions(
            kind: PassengerListExportKind.full,
            format: PassengerListExportFormat.pdf,
            sortMode: PassengerListSortMode.alphabetical,
          ),
          authorizationContext: unauthorizedCtx,
        );
        expect(denied.result.status, PassengerListExportStatus.unauthorized);
        expect(denied.document, isNull);

        final wrongEventVehicle = buildRemoteVehicle(
          vehEventId: 'ev-other-999',
        );
        final mismatch = await PassengerListExportService.generateFromData(
          event: event,
          eventId: eventId,
          vehicle: wrongEventVehicle,
          vehicleId: vehicleId,
          days: days,
          dayId: dayId,
          dayLabel: dayLabel,
          allocations: fixture.allocations,
          passengersById: fixture.passengersById,
          options: const PassengerListExportOptions(
            kind: PassengerListExportKind.full,
            format: PassengerListExportFormat.pdf,
            sortMode: PassengerListSortMode.alphabetical,
          ),
          authorizationContext: coordinatorCtx,
        );
        expect(mismatch.result.status, PassengerListExportStatus.notFound);
        expect(mismatch.document, isNull);
      },
    );
  });

  group('Regressão do fluxo local (LocalAppStore)', () {
    test(
      'prepare(store: ...) e generate(store: ...) mantêm comportamento idêntico ao prepareFromData',
      () async {
        final store = LocalAppStore();
        store.signIn(name: 'Coord Local', role: UserRole.coordinator);

        const fare = 2500;
        final created = store.createEvent(
          theme: 'Regressão Local',
          kind: EventKind.circuitAssembly,
          start: DateTime(2026, 9, 10),
          end: DateTime(2026, 9, 10),
          dailyFareCents: fare,
        );
        expect(created.ok, isTrue);
        final localEventId = created.message;
        final localDay = store.daysForEvent(localEventId).single;

        expect(
          store
              .addVehicle(
                eventId: localEventId,
                name: 'Micro Local',
                type: VehicleType.bus,
                physicalCapacity: 25,
                localCapacity: 25,
                stops: const [
                  VehicleStop(id: 'ls1', name: 'Ponto A', sequence: 1),
                  VehicleStop(id: 'ls2', name: 'Ponto B', sequence: 2),
                ],
              )
              .ok,
          isTrue,
        );
        final localVehicle = store.vehiclesForEvent(localEventId).single;
        store.setVehicleDayDeparture(
          vehicleId: localVehicle.id,
          dayId: localDay.id,
          departureMinutes: 450,
        );

        final passage = store.createPassage(
          eventId: localEventId,
          buyerName: 'Comprador Local',
          paidCents: fare * 2,
          method: PaymentMethod.pix,
          confirmBypass: true,
          registrationDate: CivilDate.parse('2026-08-01'),
          paymentDate: CivilDate.parse('2026-08-01'),
          payerNameSnapshot: 'Comprador Local',
          paymentAllocations: [
            PaymentAllocationSpec(
              passengerDraftIndex: 0,
              dayId: localDay.id,
              amountCents: fare,
            ),
            PaymentAllocationSpec(
              passengerDraftIndex: 1,
              dayId: localDay.id,
              amountCents: fare,
            ),
          ],
          passengers: [
            PassengerDraft(
              name: 'André Local',
              category: PassengerCategory.adult,
              documentType: 'CPF',
              documentNumber: '123.456.789-00',
              dayIds: [localDay.id],
            ),
            PassengerDraft(
              name: 'Beatriz Local',
              category: PassengerCategory.student,
              responsibleName: 'Responsável Estudante',
              documentType: 'RG',
              documentNumber: '98.765.432-1',
              dayIds: [localDay.id],
            ),
          ],
        );
        expect(passage.ok, isTrue);

        final pax = store.passengersForEvent(localEventId);
        final andre = pax.firstWhere((p) => p.name == 'André Local');
        final beatriz = pax.firstWhere((p) => p.name == 'Beatriz Local');

        expect(
          store
              .allocate(
                passengerId: andre.id,
                vehicleId: localVehicle.id,
                dayId: localDay.id,
                stopId: 'ls2',
              )
              .ok,
          isTrue,
        );
        expect(
          store
              .allocate(
                passengerId: beatriz.id,
                vehicleId: localVehicle.id,
                dayId: localDay.id,
                stopId: 'ls1',
              )
              .ok,
          isTrue,
        );
        expect(
          store
              .assignVehicleStaff(
                eventId: localEventId,
                vehicleId: localVehicle.id,
                captainPassengerId: andre.id,
                helperPassengerId: beatriz.id,
              )
              .ok,
          isTrue,
        );

        final localPrepared = PassengerListExportBuilder.prepare(
          store: store,
          vehicleId: localVehicle.id,
          dayId: localDay.id,
          sortMode: PassengerListSortMode.byStop,
        );

        expect(localPrepared.data.header.vehicleName, 'Micro Local');
        expect(localPrepared.data.header.captainName, 'André Local');
        expect(localPrepared.data.header.helperName, 'Beatriz Local');
        expect(localPrepared.data.header.departureMinutes, 450);
        expect(localPrepared.data.header.departureLabel, '07:30');
        expect(localPrepared.data.passengers.map((r) => r.fullName).toList(), [
          'Beatriz Local',
          'André Local',
        ]);

        final localDoc = await PassengerListExportService.generate(
          store: store,
          vehicleId: localVehicle.id,
          dayId: localDay.id,
          dayLabel: localDay.label,
          options: const PassengerListExportOptions(
            kind: PassengerListExportKind.full,
            format: PassengerListExportFormat.docx,
            sortMode: PassengerListSortMode.byStop,
          ),
        );

        expect(localDoc.result.isSuccess, isTrue);
        expect(localDoc.document, isNotNull);
        final localDocx = _extractDocxXmls(localDoc.document!.bytes);
        expect(localDocx.headerXml, contains('Micro Local'));
        expect(localDocx.headerXml, contains('André Local'));
        expect(localDocx.headerXml, contains('Beatriz Local'));
        expect(localDocx.headerXml, contains('07:30'));
        expect(localDocx.documentXml, contains('André Local'));
        expect(localDocx.documentXml, contains('Beatriz Local'));
      },
    );
  });
}
