import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/passengers_query.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore signedStore() {
    final s = LocalAppStore();
    s.signIn(name: 'Carlos', role: UserRole.coordinator);
    return s;
  }

  FinancialStatus? statusOf(LocalAppStore s, String passageId) {
    final g = s.passageById(passageId);
    if (g == null) return null;
    return s.financialStatus(g);
  }

  group('contagem por filtro', () {
    test('conta todos e cada filtro com critérios reais do seed', () {
      final s = signedStore();
      final event = s.eventById(SeedData.eventId)!;
      final pax = s.passengersForEvent(SeedData.eventId);
      final counts = PassengersQuery.countByFilter(
        passengers: pax,
        event: event,
        financialStatusOfPassage: (id) => statusOf(s, id),
      );

      expect(counts.all, pax.length);
      expect(counts.alpha, counts.all);

      var minor = 0, student = 0, missing = 0, unpaid = 0, colo = 0;
      for (final p in pax) {
        if (p.category == PassengerCategory.minor) minor++;
        if (p.category == PassengerCategory.student) student++;
        if (p.missingDocument) missing++;
        final st = statusOf(s, p.passageId);
        if (st == FinancialStatus.unpaid || st == FinancialStatus.partial) {
          unpaid++;
        }
        if (PassengersQuery.matchesColo(p)) {
          colo++;
        }
      }
      expect(counts.minor, minor);
      expect(counts.student, student);
      expect(counts.missingDoc, missing);
      expect(counts.unpaid, unpaid);
      expect(counts.colo, colo);
    });

    test('passageiro com mesmo id em lista duplicada conta uma vez', () {
      final s = signedStore();
      final event = s.eventById(SeedData.eventId)!;
      final one = s.passengersForEvent(SeedData.eventId).first;
      final duped = [one, one, one];
      final counts = PassengersQuery.countByFilter(
        passengers: duped,
        event: event,
        financialStatusOfPassage: (id) => statusOf(s, id),
      );
      expect(counts.all, 1);
      final list = PassengersQuery.applyFilter(
        passengers: duped,
        filter: PassengersStatusFilter.all,
        event: event,
        financialStatusOfPassage: (id) => statusOf(s, id),
      );
      expect(list, hasLength(1));
      expect(list.single.id, one.id);
    });

    test('dois passageiros com o mesmo nome e IDs distintos não unificam', () {
      final event = SeedData.demoEvent;
      final a = Passenger(
        id: 'id-a',
        eventId: event.id,
        passageId: 'pass-a',
        name: 'Nestor Gabriel',
        category: PassengerCategory.adult,
        dayIds: const ['day-1'],
      );
      final b = Passenger(
        id: 'id-b',
        eventId: event.id,
        passageId: 'pass-b',
        name: 'Nestor Gabriel',
        category: PassengerCategory.adult,
        dayIds: const ['day-1'],
      );
      final unique = PassengersQuery.uniqueById([a, b]);
      expect(unique, hasLength(2));
      final counts = PassengersQuery.countByFilter(
        passengers: [a, b],
        event: event,
        financialStatusOfPassage: (_) => FinancialStatus.paid,
      );
      expect(counts.all, 2);
    });

    test('atualiza após cadastro de nova passagem com passageiros', () {
      final s = signedStore();
      final event = s.eventById(SeedData.eventId)!;
      final before = PassengersQuery.countByFilter(
        passengers: s.passengersForEvent(SeedData.eventId),
        event: event,
        financialStatusOfPassage: (id) => statusOf(s, id),
      );

      final result = s.createPassage(
        eventId: SeedData.eventId,
        buyerName: 'Novo Grupo',
        paidCents: 0,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-15'),
        passengers: const [
          PassengerDraft(
            name: 'Maria Nova',
            category: PassengerCategory.minor,
            dayIds: ['day-1'],
            documentNumber: '123',
            responsibleName: 'Responsável',
          ),
          PassengerDraft(
            name: 'João Novo',
            category: PassengerCategory.student,
            dayIds: ['day-1'],
            documentNumber: '456',
            responsibleName: 'Responsável',
          ),
        ],
      );
      expect(result.ok, isTrue);

      final after = PassengersQuery.countByFilter(
        passengers: s.passengersForEvent(SeedData.eventId),
        event: event,
        financialStatusOfPassage: (id) => statusOf(s, id),
      );
      expect(after.all, before.all + 2);
      expect(after.minor, before.minor + 1);
      expect(after.student, before.student + 1);
    });

    test('pesquisa reduz a base dos contadores', () {
      final s = signedStore();
      final event = s.eventById(SeedData.eventId)!;
      final all = s.passengersForEvent(SeedData.eventId);
      final filtered = all
          .where((p) => PassengersQuery.matchesSearch(p, 'ana'))
          .toList();
      final counts = PassengersQuery.countByFilter(
        passengers: filtered,
        event: event,
        financialStatusOfPassage: (id) => statusOf(s, id),
      );
      expect(counts.all, filtered.length);
      expect(counts.all, lessThan(all.length));
      for (final p in filtered) {
        expect(p.name.toLowerCase(), contains('ana'));
      }
    });

    test('evento diferente isola a contagem', () {
      final s = signedStore();
      final created = s.createEvent(
        theme: 'Outro Evento',
        kind: EventKind.circuitAssembly,
        start: DateTime(2027, 1, 1),
        end: DateTime(2027, 1, 2),
        dailyFareCents: 4000,
      );
      expect(created.ok, isTrue);
      final otherId = created.message;
      final otherEvent = s.eventById(otherId)!;
      final dayId = s.daysForEvent(otherId).first.id;

      s.createPassage(
        eventId: otherId,
        buyerName: 'Só Outro',
        paidCents: 0,
        method: PaymentMethod.cash,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-15'),
        passengers: [
          PassengerDraft(
            name: 'Passageiro Isolado',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
        ],
      );

      final seedCounts = PassengersQuery.countByFilter(
        passengers: s.passengersForEvent(SeedData.eventId),
        event: s.eventById(SeedData.eventId)!,
        financialStatusOfPassage: (id) => statusOf(s, id),
      );
      final otherCounts = PassengersQuery.countByFilter(
        passengers: s.passengersForEvent(otherId),
        event: otherEvent,
        financialStatusOfPassage: (id) => statusOf(s, id),
      );
      expect(otherCounts.all, 1);
      expect(seedCounts.all, SeedData.passengers.length);
    });

    test('categorias sobrepostas: menor com documento pendente', () {
      final event = SeedData.demoEvent;
      final p = Passenger(
        id: 'm1',
        eventId: event.id,
        passageId: 'pass-x',
        name: 'Menor Sem Doc',
        category: PassengerCategory.minor,
        dayIds: const ['day-1'],
        // sem documentNumber → missingDocument
      );
      final counts = PassengersQuery.countByFilter(
        passengers: [p],
        event: event,
        financialStatusOfPassage: (_) => FinancialStatus.paid,
      );
      expect(counts.minor, 1);
      expect(counts.missingDoc, 1);
      expect(counts.all, 1);
    });

    test('filtro sem passageiros retorna zero', () {
      final event = SeedData.demoEvent;
      final counts = PassengersQuery.countByFilter(
        passengers: const [],
        event: event,
        financialStatusOfPassage: (_) => null,
      );
      expect(counts.all, 0);
      expect(counts.minor, 0);
      expect(counts.student, 0);
      expect(counts.unpaid, 0);
      expect(counts.colo, 0);
    });

    test('lista filtrada coerente com contador da categoria', () {
      final s = signedStore();
      final event = s.eventById(SeedData.eventId)!;
      final base = s.passengersForEvent(SeedData.eventId);
      final counts = PassengersQuery.countByFilter(
        passengers: base,
        event: event,
        financialStatusOfPassage: (id) => statusOf(s, id),
      );
      final minors = PassengersQuery.applyFilter(
        passengers: base,
        filter: PassengersStatusFilter.minor,
        event: event,
        financialStatusOfPassage: (id) => statusOf(s, id),
      );
      expect(minors.length, counts.minor);
      expect(
        minors.every((p) => p.category == PassengerCategory.minor),
        isTrue,
      );
    });
  });
}
