import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/utils/payment_destination_planner.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';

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

  ({String eventId, String dayId}) oneDayEvent(
    LocalAppStore store, {
    int fare = 3150,
  }) {
    final created = store.createEvent(
      theme: '2.7 um dia',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 12, 5),
      end: DateTime(2026, 12, 5),
      dailyFareCents: fare,
    );
    expect(created.ok, isTrue);
    final eventId = created.message;
    return (eventId: eventId, dayId: store.daysForEvent(eventId).single.id);
  }

  group('Etapa 2.7 — persistência com plano automático', () {
    test('1) criação integral associa passageiros automaticamente', () {
      final store = signedStore();
      final e = oneDayEvent(store);
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 6300,
        pendingByKey: PaymentDestinationPlanner.pendingByPassengerDay(
          candidates: const [
            (ref: 'draft:0', dayIds: ['x'], isPayingPassenger: true),
            (ref: 'draft:1', dayIds: ['x'], isPayingPassenger: true),
          ],
          dailyFareCents: 3150,
          alreadyAllocatedByKey: const {},
        ),
        hasAmbiguousHistory: false,
      );
      // Usa dayId real
      final specs = [
        PaymentAllocationSpec(
          passengerDraftIndex: 0,
          dayId: e.dayId,
          amountCents: 3150,
        ),
        PaymentAllocationSpec(
          passengerDraftIndex: 1,
          dayId: e.dayId,
          amountCents: 3150,
        ),
      ];
      expect(plan.mode, PaymentDestinationMode.autoComplete);

      final result = store.createPassage(
        eventId: e.eventId,
        buyerName: 'Integral 2.7',
        paidCents: 6300,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-20'),
        paymentDate: CivilDate.parse('2026-11-20'),
        payerNameSnapshot: 'Integral 2.7',
        paymentAllocations: specs,
        passengers: [
          PassengerDraft(
            name: 'Ana',
            category: PassengerCategory.adult,
            dayIds: [e.dayId],
          ),
          PassengerDraft(
            name: 'João',
            category: PassengerCategory.adult,
            dayIds: [e.dayId],
          ),
        ],
      );
      expect(result.ok, isTrue);
      final p = store
          .passagesForEvent(e.eventId)
          .firstWhere((x) => x.buyerName == 'Integral 2.7');
      expect(p.paidCents, 6300);
      expect(p.paymentRecords.single.allocations, hasLength(2));
      expect(p.paymentRecords.single.unallocatedCents, 0);
    });

    test('3) criação excedente: destina só o devido; paidCents integral', () {
      final store = signedStore();
      final e = oneDayEvent(store);
      final result = store.createPassage(
        eventId: e.eventId,
        buyerName: 'Excesso 2.7',
        paidCents: 4000,
        method: PaymentMethod.cash,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-20'),
        paymentDate: CivilDate.parse('2026-11-20'),
        payerNameSnapshot: 'Excesso 2.7',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: e.dayId,
            amountCents: 3150,
          ),
        ],
        passengers: [
          PassengerDraft(
            name: 'Maria',
            category: PassengerCategory.adult,
            dayIds: [e.dayId],
          ),
        ],
      );
      expect(result.ok, isTrue);
      final p = store
          .passagesForEvent(e.eventId)
          .firstWhere((x) => x.buyerName == 'Excesso 2.7');
      expect(p.paidCents, 4000);
      expect(p.paymentRecords.single.allocatedCents, 3150);
      expect(p.paymentRecords.single.unallocatedCents, 850);
    });

    test('4+18) adicional que quita pendências; anteriores intactos', () {
      final store = signedStore();
      final e = oneDayEvent(store, fare: 3150);
      final create = store.createPassage(
        eventId: e.eventId,
        buyerName: 'Parc 2.7',
        paidCents: 3150,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-20'),
        paymentDate: CivilDate.parse('2026-11-20'),
        payerNameSnapshot: 'Parc 2.7',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: e.dayId,
            amountCents: 3150,
          ),
        ],
        passengers: [
          PassengerDraft(
            name: 'Ana',
            category: PassengerCategory.adult,
            dayIds: [e.dayId],
          ),
          PassengerDraft(
            name: 'João',
            category: PassengerCategory.adult,
            dayIds: [e.dayId],
          ),
        ],
      );
      expect(create.ok, isTrue);
      final passage = store
          .passagesForEvent(e.eventId)
          .firstWhere((x) => x.buyerName == 'Parc 2.7');
      final beforeRecords = passage.paymentRecords
          .map((r) => r.toJson())
          .toList();
      final joao = store
          .passengersForEvent(e.eventId)
          .firstWhere((p) => p.name == 'João' && p.passageId == passage.id);

      final pending = PaymentDestinationPlanner.pendingByPassengerDay(
        candidates: [
          for (final id in passage.passengerIds)
            (
              ref: id,
              dayIds: store.passengerById(id)!.dayIds,
              isPayingPassenger: true,
            ),
        ],
        dailyFareCents: 3150,
        alreadyAllocatedByKey: PaymentAllocationTotals.byPassengerDay(
          passage.paymentRecords,
        ),
      );
      final plan = PaymentDestinationPlanner.plan(
        receivedNowCents: 3150,
        pendingByKey: pending,
        hasAmbiguousHistory: false,
      );
      expect(plan.mode, PaymentDestinationMode.autoComplete);

      final add = store.addPayment(
        passageId: passage.id,
        extraCents: 3150,
        method: PaymentMethod.cash,
        paymentDate: CivilDate.parse('2026-11-21'),
        payerNameSnapshot: 'Parc 2.7',
        paymentAllocations: plan.toAllocationSpecs(),
      );
      expect(add.ok, isTrue);
      final updated = store.passageById(passage.id)!;
      expect(updated.paidCents, 6300);
      expect(updated.paymentRecords, hasLength(2));
      expect(updated.paymentRecords.first.toJson(), beforeRecords.first);
      expect(updated.paymentRecords.last.allocations, hasLength(1));
      expect(
        updated.paymentRecords.last.allocations!.single.passengerId,
        joao.id,
      );
    });

    test('15) soma das alocações nunca > amountCents', () {
      final store = signedStore();
      final e = oneDayEvent(store);
      final result = store.createPassage(
        eventId: e.eventId,
        buyerName: 'Limite',
        paidCents: 3000,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-20'),
        paymentDate: CivilDate.parse('2026-11-20'),
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: e.dayId,
            amountCents: 4000,
          ),
        ],
        passengers: [
          PassengerDraft(
            name: 'A',
            category: PassengerCategory.adult,
            dayIds: [e.dayId],
          ),
        ],
      );
      expect(result.ok, isFalse);
    });

    test('17) falha de validação não muta paidCents', () {
      final store = signedStore();
      final e = oneDayEvent(store);
      final create = store.createPassage(
        eventId: e.eventId,
        buyerName: 'Rollback',
        paidCents: 0,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-20'),
        passengers: [
          PassengerDraft(
            name: 'A',
            category: PassengerCategory.adult,
            dayIds: [e.dayId],
          ),
        ],
      );
      expect(create.ok, isTrue);
      final p = store
          .passagesForEvent(e.eventId)
          .firstWhere((x) => x.buyerName == 'Rollback');
      final fail = store.addPayment(
        passageId: p.id,
        extraCents: 1000,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-21'),
        paymentAllocations: const [
          PaymentAllocationSpec(
            passengerId: 'inexistente',
            dayId: 'day-x',
            amountCents: 1000,
          ),
        ],
      );
      expect(fail.ok, isFalse);
      expect(store.passageById(p.id)!.paidCents, 0);
      expect(store.passageById(p.id)!.paymentRecords, isEmpty);
    });
  });
}
