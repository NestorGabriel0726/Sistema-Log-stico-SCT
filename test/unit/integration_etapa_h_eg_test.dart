import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';

/// Integração Etapa H — interação E (exclusões) × G (gate financeiro).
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

  ({String passageId, String aId, String bId}) createTwoPassengerUnpaid(
    LocalAppStore store,
  ) {
    final before = store
        .passagesForEvent(SeedData.eventId)
        .map((p) => p.id)
        .toSet();
    expect(
      store
          .createPassage(
            eventId: SeedData.eventId,
            buyerName: 'Comprador H',
            paidCents: 0,
            method: PaymentMethod.pix,
            passengers: const [
              PassengerDraft(
                name: 'Ana H',
                category: PassengerCategory.adult,
                dayIds: ['day-1'],
              ),
              PassengerDraft(
                name: 'Bruno H',
                category: PassengerCategory.adult,
                dayIds: ['day-1'],
              ),
            ],
            confirmBypass: true,
          )
          .ok,
      isTrue,
    );
    final passage = store
        .passagesForEvent(SeedData.eventId)
        .firstWhere((p) => !before.contains(p.id));
    return (
      passageId: passage.id,
      aId: passage.passengerIds[0],
      bId: passage.passengerIds[1],
    );
  }

  test(
    'passagem com pagamento e alocação ativa não é excluída; estado intacto',
    () {
      final store = signedStore();
      final fare = store.eventById(SeedData.eventId)!.dailyFareCents;
      final beforeIds = store
          .passagesForEvent(SeedData.eventId)
          .map((p) => p.id)
          .toSet();
      expect(
        store
            .createPassage(
              eventId: SeedData.eventId,
              buyerName: 'Maria H',
              paidCents: fare,
              method: PaymentMethod.pix,
              passengers: const [
                PassengerDraft(
                  name: 'Maria H',
                  category: PassengerCategory.adult,
                  dayIds: ['day-1'],
                ),
              ],
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerDraftIndex: 0,
                  dayId: 'day-1',
                  amountCents: fare,
                ),
              ],
              confirmBypass: true,
              paymentDate: CivilDate.parse('2026-10-08'),
            )
            .ok,
        isTrue,
      );
      final passage = store
          .passagesForEvent(SeedData.eventId)
          .firstWhere((p) => !beforeIds.contains(p.id));
      final passengerId = passage.passengerIds.first;

      expect(
        store
            .allocate(
              passengerId: passengerId,
              vehicleId: 'car-1',
              dayId: 'day-1',
            )
            .ok,
        isTrue,
      );

      final beforePaid = passage.paidCents;
      final beforeRecords = passage.paymentRecords.length;
      final beforeAllocs = store
          .allocationsForEvent(SeedData.eventId)
          .where((a) => a.passengerId == passengerId && a.isActive)
          .length;

      final deleted = store.deletePassage(passageId: passage.id);
      expect(deleted.result.ok, isFalse);

      final after = store.passageById(passage.id)!;
      expect(after.paidCents, beforePaid);
      expect(after.paymentRecords.length, beforeRecords);
      expect(
        store
            .allocationsForEvent(SeedData.eventId)
            .where((a) => a.passengerId == passengerId && a.isActive)
            .length,
        beforeAllocs,
      );
    },
  );

  test(
    'remoção de passageiro não apaga valores destinados a outro; gate do outro intacto',
    () {
      final store = signedStore();
      final fare = store.eventById(SeedData.eventId)!.dailyFareCents;
      final created = createTwoPassengerUnpaid(store);

      expect(
        store
            .addPayment(
              passageId: created.passageId,
              extraCents: fare,
              method: PaymentMethod.cash,
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerId: created.aId,
                  dayId: 'day-1',
                  amountCents: fare,
                ),
              ],
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .addPayment(
              passageId: created.passageId,
              extraCents: fare,
              method: PaymentMethod.pix,
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerId: created.bId,
                  dayId: 'day-1',
                  amountCents: fare,
                ),
              ],
            )
            .ok,
        isTrue,
      );

      final removed = store.removePassengerFromPassage(
        passageId: created.passageId,
        passengerId: created.aId,
      );
      expect(removed.result.ok, isTrue);
      expect(store.passengerById(created.aId), isNull);

      final passage = store.passageById(created.passageId)!;
      final brunoAllocated = PaymentAllocationTotals.byPassengerDay(
        passage.paymentRecords,
      )[PaymentAllocationTotals.key(created.bId, 'day-1')];
      expect(brunoAllocated, fare);
      expect(passage.paidCents, fare);

      expect(
        store.financialAllocationBlock(
          passengerId: created.bId,
          dayId: 'day-1',
        ),
        isNull,
      );
      expect(
        store
            .allocate(
              passengerId: created.bId,
              vehicleId: 'car-1',
              dayId: 'day-1',
            )
            .ok,
        isTrue,
      );
    },
  );

  test(
    'substituição bloqueada pelo gate G não altera passageiro original nem capacidade',
    () {
      final store = signedStore();
      final fare = store.eventById(SeedData.eventId)!.dailyFareCents;
      final beforeIds = store
          .passagesForEvent(SeedData.eventId)
          .map((p) => p.id)
          .toSet();
      expect(
        store
            .createPassage(
              eventId: SeedData.eventId,
              buyerName: 'Original H',
              paidCents: fare,
              method: PaymentMethod.pix,
              passengers: const [
                PassengerDraft(
                  name: 'Original H',
                  category: PassengerCategory.adult,
                  dayIds: ['day-1'],
                ),
              ],
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerDraftIndex: 0,
                  dayId: 'day-1',
                  amountCents: fare,
                ),
              ],
              confirmBypass: true,
            )
            .ok,
        isTrue,
      );
      final passage = store
          .passagesForEvent(SeedData.eventId)
          .firstWhere((p) => !beforeIds.contains(p.id));
      final passengerId = passage.passengerIds.first;

      expect(
        store
            .allocate(
              passengerId: passengerId,
              vehicleId: 'car-1',
              dayId: 'day-1',
            )
            .ok,
        isTrue,
      );
      final allocationId = store
          .allocationsForVehicleDay('car-1', 'day-1')
          .firstWhere((a) => a.passengerId == passengerId)
          .id;
      final beforeCapacity = store
          .allocationsForVehicleDay('car-1', 'day-1')
          .where((a) => a.isActive)
          .length;
      final original = store.passengerById(passengerId)!;

      final blocked = store.markDesisted(
        allocationId: allocationId,
        substitute: const PassengerDraft(
          name: 'Substituto Sem Pagamento',
          category: PassengerCategory.adult,
          dayIds: ['day-1'],
        ),
      );
      expect(blocked.ok, isFalse);
      expect(blocked.message, contains('Substituto Sem Pagamento'));

      expect(store.passengerById(passengerId)?.name, original.name);
      expect(
        store
            .allocationsForEvent(SeedData.eventId)
            .any((a) => a.id == allocationId && a.isActive),
        isTrue,
      );
      expect(
        store
            .allocationsForVehicleDay('car-1', 'day-1')
            .where((a) => a.isActive)
            .length,
        beforeCapacity,
      );
      expect(
        store
            .passengersForEvent(SeedData.eventId)
            .any((p) => p.name == 'Substituto Sem Pagamento'),
        isFalse,
      );
    },
  );

  test(
    'comprovante compartilhado permanece referenciado após exclusão de uma passagem',
    () {
      final store = signedStore();
      final fare = store.eventById(SeedData.eventId)!.dailyFareCents;
      const sharedPath = 'receipts/shared_h.jpg';

      store.updatePassage(
        passageId: 'pass-3',
        eventId: SeedData.eventId,
        buyerName: 'Daniel Oliveira',
        method: PaymentMethod.pix,
        passengers: [
          PassengerDraft(
            id: 'p4',
            name: 'Daniel Oliveira',
            category: PassengerCategory.adult,
            dayIds: const ['day-1'],
          ),
        ],
        receiptPaths: const [sharedPath],
      );

      final beforeIds = store
          .passagesForEvent(SeedData.eventId)
          .map((p) => p.id)
          .toSet();
      expect(
        store
            .createPassage(
              eventId: SeedData.eventId,
              buyerName: 'Passagem B',
              paidCents: fare,
              method: PaymentMethod.pix,
              passengers: const [
                PassengerDraft(
                  name: 'Passagem B',
                  category: PassengerCategory.adult,
                  dayIds: ['day-1'],
                ),
              ],
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerDraftIndex: 0,
                  dayId: 'day-1',
                  amountCents: fare,
                ),
              ],
              receiptPaths: const [sharedPath],
              confirmBypass: true,
            )
            .ok,
        isTrue,
      );
      final created = store
          .passagesForEvent(SeedData.eventId)
          .firstWhere((p) => !beforeIds.contains(p.id));

      final removed = store.deletePassage(passageId: created.id);
      expect(removed.result.ok, isTrue);
      // Candidatos podem listar o path; a proteção real é a referência cruzada.
      expect(store.isReceiptPathReferenced(sharedPath), isTrue);
      expect(store.passageById('pass-3')!.receiptPaths, contains(sharedPath));
    },
  );

  test(
    'exclusão permitida remove só destinações exclusivas do passageiro removido',
    () {
      final store = signedStore();
      final fare = store.eventById(SeedData.eventId)!.dailyFareCents;
      final created = createTwoPassengerUnpaid(store);

      expect(
        store
            .addPayment(
              passageId: created.passageId,
              extraCents: fare,
              method: PaymentMethod.cash,
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerId: created.aId,
                  dayId: 'day-1',
                  amountCents: fare,
                ),
              ],
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .addPayment(
              passageId: created.passageId,
              extraCents: fare,
              method: PaymentMethod.pix,
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerId: created.bId,
                  dayId: 'day-1',
                  amountCents: fare,
                ),
              ],
            )
            .ok,
        isTrue,
      );

      final result = store.removePassengerFromPassage(
        passageId: created.passageId,
        passengerId: created.aId,
      );
      expect(result.result.ok, isTrue);

      final passage = store.passageById(created.passageId)!;
      for (final record in passage.paymentRecords) {
        final allocs = record.allocations;
        if (allocs == null) continue;
        expect(allocs.any((a) => a.passengerId == created.aId), isFalse);
      }
      expect(
        PaymentAllocationTotals.byPassengerDay(
          passage.paymentRecords,
        )[PaymentAllocationTotals.key(created.bId, 'day-1')],
        fare,
      );
      expect(passage.paidCents, fare);
    },
  );

  test(
    'pagamento compartilhado bloqueia remoção e preserva ambos os valores',
    () {
      final store = signedStore();
      final fare = store.eventById(SeedData.eventId)!.dailyFareCents;
      final created = createTwoPassengerUnpaid(store);

      expect(
        store
            .addPayment(
              passageId: created.passageId,
              extraCents: fare * 2,
              method: PaymentMethod.pix,
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerId: created.aId,
                  dayId: 'day-1',
                  amountCents: fare,
                ),
                PaymentAllocationSpec(
                  passengerId: created.bId,
                  dayId: 'day-1',
                  amountCents: fare,
                ),
              ],
            )
            .ok,
        isTrue,
      );

      final before = store.passageById(created.passageId)!;
      final blocked = store.removePassengerFromPassage(
        passageId: created.passageId,
        passengerId: created.aId,
      );
      expect(blocked.result.ok, isFalse);
      expect(store.passengerById(created.aId), isNotNull);
      expect(store.passageById(created.passageId)!.paidCents, before.paidCents);
      expect(
        store.passageById(created.passageId)!.paymentRecords.length,
        before.paymentRecords.length,
      );
    },
  );
}
