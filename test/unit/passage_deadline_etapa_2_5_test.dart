import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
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

  String createEventWithDeadline(
    LocalAppStore store, {
    required DateTime deadline,
    int fare = 3150,
  }) {
    final res = store.createEvent(
      theme: 'Evento prazo 2.5',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 12, 10),
      end: DateTime(2026, 12, 10),
      dailyFareCents: fare,
      passageDeadline: deadline,
    );
    expect(res.ok, isTrue);
    return res.message;
  }

  PassengerDraft onePax(String dayId) => PassengerDraft(
    name: 'Passageiro Prazo',
    category: PassengerCategory.adult,
    dayIds: [dayId],
  );

  group('CivilDate — comparação sem fuso', () {
    test('9) compare / isAfter / isOnOrBefore estáveis', () {
      final a = CivilDate.parse('2026-11-28');
      final b = CivilDate.parse('2026-11-30');
      final c = CivilDate.parse('2026-11-30');
      expect(CivilDate.compare(a, b), lessThan(0));
      expect(a.isBefore(b), isTrue);
      expect(b.isAfter(a), isTrue);
      expect(b.isOnOrBefore(c), isTrue);
      expect(c.isOnOrAfter(b), isTrue);
      expect(a.isAfter(b), isFalse);
    });

    test('fromLocalDateTime não desloca o dia civil local', () {
      final dt = DateTime(2026, 11, 30, 23, 59);
      expect(CivilDate.fromLocalDateTime(dt).value, '2026-11-30');
    });
  });

  group('TransportEvent.isAfterPassageDeadline', () {
    test('10) sem prazo configurado nunca classifica como atrasado', () {
      final event = TransportEvent(
        id: 'e',
        theme: 'Sem prazo',
        kind: EventKind.circuitAssembly,
        lifecycle: EventLifecycle.open,
        startDate: DateTime(2026, 12, 1),
        endDate: DateTime(2026, 12, 1),
        dailyFareCents: 1000,
      );
      expect(event.passageDeadlineCivil, isNull);
      expect(
        event.isAfterPassageDeadline(CivilDate.parse('2099-01-01')),
        isFalse,
      );
    });

    test('11) sem data confiável não inventa atraso', () {
      final event = TransportEvent(
        id: 'e',
        theme: 'Com prazo',
        kind: EventKind.circuitAssembly,
        lifecycle: EventLifecycle.open,
        startDate: DateTime(2026, 12, 1),
        endDate: DateTime(2026, 12, 1),
        dailyFareCents: 1000,
        passageDeadline: DateTime(2026, 11, 30),
      );
      expect(event.isAfterPassageDeadline(null), isFalse);
    });

    test('igual ao prazo está dentro; posterior está após', () {
      final event = TransportEvent(
        id: 'e',
        theme: 'Com prazo',
        kind: EventKind.circuitAssembly,
        lifecycle: EventLifecycle.open,
        startDate: DateTime(2026, 12, 1),
        endDate: DateTime(2026, 12, 1),
        dailyFareCents: 1000,
        passageDeadline: DateTime(2026, 11, 30),
      );
      expect(
        event.isAfterPassageDeadline(CivilDate.parse('2026-11-28')),
        isFalse,
      );
      expect(
        event.isAfterPassageDeadline(CivilDate.parse('2026-11-30')),
        isFalse,
      );
      expect(
        event.isAfterPassageDeadline(CivilDate.parse('2026-12-01')),
        isTrue,
      );
    });
  });

  group('createPassage — prazo pela registrationDate', () {
    test('1) data anterior ao prazo: sem bypass mesmo se hoje for depois', () {
      final store = signedStore();
      // Prazo no passado relativo a "hoje" do dispositivo (nov/2026+).
      final eventId = createEventWithDeadline(
        store,
        deadline: DateTime(2026, 11, 30),
      );
      final dayId = store.daysForEvent(eventId).single.id;
      final reg = CivilDate.parse('2026-11-28');

      final result = store.createPassage(
        eventId: eventId,
        buyerName: 'Dentro do prazo',
        paidCents: 0,
        method: PaymentMethod.pix,
        registrationDate: reg,
        passengers: [onePax(dayId)],
      );
      expect(result.ok, isTrue, reason: result.message);
      expect(result.needsConfirm, isFalse);

      final p = store
          .passagesForEvent(eventId)
          .singleWhere((e) => e.buyerName == 'Dentro do prazo');
      expect(p.registrationDate, reg);
      expect(p.deadlineBypass, isFalse);
      expect(p.paymentRecords, isEmpty);
    });

    test('2) data exatamente igual ao prazo: dentro do prazo', () {
      final store = signedStore();
      final eventId = createEventWithDeadline(
        store,
        deadline: DateTime(2026, 11, 30),
      );
      final dayId = store.daysForEvent(eventId).single.id;
      final reg = CivilDate.parse('2026-11-30');

      final result = store.createPassage(
        eventId: eventId,
        buyerName: 'No limite',
        paidCents: 0,
        method: PaymentMethod.cash,
        registrationDate: reg,
        passengers: [onePax(dayId)],
      );
      expect(result.ok, isTrue);
      expect(
        store
            .passagesForEvent(eventId)
            .singleWhere((e) => e.buyerName == 'No limite')
            .deadlineBypass,
        isFalse,
      );
    });

    test('3) data posterior ao prazo: exige confirmação e grava bypass', () {
      final store = signedStore();
      final eventId = createEventWithDeadline(
        store,
        deadline: DateTime(2026, 11, 30),
      );
      final dayId = store.daysForEvent(eventId).single.id;
      final reg = CivilDate.parse('2026-12-01');

      final blocked = store.createPassage(
        eventId: eventId,
        buyerName: 'Atrasado',
        paidCents: 0,
        method: PaymentMethod.pix,
        registrationDate: reg,
        passengers: [onePax(dayId)],
      );
      expect(blocked.needsConfirm, isTrue);
      expect(blocked.ok, isFalse);

      final ok = store.createPassage(
        eventId: eventId,
        buyerName: 'Atrasado',
        paidCents: 0,
        method: PaymentMethod.pix,
        registrationDate: reg,
        confirmBypass: true,
        passengers: [onePax(dayId)],
      );
      expect(ok.ok, isTrue);
      final p = store
          .passagesForEvent(eventId)
          .singleWhere((e) => e.buyerName == 'Atrasado');
      expect(p.deadlineBypass, isTrue);
      expect(p.registrationDate, reg);
    });

    test('4) pagamento inicial usa a mesma data civil informada', () {
      final store = signedStore();
      final eventId = createEventWithDeadline(
        store,
        deadline: DateTime(2026, 11, 30),
      );
      final dayId = store.daysForEvent(eventId).single.id;
      final date = CivilDate.parse('2026-11-28');

      final result = store.createPassage(
        eventId: eventId,
        buyerName: 'Com pagamento',
        paidCents: 3150,
        method: PaymentMethod.pix,
        registrationDate: date,
        paymentDate: date,
        payerNameSnapshot: 'Com pagamento',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: dayId,
            amountCents: 3150,
          ),
        ],
        passengers: [onePax(dayId)],
      );
      expect(result.ok, isTrue);
      final p = store
          .passagesForEvent(eventId)
          .singleWhere((e) => e.buyerName == 'Com pagamento');
      expect(p.deadlineBypass, isFalse);
      expect(p.paymentRecords.single.paymentDate, date);
      expect(p.registrationDate, date);
    });

    test('5) sem pagamento inicial: sem PaymentRecord', () {
      final store = signedStore();
      final eventId = createEventWithDeadline(
        store,
        deadline: DateTime(2026, 11, 30),
      );
      final dayId = store.daysForEvent(eventId).single.id;
      final result = store.createPassage(
        eventId: eventId,
        buyerName: 'Só registro',
        paidCents: 0,
        method: PaymentMethod.pix,
        registrationDate: CivilDate.parse('2026-11-28'),
        passengers: [onePax(dayId)],
      );
      expect(result.ok, isTrue);
      final p = store
          .passagesForEvent(eventId)
          .singleWhere((e) => e.buyerName == 'Só registro');
      expect(p.paymentRecords, isEmpty);
      expect(p.deadlineBypass, isFalse);
    });
  });

  group('addPayment — paymentDate própria', () {
    test('6–8) classifica pela data do recebimento sem alterar históricos', () {
      final store = signedStore();
      final eventId = createEventWithDeadline(
        store,
        deadline: DateTime(2026, 11, 30),
        fare: 9450,
      );
      final dayId = store.daysForEvent(eventId).single.id;
      final event = store.eventById(eventId)!;
      final reg = CivilDate.parse('2026-11-20');

      final created = store.createPassage(
        eventId: eventId,
        buyerName: 'Parcial',
        paidCents: 3150,
        method: PaymentMethod.pix,
        registrationDate: reg,
        paymentDate: reg,
        payerNameSnapshot: 'Parcial',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: dayId,
            amountCents: 3150,
          ),
        ],
        passengers: [onePax(dayId)],
      );
      expect(created.ok, isTrue);
      final passage = store
          .passagesForEvent(eventId)
          .singleWhere((e) => e.buyerName == 'Parcial');
      expect(passage.deadlineBypass, isFalse);
      final paxId = passage.passengerIds.single;
      final beforeBypass = passage.deadlineBypass;
      final firstRecord = passage.paymentRecords.single;

      final beforeLimit = CivilDate.parse('2026-11-29');
      expect(event.isAfterPassageDeadline(beforeLimit), isFalse);
      final add1 = store.addPayment(
        passageId: passage.id,
        extraCents: 3150,
        method: PaymentMethod.cash,
        paymentDate: beforeLimit,
        payerNameSnapshot: 'Outro',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: paxId,
            dayId: dayId,
            amountCents: 3150,
          ),
        ],
      );
      expect(add1.ok, isTrue);

      final onLimit = CivilDate.parse('2026-11-30');
      expect(event.isAfterPassageDeadline(onLimit), isFalse);
      final add2 = store.addPayment(
        passageId: passage.id,
        extraCents: 1000,
        method: PaymentMethod.pix,
        paymentDate: onLimit,
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: paxId,
            dayId: dayId,
            amountCents: 1000,
          ),
        ],
      );
      expect(add2.ok, isTrue);

      final afterLimit = CivilDate.parse('2026-12-02');
      expect(event.isAfterPassageDeadline(afterLimit), isTrue);
      final add3 = store.addPayment(
        passageId: passage.id,
        extraCents: 500,
        method: PaymentMethod.cash,
        paymentDate: afterLimit,
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: paxId,
            dayId: dayId,
            amountCents: 500,
          ),
        ],
      );
      expect(add3.ok, isTrue);

      final updated = store.passageById(passage.id)!;
      expect(updated.deadlineBypass, beforeBypass);
      expect(updated.registrationDate, reg);
      expect(updated.paymentRecords.first.paymentDate, firstRecord.paymentDate);
      expect(
        updated.paymentRecords.first.payerNameSnapshot,
        firstRecord.payerNameSnapshot,
      );
      expect(updated.paymentRecords[1].paymentDate, beforeLimit);
      expect(updated.paymentRecords[2].paymentDate, onLimit);
      expect(updated.paymentRecords[3].paymentDate, afterLimit);
    });
  });

  group('legado', () {
    test('12) deadlineBypass histórico preservado na edição', () {
      final store = signedStore();
      final eventId = createEventWithDeadline(
        store,
        deadline: DateTime(2026, 11, 30),
      );
      final dayId = store.daysForEvent(eventId).single.id;
      final created = store.createPassage(
        eventId: eventId,
        buyerName: 'Legado bypass',
        paidCents: 0,
        method: PaymentMethod.pix,
        registrationDate: CivilDate.parse('2026-12-05'),
        confirmBypass: true,
        passengers: [onePax(dayId)],
      );
      expect(created.ok, isTrue);
      final passage = store
          .passagesForEvent(eventId)
          .singleWhere((e) => e.buyerName == 'Legado bypass');
      expect(passage.deadlineBypass, isTrue);

      final updated = store.updatePassage(
        passageId: passage.id,
        eventId: eventId,
        buyerName: 'Legado bypass editado',
        method: PaymentMethod.pix,
        passengers: [
          PassengerDraft(
            id: passage.passengerIds.single,
            name: 'Passageiro Prazo',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
        ],
      );
      expect(updated.ok, isTrue);
      final after = store.passageById(passage.id)!;
      expect(after.buyerName, 'Legado bypass editado');
      expect(after.deadlineBypass, isTrue);
      expect(after.registrationDate, CivilDate.parse('2026-12-05'));
    });

    test('pagamento legado sem paymentDate não é classificado como hoje', () {
      final event = TransportEvent(
        id: 'e',
        theme: 't',
        kind: EventKind.circuitAssembly,
        lifecycle: EventLifecycle.open,
        startDate: DateTime(2026, 12, 1),
        endDate: DateTime(2026, 12, 1),
        dailyFareCents: 1000,
        passageDeadline: DateTime(2020, 1, 1),
      );
      expect(event.isAfterPassageDeadline(null), isFalse);
    });
  });
}
