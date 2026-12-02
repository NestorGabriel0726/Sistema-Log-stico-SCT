import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/utils/allocation_financial_gate.dart';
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

  ({String eventId, String dayId, String passageId}) seedPassage(
    LocalAppStore store, {
    int fare = 3150,
    int paid = 3150,
  }) {
    final created = store.createEvent(
      theme: '2.8 store',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 12, 12),
      end: DateTime(2026, 12, 12),
      dailyFareCents: fare,
    );
    expect(created.ok, isTrue);
    final eventId = created.message;
    final dayId = store.daysForEvent(eventId).single.id;
    final result = store.createPassage(
      eventId: eventId,
      buyerName: 'Família 2.8',
      paidCents: paid,
      method: PaymentMethod.pix,
      confirmBypass: true,
      registrationDate: CivilDate.parse('2026-11-20'),
      paymentDate: CivilDate.parse('2026-11-20'),
      payerNameSnapshot: 'Família 2.8',
      paymentAllocations: [
        PaymentAllocationSpec(
          passengerDraftIndex: 0,
          dayId: dayId,
          amountCents: paid,
        ),
      ],
      passengers: [
        PassengerDraft(
          name: 'Ana',
          category: PassengerCategory.adult,
          dayIds: [dayId],
        ),
      ],
    );
    expect(result.ok, isTrue);
    final passage = store
        .passagesForEvent(eventId)
        .firstWhere((p) => p.buyerName == 'Família 2.8');
    return (eventId: eventId, dayId: dayId, passageId: passage.id);
  }

  group('addPassengerAndPayment — Etapa 2.8', () {
    test(
      '12–17) cria passageiro, record, paidCents uma vez; anteriores intactos',
      () {
        final store = signedStore();
        final s = seedPassage(store);
        final before = store.passageById(s.passageId)!;
        final beforeRecords = before.paymentRecords
            .map((r) => r.toJson())
            .toList();
        final beforePaid = before.paidCents;
        final beforeCount = before.passengerIds.length;

        final result = store.addPassengerAndPayment(
          passageId: s.passageId,
          newPassenger: PassengerDraft(
            name: 'João',
            category: PassengerCategory.adult,
            dayIds: [s.dayId],
          ),
          extraCents: 3150,
          method: PaymentMethod.cash,
          paymentDate: CivilDate.parse('2026-11-21'),
          payerNameSnapshot: 'Família 2.8',
          paymentAllocations: [
            PaymentAllocationSpec(
              passengerDraftIndex: 0,
              dayId: s.dayId,
              amountCents: 3150,
            ),
          ],
        );
        expect(result.ok, isTrue);

        final updated = store.passageById(s.passageId)!;
        expect(updated.passengerIds, hasLength(beforeCount + 1));
        expect(updated.paidCents, beforePaid + 3150);
        expect(updated.paymentRecords, hasLength(beforeRecords.length + 1));
        expect(updated.paymentRecords.first.toJson(), beforeRecords.first);

        final joao = store
            .passengersForEvent(s.eventId)
            .firstWhere((p) => p.name == 'João' && p.passageId == s.passageId);
        expect(updated.passengerIds, contains(joao.id));

        final last = updated.paymentRecords.last;
        expect(last.amountCents, 3150);
        expect(last.allocations, hasLength(1));
        expect(last.allocations!.single.passengerId, joao.id);
        expect(last.allocations!.single.amountCents, 3150);
      },
    );

    test('18–20) parcial não quita dia; gate G bloqueia', () {
      final store = signedStore();
      final s = seedPassage(store, paid: 3150);

      final result = store.addPassengerAndPayment(
        passageId: s.passageId,
        newPassenger: PassengerDraft(
          name: 'Maria',
          category: PassengerCategory.adult,
          dayIds: [s.dayId],
        ),
        extraCents: 1000,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-21'),
        payerNameSnapshot: 'Família 2.8',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: s.dayId,
            amountCents: 1000,
          ),
        ],
      );
      expect(result.ok, isTrue);

      final maria = store
          .passengersForEvent(s.eventId)
          .firstWhere((p) => p.name == 'Maria');
      final event = store.eventById(s.eventId)!;
      final eval = AllocationFinancialGate.evaluate(
        passenger: maria,
        dayId: s.dayId,
        dayLabel: 'dia',
        event: event,
        passage: store.passageById(s.passageId),
      );
      expect(eval.canAllocate, isFalse);
      expect(eval.pendingCents, 2150);
      expect(
        store.financialAllocationBlock(passengerId: maria.id, dayId: s.dayId),
        isNotNull,
      );
    });

    test('19) integral libera somente o dia quitado do novo', () {
      final store = signedStore();
      final s = seedPassage(store);
      final result = store.addPassengerAndPayment(
        passageId: s.passageId,
        newPassenger: PassengerDraft(
          name: 'Pedro',
          category: PassengerCategory.adult,
          dayIds: [s.dayId],
        ),
        extraCents: 3150,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-21'),
        payerNameSnapshot: 'Família 2.8',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: s.dayId,
            amountCents: 3150,
          ),
        ],
      );
      expect(result.ok, isTrue);
      final pedro = store
          .passengersForEvent(s.eventId)
          .firstWhere((p) => p.name == 'Pedro');
      expect(
        store.financialAllocationBlock(passengerId: pedro.id, dayId: s.dayId),
        isNull,
      );
    });

    test('21) COLO deve usar addPassenger (sem pagamento)', () {
      final store = signedStore();
      final s = seedPassage(store);
      final ana = store
          .passengersForEvent(s.eventId)
          .firstWhere((p) => p.passageId == s.passageId && p.name == 'Ana');
      final rejected = store.addPassengerAndPayment(
        passageId: s.passageId,
        newPassenger: PassengerDraft(
          name: 'Bebê COLO',
          category: PassengerCategory.colo,
          birthDate: DateTime(2024, 1, 1),
          documentType: 'Certidão',
          documentNumber: '123',
          responsiblePassengerId: ana.id,
          dayIds: [s.dayId],
        ),
        extraCents: 500,
        method: PaymentMethod.cash,
        paymentDate: CivilDate.parse('2026-11-21'),
        payerNameSnapshot: 'Família 2.8',
        paymentAllocations: const [],
      );
      expect(rejected.ok, isFalse);
      expect(rejected.message, contains('Colo'));

      final result = store.addPassenger(
        passageId: s.passageId,
        newPassenger: PassengerDraft(
          name: 'Bebê COLO',
          category: PassengerCategory.colo,
          birthDate: DateTime(2024, 1, 1),
          documentType: 'Certidão',
          documentNumber: '123',
          responsiblePassengerId: ana.id,
          dayIds: [s.dayId],
        ),
      );
      expect(result.ok, isTrue, reason: result.message);
      final colo = store
          .passengersForEvent(s.eventId)
          .firstWhere((p) => p.name == 'Bebê COLO');
      final event = store.eventById(s.eventId)!;
      expect(colo.isPayingForEvent(event), isFalse);
      expect(store.expectedCentsForPassenger(colo, event), 0);
      expect(
        store.financialAllocationBlock(passengerId: colo.id, dayId: s.dayId),
        isNull,
      );
    });

    test('22–23) validação falha sem mutar passageiro nem pagamento', () {
      final store = signedStore();
      final s = seedPassage(store);
      final before = store.passageById(s.passageId)!;

      final fail = store.addPassengerAndPayment(
        passageId: s.passageId,
        newPassenger: PassengerDraft(
          name: 'X',
          category: PassengerCategory.adult,
          dayIds: [s.dayId],
        ),
        extraCents: 1000,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-21'),
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: s.dayId,
            amountCents: 5000, // > amount
          ),
        ],
      );
      expect(fail.ok, isFalse);
      final after = store.passageById(s.passageId)!;
      expect(after.paidCents, before.paidCents);
      expect(after.passengerIds, before.passengerIds);
      expect(after.paymentRecords.length, before.paymentRecords.length);
      expect(
        store.passengersForEvent(s.eventId).where((p) => p.name == 'X'),
        isEmpty,
      );
    });

    test('24) comprovantes antigos preservados', () {
      final store = signedStore();
      final s = seedPassage(store);
      store.addPayment(
        passageId: s.passageId,
        extraCents: 100,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-20'),
        receiptPath: 'local://antigo.jpg',
        receiptFileName: 'antigo.jpg',
        paymentAllocations: const [],
      );
      final beforePaths = List<String>.from(
        store.passageById(s.passageId)!.receiptPaths,
      );

      final result = store.addPassengerAndPayment(
        passageId: s.passageId,
        newPassenger: PassengerDraft(
          name: 'Carla',
          category: PassengerCategory.adult,
          dayIds: [s.dayId],
        ),
        extraCents: 3150,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-21'),
        receiptPath: 'local://novo.jpg',
        receiptFileName: 'novo.jpg',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: s.dayId,
            amountCents: 3150,
          ),
        ],
      );
      expect(result.ok, isTrue);
      final paths = store.passageById(s.passageId)!.receiptPaths;
      expect(paths, containsAll(beforePaths));
      expect(paths, contains('local://novo.jpg'));
    });

    test('22b) revertPassageInMemory remove passageiro e pagamento novos', () {
      final store = signedStore();
      final s = seedPassage(store);
      final before = store.passageById(s.passageId)!;
      final beforePassengers = before.passengerIds
          .map(store.passengerById)
          .whereType<Passenger>()
          .toList();

      final result = store.addPassengerAndPayment(
        passageId: s.passageId,
        newPassenger: PassengerDraft(
          name: 'Temp',
          category: PassengerCategory.adult,
          dayIds: [s.dayId],
        ),
        extraCents: 3150,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-21'),
        receiptPath: 'local://temp-novo.jpg',
        receiptFileName: 'temp-novo.jpg',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: s.dayId,
            amountCents: 3150,
          ),
        ],
      );
      expect(result.ok, isTrue);
      expect(
        store.passageById(s.passageId)!.passengerIds.length,
        greaterThan(before.passengerIds.length),
      );

      store.revertPassageInMemory(
        passage: before,
        passengersSnapshot: beforePassengers,
      );

      final restored = store.passageById(s.passageId)!;
      expect(restored.paidCents, before.paidCents);
      expect(restored.passengerIds, before.passengerIds);
      expect(restored.paymentRecords.length, before.paymentRecords.length);
      expect(
        store.passengersForEvent(s.eventId).where((p) => p.name == 'Temp'),
        isEmpty,
      );
      expect(restored.receiptPaths, isNot(contains('local://temp-novo.jpg')));
    });

    test('duplicado pelo nome é rejeitado', () {
      final store = signedStore();
      final s = seedPassage(store);
      final result = store.addPassengerAndPayment(
        passageId: s.passageId,
        newPassenger: PassengerDraft(
          name: 'Ana',
          category: PassengerCategory.adult,
          dayIds: [s.dayId],
        ),
        extraCents: 3150,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-21'),
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: s.dayId,
            amountCents: 3150,
          ),
        ],
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('Já existe'));
    });

    test('multi-dia exige dayIds no draft', () {
      final store = signedStore();
      final created = store.createEvent(
        theme: '2.8 multi',
        kind: EventKind.regionalConvention,
        start: DateTime(2026, 12, 1),
        end: DateTime(2026, 12, 2),
        dailyFareCents: 3150,
      );
      expect(created.ok, isTrue);
      final eventId = created.message;
      final days = store.daysForEvent(eventId);
      final create = store.createPassage(
        eventId: eventId,
        buyerName: 'Multi',
        paidCents: 3150,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-20'),
        paymentDate: CivilDate.parse('2026-11-20'),
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: days.first.id,
            amountCents: 3150,
          ),
        ],
        passengers: [
          PassengerDraft(
            name: 'A',
            category: PassengerCategory.adult,
            dayIds: [days.first.id],
          ),
        ],
      );
      expect(create.ok, isTrue);
      final passage = store
          .passagesForEvent(eventId)
          .firstWhere((p) => p.buyerName == 'Multi');

      final fail = store.addPassengerAndPayment(
        passageId: passage.id,
        newPassenger: const PassengerDraft(
          name: 'B',
          category: PassengerCategory.adult,
          dayIds: [],
        ),
        extraCents: 3150,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-21'),
      );
      expect(fail.ok, isFalse);
      expect(fail.message, contains('dias'));
    });
  });
}
