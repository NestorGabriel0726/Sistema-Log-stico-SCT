import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';

/// Etapa P1.1 — remoção de equipe limpa designações residuais no veículo.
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

  String staffKey(EventStaffMember m) => m.userId ?? m.personId!;

  group('Etapa P1.1 — integridade das designações', () {
    test('remover capitão limpa captainPassengerId e captainName', () {
      final store = coordinatorStore();
      expect(
        store
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: 'bus-1',
              captainPassengerId: 'p1',
              helperPassengerId: 'p2',
            )
            .ok,
        isTrue,
      );
      final captain = store
          .getEventTeam(SeedData.eventId)
          .firstWhere((m) => m.role == UserRole.captain);

      final removed = store.removeEventStaff(
        SeedData.eventId,
        staffKey(captain),
      );
      expect(removed.ok, isTrue);

      final vehicle = store.vehicleById('bus-1')!;
      expect(vehicle.captainPassengerId, isNull);
      expect(vehicle.captainName, isNull);
      expect(vehicle.helperPassengerId, 'p2');
      expect(vehicle.helperName, isNotNull);
      expect(
        store
            .getEventTeam(SeedData.eventId)
            .any((m) => m.role == UserRole.captain && m.personId == 'p1'),
        isFalse,
      );
    });

    test('remover ajudante limpa helperPassengerId e helperName', () {
      final store = coordinatorStore();
      expect(
        store
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: 'bus-1',
              captainPassengerId: 'p1',
              helperPassengerId: 'p2',
            )
            .ok,
        isTrue,
      );
      final helper = store
          .getEventTeam(SeedData.eventId)
          .firstWhere((m) => m.role == UserRole.captainHelper);

      final removed = store.removeEventStaff(
        SeedData.eventId,
        staffKey(helper),
      );
      expect(removed.ok, isTrue);

      final vehicle = store.vehicleById('bus-1')!;
      expect(vehicle.helperPassengerId, isNull);
      expect(vehicle.helperName, isNull);
      expect(vehicle.captainPassengerId, 'p1');
      expect(vehicle.captainName, isNotNull);
    });

    test('remover um integrante preserva designação da outra pessoa', () {
      final store = coordinatorStore();
      expect(
        store
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: 'bus-1',
              captainPassengerId: 'p1',
              helperPassengerId: 'p2',
            )
            .ok,
        isTrue,
      );
      final before = store.vehicleById('bus-1')!;
      final helper = store
          .getEventTeam(SeedData.eventId)
          .firstWhere((m) => m.role == UserRole.captainHelper);

      expect(
        store.removeEventStaff(SeedData.eventId, staffKey(helper)).ok,
        isTrue,
      );

      final after = store.vehicleById('bus-1')!;
      expect(after.captainPassengerId, before.captainPassengerId);
      expect(after.captainName, before.captainName);
      expect(after.helperPassengerId, isNull);
      expect(
        store
            .getEventTeam(SeedData.eventId)
            .any((m) => m.role == UserRole.captain && m.personId == 'p1'),
        isTrue,
      );
    });

    test('remover integrante preserva demais campos do veículo', () {
      final store = coordinatorStore();
      expect(
        store
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: 'bus-1',
              captainPassengerId: 'p1',
              helperPassengerId: 'p2',
            )
            .ok,
        isTrue,
      );
      final before = store.vehicleById('bus-1')!;
      final captain = store
          .getEventTeam(SeedData.eventId)
          .firstWhere((m) => m.role == UserRole.captain);

      expect(
        store.removeEventStaff(SeedData.eventId, staffKey(captain)).ok,
        isTrue,
      );

      final after = store.vehicleById('bus-1')!;
      expect(after.id, before.id);
      expect(after.eventId, before.eventId);
      expect(after.name, before.name);
      expect(after.type, before.type);
      expect(after.physicalCapacity, before.physicalCapacity);
      expect(after.localCapacity, before.localCapacity);
      expect(after.stops.length, before.stops.length);
      expect(after.helperPassengerId, before.helperPassengerId);
      expect(after.captainPassengerId, isNull);
    });

    test('remoção de equipe não exclui passageiros nem passagens', () {
      final store = coordinatorStore();
      final passengersBefore = store
          .passengersForEvent(SeedData.eventId)
          .map((p) => p.id)
          .toSet();
      final passagesBefore = store
          .passagesForEvent(SeedData.eventId)
          .map((p) => p.id)
          .toSet();

      expect(
        store
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: 'bus-1',
              captainPassengerId: 'p1',
              helperPassengerId: 'p2',
            )
            .ok,
        isTrue,
      );
      final captain = store
          .getEventTeam(SeedData.eventId)
          .firstWhere((m) => m.role == UserRole.captain);
      expect(
        store.removeEventStaff(SeedData.eventId, staffKey(captain)).ok,
        isTrue,
      );

      expect(
        store.passengersForEvent(SeedData.eventId).map((p) => p.id).toSet(),
        passengersBefore,
      );
      expect(
        store.passagesForEvent(SeedData.eventId).map((p) => p.id).toSet(),
        passagesBefore,
      );
      expect(store.passengerById('p1'), isNotNull);
      expect(store.passengerById('p2'), isNotNull);
    });

    test('veículos de outros eventos permanecem intactos', () {
      final store = coordinatorStore();
      final otherEvent = store.createEvent(
        theme: 'P1.1 Outro Evento',
        kind: EventKind.other,
        start: DateTime(2027, 6, 1),
        end: DateTime(2027, 6, 1),
        dailyFareCents: 1000,
      );
      expect(otherEvent.ok, isTrue);
      final otherEventId = otherEvent.message;

      final added = store.addVehicle(
        eventId: otherEventId,
        name: 'Ônibus Outro',
        type: VehicleType.bus,
        physicalCapacity: 40,
        localCapacity: 40,
      );
      expect(added.ok, isTrue);
      final otherVehicleId = store.vehiclesForEvent(otherEventId).single.id;

      // Designação no evento seed; veículo do outro evento sem equipe.
      expect(
        store
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: 'bus-1',
              captainPassengerId: 'p1',
              helperPassengerId: 'p2',
            )
            .ok,
        isTrue,
      );
      final otherBefore = store.vehicleById(otherVehicleId)!;
      expect(otherBefore.captainPassengerId, isNull);
      expect(otherBefore.helperPassengerId, isNull);

      final captain = store
          .getEventTeam(SeedData.eventId)
          .firstWhere((m) => m.role == UserRole.captain);
      expect(
        store.removeEventStaff(SeedData.eventId, staffKey(captain)).ok,
        isTrue,
      );

      final otherAfter = store.vehicleById(otherVehicleId)!;
      expect(otherAfter.captainPassengerId, isNull);
      expect(otherAfter.helperPassengerId, isNull);
      expect(otherAfter.name, otherBefore.name);
      expect(otherAfter.eventId, otherEventId);
      expect(store.vehicleById('bus-1')!.captainPassengerId, isNull);
      expect(store.vehicleById('bus-1')!.helperPassengerId, 'p2');
    });

    test('sem canManageEvent não remove nem altera designações', () {
      for (final role in [
        UserRole.coordinatorHelper,
        UserRole.captain,
        UserRole.captainHelper,
      ]) {
        final store = coordinatorStore();
        expect(
          store
              .assignVehicleStaff(
                eventId: SeedData.eventId,
                vehicleId: 'bus-1',
                captainPassengerId: 'p1',
                helperPassengerId: 'p2',
              )
              .ok,
          isTrue,
        );
        final staffId = staffKey(
          store
              .getEventTeam(SeedData.eventId)
              .firstWhere((m) => m.role == UserRole.captain),
        );
        final beforeVehicle = store.vehicleById('bus-1')!;
        final beforeTeam = store
            .getEventTeam(SeedData.eventId)
            .map((m) => '${m.userId}|${m.personId}|${m.role.name}')
            .toSet();

        store.signIn(
          name: 'Negado',
          role: role,
          assignedVehicleId: role == UserRole.coordinatorHelper
              ? null
              : 'bus-1',
        );
        final denied = store.removeEventStaff(SeedData.eventId, staffId);
        expect(denied.ok, isFalse);
        expect(denied.message, 'Sem permissão.');

        final afterVehicle = store.vehicleById('bus-1')!;
        expect(
          afterVehicle.captainPassengerId,
          beforeVehicle.captainPassengerId,
        );
        expect(afterVehicle.helperPassengerId, beforeVehicle.helperPassengerId);
        expect(afterVehicle.captainName, beforeVehicle.captainName);
        expect(afterVehicle.helperName, beforeVehicle.helperName);
        expect(
          store
              .getEventTeam(SeedData.eventId)
              .map((m) => '${m.userId}|${m.personId}|${m.role.name}')
              .toSet(),
          beforeTeam,
        );
      }
    });
  });
}
