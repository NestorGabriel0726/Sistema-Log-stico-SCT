import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore storeAs(UserRole? role, {String? vehicleId}) {
    final store = LocalAppStore();
    if (role != null) {
      store.signIn(
        name: 'User ${role.name}',
        role: role,
        assignedVehicleId: vehicleId,
      );
    }
    return store;
  }

  group('VehicleDaySchedule — modelo', () {
    test('construção válida', () {
      const schedule = VehicleDaySchedule(
        vehicleId: 'bus-1',
        dayId: 'day-1',
        departureMinutes: 360,
      );
      expect(schedule.vehicleId, 'bus-1');
      expect(schedule.dayId, 'day-1');
      expect(schedule.departureMinutes, 360);
    });

    test('conversão para JSON e recuperação', () {
      const schedule = VehicleDaySchedule(
        vehicleId: 'bus-1',
        dayId: 'day-2',
        departureMinutes: 390,
      );
      final json = schedule.toJson();
      expect(json['vehicleId'], 'bus-1');
      expect(json['dayId'], 'day-2');
      expect(json['departureMinutes'], 390);

      final restored = VehicleDaySchedule.fromJson(json);
      expect(restored, schedule);
      expect(restored.departureLabel, '06:30');
    });

    test('validação de limites de horário', () {
      expect(VehicleDaySchedule.isValidDepartureMinutes(0), isTrue);
      expect(VehicleDaySchedule.isValidDepartureMinutes(1439), isTrue);
      expect(VehicleDaySchedule.isValidDepartureMinutes(-1), isFalse);
      expect(VehicleDaySchedule.isValidDepartureMinutes(1440), isFalse);

      expect(
        () => VehicleDaySchedule(
          vehicleId: 'v',
          dayId: 'd',
          departureMinutes: 1440,
        ),
        throwsA(isA<AssertionError>()),
      );

      expect(
        () => VehicleDaySchedule.fromJson({
          'vehicleId': 'v',
          'dayId': 'd',
          'departureMinutes': 2000,
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('representação HH:mm e parse', () {
      expect(VehicleDaySchedule.formatDepartureMinutes(0), '00:00');
      expect(VehicleDaySchedule.formatDepartureMinutes(360), '06:00');
      expect(VehicleDaySchedule.formatDepartureMinutes(390), '06:30');
      expect(VehicleDaySchedule.formatDepartureMinutes(420), '07:00');
      expect(VehicleDaySchedule.formatDepartureMinutes(1439), '23:59');

      expect(VehicleDaySchedule.tryParseDepartureLabel('06:00'), 360);
      expect(VehicleDaySchedule.tryParseDepartureLabel('6:30'), 390);
      expect(VehicleDaySchedule.tryParseDepartureLabel('23:59'), 1439);
      expect(VehicleDaySchedule.tryParseDepartureLabel('24:00'), isNull);
      expect(VehicleDaySchedule.tryParseDepartureLabel('abc'), isNull);
      expect(VehicleDaySchedule.timeOfDayToMinutes(6, 15), 375);
    });
  });

  group('VehicleDaySchedule — persistência e store', () {
    test('salva horários distintos do mesmo veículo em dias diferentes', () {
      final store = storeAs(UserRole.coordinator);
      expect(
        store
            .setVehicleDayDeparture(
              vehicleId: 'bus-1',
              dayId: 'day-1',
              departureMinutes: 360,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .setVehicleDayDeparture(
              vehicleId: 'bus-1',
              dayId: 'day-2',
              departureMinutes: 390,
            )
            .ok,
        isTrue,
      );

      expect(store.departureLabelFor('bus-1', 'day-1'), '06:00');
      expect(store.departureLabelFor('bus-1', 'day-2'), '06:30');
      expect(store.departureLabelFor('bus-1', 'day-3'), isNull);
      expect(store.schedulesForVehicle('bus-1'), hasLength(2));
    });

    test('salva horários de veículos diferentes no mesmo dia', () {
      final store = storeAs(UserRole.coordinator);
      expect(
        store
            .setVehicleDayDeparture(
              vehicleId: 'bus-1',
              dayId: 'day-1',
              departureMinutes: 360,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .setVehicleDayDeparture(
              vehicleId: 'bus-2',
              dayId: 'day-1',
              departureMinutes: 375,
            )
            .ok,
        isTrue,
      );

      expect(store.departureLabelFor('bus-1', 'day-1'), '06:00');
      expect(store.departureLabelFor('bus-2', 'day-1'), '06:15');
    });

    test('atualiza horário sem duplicar registros', () {
      final store = storeAs(UserRole.coordinator);
      store.setVehicleDayDeparture(
        vehicleId: 'bus-1',
        dayId: 'day-1',
        departureMinutes: 360,
      );
      store.setVehicleDayDeparture(
        vehicleId: 'bus-1',
        dayId: 'day-1',
        departureMinutes: 420,
      );

      expect(store.schedulesForVehicle('bus-1'), hasLength(1));
      expect(store.departureMinutesFor('bus-1', 'day-1'), 420);
      expect(store.departureLabelFor('bus-1', 'day-1'), '07:00');
    });

    test('limpa horário sem inventar default', () {
      final store = storeAs(UserRole.coordinator);
      store.setVehicleDayDeparture(
        vehicleId: 'bus-1',
        dayId: 'day-1',
        departureMinutes: 360,
      );
      expect(
        store.clearVehicleDayDeparture(vehicleId: 'bus-1', dayId: 'day-1').ok,
        isTrue,
      );
      expect(store.vehicleDaySchedule('bus-1', 'day-1'), isNull);
      expect(store.departureMinutesFor('bus-1', 'day-1'), isNull);
      expect(store.departureLabelFor('bus-1', 'day-1'), isNull);
    });

    test('recupera valores após reconstrução do store', () async {
      final store = storeAs(UserRole.coordinator);
      store.setVehicleDayDeparture(
        vehicleId: 'bus-1',
        dayId: 'day-1',
        departureMinutes: 360,
      );
      store.setVehicleDayDeparture(
        vehicleId: 'bus-2',
        dayId: 'day-2',
        departureMinutes: 405,
      );
      await store.flushPersist();

      final reloaded = LocalAppStore();
      await reloaded.hydrate();
      expect(reloaded.departureLabelFor('bus-1', 'day-1'), '06:00');
      expect(reloaded.departureLabelFor('bus-2', 'day-2'), '06:45');
      expect(reloaded.departureLabelFor('bus-1', 'day-2'), isNull);
    });

    test('carrega estado antigo sem a nova coleção', () async {
      SharedPreferences.setMockInitialValues({
        'sct_local_state_v2': jsonEncode({
          'user': {
            'id': 'u1',
            'name': 'Carlos',
            'role': UserRole.coordinator.name,
          },
          'events': [SeedData.demoEvent.toJson()],
          'days': SeedData.days.map((d) => d.toJson()).toList(),
          'vehicles': SeedData.vehicles.map((v) => v.toJson()).toList(),
          'passengers': SeedData.passengers.map((p) => p.toJson()).toList(),
          'allocations': SeedData.allocations.map((a) => a.toJson()).toList(),
          'passages': SeedData.passages.map((p) => p.toJson()).toList(),
          'checkIns': <Map<String, dynamic>>[],
          'people': SeedData.people.map((p) => p.toJson()).toList(),
          'activity': SeedData.activities.map((a) => a.toJson()).toList(),
        }),
      });

      final store = LocalAppStore();
      await store.hydrate();

      expect(store.storageCorrupted, isFalse);
      expect(store.persistenceBlocked, isFalse);
      expect(store.vehicleDaySchedules, isEmpty);
      expect(store.vehiclesForEvent(SeedData.eventId), isNotEmpty);
      expect(store.passengersForEvent(SeedData.eventId), isNotEmpty);
      expect(store.allocationsForEvent(SeedData.eventId), isNotEmpty);
      expect(store.passagesForEvent(SeedData.eventId), isNotEmpty);
      expect(
        store.eventById(SeedData.eventId)!.theme,
        SeedData.demoEvent.theme,
      );
    });

    test('preserva outros dados ao gravar horários', () async {
      final store = storeAs(UserRole.coordinator);
      final passengersBefore = store
          .passengersForEvent(SeedData.eventId)
          .length;
      final passagesBefore = store.passagesForEvent(SeedData.eventId).length;
      final allocationsBefore = store
          .allocationsForEvent(SeedData.eventId)
          .length;

      store.setVehicleDayDeparture(
        vehicleId: 'bus-1',
        dayId: 'day-1',
        departureMinutes: 360,
      );
      await store.flushPersist();

      final reloaded = LocalAppStore();
      await reloaded.hydrate();
      expect(
        reloaded.passengersForEvent(SeedData.eventId).length,
        passengersBefore,
      );
      expect(
        reloaded.passagesForEvent(SeedData.eventId).length,
        passagesBefore,
      );
      expect(
        reloaded.allocationsForEvent(SeedData.eventId).length,
        allocationsBefore,
      );
      expect(reloaded.departureLabelFor('bus-1', 'day-1'), '06:00');
    });

    test('remove programações órfãs ao excluir evento sem histórico', () {
      final store = storeAs(UserRole.coordinator);
      final created = store.createEvent(
        theme: 'Evento limpo M2',
        kind: EventKind.other,
        start: DateTime(2027, 5, 1),
        end: DateTime(2027, 5, 2),
        dailyFareCents: 1000,
      );
      expect(created.ok, isTrue);
      final eventId = created.message;
      final days = store.daysForEvent(eventId);
      expect(days, hasLength(2));

      final add = store.addVehicle(
        eventId: eventId,
        name: 'Van M2',
        type: VehicleType.car,
        physicalCapacity: 5,
        localCapacity: 4,
      );
      expect(add.ok, isTrue);
      final vehicle = store.vehiclesForEvent(eventId).single;

      store.setVehicleDayDeparture(
        vehicleId: vehicle.id,
        dayId: days.first.id,
        departureMinutes: 360,
      );
      store.setVehicleDayDeparture(
        vehicleId: 'bus-1',
        dayId: 'day-1',
        departureMinutes: 400,
      );
      expect(store.schedulesForVehicle(vehicle.id), hasLength(1));

      final confirm = store.deleteEvent(eventId);
      expect(confirm.ok, isFalse);
      expect(confirm.needsConfirm, isTrue);
      expect(store.deleteEvent(eventId, confirmed: true).ok, isTrue);

      expect(store.schedulesForVehicle(vehicle.id), isEmpty);
      expect(store.departureLabelFor('bus-1', 'day-1'), '06:40');
    });

    test('remove programações órfãs ao encolher dias sem dependências', () {
      final store = storeAs(UserRole.coordinator);
      final created = store.createEvent(
        theme: 'Evento dias M2',
        kind: EventKind.other,
        start: DateTime(2027, 6, 1),
        end: DateTime(2027, 6, 3),
        dailyFareCents: 1000,
      );
      final eventId = created.message;
      final days = store.daysForEvent(eventId);
      store.addVehicle(
        eventId: eventId,
        name: 'Ônibus M2',
        type: VehicleType.bus,
        physicalCapacity: 40,
        localCapacity: 30,
      );
      final vehicle = store.vehiclesForEvent(eventId).single;

      for (final day in days) {
        store.setVehicleDayDeparture(
          vehicleId: vehicle.id,
          dayId: day.id,
          departureMinutes: 360,
        );
      }
      expect(store.schedulesForVehicle(vehicle.id), hasLength(3));

      final event = store.eventById(eventId)!;
      expect(
        store
            .updateEvent(
              event.copyWith(
                startDate: DateTime(2027, 6, 1),
                endDate: DateTime(2027, 6, 1),
              ),
            )
            .ok,
        isTrue,
      );

      final remaining = store.daysForEvent(eventId);
      expect(remaining, hasLength(1));
      expect(store.schedulesForVehicle(vehicle.id), hasLength(1));
      expect(store.departureLabelFor(vehicle.id, remaining.single.id), '06:00');
    });

    test('recusa horário inválido e dia de outro evento', () {
      final store = storeAs(UserRole.coordinator);
      expect(
        store
            .setVehicleDayDeparture(
              vehicleId: 'bus-1',
              dayId: 'day-1',
              departureMinutes: 1440,
            )
            .ok,
        isFalse,
      );
      expect(store.vehicleDaySchedules, isEmpty);

      final created = store.createEvent(
        theme: 'Outro',
        kind: EventKind.other,
        start: DateTime(2027, 7, 1),
        end: DateTime(2027, 7, 1),
        dailyFareCents: 1000,
      );
      final otherDay = store.daysForEvent(created.message).single;
      expect(
        store
            .setVehicleDayDeparture(
              vehicleId: 'bus-1',
              dayId: otherDay.id,
              departureMinutes: 360,
            )
            .ok,
        isFalse,
      );
    });
  });

  group('VehicleDaySchedule — proteção administrativa', () {
    test('coordenador consegue definir e limpar', () {
      final store = storeAs(UserRole.coordinator);
      expect(
        store
            .setVehicleDayDeparture(
              vehicleId: 'bus-1',
              dayId: 'day-1',
              departureMinutes: 360,
            )
            .ok,
        isTrue,
      );
      expect(
        store.clearVehicleDayDeparture(vehicleId: 'bus-1', dayId: 'day-1').ok,
        isTrue,
      );
    });

    for (final role in [
      UserRole.coordinatorHelper,
      UserRole.captain,
      UserRole.captainHelper,
    ]) {
      test('${role.name} não altera horário', () {
        final coordinator = storeAs(UserRole.coordinator);
        coordinator.setVehicleDayDeparture(
          vehicleId: 'bus-1',
          dayId: 'day-1',
          departureMinutes: 360,
        );

        final store = storeAs(
          role,
          vehicleId: role == UserRole.coordinatorHelper ? null : 'bus-1',
        );
        // Reaplica o horário no mesmo processo de memória do seed; o usuário
        // logado muda, então recria com o papel e tenta mutar o seed padrão.
        final deniedSet = store.setVehicleDayDeparture(
          vehicleId: 'bus-1',
          dayId: 'day-1',
          departureMinutes: 400,
        );
        expect(deniedSet.ok, isFalse);
        expect(deniedSet.message, 'Sem permissão.');
        expect(store.departureLabelFor('bus-1', 'day-1'), isNull);

        // Garante limpeza também bloqueada mesmo com registro prévio no seed
        // recarregado: injeta via JSON hydrate com usuário coordenador ausente.
      });
    }

    test('ajudante/capitão não sobrescrevem horário já persistido', () async {
      final setup = storeAs(UserRole.coordinator);
      setup.setVehicleDayDeparture(
        vehicleId: 'bus-1',
        dayId: 'day-1',
        departureMinutes: 360,
      );
      await setup.flushPersist();

      for (final role in [
        UserRole.coordinatorHelper,
        UserRole.captain,
        UserRole.captainHelper,
      ]) {
        final store = LocalAppStore();
        await store.hydrate();
        store.signIn(
          name: 'Denied',
          role: role,
          assignedVehicleId: role == UserRole.coordinatorHelper
              ? null
              : 'bus-1',
        );

        expect(
          store
              .setVehicleDayDeparture(
                vehicleId: 'bus-1',
                dayId: 'day-1',
                departureMinutes: 500,
              )
              .ok,
          isFalse,
        );
        expect(
          store.clearVehicleDayDeparture(vehicleId: 'bus-1', dayId: 'day-1').ok,
          isFalse,
        );
        expect(store.departureLabelFor('bus-1', 'day-1'), '06:00');
      }
    });

    test('sem usuário não altera horário', () {
      final store = storeAs(null);
      expect(
        store
            .setVehicleDayDeparture(
              vehicleId: 'bus-1',
              dayId: 'day-1',
              departureMinutes: 360,
            )
            .ok,
        isFalse,
      );
    });
  });
}
