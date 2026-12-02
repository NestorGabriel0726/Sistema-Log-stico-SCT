import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/utils/domain_calculations.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore signedStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Coord E2.1', role: UserRole.coordinator);
    return store;
  }

  ({
    String eventId,
    String dayId,
    String passageId,
    String adultId,
    String minorId,
  })
  seedMinorWithExplicitPayment(LocalAppStore store, {int fare = 3150}) {
    final created = store.createEvent(
      theme: 'E2.1 cat',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 12, 10),
      end: DateTime(2026, 12, 10),
      dailyFareCents: fare,
    );
    expect(created.ok, isTrue);
    final eventId = created.message;
    final dayId = store.daysForEvent(eventId).single.id;
    final result = store.createPassage(
      eventId: eventId,
      buyerName: 'Família E21',
      paidCents: fare * 2,
      method: PaymentMethod.pix,
      confirmBypass: true,
      registrationDate: CivilDate.parse('2026-11-20'),
      paymentDate: CivilDate.parse('2026-11-20'),
      payerNameSnapshot: 'Família E21',
      paymentAllocations: [
        PaymentAllocationSpec(
          passengerDraftIndex: 0,
          dayId: dayId,
          amountCents: fare,
        ),
        PaymentAllocationSpec(
          passengerDraftIndex: 1,
          dayId: dayId,
          amountCents: fare,
        ),
      ],
      passengers: [
        PassengerDraft(
          id: 'draft-adult',
          name: 'Adulto Resp',
          category: PassengerCategory.adult,
          dayIds: [dayId],
        ),
        PassengerDraft(
          id: 'draft-minor',
          name: 'Menor Pagante',
          category: PassengerCategory.minor,
          responsibleName: 'Adulto Resp',
          dayIds: [dayId],
        ),
      ],
    );
    expect(result.ok, isTrue, reason: result.message);
    final passage = store.passagesForEvent(eventId).single;
    final adult = store
        .passengersForEvent(eventId)
        .firstWhere((p) => p.name == 'Adulto Resp');
    final minor = store
        .passengersForEvent(eventId)
        .firstWhere((p) => p.name == 'Menor Pagante');
    return (
      eventId: eventId,
      dayId: dayId,
      passageId: passage.id,
      adultId: adult.id,
      minorId: minor.id,
    );
  }

  group('E2.1 — MENOR → COLO', () {
    test('com destinação explícita: operação bloqueada; histórico intacto', () {
      final store = signedStore();
      final s = seedMinorWithExplicitPayment(store);
      final before = store.passageById(s.passageId)!;
      final beforePaid = before.paidCents;
      final beforeExpected = store.expectedCentsForPassage(before);
      final beforeRecords = before.paymentRecords
          .map((r) => r.toJson())
          .toList();
      final minorBefore = store.passengerById(s.minorId)!;

      final blocked = store.updatePassage(
        passageId: s.passageId,
        eventId: s.eventId,
        buyerName: before.buyerName,
        method: before.paymentMethod,
        passengers: [
          PassengerDraft(
            id: s.adultId,
            name: 'Adulto Resp',
            category: PassengerCategory.adult,
            dayIds: [s.dayId],
          ),
          PassengerDraft(
            id: s.minorId,
            name: minorBefore.name,
            category: PassengerCategory.colo,
            // Abaixo da idade mínima → isento; bloqueia com destinações.
            birthDate: DateTime(2024, 5, 5),
            documentType: 'Certidão',
            documentNumber: 'M2C',
            responsiblePassengerId: s.adultId,
            dayIds: [s.dayId],
          ),
        ],
      );

      expect(blocked.ok, isFalse);
      expect(blocked.message, contains('destinações explícitas'));

      final after = store.passageById(s.passageId)!;
      final minorAfter = store.passengerById(s.minorId)!;
      expect(minorAfter.category, PassengerCategory.minor);
      expect(after.paidCents, beforePaid);
      expect(store.expectedCentsForPassage(after), beforeExpected);
      expect(after.paymentRecords.length, beforeRecords.length);
      expect(after.paymentRecords.first.toJson(), beforeRecords.first);
      expect(
        after.paymentRecords.first.amountCents,
        beforeRecords.first['amountCents'],
      );
      final destToMinor = after.paymentRecords
          .expand((r) => r.allocations ?? const <PaymentAllocation>[])
          .where((a) => a.passengerId == s.minorId)
          .toList();
      expect(destToMinor, isNotEmpty);
      expect(destToMinor.every((a) => a.amountCents > 0), isTrue);
    });

    test(
      'sem destinação explícita (pago ambíguo): permite; expected cai; paid/records intactos; OVERPAID',
      () {
        final store = signedStore();
        final created = store.createEvent(
          theme: 'E2.1 ambíguo',
          kind: EventKind.circuitAssembly,
          start: DateTime(2026, 12, 11),
          end: DateTime(2026, 12, 11),
          dailyFareCents: 4000,
        );
        final eventId = created.message;
        final dayId = store.daysForEvent(eventId).single.id;
        final made = store.createPassage(
          eventId: eventId,
          buyerName: 'Ambíguo',
          paidCents: 8000,
          method: PaymentMethod.cash,
          confirmBypass: true,
          registrationDate: CivilDate.parse('2026-11-20'),
          paymentDate: CivilDate.parse('2026-11-20'),
          paymentAllocations: const [], // ambíguo / sem destinação explícita
          passengers: [
            PassengerDraft(
              id: 'a',
              name: 'Adulto',
              category: PassengerCategory.adult,
              dayIds: [dayId],
            ),
            PassengerDraft(
              id: 'm',
              name: 'Menor Amb',
              category: PassengerCategory.minor,
              responsibleName: 'Adulto',
              dayIds: [dayId],
            ),
          ],
        );
        expect(made.ok, isTrue, reason: made.message);
        final passageId = store.passagesForEvent(eventId).single.id;
        final adultId = store
            .passengersForEvent(eventId)
            .firstWhere((p) => p.name == 'Adulto')
            .id;
        final minorId = store
            .passengersForEvent(eventId)
            .firstWhere((p) => p.name == 'Menor Amb')
            .id;
        final before = store.passageById(passageId)!;
        expect(store.expectedCentsForPassage(before), 8000);
        expect(before.paidCents, 8000);
        expect(before.paymentRecords.single.amountCents, 8000);
        expect(before.paymentRecords.single.allocations, isEmpty);

        final ok = store.updatePassage(
          passageId: passageId,
          eventId: eventId,
          buyerName: 'Ambíguo',
          method: PaymentMethod.cash,
          passengers: [
            PassengerDraft(
              id: adultId,
              name: 'Adulto',
              category: PassengerCategory.adult,
              dayIds: [dayId],
            ),
            PassengerDraft(
              id: minorId,
              name: 'Menor Amb',
              category: PassengerCategory.colo,
              birthDate: DateTime(2021, 1, 1),
              documentType: 'Certidão',
              documentNumber: 'AMB',
              responsiblePassengerId: adultId,
              dayIds: [dayId],
            ),
          ],
        );
        expect(ok.ok, isTrue, reason: ok.message);

        final after = store.passageById(passageId)!;
        final converted = store.passengerById(minorId)!;
        expect(converted.category, PassengerCategory.colo);
        expect(after.paidCents, 8000);
        expect(after.paymentRecords.single.amountCents, 8000);
        expect(after.paymentRecords.single.allocations, isEmpty);
        expect(store.expectedCentsForPassage(after), 4000);
        expect(store.financialStatus(after), FinancialStatus.overpaid);
      },
    );
  });

  group('E2.1 — COLO → MENOR', () {
    test(
      'sem nascimento: permitido; expected sobe; sem pagamento fictício',
      () {
        final store = signedStore();
        final created = store.createEvent(
          theme: 'E2.1 colo→menor',
          kind: EventKind.circuitAssembly,
          start: DateTime(2026, 12, 12),
          end: DateTime(2026, 12, 12),
          dailyFareCents: 3150,
        );
        final eventId = created.message;
        final dayId = store.daysForEvent(eventId).single.id;
        final made = store.createPassage(
          eventId: eventId,
          buyerName: 'Conversão',
          paidCents: 0,
          method: PaymentMethod.pix,
          confirmBypass: true,
          registrationDate: CivilDate.parse('2026-11-20'),
          passengers: [
            PassengerDraft(
              id: 'ad',
              name: 'Responsável',
              category: PassengerCategory.adult,
              dayIds: [dayId],
            ),
            PassengerDraft(
              id: 'co',
              name: 'Ex COLO',
              category: PassengerCategory.colo,
              birthDate: DateTime(2024, 2, 2),
              documentType: 'Certidão',
              documentNumber: 'C2M',
              responsiblePassengerId: 'ad',
              dayIds: [dayId],
            ),
          ],
        );
        expect(made.ok, isTrue, reason: made.message);
        final passageId = store.passagesForEvent(eventId).single.id;
        final adultId = store
            .passengersForEvent(eventId)
            .firstWhere((p) => p.name == 'Responsável')
            .id;
        final coloId = store
            .passengersForEvent(eventId)
            .firstWhere((p) => p.name == 'Ex COLO')
            .id;
        final before = store.passageById(passageId)!;
        expect(store.expectedCentsForPassage(before), 3150);
        expect(before.paidCents, 0);
        expect(before.paymentRecords, isEmpty);

        final converted = store.updatePassage(
          passageId: passageId,
          eventId: eventId,
          buyerName: 'Conversão',
          method: PaymentMethod.pix,
          passengers: [
            PassengerDraft(
              id: adultId,
              name: 'Responsável',
              category: PassengerCategory.adult,
              dayIds: [dayId],
            ),
            PassengerDraft(
              id: coloId,
              name: 'Ex COLO',
              category: PassengerCategory.minor,
              birthDate: null,
              responsibleName: 'Responsável',
              dayIds: [dayId],
            ),
          ],
        );
        expect(converted.ok, isTrue, reason: converted.message);

        final after = store.passageById(passageId)!;
        final minor = store.passengerById(coloId)!;
        expect(minor.category, PassengerCategory.minor);
        expect(minor.birthDate, isNull);
        expect(minor.isPayingPassenger, isTrue);
        expect(store.expectedCentsForPassage(after), 6300);
        expect(after.paidCents, 0);
        expect(after.paymentRecords, isEmpty);
        expect(store.financialStatus(after), FinancialStatus.unpaid);
        final pending = store.expectedCentsForPassage(after) - after.paidCents;
        expect(pending, 6300);
      },
    );

    test(
      'com recebimento na passagem (adulto): records/paid intactos; expected sobe',
      () {
        final store = signedStore();
        final created = store.createEvent(
          theme: 'E2.1 colo→menor pago',
          kind: EventKind.circuitAssembly,
          start: DateTime(2026, 12, 13),
          end: DateTime(2026, 12, 13),
          dailyFareCents: 2000,
        );
        final eventId = created.message;
        final dayId = store.daysForEvent(eventId).single.id;
        final made = store.createPassage(
          eventId: eventId,
          buyerName: 'Pago',
          paidCents: 2000,
          method: PaymentMethod.pix,
          confirmBypass: true,
          registrationDate: CivilDate.parse('2026-11-20'),
          paymentDate: CivilDate.parse('2026-11-20'),
          paymentAllocations: [
            PaymentAllocationSpec(
              passengerDraftIndex: 0,
              dayId: dayId,
              amountCents: 2000,
            ),
          ],
          passengers: [
            PassengerDraft(
              id: 'ad',
              name: 'Pagante',
              category: PassengerCategory.adult,
              dayIds: [dayId],
            ),
            PassengerDraft(
              id: 'co',
              name: 'COLO pago',
              category: PassengerCategory.colo,
              birthDate: DateTime(2023, 3, 3),
              documentType: 'Certidão',
              documentNumber: 'CP',
              responsiblePassengerId: 'ad',
              dayIds: [dayId],
            ),
          ],
        );
        expect(made.ok, isTrue, reason: made.message);
        final passageId = store.passagesForEvent(eventId).single.id;
        final adultId = store
            .passengersForEvent(eventId)
            .firstWhere((p) => p.name == 'Pagante')
            .id;
        final coloId = store
            .passengersForEvent(eventId)
            .firstWhere((p) => p.name == 'COLO pago')
            .id;
        final before = store.passageById(passageId)!;
        final beforeJson = before.paymentRecords.first.toJson();

        final ok = store.updatePassage(
          passageId: passageId,
          eventId: eventId,
          buyerName: 'Pago',
          method: PaymentMethod.pix,
          passengers: [
            PassengerDraft(
              id: adultId,
              name: 'Pagante',
              category: PassengerCategory.adult,
              dayIds: [dayId],
            ),
            PassengerDraft(
              id: coloId,
              name: 'COLO pago',
              category: PassengerCategory.minor,
              responsibleName: 'Pagante',
              dayIds: [dayId],
            ),
          ],
        );
        expect(ok.ok, isTrue, reason: ok.message);
        final after = store.passageById(passageId)!;
        expect(after.paidCents, 2000);
        expect(after.paymentRecords.single.toJson(), beforeJson);
        expect(store.expectedCentsForPassage(after), 4000);
        expect(store.financialStatus(after), FinancialStatus.partial);
        expect(
          after.paymentRecords.single.allocations!.every(
            (a) => a.passengerId == adultId,
          ),
          isTrue,
        );
      },
    );
  });

  group('E2.1 — atomicidade addPassenger', () {
    test('validação falha antes de mutar; nada permanece', () {
      final store = signedStore();
      final created = store.createEvent(
        theme: 'E2.1 atom',
        kind: EventKind.circuitAssembly,
        start: DateTime(2026, 12, 14),
        end: DateTime(2026, 12, 14),
        dailyFareCents: 3150,
      );
      final eventId = created.message;
      final dayId = store.daysForEvent(eventId).single.id;
      final made = store.createPassage(
        eventId: eventId,
        buyerName: 'Atom',
        paidCents: 3150,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-20'),
        paymentDate: CivilDate.parse('2026-11-20'),
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: dayId,
            amountCents: 3150,
          ),
        ],
        passengers: [
          PassengerDraft(
            name: 'Adulto',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
        ],
      );
      expect(made.ok, isTrue);
      final passageId = store.passagesForEvent(eventId).single.id;
      final beforeIds = List<String>.from(
        store.passageById(passageId)!.passengerIds,
      );
      final beforePaid = store.passageById(passageId)!.paidCents;
      final beforeRecords = store.passageById(passageId)!.paymentRecords.length;

      final fail = store.addPassenger(
        passageId: passageId,
        newPassenger: PassengerDraft(
          name: 'COLO inválido',
          category: PassengerCategory.colo,
          // sem nascimento / doc / responsável
          dayIds: [dayId],
        ),
      );
      expect(fail.ok, isFalse);
      expect(store.passageById(passageId)!.passengerIds, beforeIds);
      expect(store.passageById(passageId)!.paidCents, beforePaid);
      expect(
        store.passageById(passageId)!.paymentRecords.length,
        beforeRecords,
      );
      expect(
        store
            .passengersForEvent(eventId)
            .where((p) => p.name == 'COLO inválido'),
        isEmpty,
      );
    });

    test('sucesso: sem PaymentRecord; paid/expected intactos', () {
      final store = signedStore();
      final created = store.createEvent(
        theme: 'E2.1 atom ok',
        kind: EventKind.circuitAssembly,
        start: DateTime(2026, 12, 15),
        end: DateTime(2026, 12, 15),
        dailyFareCents: 3150,
      );
      final eventId = created.message;
      final dayId = store.daysForEvent(eventId).single.id;
      final made = store.createPassage(
        eventId: eventId,
        buyerName: 'Atom OK',
        paidCents: 3150,
        method: PaymentMethod.cash,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-20'),
        paymentDate: CivilDate.parse('2026-11-20'),
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: dayId,
            amountCents: 3150,
          ),
        ],
        passengers: [
          PassengerDraft(
            name: 'Adulto',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
        ],
      );
      expect(made.ok, isTrue);
      final passageId = store.passagesForEvent(eventId).single.id;
      final adultId = store
          .passengersForEvent(eventId)
          .firstWhere((p) => p.name == 'Adulto')
          .id;
      final before = store.passageById(passageId)!;
      final beforeExpected = store.expectedCentsForPassage(before);
      final beforeRecordJson = before.paymentRecords.first.toJson();

      final ok = store.addPassenger(
        passageId: passageId,
        newPassenger: PassengerDraft(
          name: 'COLO Atom',
          category: PassengerCategory.colo,
          birthDate: DateTime(2024, 6, 6),
          documentType: 'Certidão',
          documentNumber: 'AT',
          responsiblePassengerId: adultId,
          dayIds: [dayId],
        ),
      );
      expect(ok.ok, isTrue, reason: ok.message);
      final after = store.passageById(passageId)!;
      expect(after.paidCents, before.paidCents);
      expect(store.expectedCentsForPassage(after), beforeExpected);
      expect(after.paymentRecords.length, 1);
      expect(after.paymentRecords.first.toJson(), beforeRecordJson);
      expect(after.passengerIds.length, before.passengerIds.length + 1);
    });

    test(
      'falha de persistência: revertPassageInMemory remove COLO; financeiro intacto',
      () async {
        final store = signedStore();
        await store.flushPersist();
        final created = store.createEvent(
          theme: 'E2.1 persist',
          kind: EventKind.circuitAssembly,
          start: DateTime(2026, 12, 16),
          end: DateTime(2026, 12, 16),
          dailyFareCents: 3150,
        );
        final eventId = created.message;
        final dayId = store.daysForEvent(eventId).single.id;
        final made = store.createPassage(
          eventId: eventId,
          buyerName: 'Persist',
          paidCents: 3150,
          method: PaymentMethod.pix,
          confirmBypass: true,
          registrationDate: CivilDate.parse('2026-11-20'),
          paymentDate: CivilDate.parse('2026-11-20'),
          paymentAllocations: [
            PaymentAllocationSpec(
              passengerDraftIndex: 0,
              dayId: dayId,
              amountCents: 3150,
            ),
          ],
          passengers: [
            PassengerDraft(
              name: 'Adulto',
              category: PassengerCategory.adult,
              dayIds: [dayId],
            ),
          ],
        );
        expect(made.ok, isTrue);
        await store.flushPersist();
        expect(store.lastPersistError, isNull);

        final passageId = store.passagesForEvent(eventId).single.id;
        final adultId = store
            .passengersForEvent(eventId)
            .firstWhere((p) => p.name == 'Adulto')
            .id;
        final before = store.passageById(passageId)!;
        final snapshotPassengers = before.passengerIds
            .map(store.passengerById)
            .whereType<Passenger>()
            .toList();

        final added = store.addPassenger(
          passageId: passageId,
          newPassenger: PassengerDraft(
            name: 'COLO Persist',
            category: PassengerCategory.colo,
            birthDate: DateTime(2024, 7, 7),
            documentType: 'Certidão',
            documentNumber: 'PF',
            responsiblePassengerId: adultId,
            dayIds: [dayId],
          ),
        );
        expect(added.ok, isTrue);

        store.failNextPersist = true;
        await store.flushPersist();
        expect(store.lastPersistError, isNotNull);

        // Mesmo fluxo da UI (_saveColoOnly): reverte memória após falha.
        store.revertPassageInMemory(
          passage: before,
          passengersSnapshot: snapshotPassengers,
        );

        final after = store.passageById(passageId)!;
        expect(after.passengerIds, before.passengerIds);
        expect(after.paidCents, before.paidCents);
        expect(after.paymentRecords.length, before.paymentRecords.length);
        expect(
          store
              .passengersForEvent(eventId)
              .where((p) => p.name == 'COLO Persist'),
          isEmpty,
        );
        expect(
          DomainCalculations.calculateFinancialStatus(
            expectedCents: store.expectedCentsForPassage(after),
            paidCents: after.paidCents,
          ),
          DomainCalculations.calculateFinancialStatus(
            expectedCents: store.expectedCentsForPassage(before),
            paidCents: before.paidCents,
          ),
        );
      },
    );
  });
}
