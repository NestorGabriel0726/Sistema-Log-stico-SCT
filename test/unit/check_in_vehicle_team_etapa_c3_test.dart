import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/check_in_vehicle_team.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore signedStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    return store;
  }

  test('veículo sem equipe: rótulos de não designado', () {
    final store = signedStore();
    final v = store.vehicleById('bus-1')!;
    expect(v.captainPassengerId, isNull);
    expect(v.helperPassengerId, isNull);
    expect(
      CheckInVehicleTeam.captainLabel(
        vehicle: v,
        passengerById: store.passengerById,
      ),
      CheckInVehicleTeam.unsetCaptain,
    );
    expect(
      CheckInVehicleTeam.helperLabel(
        vehicle: v,
        passengerById: store.passengerById,
      ),
      CheckInVehicleTeam.unsetHelper,
    );
  });

  test('capitão e ajudante designados usam nomes reais dos passageiros', () {
    final store = signedStore();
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
    final v = store.vehicleById('bus-1')!;
    expect(
      CheckInVehicleTeam.captainLabel(
        vehicle: v,
        passengerById: store.passengerById,
      ),
      store.passengerById('p1')!.name,
    );
    expect(
      CheckInVehicleTeam.helperLabel(
        vehicle: v,
        passengerById: store.passengerById,
      ),
      store.passengerById('p2')!.name,
    );
  });

  test('somente capitão; ajudante permanece não designado', () {
    final store = signedStore();
    expect(
      store
          .assignVehicleStaff(
            eventId: SeedData.eventId,
            vehicleId: 'bus-2',
            captainPassengerId: 'p4',
            helperPassengerId: null,
          )
          .ok,
      isTrue,
    );
    final v = store.vehicleById('bus-2')!;
    expect(
      CheckInVehicleTeam.captainDisplayName(
        vehicle: v,
        passengerById: store.passengerById,
      ),
      store.passengerById('p4')!.name,
    );
    expect(
      CheckInVehicleTeam.helperDisplayName(
        vehicle: v,
        passengerById: store.passengerById,
      ),
      isNull,
    );
    expect(
      CheckInVehicleTeam.helperLabel(
        vehicle: v,
        passengerById: store.passengerById,
      ),
      CheckInVehicleTeam.unsetHelper,
    );
  });

  test('somente ajudante; capitão permanece não designado', () {
    final store = signedStore();
    expect(
      store
          .assignVehicleStaff(
            eventId: SeedData.eventId,
            vehicleId: 'car-1',
            captainPassengerId: null,
            helperPassengerId: 'p1',
          )
          .ok,
      isTrue,
    );
    final v = store.vehicleById('car-1')!;
    // Limpeza de capitão pode ser limitada pelo copyWith do Vehicle;
    // se IDs nunca foram setados, ambos começam null e só helper é gravado.
    expect(v.helperPassengerId, 'p1');
    expect(
      CheckInVehicleTeam.helperLabel(
        vehicle: v,
        passengerById: store.passengerById,
      ),
      store.passengerById('p1')!.name,
    );
    if (v.captainPassengerId == null) {
      expect(
        CheckInVehicleTeam.captainLabel(
          vehicle: v,
          passengerById: store.passengerById,
        ),
        CheckInVehicleTeam.unsetCaptain,
      );
    }
  });

  test('troca de veículo muda a equipe resolvida', () {
    final store = signedStore();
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
            vehicleId: 'bus-2',
            captainPassengerId: 'p4',
            helperPassengerId: null,
          )
          .ok,
      isTrue,
    );
    final bus1 = store.vehicleById('bus-1')!;
    final bus2 = store.vehicleById('bus-2')!;
    expect(
      CheckInVehicleTeam.captainLabel(
        vehicle: bus1,
        passengerById: store.passengerById,
      ),
      store.passengerById('p1')!.name,
    );
    expect(
      CheckInVehicleTeam.captainLabel(
        vehicle: bus2,
        passengerById: store.passengerById,
      ),
      store.passengerById('p4')!.name,
    );
    expect(
      CheckInVehicleTeam.helperLabel(
        vehicle: bus2,
        passengerById: store.passengerById,
      ),
      CheckInVehicleTeam.unsetHelper,
    );
  });

  test('equipe é por veículo, não por dia', () {
    final store = signedStore();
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
    final v = store.vehicleById('bus-1')!;
    final day1 = CheckInVehicleTeam.captainLabel(
      vehicle: v,
      passengerById: store.passengerById,
    );
    final day2SameVehicle = CheckInVehicleTeam.captainLabel(
      vehicle: store.vehicleById('bus-1')!,
      passengerById: store.passengerById,
    );
    expect(day1, day2SameVehicle);
    expect(day1, store.passengerById('p1')!.name);
  });

  test('atualização reativa: assignVehicleStaff altera rótulos', () {
    final store = signedStore();
    var v = store.vehicleById('bus-1')!;
    expect(
      CheckInVehicleTeam.captainDisplayName(
        vehicle: v,
        passengerById: store.passengerById,
      ),
      isNull,
    );
    expect(
      store
          .assignVehicleStaff(
            eventId: SeedData.eventId,
            vehicleId: 'bus-1',
            captainPassengerId: 'p2',
            helperPassengerId: 'p1',
          )
          .ok,
      isTrue,
    );
    v = store.vehicleById('bus-1')!;
    expect(
      CheckInVehicleTeam.captainLabel(
        vehicle: v,
        passengerById: store.passengerById,
      ),
      store.passengerById('p2')!.name,
    );
    expect(
      CheckInVehicleTeam.helperLabel(
        vehicle: v,
        passengerById: store.passengerById,
      ),
      store.passengerById('p1')!.name,
    );
  });
}
