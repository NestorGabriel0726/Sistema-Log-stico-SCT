import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';

/// Etapa P1.1 + Etapa C — designação operacional ≠ autorização de conta.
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

  group('Etapa C — designação operacional sem EventStaffMember', () {
    test('assignVehicleStaff atualiza veículo e não cria staff de acesso', () {
      final store = coordinatorStore();
      final teamBefore = store
          .getEventTeam(SeedData.eventId)
          .map((m) => '${m.userId}|${m.personId}|${m.role.name}')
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

      final vehicle = store.vehicleById('bus-1')!;
      expect(vehicle.captainPassengerId, 'p1');
      expect(vehicle.captainName, isNotNull);
      expect(vehicle.helperPassengerId, 'p2');
      expect(vehicle.helperName, isNotNull);

      expect(
        store
            .getEventTeam(SeedData.eventId)
            .any(
              (m) =>
                  m.role == UserRole.captain ||
                  m.role == UserRole.captainHelper,
            ),
        isFalse,
      );
      expect(
        store
            .getEventTeam(SeedData.eventId)
            .map((m) => '${m.userId}|${m.personId}|${m.role.name}')
            .toSet(),
        teamBefore,
      );
    });

    test('limpar designação operacional via assign null não remove conta', () {
      final store = coordinatorStore();
      expect(
        store
            .assignEventAccessStaff(
              eventId: SeedData.eventId,
              userId: 'auth-captain-1',
              fullName: 'Capitão Conta',
              role: UserRole.captain,
              assignedVehicleId: 'bus-1',
            )
            .ok,
        isTrue,
      );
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

      expect(
        store
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: 'bus-1',
              captainPassengerId: null,
              helperPassengerId: null,
            )
            .ok,
        isTrue,
      );

      final vehicle = store.vehicleById('bus-1')!;
      expect(vehicle.captainPassengerId, isNull);
      expect(vehicle.helperPassengerId, isNull);
      expect(
        store
            .getEventTeam(SeedData.eventId)
            .any((m) => m.userId == 'auth-captain-1'),
        isTrue,
      );
    });

    test('remover atribuição de conta não limpa designação operacional', () {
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
      expect(
        store
            .assignEventAccessStaff(
              eventId: SeedData.eventId,
              userId: 'auth-captain-2',
              fullName: 'Conta Capitão',
              role: UserRole.captain,
              assignedVehicleId: 'bus-1',
            )
            .ok,
        isTrue,
      );

      expect(
        store.removeEventStaff(SeedData.eventId, 'auth-captain-2').ok,
        isTrue,
      );

      final vehicle = store.vehicleById('bus-1')!;
      expect(vehicle.captainPassengerId, 'p1');
      expect(vehicle.helperPassengerId, 'p2');
    });

    test('designação operacional preserva passageiros e outros eventos', () {
      final store = coordinatorStore();
      final passengersBefore = store
          .passengersForEvent(SeedData.eventId)
          .map((p) => p.id)
          .toSet();

      final otherEvent = store.createEvent(
        theme: 'P1.1 Outro Evento',
        kind: EventKind.other,
        start: DateTime(2027, 6, 1),
        end: DateTime(2027, 6, 1),
        dailyFareCents: 1000,
      );
      expect(otherEvent.ok, isTrue);
      final otherEventId = otherEvent.message;
      expect(
        store
            .addVehicle(
              eventId: otherEventId,
              name: 'Ônibus Outro',
              type: VehicleType.bus,
              physicalCapacity: 40,
              localCapacity: 40,
            )
            .ok,
        isTrue,
      );
      final otherVehicleId = store.vehiclesForEvent(otherEventId).single.id;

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

      expect(
        store.passengersForEvent(SeedData.eventId).map((p) => p.id).toSet(),
        passengersBefore,
      );
      expect(store.vehicleById(otherVehicleId)!.captainPassengerId, isNull);
      expect(store.vehicleById('bus-1')!.captainPassengerId, 'p1');
    });

    test('sem canManageEvent não altera designação operacional', () {
      for (final role in [
        UserRole.coordinatorHelper,
        UserRole.captain,
        UserRole.captainHelper,
      ]) {
        final store = coordinatorStore();
        store.signIn(
          name: 'Negado',
          role: role,
          assignedVehicleId: role == UserRole.coordinatorHelper
              ? null
              : 'bus-1',
        );
        final denied = store.assignVehicleStaff(
          eventId: SeedData.eventId,
          vehicleId: 'bus-1',
          captainPassengerId: 'p1',
          helperPassengerId: 'p2',
        );
        expect(denied.ok, isFalse);
        expect(denied.message, 'Sem permissão.');
        expect(store.vehicleById('bus-1')!.captainPassengerId, isNull);
      }
    });
  });
}
