import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/utils/domain_calculations.dart';
import 'package:transport_logistics/core/utils/payment_allocation_builder.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore signedStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Coord E2', role: UserRole.coordinator);
    return store;
  }

  ({String eventId, String day1, String day2, String passageId, String adultId})
  seedTwoDayPassage(LocalAppStore store, {int fare = 3150, int paid = 6300}) {
    final created = store.createEvent(
      theme: 'E2 cadastro',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 12, 12),
      end: DateTime(2026, 12, 13),
      dailyFareCents: fare,
    );
    expect(created.ok, isTrue);
    final eventId = created.message;
    final days = store.daysForEvent(eventId);
    final day1 = days[0].id;
    final day2 = days[1].id;
    final result = store.createPassage(
      eventId: eventId,
      buyerName: 'Família E2',
      paidCents: paid,
      method: PaymentMethod.pix,
      confirmBypass: true,
      registrationDate: CivilDate.parse('2026-11-20'),
      paymentDate: CivilDate.parse('2026-11-20'),
      payerNameSnapshot: 'Família E2',
      paymentAllocations: paid <= 0
          ? const <PaymentAllocationSpec>[]
          : [
              PaymentAllocationSpec(
                passengerDraftIndex: 0,
                dayId: day1,
                amountCents: fare,
              ),
              if (paid >= fare * 2)
                PaymentAllocationSpec(
                  passengerDraftIndex: 0,
                  dayId: day2,
                  amountCents: fare,
                ),
            ],
      passengers: [
        PassengerDraft(
          id: 'draft-adult-e2',
          name: 'Ana Responsável',
          category: PassengerCategory.adult,
          dayIds: [day1, day2],
        ),
      ],
    );
    expect(result.ok, isTrue, reason: result.message);
    final passage = store.passagesForEvent(eventId).single;
    final adult = store
        .passengersForEvent(eventId)
        .firstWhere((p) => p.name == 'Ana Responsável');
    return (
      eventId: eventId,
      day1: day1,
      day2: day2,
      passageId: passage.id,
      adultId: adult.id,
    );
  }

  PassengerDraft coloDraft({
    required String name,
    required String responsibleId,
    required List<String> dayIds,
    DateTime? birthDate,
    bool clearBirthDate = false,
    String? documentType = 'Certidão',
    String? documentNumber = 'ABC-1',
    String? id,
  }) {
    return PassengerDraft(
      id: id,
      name: name,
      category: PassengerCategory.colo,
      birthDate: clearBirthDate ? null : (birthDate ?? DateTime(2024, 3, 15)),
      documentType: documentType,
      documentNumber: documentNumber,
      responsiblePassengerId: responsibleId,
      dayIds: dayIds,
    );
  }

  int pendingOf(LocalAppStore store, PassageGroup passage) {
    final expected = store.expectedCentsForPassage(passage);
    final status = DomainCalculations.calculateFinancialStatus(
      expectedCents: expected,
      paidCents: passage.paidCents,
    );
    if (status == 'PAID' ||
        status == 'OVERPAID' ||
        status == 'NOT_APPLICABLE') {
      return 0;
    }
    final pending = expected - passage.paidCents;
    return pending < 0 ? 0 : pending;
  }

  group('E2 — cadastro MENOR e COLO (store)', () {
    test('1–2) MENOR sem nascimento continua pagante', () {
      final store = signedStore();
      final s = seedTwoDayPassage(store, paid: 0);
      final created = store.createPassage(
        eventId: s.eventId,
        buyerName: 'MENOR OK',
        paidCents: 0,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-20'),
        passengers: [
          PassengerDraft(
            name: 'João Menor',
            category: PassengerCategory.minor,
            responsibleName: 'Maria',
            dayIds: [s.day1],
          ),
        ],
      );
      expect(created.ok, isTrue, reason: created.message);
      final minor = store
          .passengersForEvent(s.eventId)
          .firstWhere((p) => p.name == 'João Menor');
      final event = store.eventById(s.eventId)!;
      expect(minor.birthDate, isNull);
      expect(minor.isPayingPassenger, isTrue);
      expect(store.expectedCentsForPassenger(minor, event), 3150);
    });

    test('3) COLO com nascimento válido via addPassenger', () {
      final store = signedStore();
      final s = seedTwoDayPassage(store);
      final result = store.addPassenger(
        passageId: s.passageId,
        newPassenger: coloDraft(
          name: 'Bebê Válido',
          responsibleId: s.adultId,
          dayIds: [s.day1],
        ),
      );
      expect(result.ok, isTrue, reason: result.message);
      final colo = store
          .passengersForEvent(s.eventId)
          .firstWhere((p) => p.name == 'Bebê Válido');
      expect(colo.category, PassengerCategory.colo);
      expect(colo.birthDate, isNotNull);
      expect(colo.responsiblePassengerId, s.adultId);
    });

    test('4) bloqueia COLO sem nascimento', () {
      final store = signedStore();
      final s = seedTwoDayPassage(store);
      final result = store.addPassenger(
        passageId: s.passageId,
        newPassenger: coloDraft(
          name: 'Sem Nasc',
          responsibleId: s.adultId,
          dayIds: [s.day1],
          clearBirthDate: true,
        ),
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('nascimento'));
    });

    test('5) bloqueia COLO sem tipo de documento', () {
      final store = signedStore();
      final s = seedTwoDayPassage(store);
      final result = store.addPassenger(
        passageId: s.passageId,
        newPassenger: coloDraft(
          name: 'Sem Tipo',
          responsibleId: s.adultId,
          dayIds: [s.day1],
          documentType: null,
        ),
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('tipo'));
    });

    test('6) bloqueia COLO sem número de documento', () {
      final store = signedStore();
      final s = seedTwoDayPassage(store);
      final result = store.addPassenger(
        passageId: s.passageId,
        newPassenger: coloDraft(
          name: 'Sem Número',
          responsibleId: s.adultId,
          dayIds: [s.day1],
          documentNumber: '   ',
        ),
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('número'));
    });

    test('7) bloqueia COLO sem responsável', () {
      final store = signedStore();
      final s = seedTwoDayPassage(store);
      final result = store.addPassenger(
        passageId: s.passageId,
        newPassenger: coloDraft(
          name: 'Sem Resp',
          responsibleId: '',
          dayIds: [s.day1],
        ),
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('responsável'));
    });

    test('8) bloqueia autorreferência', () {
      final store = signedStore();
      final s = seedTwoDayPassage(store);
      final result = store.addPassenger(
        passageId: s.passageId,
        newPassenger: coloDraft(
          id: 'self-colo',
          name: 'Auto',
          responsibleId: 'self-colo',
          dayIds: [s.day1],
        ),
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('próprio'));
    });

    test('9–10) bloqueia responsável COLO e de outra passagem', () {
      final store = signedStore();
      final s = seedTwoDayPassage(store);
      final firstColo = store.addPassenger(
        passageId: s.passageId,
        newPassenger: coloDraft(
          name: 'COLO A',
          responsibleId: s.adultId,
          dayIds: [s.day1],
        ),
      );
      expect(firstColo.ok, isTrue);
      final coloA = store
          .passengersForEvent(s.eventId)
          .firstWhere((p) => p.name == 'COLO A');

      final asColoResp = store.addPassenger(
        passageId: s.passageId,
        newPassenger: coloDraft(
          name: 'COLO B',
          responsibleId: coloA.id,
          dayIds: [s.day1],
        ),
      );
      expect(asColoResp.ok, isFalse);
      expect(asColoResp.message, contains('outro Colo'));

      final other = store.createPassage(
        eventId: s.eventId,
        buyerName: 'Outra',
        paidCents: 0,
        method: PaymentMethod.cash,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-20'),
        passengers: [
          PassengerDraft(
            name: 'Outro Adulto',
            category: PassengerCategory.adult,
            dayIds: [s.day1],
          ),
        ],
      );
      expect(other.ok, isTrue);
      final otherAdult = store
          .passengersForEvent(s.eventId)
          .firstWhere((p) => p.name == 'Outro Adulto');

      final cross = store.addPassenger(
        passageId: s.passageId,
        newPassenger: coloDraft(
          name: 'COLO C',
          responsibleId: otherAdult.id,
          dayIds: [s.day1],
        ),
      );
      expect(cross.ok, isFalse);
      expect(cross.message, contains('mesma passagem'));
    });

    test('11) responsável pode ter vários COLOs', () {
      final store = signedStore();
      final s = seedTwoDayPassage(store);
      for (final name in ['COLO 1', 'COLO 2']) {
        final r = store.addPassenger(
          passageId: s.passageId,
          newPassenger: coloDraft(
            name: name,
            responsibleId: s.adultId,
            dayIds: [s.day1],
            documentNumber: name,
          ),
        );
        expect(r.ok, isTrue, reason: r.message);
      }
      final linked = store
          .passengersForEvent(s.eventId)
          .where((p) => p.responsiblePassengerId == s.adultId)
          .toList();
      expect(linked, hasLength(2));
    });

    test('12–13) dias COLO ⊆ responsável', () {
      final store = signedStore();
      final s = seedTwoDayPassage(store);
      final adultOnlyDay1 = store.createPassage(
        eventId: s.eventId,
        buyerName: 'Dias parciais',
        paidCents: 0,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-20'),
        passengers: [
          PassengerDraft(
            id: 'draft-d1',
            name: 'Só sexta',
            category: PassengerCategory.adult,
            dayIds: [s.day1],
          ),
        ],
      );
      expect(adultOnlyDay1.ok, isTrue);
      final passage = store
          .passagesForEvent(s.eventId)
          .firstWhere((p) => p.buyerName == 'Dias parciais');
      final adult = store
          .passengersForEvent(s.eventId)
          .firstWhere((p) => p.name == 'Só sexta');

      final blocked = store.addPassenger(
        passageId: passage.id,
        newPassenger: coloDraft(
          name: 'COLO extras',
          responsibleId: adult.id,
          dayIds: [s.day1, s.day2],
        ),
      );
      expect(blocked.ok, isFalse);
      expect(blocked.message, contains('dias'));

      final ok = store.addPassenger(
        passageId: passage.id,
        newPassenger: coloDraft(
          name: 'COLO ok dias',
          responsibleId: adult.id,
          dayIds: [s.day1],
        ),
      );
      expect(ok.ok, isTrue, reason: ok.message);
    });
  });

  group('E2 — criação de passagem com COLO', () {
    test('14–17) pagante + COLO, remap de draft e expected só pagantes', () {
      final store = signedStore();
      final created = store.createEvent(
        theme: 'E2 create',
        kind: EventKind.circuitAssembly,
        start: DateTime(2026, 12, 1),
        end: DateTime(2026, 12, 2),
        dailyFareCents: 4000,
      );
      final eventId = created.message;
      final days = store.daysForEvent(eventId);
      final day1 = days[0].id;
      final day2 = days[1].id;

      final result = store.createPassage(
        eventId: eventId,
        buyerName: 'Nova com COLO',
        paidCents: 8000,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-18'),
        paymentDate: CivilDate.parse('2026-11-18'),
        payerNameSnapshot: 'Nova com COLO',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: day1,
            amountCents: 4000,
          ),
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: day2,
            amountCents: 4000,
          ),
        ],
        passengers: [
          PassengerDraft(
            id: 'draft_adult',
            name: 'Adulto Draft',
            category: PassengerCategory.adult,
            dayIds: [day1, day2],
          ),
          PassengerDraft(
            id: 'draft_colo',
            name: 'COLO Draft',
            category: PassengerCategory.colo,
            birthDate: DateTime(2025, 1, 1),
            documentType: 'Certidão',
            documentNumber: 'X1',
            responsiblePassengerId: 'draft_adult',
            dayIds: [day1, day2],
          ),
        ],
      );
      expect(result.ok, isTrue, reason: result.message);

      final adult = store
          .passengersForEvent(eventId)
          .firstWhere((p) => p.name == 'Adulto Draft');
      final colo = store
          .passengersForEvent(eventId)
          .firstWhere((p) => p.name == 'COLO Draft');
      expect(colo.responsiblePassengerId, adult.id);
      expect(colo.responsiblePassengerId, isNot('draft_adult'));

      final passage = store.passagesForEvent(eventId).single;
      final event = store.eventById(eventId)!;
      expect(store.expectedCentsForPassage(passage), 8000);
      expect(store.expectedCentsForPassenger(colo, event), 0);
      expect(passage.paidCents, 8000);
      expect(pendingOf(store, passage), 0);
    });

    test('18) rejeita vínculo inválido na criação', () {
      final store = signedStore();
      final created = store.createEvent(
        theme: 'E2 invalid',
        kind: EventKind.circuitAssembly,
        start: DateTime(2026, 12, 1),
        end: DateTime(2026, 12, 1),
        dailyFareCents: 3000,
      );
      final eventId = created.message;
      final dayId = store.daysForEvent(eventId).single.id;
      final bad = store.createPassage(
        eventId: eventId,
        buyerName: 'Inválida',
        paidCents: 0,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-18'),
        passengers: [
          PassengerDraft(
            id: 'a',
            name: 'Adulto',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
          PassengerDraft(
            id: 'c',
            name: 'COLO',
            category: PassengerCategory.colo,
            birthDate: DateTime(2024, 1, 1),
            documentType: 'CPF',
            documentNumber: '1',
            responsiblePassengerId: 'missing',
            dayIds: [dayId],
          ),
        ],
      );
      expect(bad.ok, isFalse);
    });
  });

  group('E2 — inclusão em passagem existente sem pagamento', () {
    test('19–27) COLO em passagem paga preserva financeiro', () {
      final store = signedStore();
      final s = seedTwoDayPassage(store, paid: 6300);
      final before = store.passageById(s.passageId)!;
      final beforeRecords = before.paymentRecords
          .map((r) => r.toJson())
          .toList();
      final beforePaid = before.paidCents;
      final beforeExpected = store.expectedCentsForPassage(before);
      final beforePending = pendingOf(store, before);

      final result = store.addPassenger(
        passageId: s.passageId,
        newPassenger: coloDraft(
          name: 'COLO na paga',
          responsibleId: s.adultId,
          dayIds: [s.day1, s.day2],
        ),
      );
      expect(result.ok, isTrue, reason: result.message);

      final after = store.passageById(s.passageId)!;
      expect(after.paidCents, beforePaid);
      expect(store.expectedCentsForPassage(after), beforeExpected);
      expect(pendingOf(store, after), beforePending);
      expect(after.paymentRecords.length, beforeRecords.length);
      expect(after.paymentRecords.first.toJson(), beforeRecords.first);
      final coloId = store
          .passengersForEvent(s.eventId)
          .firstWhere((p) => p.name == 'COLO na paga')
          .id;
      expect(
        after.paymentRecords.any(
          (r) => (r.allocations ?? []).any((a) => a.passengerId == coloId),
        ),
        isFalse,
      );
    });

    test('20) COLO em passagem parcialmente paga', () {
      final store = signedStore();
      final s = seedTwoDayPassage(store, paid: 3150);
      final before = store.passageById(s.passageId)!;
      final beforePaid = before.paidCents;
      final beforeExpected = store.expectedCentsForPassage(before);

      final result = store.addPassenger(
        passageId: s.passageId,
        newPassenger: coloDraft(
          name: 'COLO parcial',
          responsibleId: s.adultId,
          dayIds: [s.day1],
        ),
      );
      expect(result.ok, isTrue, reason: result.message);
      final after = store.passageById(s.passageId)!;
      expect(after.paidCents, beforePaid);
      expect(store.expectedCentsForPassage(after), beforeExpected);
      expect(after.paymentRecords.length, before.paymentRecords.length);
    });

    test('21–24) inclusão COLO não cria PaymentRecord; pending intacto', () {
      final store = signedStore();
      final s = seedTwoDayPassage(store, paid: 0);
      final before = store.passageById(s.passageId)!;
      expect(before.paymentRecords, isEmpty);
      expect(before.paidCents, 0);
      final beforeExpected = store.expectedCentsForPassage(before);

      final result = store.addPassenger(
        passageId: s.passageId,
        newPassenger: coloDraft(
          name: 'COLO zero pay',
          responsibleId: s.adultId,
          dayIds: [s.day1],
        ),
      );
      expect(result.ok, isTrue, reason: result.message);
      final after = store.passageById(s.passageId)!;
      expect(after.paymentRecords, isEmpty);
      expect(after.paidCents, 0);
      expect(store.expectedCentsForPassage(after), beforeExpected);
      expect(pendingOf(store, after), pendingOf(store, before));
    });

    test('28–31) inclusão MENOR com pagamento aumenta expected', () {
      final store = signedStore();
      final s = seedTwoDayPassage(store, paid: 6300);
      final beforeExpected = store.expectedCentsForPassage(
        store.passageById(s.passageId)!,
      );

      final blockedColoPath = store.addPassenger(
        passageId: s.passageId,
        newPassenger: PassengerDraft(
          name: 'Tentativa MENOR',
          category: PassengerCategory.minor,
          responsibleName: 'Ana',
          dayIds: [s.day1],
        ),
      );
      expect(blockedColoPath.ok, isFalse);

      final result = store.addPassengerAndPayment(
        passageId: s.passageId,
        newPassenger: PassengerDraft(
          name: 'Novo MENOR',
          category: PassengerCategory.minor,
          responsibleName: 'Ana Responsável',
          dayIds: [s.day1],
        ),
        extraCents: 3150,
        method: PaymentMethod.cash,
        paymentDate: CivilDate.parse('2026-11-21'),
        payerNameSnapshot: 'Família E2',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: s.day1,
            amountCents: 3150,
          ),
        ],
      );
      expect(result.ok, isTrue, reason: result.message);
      final minor = store
          .passengersForEvent(s.eventId)
          .firstWhere((p) => p.name == 'Novo MENOR');
      expect(minor.birthDate, isNull);
      expect(minor.isPayingPassenger, isTrue);
      expect(minor.occupiesSeatForEvent(store.eventById(s.eventId)), isTrue);
      final after = store.passageById(s.passageId)!;
      expect(store.expectedCentsForPassage(after), beforeExpected + 3150);
      expect(after.paidCents, 6300 + 3150);
    });
  });

  group('E2 — edição, responsável e categoria', () {
    test('32–36) editar COLO, dias e troca de responsável', () {
      final store = signedStore();
      final s = seedTwoDayPassage(store);
      expect(
        store
            .addPassenger(
              passageId: s.passageId,
              newPassenger: coloDraft(
                name: 'COLO Edit',
                responsibleId: s.adultId,
                dayIds: [s.day1, s.day2],
              ),
            )
            .ok,
        isTrue,
      );
      final colo = store
          .passengersForEvent(s.eventId)
          .firstWhere((p) => p.name == 'COLO Edit');
      final adult = store.passengerById(s.adultId)!;

      final secondAdult = store.addPassengerAndPayment(
        passageId: s.passageId,
        newPassenger: PassengerDraft(
          name: 'Bruno',
          category: PassengerCategory.adult,
          dayIds: [s.day1, s.day2],
        ),
        extraCents: 6300,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-21'),
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: s.day1,
            amountCents: 3150,
          ),
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: s.day2,
            amountCents: 3150,
          ),
        ],
      );
      expect(secondAdult.ok, isTrue);
      final bruno = store
          .passengersForEvent(s.eventId)
          .firstWhere((p) => p.name == 'Bruno');

      final updated = store.updatePassage(
        passageId: s.passageId,
        eventId: s.eventId,
        buyerName: 'Família E2',
        method: PaymentMethod.pix,
        passengers: [
          PassengerDraft(
            id: adult.id,
            name: adult.name,
            category: adult.category,
            dayIds: adult.dayIds,
          ),
          PassengerDraft(
            id: bruno.id,
            name: bruno.name,
            category: bruno.category,
            dayIds: bruno.dayIds,
          ),
          PassengerDraft(
            id: colo.id,
            name: 'COLO Editado',
            category: PassengerCategory.colo,
            birthDate: DateTime(2024, 3, 15),
            documentType: 'Certidão',
            documentNumber: 'ABC-1',
            responsiblePassengerId: bruno.id,
            dayIds: [s.day1],
          ),
        ],
      );
      expect(updated.ok, isTrue, reason: updated.message);
      final coloAfter = store.passengerById(colo.id)!;
      expect(coloAfter.name, 'COLO Editado');
      expect(coloAfter.responsiblePassengerId, bruno.id);
      expect(coloAfter.dayIds, [s.day1]);
    });

    test('33–35) impede remover responsável / reduzir dias / dias extras', () {
      final store = signedStore();
      final s = seedTwoDayPassage(store);
      store.addPassenger(
        passageId: s.passageId,
        newPassenger: coloDraft(
          name: 'COLO Dep',
          responsibleId: s.adultId,
          dayIds: [s.day1, s.day2],
        ),
      );
      final colo = store
          .passengersForEvent(s.eventId)
          .firstWhere((p) => p.name == 'COLO Dep');

      final rem = store.removePassengerFromPassage(
        passageId: s.passageId,
        passengerId: s.adultId,
      );
      expect(rem.result.ok, isFalse);
      expect(rem.result.message, contains('Colo'));

      final shrink = store.updatePassengerDays(
        passengerId: s.adultId,
        dayIds: [s.day1],
      );
      expect(shrink.ok, isFalse);
      expect(shrink.message, contains('dias'));

      final extra = store.updatePassengerDays(
        passengerId: colo.id,
        dayIds: [s.day1, s.day2, 'dia-fantasma'],
      );
      expect(extra.ok, isFalse);
    });

    test('37–38) mudança de categoria com destinação explícita bloqueada', () {
      final store = signedStore();
      final s = seedTwoDayPassage(store, paid: 6300);
      final beforePaid = store.passageById(s.passageId)!.paidCents;
      final beforeRecords = store
          .passageById(s.passageId)!
          .paymentRecords
          .map((r) => r.toJson())
          .toList();
      final adult = store.passengerById(s.adultId)!;

      final companion = store.addPassengerAndPayment(
        passageId: s.passageId,
        newPassenger: PassengerDraft(
          name: 'Companheiro',
          category: PassengerCategory.adult,
          dayIds: [s.day1, s.day2],
        ),
        extraCents: 6300,
        method: PaymentMethod.cash,
        paymentDate: CivilDate.parse('2026-11-21'),
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: s.day1,
            amountCents: 3150,
          ),
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: s.day2,
            amountCents: 3150,
          ),
        ],
      );
      expect(companion.ok, isTrue, reason: companion.message);
      final other = store
          .passengersForEvent(s.eventId)
          .firstWhere((p) => p.name == 'Companheiro');

      final blocked = store.updatePassage(
        passageId: s.passageId,
        eventId: s.eventId,
        buyerName: 'Família E2',
        method: PaymentMethod.pix,
        passengers: [
          PassengerDraft(
            id: other.id,
            name: other.name,
            category: other.category,
            dayIds: other.dayIds,
          ),
          PassengerDraft(
            id: adult.id,
            name: adult.name,
            category: PassengerCategory.colo,
            // Idade abaixo do mínimo → isento; bloqueia enquanto há destinações.
            birthDate: DateTime(2024, 1, 1),
            documentType: 'CPF',
            documentNumber: '123',
            responsiblePassengerId: other.id,
            dayIds: adult.dayIds,
          ),
        ],
      );
      expect(blocked.ok, isFalse);
      expect(blocked.message, contains('destinações explícitas'));

      final after = store.passageById(s.passageId)!;
      expect(after.paidCents, beforePaid + 6300);
      expect(after.paymentRecords.first.toJson(), beforeRecords.first);
      expect(store.passengerById(s.adultId)!.category, PassengerCategory.adult);
    });
  });

  group('E2 — registro de pagamento com COLO', () {
    test(
      '39–43) pagar pagantes; bloquear COLO beneficiário; expected 0 visível',
      () {
        final store = signedStore();
        final s = seedTwoDayPassage(store, paid: 0);
        store.addPassenger(
          passageId: s.passageId,
          newPassenger: coloDraft(
            name: 'COLO info',
            responsibleId: s.adultId,
            dayIds: [s.day1],
          ),
        );
        final colo = store
            .passengersForEvent(s.eventId)
            .firstWhere((p) => p.name == 'COLO info');
        final event = store.eventById(s.eventId)!;
        final daysById = {
          for (final d in store.daysForEvent(s.eventId)) d.id: d,
        };

        final badAlloc = buildPaymentAllocations(
          specs: [
            PaymentAllocationSpec(
              passengerId: colo.id,
              dayId: s.day1,
              amountCents: 100,
            ),
          ],
          passengersById: {colo.id: colo},
          passengersByDraftIndex: const {},
          daysById: daysById,
          allowedPassengerIds: {colo.id, s.adultId},
          event: event,
        );
        expect(badAlloc.error, contains('Colo'));

        final pay = store.addPayment(
          passageId: s.passageId,
          extraCents: 6300,
          method: PaymentMethod.pix,
          paymentDate: CivilDate.parse('2026-11-22'),
          receiptPath: 'local://e2-pix.jpg',
          receiptFileName: 'e2-pix.jpg',
          paymentAllocations: [
            PaymentAllocationSpec(
              passengerId: s.adultId,
              dayId: s.day1,
              amountCents: 3150,
            ),
            PaymentAllocationSpec(
              passengerId: s.adultId,
              dayId: s.day2,
              amountCents: 3150,
            ),
          ],
        );
        expect(pay.ok, isTrue, reason: pay.message);
        final passage = store.passageById(s.passageId)!;
        expect(passage.paidCents, 6300);
        expect(passage.receiptPaths, contains('local://e2-pix.jpg'));
        expect(passage.paymentRecords.single.method, PaymentMethod.pix);
        expect(
          passage.paymentRecords.single.allocations!.every(
            (a) => a.passengerId != colo.id,
          ),
          isTrue,
        );
        expect(store.expectedCentsForPassage(passage), 6300);
        expect(store.expectedCentsForPassenger(colo, event), 0);

        // expected 0 + paid > 0 não oculta recebimento (OVERPAID).
        final synthetic = PassageGroup(
          id: 'pg-e2-over',
          eventId: s.eventId,
          buyerName: 'Sintético',
          passengerIds: [colo.id],
          paidCents: 500,
          paymentRecords: [
            PaymentRecord(
              id: 'r-over',
              amountCents: 500,
              method: PaymentMethod.cash,
            ),
          ],
          createdAt: DateTime(2026, 1, 1),
        );
        expect(store.expectedCentsForPassage(synthetic), 0);
        expect(store.financialStatus(synthetic), FinancialStatus.overpaid);
        expect(synthetic.paidCents, 500);
        expect(synthetic.paymentRecords, hasLength(1));
      },
    );
  });
}
