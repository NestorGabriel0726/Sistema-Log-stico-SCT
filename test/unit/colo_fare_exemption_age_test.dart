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

  group('Isenção Colo por idade na data do evento', () {
    final eventDate = DateTime(2026, 10, 15);

    test('abaixo da idade mínima → isento', () {
      expect(
        PassengerDomain.qualifiesForColoFareExemption(
          birthDate: DateTime(2023, 10, 15),
          eventDate: eventDate,
          minimumPayingAge: 5,
        ),
        isTrue,
      );
      expect(
        PassengerDomain.isPayingPassenger(
          PassengerCategory.colo,
          birthDate: DateTime(2023, 10, 15),
          eventDate: eventDate,
          minimumPayingAge: 5,
        ),
        isFalse,
      );
    });

    test('exatamente na idade mínima → paga', () {
      expect(
        PassengerDomain.qualifiesForColoFareExemption(
          birthDate: DateTime(2021, 10, 15),
          eventDate: eventDate,
          minimumPayingAge: 5,
        ),
        isFalse,
      );
      expect(
        PassengerDomain.isPayingPassenger(
          PassengerCategory.colo,
          birthDate: DateTime(2021, 10, 15),
          eventDate: eventDate,
          minimumPayingAge: 5,
        ),
        isTrue,
      );
    });

    test('acima da idade mínima → paga', () {
      expect(
        PassengerDomain.isPayingPassenger(
          PassengerCategory.colo,
          birthDate: DateTime(2019, 1, 1),
          eventDate: eventDate,
          minimumPayingAge: 5,
        ),
        isTrue,
      );
    });

    test('aniversário no dia do evento conta a idade completa', () {
      expect(
        DomainCalculations.calculateAgeOnDate(
          birthDate: DateTime(2021, 10, 15),
          targetDate: eventDate,
        ),
        5,
      );
      expect(
        PassengerDomain.ageOnEventDate(
          birthDate: DateTime(2021, 10, 16),
          eventDate: eventDate,
        ),
        4,
      );
    });

    test('sem data de nascimento → sem isenção', () {
      expect(
        PassengerDomain.qualifiesForColoFareExemption(
          birthDate: null,
          eventDate: eventDate,
          minimumPayingAge: 5,
        ),
        isFalse,
      );
    });

    test('advertência apresenta idades reais', () {
      final msg = PassengerDomain.coloFareChargeWarning(
        category: PassengerCategory.colo,
        birthDate: DateTime(2019, 5, 1),
        eventDate: eventDate,
        minimumPayingAge: 5,
      );
      expect(msg, isNotNull);
      expect(msg, contains('7 anos'));
      expect(msg, contains('5 anos'));
      expect(msg, contains('deverá ser cobrada'));
    });

    test('advertência ausente quando há isenção', () {
      expect(
        PassengerDomain.coloFareChargeWarning(
          category: PassengerCategory.colo,
          birthDate: DateTime(2024, 1, 1),
          eventDate: eventDate,
          minimumPayingAge: 5,
        ),
        isNull,
      );
    });

    test('rótulo da categoria é Colo (não COLO)', () {
      expect(PassengerCategory.colo.label, 'Colo');
      expect(PassengerCategory.colo.label, isNot(equals('COLO')));
    });

    test('store: Colo cobrado e isento conforme idade e configuração', () {
      final store = LocalAppStore()
        ..signIn(name: 'Coord', role: UserRole.coordinator);
      final created = store.createEvent(
        theme: 'Isenção Colo',
        kind: EventKind.circuitAssembly,
        start: DateTime(2026, 11, 15),
        end: DateTime(2026, 11, 15),
        dailyFareCents: 3150,
        minimumPayingAge: 5,
      );
      expect(created.ok, isTrue);
      final eventId = created.message;
      final dayId = store.daysForEvent(eventId).single.id;
      final event = store.eventById(eventId)!;

      final paying = store.createPassage(
        eventId: eventId,
        buyerName: 'Família Ok',
        paidCents: 0,
        method: PaymentMethod.pix,
        confirmBypass: true,
        passengers: [
          PassengerDraft(
            id: 'draft-resp',
            name: 'Ana Responsável',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
          PassengerDraft(
            id: 'draft-colo',
            name: 'Pedro Colo',
            category: PassengerCategory.colo,
            birthDate: DateTime(2019, 11, 15),
            documentType: 'Certidão',
            documentNumber: '55',
            dayIds: [dayId],
            responsiblePassengerId: 'draft-resp',
          ),
        ],
      );
      expect(paying.ok, isTrue, reason: paying.message);
      final colo = store
          .passengersForEvent(eventId)
          .firstWhere((p) => p.name == 'Pedro Colo');
      expect(colo.isPayingForEvent(event), isTrue);
      expect(store.expectedCentsForPassenger(colo, event), 3150);

      final young = store.createPassage(
        eventId: eventId,
        buyerName: 'Família Jovem',
        paidCents: 0,
        method: PaymentMethod.pix,
        confirmBypass: true,
        passengers: [
          PassengerDraft(
            id: 'draft-resp2',
            name: 'Carlos Responsável',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
          PassengerDraft(
            id: 'draft-colo2',
            name: 'Bebê Colo',
            category: PassengerCategory.colo,
            birthDate: DateTime(2024, 11, 15),
            documentType: 'Certidão',
            documentNumber: '11',
            dayIds: [dayId],
            responsiblePassengerId: 'draft-resp2',
          ),
        ],
      );
      expect(young.ok, isTrue, reason: young.message);
      final baby = store
          .passengersForEvent(eventId)
          .firstWhere((p) => p.name == 'Bebê Colo');
      expect(baby.isPayingForEvent(event), isFalse);
      expect(store.expectedCentsForPassenger(baby, event), 0);
      final youngGroup = store
          .passagesForEvent(eventId)
          .firstWhere((p) => p.buyerName == 'Família Jovem');
      expect(store.expectedCentsForPassage(youngGroup), 3150);
    });

    test('alterar idade mínima do evento muda cobrança do Colo', () {
      final store = LocalAppStore()
        ..signIn(name: 'Coord', role: UserRole.coordinator);
      final created = store.createEvent(
        theme: 'Min age flip',
        kind: EventKind.circuitAssembly,
        start: DateTime(2026, 6, 1),
        end: DateTime(2026, 6, 1),
        dailyFareCents: 2000,
        minimumPayingAge: 8,
      );
      final eventId = created.message;
      final dayId = store.daysForEvent(eventId).single.id;
      final passage = store.createPassage(
        eventId: eventId,
        buyerName: 'Flip',
        paidCents: 0,
        method: PaymentMethod.pix,
        confirmBypass: true,
        passengers: [
          PassengerDraft(
            id: 'r',
            name: 'Resp',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
          PassengerDraft(
            id: 'c',
            name: 'Colo 6',
            category: PassengerCategory.colo,
            birthDate: DateTime(2020, 6, 1),
            documentType: 'RG',
            documentNumber: '1',
            dayIds: [dayId],
            responsiblePassengerId: 'r',
          ),
        ],
      );
      expect(passage.ok, isTrue, reason: passage.message);
      var event = store.eventById(eventId)!;
      final colo = store
          .passengersForEvent(eventId)
          .firstWhere((p) => p.category == PassengerCategory.colo);
      expect(colo.isPayingForEvent(event), isFalse);

      expect(store.updateEvent(event.copyWith(minimumPayingAge: 5)).ok, isTrue);
      event = store.eventById(eventId)!;
      expect(colo.isPayingForEvent(event), isTrue);
      expect(store.expectedCentsForPassenger(colo, event), 2000);
    });
  });

  group('Quantidade de passageiros com Colos separados', () {
    test('formata com plural e omite zero', () {
      expect(
        PassengerDomain.formatPassengerQuantityLabel(
          seatPassengerCount: 22,
          coloCount: 3,
        ),
        '22 (+3 colos)',
      );
      expect(
        PassengerDomain.formatPassengerQuantityLabel(
          seatPassengerCount: 30,
          coloCount: 1,
        ),
        '30 (+1 colo)',
      );
      expect(
        PassengerDomain.formatPassengerQuantityLabel(
          seatPassengerCount: 18,
          coloCount: 0,
        ),
        '18',
      );
    });
  });

  group('Pagamento único para vários passageiros', () {
    test('um PaymentRecord com várias destinações; total único', () {
      final store = LocalAppStore()
        ..signIn(name: 'Coord', role: UserRole.coordinator);
      final created = store.createEvent(
        theme: 'Multi pay',
        kind: EventKind.circuitAssembly,
        start: DateTime(2026, 8, 1),
        end: DateTime(2026, 8, 1),
        dailyFareCents: 1000,
      );
      final eventId = created.message;
      final dayId = store.daysForEvent(eventId).single.id;
      final passageRes = store.createPassage(
        eventId: eventId,
        buyerName: 'Grupo',
        paidCents: 0,
        method: PaymentMethod.pix,
        confirmBypass: true,
        passengers: [
          PassengerDraft(
            name: 'P1',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
          PassengerDraft(
            name: 'P2',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
        ],
      );
      expect(passageRes.ok, isTrue, reason: passageRes.message);
      final passage = store.passagesForEvent(eventId).single;
      final p1 = store
          .passengersForEvent(eventId)
          .firstWhere((p) => p.name == 'P1');
      final p2 = store
          .passengersForEvent(eventId)
          .firstWhere((p) => p.name == 'P2');

      final pay = store.addPayment(
        passageId: passage.id,
        extraCents: 2000,
        method: PaymentMethod.pix,
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: p1.id,
            dayId: dayId,
            amountCents: 1000,
          ),
          PaymentAllocationSpec(
            passengerId: p2.id,
            dayId: dayId,
            amountCents: 1000,
          ),
        ],
      );
      expect(pay.ok, isTrue, reason: pay.message);
      final updated = store.passageById(passage.id)!;
      expect(updated.paymentRecords, hasLength(1));
      expect(updated.paymentRecords.single.amountCents, 2000);
      expect(updated.paymentRecords.single.allocations, hasLength(2));
      expect(updated.paidCents, 2000);
    });

    test('destinação duplicada é rejeitada sem registro parcial', () {
      final store = LocalAppStore()
        ..signIn(name: 'Coord', role: UserRole.coordinator);
      final created = store.createEvent(
        theme: 'Dup pay',
        kind: EventKind.circuitAssembly,
        start: DateTime(2026, 8, 2),
        end: DateTime(2026, 8, 2),
        dailyFareCents: 1000,
      );
      final eventId = created.message;
      final dayId = store.daysForEvent(eventId).single.id;
      expect(
        store
            .createPassage(
              eventId: eventId,
              buyerName: 'G',
              paidCents: 0,
              method: PaymentMethod.cash,
              confirmBypass: true,
              passengers: [
                PassengerDraft(
                  name: 'Só',
                  category: PassengerCategory.adult,
                  dayIds: [dayId],
                ),
              ],
            )
            .ok,
        isTrue,
      );
      final passage = store.passagesForEvent(eventId).single;
      final p = store.passengersForEvent(eventId).single;
      final before = passage.paidCents;
      final fail = store.addPayment(
        passageId: passage.id,
        extraCents: 1000,
        method: PaymentMethod.cash,
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: p.id,
            dayId: dayId,
            amountCents: 500,
          ),
          PaymentAllocationSpec(
            passengerId: p.id,
            dayId: dayId,
            amountCents: 500,
          ),
        ],
      );
      expect(fail.ok, isFalse);
      expect(store.passageById(passage.id)!.paidCents, before);
      expect(store.passageById(passage.id)!.paymentRecords, isEmpty);
    });
  });
}
