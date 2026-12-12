import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/formatters.dart';
import 'package:transport_logistics/core/utils/domain_calculations.dart';
import 'package:transport_logistics/core/utils/payment_destination_planner.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore signedStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Coord E1', role: UserRole.coordinator);
    return store;
  }

  group('PassengerDomain — helpers', () {
    test('isPayingPassenger / occupiesSeat / needsResponsible', () {
      // Sem idade/evento: não concede isenção.
      expect(
        PassengerDomain.isPayingPassenger(PassengerCategory.colo),
        isTrue,
      );
      expect(
        PassengerDomain.isPayingPassenger(
          PassengerCategory.colo,
          birthDate: DateTime(2024, 1, 1),
          eventDate: DateTime(2026, 12, 12),
          minimumPayingAge: 6,
        ),
        isFalse,
      );
      expect(PassengerDomain.occupiesSeatInContext(PassengerCategory.colo, birthDate: DateTime(2024, 1, 1), eventDate: DateTime(2026, 12, 12), minimumPayingAge: 6), isFalse);
      expect(PassengerDomain.needsResponsible(PassengerCategory.colo), isTrue);
      expect(PassengerCategory.colo.label, 'Colo');

      expect(
        PassengerDomain.isPayingPassenger(PassengerCategory.minor),
        isTrue,
      );
      expect(PassengerDomain.occupiesSeatInContext(PassengerCategory.minor, birthDate: null, eventDate: null, minimumPayingAge: null), isTrue);
      expect(PassengerDomain.needsResponsible(PassengerCategory.minor), isTrue);

      expect(
        PassengerDomain.isPayingPassenger(PassengerCategory.adult),
        isTrue,
      );
      expect(
        PassengerDomain.needsResponsible(PassengerCategory.adult),
        isFalse,
      );
    });

    test('1) responsável válido', () {
      final responsible = Passenger(
        id: 'p1',
        eventId: 'e1',
        passageId: 'pass-a',
        name: 'Ana',
        category: PassengerCategory.adult,
        dayIds: const ['d1', 'd2'],
      );
      expect(
        PassengerDomain.validateColoResponsibleLink(
          coloPassengerId: 'colo',
          responsiblePassengerId: 'p1',
          coloDayIds: const ['d1'],
          responsible: responsible,
          expectedPassageId: 'pass-a',
        ),
        isNull,
      );
    });

    test('2) autorreferência bloqueada', () {
      final self = Passenger(
        id: 'colo',
        eventId: 'e1',
        passageId: 'pass-a',
        name: 'Bebê',
        category: PassengerCategory.colo,
        dayIds: const ['d1'],
      );
      expect(
        PassengerDomain.validateColoResponsibleLink(
          coloPassengerId: 'colo',
          responsiblePassengerId: 'colo',
          coloDayIds: const ['d1'],
          responsible: self,
          expectedPassageId: 'pass-a',
        ),
        contains('próprio'),
      );
    });

    test('3) responsável inexistente', () {
      expect(
        PassengerDomain.validateColoResponsibleLink(
          coloPassengerId: 'colo',
          responsiblePassengerId: 'missing',
          coloDayIds: const ['d1'],
          responsible: null,
          expectedPassageId: 'pass-a',
        ),
        contains('não encontrado'),
      );
    });

    test('4) responsável de outra passagem', () {
      final other = Passenger(
        id: 'p1',
        eventId: 'e1',
        passageId: 'pass-b',
        name: 'Ana',
        category: PassengerCategory.adult,
        dayIds: const ['d1'],
      );
      expect(
        PassengerDomain.validateColoResponsibleLink(
          coloPassengerId: 'colo',
          responsiblePassengerId: 'p1',
          coloDayIds: const ['d1'],
          responsible: other,
          expectedPassageId: 'pass-a',
        ),
        contains('mesma passagem'),
      );
    });

    test('5) responsável classificado como COLO', () {
      final coloResp = Passenger(
        id: 'p2',
        eventId: 'e1',
        passageId: 'pass-a',
        name: 'Outro COLO',
        category: PassengerCategory.colo,
        dayIds: const ['d1', 'd2'],
      );
      expect(
        PassengerDomain.validateColoResponsibleLink(
          coloPassengerId: 'colo',
          responsiblePassengerId: 'p2',
          coloDayIds: const ['d1'],
          responsible: coloResp,
          expectedPassageId: 'pass-a',
        ),
        contains('outro Colo'),
      );
    });

    test('6) responsável sem um dos dias exigidos', () {
      final responsible = Passenger(
        id: 'p1',
        eventId: 'e1',
        passageId: 'pass-a',
        name: 'Ana',
        category: PassengerCategory.adult,
        dayIds: const ['d1'],
      );
      expect(
        PassengerDomain.validateColoResponsibleLink(
          coloPassengerId: 'colo',
          responsiblePassengerId: 'p1',
          coloDayIds: const ['d1', 'd2'],
          responsible: responsible,
          expectedPassageId: 'pass-a',
        ),
        contains('dias'),
      );
    });

    test('7) COLO com vários dias e responsável com todos eles', () {
      final responsible = Passenger(
        id: 'p1',
        eventId: 'e1',
        passageId: 'pass-a',
        name: 'Ana',
        category: PassengerCategory.student,
        dayIds: const ['d1', 'd2', 'd3'],
      );
      expect(
        PassengerDomain.validateColoResponsibleLink(
          coloPassengerId: 'colo',
          responsiblePassengerId: 'p1',
          coloDayIds: const ['d1', 'd3'],
          responsible: responsible,
          expectedPassageId: 'pass-a',
        ),
        isNull,
      );
    });
  });

  group('Passenger serialização e copyWith', () {
    test('copyWith clearBirthDate', () {
      final p = Passenger(
        id: 'x',
        eventId: 'e',
        passageId: 'pg',
        name: 'Teste',
        birthDate: DateTime(2020, 1, 1),
        category: PassengerCategory.minor,
        dayIds: const ['d1'],
      );
      final cleared = p.copyWith(clearBirthDate: true);
      expect(cleared.birthDate, isNull);
    });

    test('round-trip colo + responsiblePassengerId', () {
      final original = Passenger(
        id: 'p3',
        eventId: SeedData.eventId,
        passageId: 'pass-1',
        name: 'Lucas Santos',
        category: PassengerCategory.colo,
        responsiblePassengerId: 'p1',
        dayIds: const ['day-1', 'day-2'],
      );
      final decoded = Passenger.fromJson(original.toJson());
      expect(decoded.category, PassengerCategory.colo);
      expect(decoded.responsiblePassengerId, 'p1');

      final legacy = Passenger.fromJson({
        ...original.toJson(),
        'category': 'exempt',
      });
      expect(legacy.category, PassengerCategory.adult);
      expect(legacy.isPayingPassenger, isTrue);
    });
  });

  group('Financeiro E1 — store e planner', () {
    test('COLO esperado 0; MENOR sem birth paga', () {
      final store = signedStore();
      final event = store.eventById(SeedData.eventId)!;
      final lucas = store.passengerById('p3')!;
      final camila = store.passengerById('p7')!;

      expect(lucas.category, PassengerCategory.colo);
      expect(camila.category, PassengerCategory.minor);
      expect(camila.birthDate, isNull);
      expect(store.expectedCentsForPassenger(lucas, event), 0);
      expect(store.expectedCentsForPassenger(camila, event), greaterThan(0));
    });

    test('status N/A e OVERPAID quando expected 0', () {
      expect(
        DomainCalculations.calculateFinancialStatus(
          expectedCents: 0,
          paidCents: 0,
        ),
        'NOT_APPLICABLE',
      );
      expect(
        DomainCalculations.calculateFinancialStatus(
          expectedCents: 0,
          paidCents: 100,
        ),
        'OVERPAID',
      );
      expect(
        AppFormatters.fromCode('NOT_APPLICABLE'),
        FinancialStatus.notApplicable,
      );

      final onlyColo = PassageGroup(
        id: 'pg-colo',
        eventId: SeedData.eventId,
        buyerName: 'Só COLO',
        passengerIds: const ['p3'],
        paidCents: 0,
        createdAt: DateTime(2026, 1, 1),
      );
      final store = signedStore();
      expect(store.financialStatus(onlyColo), FinancialStatus.notApplicable);

      final overpaidColo = onlyColo.copyWith(paidCents: 500);
      expect(store.financialStatus(overpaidColo), FinancialStatus.overpaid);
    });

    test(
      'addPayment exige pagantes; responsável de COLO não pode ser removido',
      () {
        final store = signedStore();
        final eventCreated = store.createEvent(
          theme: 'E1 só COLO',
          kind: EventKind.circuitAssembly,
          start: DateTime(2026, 12, 1),
          end: DateTime(2026, 12, 1),
          dailyFareCents: 3150,
        );
        expect(eventCreated.ok, isTrue);
        final eventId = eventCreated.message;
        final dayId = store.daysForEvent(eventId).single.id;
        const adultRef = 'e1-adult-bridge';
        const coloRef = 'e1-colo-bridge';
        final created = store.createPassage(
          eventId: eventId,
          buyerName: 'Família só COLO',
          paidCents: 0,
          method: PaymentMethod.pix,
          confirmBypass: true,
          registrationDate: CivilDate.parse('2026-11-15'),
          passengers: [
            PassengerDraft(
              id: adultRef,
              name: 'Adulto ponte',
              category: PassengerCategory.adult,
              dayIds: [dayId],
            ),
            PassengerDraft(
              id: coloRef,
              name: 'Bebê COLO',
              category: PassengerCategory.colo,
              birthDate: DateTime(2024, 1, 1),
              documentType: 'Certidão',
              documentNumber: 'E1-1',
              responsiblePassengerId: adultRef,
              dayIds: [dayId],
            ),
          ],
        );
        expect(created.ok, isTrue, reason: created.message);
        final passageId = store.passagesForEvent(eventId).single.id;
        final adultId = store
            .passengersForEvent(eventId)
            .firstWhere((p) => p.name == 'Adulto ponte')
            .id;

        final removed = store.removePassengerFromPassage(
          passageId: passageId,
          passengerId: adultId,
        );
        expect(removed.result.ok, isFalse);
        expect(removed.result.message, contains('Colo'));

        final okPay = store.addPayment(
          passageId: passageId,
          extraCents: 1000,
          method: PaymentMethod.pix,
        );
        expect(okPay.ok, isTrue, reason: okPay.message);

        // Guard de ausência de pagantes: passagem sem passengerIds pagantes
        // (expected 0) permanece coerente no status financeiro.
        final onlyColo = PassageGroup(
          id: 'pg-colo-only',
          eventId: eventId,
          buyerName: 'Só COLO',
          passengerIds: store
              .passengersForEvent(eventId)
              .where((p) => p.category == PassengerCategory.colo)
              .map((p) => p.id)
              .toList(),
          paidCents: 0,
          createdAt: DateTime(2026, 1, 1),
        );
        expect(store.expectedCentsForPassage(onlyColo), 0);
        expect(store.financialStatus(onlyColo), FinancialStatus.notApplicable);
      },
    );

    test('planner sem pending para COLO', () {
      final pending = PaymentDestinationPlanner.pendingByPassengerDay(
        candidates: const [
          (ref: 'adult', dayIds: ['d1'], isPayingPassenger: true),
          (ref: 'colo', dayIds: ['d1'], isPayingPassenger: false),
        ],
        dailyFareCents: 3150,
        alreadyAllocatedByKey: const {},
      );
      expect(pending['adult|d1'], 3150);
      expect(pending['colo|d1'], 0);
      expect(pending.values.fold<int>(0, (a, b) => a + b), 3150);
    });
  });

  group('Store — validateColoResponsibleLink na criação/atualização', () {
    test('createPassage bloqueia responsável COLO e dias incompletos', () {
      final store = signedStore();
      final days = store.daysForEvent(SeedData.eventId);
      final day1 = days.first.id;
      final day2 = days[1].id;

      final blockedColoResp = store.createPassage(
        eventId: SeedData.eventId,
        buyerName: 'Inválido COLO-COLO',
        paidCents: 0,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-15'),
        passengers: [
          PassengerDraft(
            id: 'draft-resp',
            name: 'COLO A',
            category: PassengerCategory.colo,
            birthDate: DateTime(2022, 1, 1),
            documentType: 'Certidão',
            documentNumber: '1',
            responsiblePassengerId: 'draft-colo',
            dayIds: [day1],
          ),
          PassengerDraft(
            id: 'draft-colo',
            name: 'COLO B',
            category: PassengerCategory.colo,
            birthDate: DateTime(2023, 1, 1),
            documentType: 'Certidão',
            documentNumber: '2',
            responsiblePassengerId: 'draft-resp',
            dayIds: [day1],
          ),
        ],
      );
      expect(blockedColoResp.ok, isFalse);
      expect(blockedColoResp.message, contains('Colo'));

      final missingDay = store.createPassage(
        eventId: SeedData.eventId,
        buyerName: 'Dias incompletos',
        paidCents: 5000,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-15'),
        passengers: [
          PassengerDraft(
            id: 'draft-adult',
            name: 'Adulto',
            category: PassengerCategory.adult,
            dayIds: [day1],
          ),
          PassengerDraft(
            id: 'draft-colo2',
            name: 'COLO dias',
            category: PassengerCategory.colo,
            birthDate: DateTime(2023, 5, 5),
            documentType: 'Certidão',
            documentNumber: '3',
            responsiblePassengerId: 'draft-adult',
            dayIds: [day1, day2],
          ),
        ],
      );
      expect(missingDay.ok, isFalse);
      expect(missingDay.message, contains('dias'));
    });

    test('createPassage aceita responsável válido e remapeia draft id', () {
      final store = signedStore();
      final days = store.daysForEvent(SeedData.eventId);
      final day1 = days[0].id;
      final day2 = days[1].id;

      final ok = store.createPassage(
        eventId: SeedData.eventId,
        buyerName: 'Família OK',
        paidCents: 10000,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-15'),
        passengers: [
          PassengerDraft(
            id: 'draft-adult',
            name: 'Responsável OK',
            category: PassengerCategory.adult,
            dayIds: [day1, day2],
          ),
          PassengerDraft(
            id: 'draft-colo',
            name: 'COLO OK',
            category: PassengerCategory.colo,
            birthDate: DateTime(2024, 2, 2),
            documentType: 'Certidão',
            documentNumber: '99',
            responsiblePassengerId: 'draft-adult',
            dayIds: [day1, day2],
          ),
        ],
      );
      expect(ok.ok, isTrue, reason: ok.message);

      final colo = store
          .passengersForEvent(SeedData.eventId)
          .firstWhere((p) => p.name == 'COLO OK');
      final adult = store
          .passengersForEvent(SeedData.eventId)
          .firstWhere((p) => p.name == 'Responsável OK');
      expect(colo.responsiblePassengerId, adult.id);
      expect(colo.responsiblePassengerId, isNot('draft-adult'));
    });
  });
}
