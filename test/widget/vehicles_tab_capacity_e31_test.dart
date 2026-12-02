import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/widgets/ui_bits.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/tabs/vehicles_tab.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    'E3.1 VehiclesTab: barra diferencia pessoas, COLO, vagas e livres',
    (tester) async {
      final store = LocalAppStore();
      store.signIn(name: 'Coord E3.1', role: UserRole.coordinator);
      final created = store.createEvent(
        theme: 'E3.1 UI',
        kind: EventKind.circuitAssembly,
        start: DateTime(2026, 12, 12),
        end: DateTime(2026, 12, 12),
        dailyFareCents: 3150,
      );
      expect(created.ok, isTrue);
      final eventId = created.message;
      final dayId = store.daysForEvent(eventId).single.id;
      expect(
        store
            .addVehicle(
              eventId: eventId,
              name: 'Van Teste',
              type: VehicleType.car,
              physicalCapacity: 4,
              localCapacity: 4,
            )
            .ok,
        isTrue,
      );
      final vehicleId = store.vehiclesForEvent(eventId).single.id;
      final passage = store.createPassage(
        eventId: eventId,
        buyerName: 'Família',
        paidCents: 3150 * 4,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-20'),
        paymentDate: CivilDate.parse('2026-11-20'),
        payerNameSnapshot: 'Família',
        paymentAllocations: [
          for (var i = 0; i < 4; i++)
            PaymentAllocationSpec(
              passengerDraftIndex: i,
              dayId: dayId,
              amountCents: 3150,
            ),
        ],
        passengers: [
          for (var i = 1; i <= 4; i++)
            PassengerDraft(
              name: 'Adulto $i',
              category: PassengerCategory.adult,
              dayIds: [dayId],
            ),
        ],
      );
      expect(passage.ok, isTrue, reason: passage.message);
      final passageId = store.passagesForEvent(eventId).single.id;
      final adult1 = store
          .passengersForEvent(eventId)
          .firstWhere((p) => p.name == 'Adulto 1');
      final colo = store.addPassenger(
        passageId: passageId,
        newPassenger: PassengerDraft(
          name: 'COLO UI',
          category: PassengerCategory.colo,
          birthDate: DateTime(2024, 6, 1),
          documentType: 'Certidão',
          documentNumber: 'UI-1',
          responsiblePassengerId: adult1.id,
          dayIds: [dayId],
        ),
      );
      expect(colo.ok, isTrue, reason: colo.message);
      for (final p in store.passengersForEvent(eventId)) {
        expect(
          store
              .allocate(passengerId: p.id, vehicleId: vehicleId, dayId: dayId)
              .ok,
          isTrue,
          reason: p.name,
        );
      }

      await tester.pumpWidget(
        ProviderScope(
          overrides: [localStoreProvider.overrideWith((ref) => store)],
          child: MaterialApp(
            home: Scaffold(body: VehiclesTab(eventId: eventId)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final bar = tester.widget<CapacityBar>(find.byType(CapacityBar).first);
      expect(bar.label, 'Pessoas 5 · Colo 1 · livres 0');
      expect(bar.trailing, '4/4 vagas');
      expect(bar.ratio, 1.0);
    },
  );
}
