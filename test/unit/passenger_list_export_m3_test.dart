import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_builder.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_name_sort.dart';
import 'package:transport_logistics/features/event/export/passenger_list_sorter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore coordinatorStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    return store;
  }

  Future<LocalAppStore> hydrateFromMap(Map<String, dynamic> map) async {
    SharedPreferences.setMockInitialValues({
      'sct_local_state_v3': jsonEncode(map),
    });
    final store = LocalAppStore();
    await store.hydrate();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    return store;
  }

  Map<String, dynamic> baseState({
    List<Map<String, dynamic>>? vehicles,
    List<Map<String, dynamic>>? passengers,
    List<Map<String, dynamic>>? allocations,
    List<Map<String, dynamic>>? schedules,
  }) {
    return {
      'user': {
        'id': 'u1',
        'name': 'Carlos',
        'email': 'c@demo.local',
        'role': UserRole.coordinator.name,
      },
      'events': [SeedData.demoEvent.toJson()],
      'days': SeedData.days.map((d) => d.toJson()).toList(),
      'vehicles': vehicles ?? SeedData.vehicles.map((v) => v.toJson()).toList(),
      'vehicleDaySchedules': schedules ?? <Map<String, dynamic>>[],
      'passengers':
          passengers ?? SeedData.passengers.map((p) => p.toJson()).toList(),
      'allocations':
          allocations ?? SeedData.allocations.map((a) => a.toJson()).toList(),
      'passages': SeedData.passages.map((p) => p.toJson()).toList(),
      'checkIns': <Map<String, dynamic>>[],
      'people': <Map<String, dynamic>>[],
      'activity': <Map<String, dynamic>>[],
    };
  }

  group('PassengerListNameSort', () {
    test('ordem alfabética com acentos e case-insensitive', () {
      expect(PassengerListNameSort.sortKey('Álvaro'), 'alvaro');
      expect(PassengerListNameSort.sortKey('ANDRÉ'), 'andre');
      expect(PassengerListNameSort.sortKey('Érica'), 'erica');
      expect(PassengerListNameSort.sortKey('João'), 'joao');
      expect(PassengerListNameSort.sortKey('José'), 'jose');
      expect(PassengerListNameSort.sortKey('Márcia'), 'marcia');

      final names = ['José', 'Álvaro', 'Érica', 'bruno', 'André', 'João'];
      names.sort(
        (a, b) => PassengerListNameSort.compareNames(
          nameA: a,
          passengerIdA: a,
          nameB: b,
          passengerIdB: b,
        ),
      );
      expect(names, ['Álvaro', 'André', 'bruno', 'Érica', 'João', 'José']);
    });

    test('desempate determinístico por passengerId', () {
      expect(
        PassengerListNameSort.compareNames(
          nameA: 'Ana',
          passengerIdA: 'p-b',
          nameB: 'Ana',
          passengerIdB: 'p-a',
        ),
        greaterThan(0),
      );
    });
  });

  group('Fonte e filtragem', () {
    test('somente ativas do veículo/dia; exclui outros veículos/dias', () {
      final store = coordinatorStore();
      final bus1Day1 = PassengerListExportBuilder.prepare(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        sortMode: PassengerListSortMode.alphabetical,
      );
      final bus2Day1 = PassengerListExportBuilder.prepare(
        store: store,
        vehicleId: 'bus-2',
        dayId: 'day-1',
        sortMode: PassengerListSortMode.alphabetical,
      );
      final bus1Day2 = PassengerListExportBuilder.prepare(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-2',
        sortMode: PassengerListSortMode.alphabetical,
      );

      expect(bus1Day1.activeAllocationCount, 2);
      expect(bus1Day1.data.passengers.map((p) => p.passengerId), ['p1', 'p2']);
      expect(bus2Day1.data.passengers.map((p) => p.passengerId), ['p4']);
      expect(bus1Day2.data.passengers.map((p) => p.passengerId), ['p1']);
    });

    test('não inclui desistências nem origem realocada', () async {
      final store = await hydrateFromMap(
        baseState(
          allocations: [
            {
              'id': 'a1',
              'passengerId': 'p1',
              'vehicleId': 'bus-1',
              'dayId': 'day-1',
              'position': 1,
              'status': AllocationStatus.relocated.name,
              'relocatedToVehicleId': 'bus-2',
            },
            {
              'id': 'a1-dest',
              'passengerId': 'p1',
              'vehicleId': 'bus-2',
              'dayId': 'day-1',
              'position': 2,
              'status': AllocationStatus.active.name,
            },
            {
              'id': 'a2',
              'passengerId': 'p2',
              'vehicleId': 'bus-1',
              'dayId': 'day-1',
              'position': 2,
              'status': AllocationStatus.desisted.name,
            },
            {
              'id': 'a3',
              'passengerId': 'p4',
              'vehicleId': 'bus-2',
              'dayId': 'day-1',
              'position': 1,
              'status': AllocationStatus.active.name,
            },
          ],
        ),
      );

      final origin = PassengerListExportBuilder.prepare(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        sortMode: PassengerListSortMode.alphabetical,
      );
      expect(origin.data.passengers, isEmpty);
      expect(origin.activeAllocationCount, 0);

      final dest = PassengerListExportBuilder.prepare(
        store: store,
        vehicleId: 'bus-2',
        dayId: 'day-1',
        sortMode: PassengerListSortMode.alphabetical,
      );
      expect(dest.data.passengers.any((p) => p.passengerId == 'p1'), isTrue);
      expect(dest.data.passengers.any((p) => p.passengerId == 'p2'), isFalse);
    });

    test('preserva campos disponíveis', () {
      final store = coordinatorStore();
      final result = PassengerListExportBuilder.prepare(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        sortMode: PassengerListSortMode.alphabetical,
      );
      final ana = result.data.passengers.singleWhere(
        (p) => p.passengerId == 'p1',
      );
      expect(ana.fullName, 'Ana Silva');
      expect(ana.documentType, 'CPF');
      expect(ana.documentNumber, '123.456.789-00');
    });

    test('registra inconsistência quando passageiro não existe', () async {
      final allocs = SeedData.allocations.map((a) => a.toJson()).toList();
      allocs[0] = {...allocs[0], 'passengerId': 'missing-pax'};
      final store = await hydrateFromMap(baseState(allocations: allocs));

      final result = PassengerListExportBuilder.prepare(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        sortMode: PassengerListSortMode.alphabetical,
      );

      expect(result.hasMissingPassengers, isTrue);
      expect(
        result.issues.any(
          (i) =>
              i.kind == PassengerListExportIssueKind.missingPassenger &&
              i.passengerId == 'missing-pax',
        ),
        isTrue,
      );
      expect(
        result.data.passengers.any(
          (p) => p.isUnresolvedPassenger && p.fullName == null,
        ),
        isTrue,
      );
    });

    test('não deduplica alocações ativas duplicadas', () async {
      final allocs = [
        ...SeedData.allocations.map((a) => a.toJson()),
        {
          'id': 'a1-dup',
          'passengerId': 'p1',
          'vehicleId': 'bus-1',
          'dayId': 'day-1',
          'position': 99,
          'status': AllocationStatus.active.name,
        },
      ];
      final store = await hydrateFromMap(baseState(allocations: allocs));

      final result = PassengerListExportBuilder.prepare(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        sortMode: PassengerListSortMode.alphabetical,
      );

      expect(
        result.data.passengers.where((p) => p.passengerId == 'p1').length,
        2,
      );
      expect(
        result.issues.where(
          (i) =>
              i.kind == PassengerListExportIssueKind.duplicateActiveAllocation,
        ),
        isNotEmpty,
      );
    });
  });

  group('Cabeçalho', () {
    test('identificação, equipe, pontos, horário M2 e contagem', () async {
      final vehicles = SeedData.vehicles.map((v) {
        if (v.id != 'bus-1') return v.toJson();
        return v
            .copyWith(
              stops: const [
                VehicleStop(id: 's2', name: 'Ponto B', sequence: 2),
                VehicleStop(id: 's1', name: 'Ponto A', sequence: 1),
              ],
              captainPassengerId: 'p1',
              captainName: 'Ana Silva',
              helperPassengerId: 'p2',
              helperName: 'Bruno Costa',
            )
            .toJson();
      }).toList();

      final store = await hydrateFromMap(
        baseState(
          vehicles: vehicles,
          schedules: [
            {'vehicleId': 'bus-1', 'dayId': 'day-1', 'departureMinutes': 360},
          ],
        ),
      );

      final result = PassengerListExportBuilder.prepare(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        sortMode: PassengerListSortMode.alphabetical,
      );
      final h = result.data.header;

      expect(h.vehicleName, 'Ônibus 01');
      expect(h.captainName, 'Ana Silva');
      expect(h.helperName, 'Bruno Costa');
      expect(h.stopNames, ['Ponto A', 'Ponto B']);
      expect(h.departureMinutes, 360);
      expect(h.departureLabel, '06:00');
      expect(h.passengerCount, result.data.passengers.length);
      expect(h.passengerCount, 2);
    });

    test('ausência de horário e de equipe permanece null', () {
      final store = coordinatorStore();
      final result = PassengerListExportBuilder.prepare(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        sortMode: PassengerListSortMode.alphabetical,
      );
      expect(result.data.header.departureMinutes, isNull);
      expect(result.data.header.departureLabel, isNull);
      expect(result.data.header.captainName, isNull);
      expect(result.data.header.helperName, isNull);
    });

    test('horário de um dia não vaza para outro', () {
      final store = coordinatorStore();
      store.setVehicleDayDeparture(
        vehicleId: 'bus-1',
        dayId: 'day-1',
        departureMinutes: 360,
      );
      store.setVehicleDayDeparture(
        vehicleId: 'bus-1',
        dayId: 'day-2',
        departureMinutes: 390,
      );

      final d1 = PassengerListExportBuilder.prepare(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        sortMode: PassengerListSortMode.alphabetical,
      );
      final d2 = PassengerListExportBuilder.prepare(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-2',
        sortMode: PassengerListSortMode.alphabetical,
      );

      expect(d1.data.header.departureLabel, '06:00');
      expect(d2.data.header.departureLabel, '06:30');
    });
  });

  group('Dados dos passageiros', () {
    test('menor, estudante, responsável e COLO', () async {
      final vehicles = [
        Vehicle(
          id: 'bus-x',
          eventId: SeedData.eventId,
          name: 'Ônibus X',
          physicalCapacity: 40,
          localCapacity: 20,
          stops: const [VehicleStop(id: 'sx', name: 'Centro', sequence: 1)],
        ).toJson(),
      ];
      final passengers = [
        Passenger(
          id: 'minor-1',
          eventId: SeedData.eventId,
          passageId: 'pass-1',
          name: 'Criança Teste',
          category: PassengerCategory.minor,
          responsibleName: 'Resp A',
          dayIds: const ['day-1'],
        ).toJson(),
        Passenger(
          id: 'stud-1',
          eventId: SeedData.eventId,
          passageId: 'pass-1',
          name: 'Estudante Teste',
          category: PassengerCategory.student,
          responsibleName: null,
          dayIds: const ['day-1'],
        ).toJson(),
        Passenger(
          id: 'colo-1',
          eventId: SeedData.eventId,
          passageId: 'pass-1',
          name: 'COLO Teste',
          category: PassengerCategory.colo,
          birthDate: DateTime(2021, 1, 1),
          responsiblePassengerId: 'minor-1',
          dayIds: const ['day-1'],
        ).toJson(),
        Passenger(
          id: 'no-stop',
          eventId: SeedData.eventId,
          passageId: 'pass-1',
          name: 'Sem Ponto',
          category: PassengerCategory.adult,
          documentType: 'RG',
          documentNumber: '1',
          dayIds: const ['day-1'],
        ).toJson(),
      ];
      final allocations = [
        {
          'id': 'am',
          'passengerId': 'minor-1',
          'vehicleId': 'bus-x',
          'dayId': 'day-1',
          'position': 1,
          'status': 'active',
          'stopId': 'sx',
        },
        {
          'id': 'as',
          'passengerId': 'stud-1',
          'vehicleId': 'bus-x',
          'dayId': 'day-1',
          'position': 2,
          'status': 'active',
          'stopId': 'sx',
        },
        {
          'id': 'ae',
          'passengerId': 'colo-1',
          'vehicleId': 'bus-x',
          'dayId': 'day-1',
          'position': 3,
          'status': 'active',
          'stopId': 'sx',
        },
        {
          'id': 'an',
          'passengerId': 'no-stop',
          'vehicleId': 'bus-x',
          'dayId': 'day-1',
          'position': 4,
          'status': 'active',
        },
        {
          'id': 'abad',
          'passengerId': 'bad-stop',
          'vehicleId': 'bus-x',
          'dayId': 'day-1',
          'position': 5,
          'status': 'active',
          'stopId': 'ghost-stop',
        },
      ];
      passengers.add(
        Passenger(
          id: 'bad-stop',
          eventId: SeedData.eventId,
          passageId: 'pass-1',
          name: 'Ponto Fantasma',
          category: PassengerCategory.adult,
          dayIds: const ['day-1'],
        ).toJson(),
      );

      final store = await hydrateFromMap(
        baseState(
          vehicles: vehicles,
          passengers: passengers,
          allocations: allocations,
        ),
      );

      final result = PassengerListExportBuilder.prepare(
        store: store,
        vehicleId: 'bus-x',
        dayId: 'day-1',
        sortMode: PassengerListSortMode.alphabetical,
      );

      final minor = result.data.passengers.singleWhere(
        (p) => p.passengerId == 'minor-1',
      );
      expect(minor.isMinor, isTrue);
      expect(minor.isStudent, isFalse);
      expect(minor.needsResponsible, isTrue);
      expect(minor.responsibleName, 'Resp A');
      expect(minor.stopName, 'Centro');

      final stud = result.data.passengers.singleWhere(
        (p) => p.passengerId == 'stud-1',
      );
      expect(stud.isStudent, isTrue);
      expect(stud.needsResponsible, isTrue);
      expect(stud.responsibleName, isNull);

      final colo = result.data.passengers.singleWhere(
        (p) => p.passengerId == 'colo-1',
      );
      expect(colo.isMinor, isFalse);
      expect(colo.isStudent, isFalse);
      expect(colo.needsResponsible, isTrue);

      final noStop = result.data.passengers.singleWhere(
        (p) => p.passengerId == 'no-stop',
      );
      expect(noStop.hasUnresolvedStop, isTrue);
      expect(noStop.stopName, isNull);
      expect(noStop.documentType, 'RG');

      final ghost = result.data.passengers.singleWhere(
        (p) => p.passengerId == 'bad-stop',
      );
      expect(ghost.hasUnresolvedStop, isTrue);
      expect(
        result.issues.any(
          (i) =>
              i.kind == PassengerListExportIssueKind.unresolvedStop &&
              i.stopId == 'ghost-stop',
        ),
        isTrue,
      );
    });
  });

  group('Ordenação e numeração', () {
    PassengerListPassengerData row({
      required String id,
      required String name,
      String? stopId,
      String? stopName,
      int? stopSequence,
      bool unresolved = false,
    }) {
      return PassengerListPassengerData(
        allocationId: 'a-$id',
        passengerId: id,
        sequenceNumber: 0,
        fullName: name,
        documentType: null,
        documentNumber: null,
        stopId: stopId,
        stopName: stopName,
        stopSequence: stopSequence,
        hasUnresolvedStop: unresolved || stopId == null,
        isMinor: false,
        isStudent: false,
        needsResponsible: false,
        responsibleName: null,
        isUnresolvedPassenger: false,
      );
    }

    test('ordem alfabética e numeração contínua', () {
      final sorted = PassengerListSorter.sortAndNumber(
        passengers: [
          row(id: '3', name: 'Carla'),
          row(id: '1', name: 'ana'),
          row(id: '2', name: 'Bruno'),
        ],
        mode: PassengerListSortMode.alphabetical,
      );
      expect(sorted.map((p) => p.fullName), ['ana', 'Bruno', 'Carla']);
      expect(sorted.map((p) => p.sequenceNumber), [1, 2, 3]);
    });

    test('ordem por pontos com alfabética interna e sem ponto no final', () {
      final sorted = PassengerListSorter.sortAndNumber(
        passengers: [
          row(
            id: 'd',
            name: 'Daniel',
            stopId: 's2',
            stopName: 'P2',
            stopSequence: 2,
          ),
          row(
            id: 'b',
            name: 'Bruno',
            stopId: 's1',
            stopName: 'P1',
            stopSequence: 1,
          ),
          row(
            id: 'a',
            name: 'Ana',
            stopId: 's1',
            stopName: 'P1',
            stopSequence: 1,
          ),
          row(id: 'z', name: 'Zeca', unresolved: true),
          row(id: 'm', name: 'Maria', unresolved: true),
          row(id: 'c', name: 'Carla', stopId: 'ghost', unresolved: true),
        ],
        mode: PassengerListSortMode.byStop,
      );

      expect(sorted.map((p) => p.fullName).toList(), [
        'Ana',
        'Bruno',
        'Daniel',
        'Carla',
        'Maria',
        'Zeca',
      ]);
      expect(sorted.map((p) => p.sequenceNumber).toList(), [1, 2, 3, 4, 5, 6]);
      expect(sorted.where((p) => p.hasUnresolvedStop).length, 3);
    });

    test('nenhum passageiro perdido e números únicos', () {
      final input = [
        row(id: '1', name: 'A', stopId: 's1', stopName: 'P1', stopSequence: 1),
        row(id: '2', name: 'B', unresolved: true),
        row(id: '3', name: 'C', stopId: 's2', stopName: 'P2', stopSequence: 2),
      ];
      for (final mode in PassengerListSortMode.values) {
        final sorted = PassengerListSorter.sortAndNumber(
          passengers: input,
          mode: mode,
        );
        expect(sorted.length, input.length);
        expect(sorted.map((p) => p.passengerId).toSet(), {'1', '2', '3'});
        expect(sorted.map((p) => p.sequenceNumber).toSet(), {1, 2, 3});
        expect(sorted.first.sequenceNumber, 1);
      }
    });
  });

  group('Imutabilidade e ausência de efeitos colaterais', () {
    test('preparar não altera alocações, passageiros nem horários', () async {
      final store = coordinatorStore();
      store.setVehicleDayDeparture(
        vehicleId: 'bus-1',
        dayId: 'day-1',
        departureMinutes: 360,
      );
      await store.flushPersist();

      final allocBefore = store
          .allocationsForVehicleDay('bus-1', 'day-1')
          .map((a) => a.toJson())
          .toList();
      final paxBefore = store
          .passengersForEvent(SeedData.eventId)
          .map((p) => p.toJson())
          .toList();
      final scheduleBefore = store.departureMinutesFor('bus-1', 'day-1');
      final schedulesLen = store.vehicleDaySchedules.length;

      final alpha = PassengerListExportBuilder.prepare(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        sortMode: PassengerListSortMode.alphabetical,
      );
      final byStop = PassengerListExportBuilder.prepare(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        sortMode: PassengerListSortMode.byStop,
      );

      expect(alpha.data.sortMode, PassengerListSortMode.alphabetical);
      expect(byStop.data.sortMode, PassengerListSortMode.byStop);

      expect(
        store.allocationsForVehicleDay('bus-1', 'day-1').map((a) => a.toJson()),
        allocBefore,
      );
      expect(
        store.passengersForEvent(SeedData.eventId).map((p) => p.toJson()),
        paxBefore,
      );
      expect(store.departureMinutesFor('bus-1', 'day-1'), scheduleBefore);
      expect(store.vehicleDaySchedules.length, schedulesLen);
    });
  });
}
