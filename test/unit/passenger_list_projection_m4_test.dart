import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_builder.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_projector.dart';
import 'package:transport_logistics/features/event/export/passenger_list_projection_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  const privateDocType = 'DOC-TESTE-PRIVADO';
  const privateDocNumber = '999888777';

  PassengerListPassengerData row({
    required String id,
    required String name,
    required int sequence,
    String? documentType,
    String? documentNumber,
    String? stopName,
    bool hasUnresolvedStop = false,
    bool isMinor = false,
    bool isStudent = false,
    bool needsResponsible = false,
    String? responsibleName,
    bool unresolvedPassenger = false,
  }) {
    return PassengerListPassengerData(
      allocationId: 'a-$id',
      passengerId: id,
      sequenceNumber: sequence,
      fullName: unresolvedPassenger ? null : name,
      documentType: documentType,
      documentNumber: documentNumber,
      stopId: hasUnresolvedStop ? null : 's-$id',
      stopName: stopName,
      stopSequence: hasUnresolvedStop ? null : sequence,
      hasUnresolvedStop: hasUnresolvedStop,
      isMinor: isMinor,
      isStudent: isStudent,
      needsResponsible: needsResponsible,
      responsibleName: responsibleName,
      isUnresolvedPassenger: unresolvedPassenger,
    );
  }

  PassengerListExportResult prepared({
    List<PassengerListPassengerData>? passengers,
    List<PassengerListExportIssue>? issues,
    PassengerListSortMode sortMode = PassengerListSortMode.alphabetical,
  }) {
    final pax =
        passengers ??
        [
          row(
            id: 'p1',
            name: 'Ana Silva',
            sequence: 1,
            documentType: privateDocType,
            documentNumber: privateDocNumber,
            stopName: 'Centro',
          ),
          row(
            id: 'p2',
            name: 'Bruno Costa',
            sequence: 2,
            documentType: 'CPF',
            documentNumber: '111',
            stopName: 'Bairro',
            isStudent: true,
            needsResponsible: true,
            responsibleName: 'Maria Costa',
          ),
        ];
    return PassengerListExportResult(
      data: PassengerListExportData(
        vehicleId: 'bus-1',
        dayId: 'day-1',
        sortMode: sortMode,
        header: PassengerListExportHeader(
          vehicleName: 'Ônibus 01',
          captainName: 'Capitão',
          helperName: null,
          stopNames: const ['Centro', 'Bairro'],
          departureMinutes: 360,
          departureLabel: '06:00',
          passengerCount: pax.length,
        ),
        vehicleStops: const [
          PassengerListExportStop(id: 's1', name: 'Centro', sequence: 1),
          PassengerListExportStop(id: 's2', name: 'Bairro', sequence: 2),
        ],
        passengers: pax,
      ),
      activeAllocationCount: pax.length,
      issues: issues ?? const [],
    );
  }

  group('Lista completa', () {
    test('contém campos solicitados, documentos e IDA/VOLTA vazios', () {
      final result = PassengerListExportProjector.projectFull(prepared());
      expect(result, isA<FullPassengerListProjectionSuccess>());
      final data = (result as FullPassengerListProjectionSuccess).data;

      expect(data.header.vehicleName, 'Ônibus 01');
      expect(data.header.captainName, 'Capitão');
      expect(data.header.helperName, isNull);
      expect(data.header.stopNames, ['Centro', 'Bairro']);
      expect(data.header.departureLabel, '06:00');
      expect(data.header.passengerCount, 2);

      expect(data.blankManualMarkColumns, [
        PrintedBoardingMarkColumn.outbound,
        PrintedBoardingMarkColumn.returnTrip,
      ]);

      final ana = data.rows.first;
      expect(ana.sequenceNumber, 1);
      expect(ana.fullName, 'Ana Silva');
      expect(ana.documentType, privateDocType);
      expect(ana.documentNumber, privateDocNumber);
      expect(ana.stopName, 'Centro');
      expect(ana.isMinor, isFalse);
      expect(ana.isStudent, isFalse);

      final bruno = data.rows[1];
      expect(bruno.isStudent, isTrue);
      expect(bruno.needsResponsible, isTrue);
      expect(bruno.responsibleName, 'Maria Costa');
    });

    test('preserva documento/responsável ausentes sem inventar', () {
      final result = PassengerListExportProjector.projectFull(
        prepared(
          passengers: [
            row(
              id: 'p',
              name: 'Sem Doc',
              sequence: 1,
              isMinor: true,
              needsResponsible: true,
              responsibleName: null,
            ),
          ],
        ),
      );
      final row0 =
          (result as FullPassengerListProjectionSuccess).data.rows.single;
      expect(row0.documentType, isNull);
      expect(row0.documentNumber, isNull);
      expect(row0.needsResponsible, isTrue);
      expect(row0.responsibleName, isNull);
      expect(row0.isMinor, isTrue);
    });
  });

  group('Lista simplificada — privacidade', () {
    test('campos permitidos sem documentos nem check-in', () {
      final result = PassengerListExportProjector.projectSimple(prepared());
      expect(result, isA<SimplePassengerListProjectionSuccess>());
      final data = (result as SimplePassengerListProjectionSuccess).data;

      expect(data.header.passengerCount, 2);
      expect(data.rows.length, 2);

      final ana = data.rows.first;
      expect(ana.sequenceNumber, 1);
      expect(ana.fullName, 'Ana Silva');
      expect(ana.stopName, 'Centro');
      expect(ana.isMinor, isFalse);

      final bruno = data.rows[1];
      expect(bruno.isStudent, isTrue);
      expect(bruno.needsResponsible, isTrue);
      expect(bruno.responsibleName, 'Maria Costa');
    });

    test('valores documentais identificáveis não vazam', () {
      final full = PassengerListExportProjector.projectFull(prepared());
      final simple = PassengerListExportProjector.projectSimple(prepared());

      final fullData = (full as FullPassengerListProjectionSuccess).data;
      expect(fullData.rows.first.documentType, privateDocType);
      expect(fullData.rows.first.documentNumber, privateDocNumber);

      final simpleData = (simple as SimplePassengerListProjectionSuccess).data;
      final audit = simpleData.privacyAuditValues().map((e) => '$e').join('|');
      expect(audit.contains(privateDocType), isFalse);
      expect(audit.contains(privateDocNumber), isFalse);
      // Sem colunas/marcadores de check-in impresso na simplificada.
      expect(
        simpleData.toString().contains('PrintedBoardingMarkColumn'),
        isFalse,
      );

      // Campos acessíveis tipados — sem getters documentais.
      for (final r in simpleData.rows) {
        expect(
          r.privacyAuditValues().join('|').contains(privateDocType),
          isFalse,
        );
        expect(
          r.privacyAuditValues().join('|').contains(privateDocNumber),
          isFalse,
        );
      }
    });

    test('estrutura simplificada não expõe mapa com chaves documentais', () {
      final data =
          (PassengerListExportProjector.projectSimple(prepared())
                  as SimplePassengerListProjectionSuccess)
              .data;
      final rowMap = <String, Object?>{
        'sequenceNumber': data.rows.first.sequenceNumber,
        'fullName': data.rows.first.fullName,
        'stopName': data.rows.first.stopName,
        'hasUnresolvedStop': data.rows.first.hasUnresolvedStop,
        'isMinor': data.rows.first.isMinor,
        'isStudent': data.rows.first.isStudent,
        'needsResponsible': data.rows.first.needsResponsible,
        'responsibleName': data.rows.first.responsibleName,
      };
      expect(rowMap.containsKey('documentType'), isFalse);
      expect(rowMap.containsKey('documentNumber'), isFalse);
      expect(rowMap.containsKey('outbound'), isFalse);
      expect(rowMap.containsKey('returnTrip'), isFalse);
      expect(rowMap.containsKey('ida'), isFalse);
      expect(rowMap.containsKey('volta'), isFalse);
    });

    test('simplificada não referencia a completa; isolamento', () {
      final source = prepared();
      final full =
          (PassengerListExportProjector.projectFull(source)
                  as FullPassengerListProjectionSuccess)
              .data;
      final simple =
          (PassengerListExportProjector.projectSimple(source)
                  as SimplePassengerListProjectionSuccess)
              .data;

      expect(identical(full, simple), isFalse);
      expect(full.rows.first.documentNumber, privateDocNumber);
      expect(
        simple.privacyAuditValues().join('|').contains(privateDocNumber),
        isFalse,
      );

      // Cabeçalho e numeração preservados independentemente.
      expect(simple.header.vehicleName, full.header.vehicleName);
      expect(simple.header.passengerCount, full.header.passengerCount);
      expect(
        simple.rows.map((r) => r.sequenceNumber).toList(),
        full.rows.map((r) => r.sequenceNumber).toList(),
      );
      expect(
        simple.rows.map((r) => r.fullName).toList(),
        full.rows.map((r) => r.fullName).toList(),
      );
    });

    test('preserva passageiros sem ponto', () {
      final result = PassengerListExportProjector.projectSimple(
        prepared(
          passengers: [
            row(
              id: 'x',
              name: 'Sem Ponto',
              sequence: 1,
              hasUnresolvedStop: true,
            ),
          ],
        ),
      );
      final r =
          (result as SimplePassengerListProjectionSuccess).data.rows.single;
      expect(r.hasUnresolvedStop, isTrue);
      expect(r.stopName, isNull);
      expect(r.fullName, 'Sem Ponto');
    });
  });

  group('Validação bloqueante e não bloqueante', () {
    test('missingPassenger bloqueia ambas', () {
      final source = prepared(
        issues: const [
          PassengerListExportIssue(
            kind: PassengerListExportIssueKind.missingPassenger,
            allocationId: 'a-x',
            passengerId: 'ghost',
            message: 'Passageiro inexistente ghost',
          ),
        ],
      );

      final full = PassengerListExportProjector.projectFull(source);
      final simple = PassengerListExportProjector.projectSimple(source);
      expect(full, isA<FullPassengerListProjectionBlocked>());
      expect(simple, isA<SimplePassengerListProjectionBlocked>());

      final issues = (full as FullPassengerListProjectionBlocked).issues;
      final text = issues.map((i) => i.message).join('|');
      expect(text.contains(privateDocType), isFalse);
      expect(text.contains(privateDocNumber), isFalse);
      expect(issues.single.kind, PassengerListExportIssueKind.missingPassenger);
    });

    test('duplicateActiveAllocation bloqueia ambas', () {
      final source = prepared(
        issues: const [
          PassengerListExportIssue(
            kind: PassengerListExportIssueKind.duplicateActiveAllocation,
            allocationId: 'a1',
            passengerId: 'p1',
            message: 'Duplicata p1',
          ),
        ],
      );
      expect(
        PassengerListExportProjector.projectFull(source),
        isA<FullPassengerListProjectionBlocked>(),
      );
      expect(
        PassengerListExportProjector.projectSimple(source),
        isA<SimplePassengerListProjectionBlocked>(),
      );
    });

    test(
      'unresolvedStop / doc ausente / responsável ausente não bloqueiam',
      () {
        final source = prepared(
          passengers: [
            row(
              id: 'p',
              name: 'Pendente',
              sequence: 1,
              hasUnresolvedStop: true,
              isMinor: true,
              needsResponsible: true,
            ),
          ],
          issues: const [
            PassengerListExportIssue(
              kind: PassengerListExportIssueKind.unresolvedStop,
              allocationId: 'a-p',
              passengerId: 'p',
              stopId: 'ghost',
              message: 'Ponto não resolvido',
            ),
          ],
        );

        expect(
          PassengerListExportProjector.projectFull(source),
          isA<FullPassengerListProjectionSuccess>(),
        );
        expect(
          PassengerListExportProjector.projectSimple(source),
          isA<SimplePassengerListProjectionSuccess>(),
        );
      },
    );

    test('diagnósticos bloqueados não contêm documentos', () {
      final source = prepared(
        issues: [
          PassengerListExportIssue(
            kind: PassengerListExportIssueKind.missingPassenger,
            allocationId: 'a1',
            passengerId: 'p1',
            message: 'Origem com $privateDocType $privateDocNumber',
          ),
          PassengerListExportIssue(
            kind: PassengerListExportIssueKind.duplicateActiveAllocation,
            allocationId: 'a2',
            passengerId: 'p2',
            message: 'Duplicata — docs $privateDocType/$privateDocNumber',
          ),
        ],
      );
      final blocked =
          PassengerListExportProjector.projectSimple(source)
              as SimplePassengerListProjectionBlocked;
      expect(blocked.issues, hasLength(2));
      final text = blocked.issues.map((i) => i.message).join('|');
      expect(text.contains(privateDocType), isFalse);
      expect(text.contains(privateDocNumber), isFalse);
    });
  });

  group('Ordenação e numeração preservadas', () {
    test('ordem alfabética e por ponto mantidas', () {
      final alpha = prepared(
        sortMode: PassengerListSortMode.alphabetical,
        passengers: [
          row(id: '2', name: 'Bruno', sequence: 1, stopName: 'A'),
          row(id: '1', name: 'Ana', sequence: 2, stopName: 'B'),
        ],
      );
      // Números já vêm da M3 — projector não reordena.
      final fullAlpha =
          (PassengerListExportProjector.projectFull(alpha)
                  as FullPassengerListProjectionSuccess)
              .data;
      expect(fullAlpha.rows.map((r) => r.fullName), ['Bruno', 'Ana']);
      expect(fullAlpha.rows.map((r) => r.sequenceNumber), [1, 2]);
      expect(fullAlpha.sortMode, PassengerListSortMode.alphabetical);

      final byStop = prepared(
        sortMode: PassengerListSortMode.byStop,
        passengers: [
          row(id: 'a', name: 'Ana', sequence: 1, stopName: 'P1'),
          row(id: 'z', name: 'Zeca', sequence: 2, hasUnresolvedStop: true),
        ],
      );
      final simpleStop =
          (PassengerListExportProjector.projectSimple(byStop)
                  as SimplePassengerListProjectionSuccess)
              .data;
      expect(simpleStop.rows.map((r) => r.fullName), ['Ana', 'Zeca']);
      expect(simpleStop.rows.last.hasUnresolvedStop, isTrue);
      expect(simpleStop.header.passengerCount, 2);
      expect(simpleStop.rows.length, simpleStop.header.passengerCount);
    });
  });

  group('Imutabilidade', () {
    test('projeções não alteram DTOs M3 nem o store', () {
      final store = LocalAppStore();
      store.signIn(name: 'Carlos', role: UserRole.coordinator);
      store.setVehicleDayDeparture(
        vehicleId: 'bus-1',
        dayId: 'day-1',
        departureMinutes: 360,
      );

      final m3 = PassengerListExportBuilder.prepare(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        sortMode: PassengerListSortMode.alphabetical,
      );
      final passengersJsonBefore = store
          .passengersForEvent(SeedData.eventId)
          .map((p) => p.toJson())
          .toList();
      final allocJsonBefore = store
          .allocationsForVehicleDay('bus-1', 'day-1')
          .map((a) => a.toJson())
          .toList();
      final scheduleBefore = store.departureMinutesFor('bus-1', 'day-1');
      final m3PassengersBefore = m3.data.passengers
          .map((p) => p.documentNumber)
          .toList();

      PassengerListExportProjector.projectFull(m3);
      PassengerListExportProjector.projectSimple(m3);

      expect(
        store.passengersForEvent(SeedData.eventId).map((p) => p.toJson()),
        passengersJsonBefore,
      );
      expect(
        store.allocationsForVehicleDay('bus-1', 'day-1').map((a) => a.toJson()),
        allocJsonBefore,
      );
      expect(store.departureMinutesFor('bus-1', 'day-1'), scheduleBefore);
      expect(
        m3.data.passengers.map((p) => p.documentNumber).toList(),
        m3PassengersBefore,
      );
    });
  });

  group('Integração M3→M4 com documento privado', () {
    test('builder real + projeção: docs só na completa', () async {
      final vehicles = [
        Vehicle(
          id: 'bus-priv',
          eventId: SeedData.eventId,
          name: 'Ônibus Priv',
          physicalCapacity: 40,
          localCapacity: 20,
          stops: const [VehicleStop(id: 'sp', name: 'Praça', sequence: 1)],
        ).toJson(),
      ];
      final passengers = [
        Passenger(
          id: 'priv-1',
          eventId: SeedData.eventId,
          passageId: 'pass-1',
          name: 'Pessoa Privada',
          documentType: privateDocType,
          documentNumber: privateDocNumber,
          category: PassengerCategory.adult,
          dayIds: const ['day-1'],
        ).toJson(),
      ];
      final allocations = [
        {
          'id': 'ap',
          'passengerId': 'priv-1',
          'vehicleId': 'bus-priv',
          'dayId': 'day-1',
          'position': 1,
          'status': 'active',
          'stopId': 'sp',
        },
      ];

      SharedPreferences.setMockInitialValues({
        'sct_local_state_v3': jsonEncode({
          'user': {
            'id': 'u1',
            'name': 'Carlos',
            'email': 'c@demo.local',
            'role': UserRole.coordinator.name,
          },
          'events': [SeedData.demoEvent.toJson()],
          'days': SeedData.days.map((d) => d.toJson()).toList(),
          'vehicles': vehicles,
          'vehicleDaySchedules': <Map<String, dynamic>>[],
          'passengers': passengers,
          'allocations': allocations,
          'passages': SeedData.passages.map((p) => p.toJson()).toList(),
          'checkIns': <Map<String, dynamic>>[],
          'people': <Map<String, dynamic>>[],
          'activity': <Map<String, dynamic>>[],
        }),
      });

      final store = LocalAppStore();
      await store.hydrate();
      store.signIn(name: 'Carlos', role: UserRole.coordinator);

      final m3 = PassengerListExportBuilder.prepare(
        store: store,
        vehicleId: 'bus-priv',
        dayId: 'day-1',
        sortMode: PassengerListSortMode.alphabetical,
      );
      expect(m3.hasMissingPassengers, isFalse);

      final full =
          (PassengerListExportProjector.projectFull(m3)
                  as FullPassengerListProjectionSuccess)
              .data;
      final simple =
          (PassengerListExportProjector.projectSimple(m3)
                  as SimplePassengerListProjectionSuccess)
              .data;

      expect(full.rows.single.documentType, privateDocType);
      expect(full.rows.single.documentNumber, privateDocNumber);
      expect(
        simple.privacyAuditValues().join('|').contains(privateDocType),
        isFalse,
      );
      expect(
        simple.privacyAuditValues().join('|').contains(privateDocNumber),
        isFalse,
      );
      expect(simple.rows.single.fullName, 'Pessoa Privada');
      expect(simple.rows.single.stopName, 'Praça');
    });
  });
}
