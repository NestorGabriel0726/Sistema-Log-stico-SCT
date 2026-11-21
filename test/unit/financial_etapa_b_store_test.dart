import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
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
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    return store;
  }

  group('createPassage Etapa B', () {
    test('persiste registrationDate e pagamento inicial detalhado', () {
      final store = signedStore();
      final reg = CivilDate.parse('2026-11-10');
      final pay = CivilDate.parse('2026-11-11');
      final result = store.createPassage(
        eventId: SeedData.eventId,
        buyerName: 'Comprador X',
        paidCents: 10000,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: reg,
        paymentDate: pay,
        payerNameSnapshot: 'Pagador Y',
        paymentAllocations: const [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: 'day-1',
            amountCents: 5000,
          ),
          PaymentAllocationSpec(
            passengerDraftIndex: 1,
            dayId: 'day-2',
            amountCents: 5000,
          ),
        ],
        passengers: const [
          PassengerDraft(
            name: 'Alice',
            category: PassengerCategory.adult,
            dayIds: ['day-1', 'day-2'],
          ),
          PassengerDraft(
            name: 'Bob',
            category: PassengerCategory.adult,
            dayIds: ['day-1', 'day-2'],
          ),
        ],
      );
      expect(result.ok, isTrue);

      final passage = store
          .passagesForEvent(SeedData.eventId)
          .firstWhere((p) => p.buyerName == 'Comprador X');
      expect(passage.registrationDate, reg);
      expect(passage.createdAt, isNotNull);
      expect(passage.paidCents, 10000);
      expect(passage.paymentRecords, hasLength(1));
      final record = passage.paymentRecords.single;
      expect(record.id, isNotNull);
      expect(record.paymentDate, pay);
      expect(record.payerNameSnapshot, 'Pagador Y');
      expect(record.allocations, hasLength(2));
      expect(record.allocatedCents, 10000);
      expect(record.unallocatedCents, 0);
      expect(record.allocations!.first.passengerNameSnapshot, 'Alice');
      expect(record.allocations!.first.eventDate.value, '2026-10-16');
      expect(record.allocations!.last.passengerNameSnapshot, 'Bob');
    });

    test('permite alterar registrationDate na criação', () {
      final store = signedStore();
      final d1 = CivilDate.parse('2026-01-01');
      final d2 = CivilDate.parse('2026-02-02');
      // Simula usuário alterando a data antes de salvar (última vence).
      final chosen = d1 == d2 ? d1 : d2;
      final result = store.createPassage(
        eventId: SeedData.eventId,
        buyerName: 'Data Edit',
        paidCents: 0,
        method: PaymentMethod.cash,
        confirmBypass: true,
        registrationDate: chosen,
        passengers: const [
          PassengerDraft(
            name: 'Só Viagem',
            category: PassengerCategory.adult,
            dayIds: ['day-1'],
          ),
        ],
      );
      expect(result.ok, isTrue);
      final p = store
          .passagesForEvent(SeedData.eventId)
          .firstWhere((e) => e.buyerName == 'Data Edit');
      expect(p.registrationDate, d2);
      expect(p.paymentRecords, isEmpty);
    });

    test('pagador diferente do comprador', () {
      final store = signedStore();
      final result = store.createPassage(
        eventId: SeedData.eventId,
        buyerName: 'Comprador',
        paidCents: 5000,
        method: PaymentMethod.cash,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-15'),
        paymentDate: CivilDate.parse('2026-11-15'),
        payerNameSnapshot: 'Terceiro Pagador',
        paymentAllocations: const [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: 'day-1',
            amountCents: 5000,
          ),
        ],
        passengers: const [
          PassengerDraft(
            name: 'Beneficiário',
            category: PassengerCategory.adult,
            dayIds: ['day-1'],
          ),
        ],
      );
      expect(result.ok, isTrue);
      final p = store
          .passagesForEvent(SeedData.eventId)
          .firstWhere((e) => e.buyerName == 'Comprador');
      expect(p.paymentRecords.single.payerNameSnapshot, 'Terceiro Pagador');
      expect(
        p.paymentRecords.single.allocations!.single.passengerNameSnapshot,
        'Beneficiário',
      );
    });

    test('rejeita alocação acima do pagamento', () {
      final store = signedStore();
      final result = store.createPassage(
        eventId: SeedData.eventId,
        buyerName: 'Excesso',
        paidCents: 3000,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-15'),
        paymentDate: CivilDate.parse('2026-11-15'),
        paymentAllocations: const [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: 'day-1',
            amountCents: 5000,
          ),
        ],
        passengers: const [
          PassengerDraft(
            name: 'A',
            category: PassengerCategory.adult,
            dayIds: ['day-1'],
          ),
        ],
      );
      expect(result.ok, isFalse);
      expect(
        store
            .passagesForEvent(SeedData.eventId)
            .any((p) => p.buyerName == 'Excesso'),
        isFalse,
      );
    });

    test('rejeita dia inexistente no evento', () {
      final store = signedStore();
      final result = store.createPassage(
        eventId: SeedData.eventId,
        buyerName: 'Dia Ruim',
        paidCents: 5000,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-15'),
        paymentDate: CivilDate.parse('2026-11-15'),
        paymentAllocations: const [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: 'day-inexistente',
            amountCents: 5000,
          ),
        ],
        passengers: const [
          PassengerDraft(
            name: 'A',
            category: PassengerCategory.adult,
            dayIds: ['day-1'],
          ),
        ],
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('Dia do evento'));
    });

    test('evento de um único dia via alocação automática do dayId', () {
      final store = signedStore();
      // Cria evento mono-dia.
      final created = store.createEvent(
        theme: 'Assembleia 1 dia',
        kind: EventKind.circuitAssembly,
        start: DateTime(2026, 12, 1),
        end: DateTime(2026, 12, 1),
        dailyFareCents: 4000,
      );
      expect(created.ok, isTrue);
      final eventId = created.message;
      final dayId = store.daysForEvent(eventId).single.id;

      final result = store.createPassage(
        eventId: eventId,
        buyerName: 'Mono',
        paidCents: 4000,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-15'),
        paymentDate: CivilDate.parse('2026-11-15'),
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: dayId,
            amountCents: 4000,
          ),
        ],
        passengers: [
          PassengerDraft(
            name: 'Único',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
        ],
      );
      expect(result.ok, isTrue);
      final p = store
          .passagesForEvent(eventId)
          .firstWhere((e) => e.buyerName == 'Mono');
      expect(p.paymentRecords.single.allocations!.single.dayId, dayId);
    });
  });

  group('addPayment Etapa B', () {
    test(
      'novo pagamento em data diferente preserva anteriores e comprovantes',
      () {
        final store = signedStore();
        final passage = store.passageById('pass-1')!;
        final beforeCount = passage.paymentRecords.length;
        final beforePaid = passage.paidCents;
        final beforePaths = List<String>.from(passage.receiptPaths);

        final result = store.addPayment(
          passageId: 'pass-1',
          extraCents: 5000,
          method: PaymentMethod.cash,
          paymentDate: CivilDate.parse('2026-12-01'),
          payerNameSnapshot: 'Outro Pagador',
          receiptPath: 'local://novo-comprovante.jpg',
          receiptFileName: 'novo-comprovante.jpg',
          paymentAllocations: const [
            PaymentAllocationSpec(
              passengerId: 'p1',
              dayId: 'day-1',
              amountCents: 2500,
            ),
            PaymentAllocationSpec(
              passengerId: 'p1',
              dayId: 'day-2',
              amountCents: 2500,
            ),
          ],
        );
        expect(result.ok, isTrue, reason: result.message);
        final updated = store.passageById('pass-1')!;
        expect(updated.paymentRecords, hasLength(beforeCount + 1));
        expect(updated.paidCents, beforePaid + 5000);
        expect(updated.receiptPaths, containsAll(beforePaths));
        expect(updated.receiptPaths, contains('local://novo-comprovante.jpg'));
        final last = updated.paymentRecords.last;
        expect(last.paymentDate!.value, '2026-12-01');
        expect(last.payerNameSnapshot, 'Outro Pagador');
        expect(last.allocations, hasLength(2));
        expect(
          last.allocations!.every((a) => a.passengerId == 'p1'),
          isTrue,
        );
        // Anteriores intactos
        for (var i = 0; i < beforeCount; i++) {
          expect(
            updated.paymentRecords[i].amountCents,
            passage.paymentRecords[i].amountCents,
          );
          expect(
            updated.paymentRecords[i].paymentDate,
            passage.paymentRecords[i].paymentDate,
          );
        }
      },
    );

    test('rejeita passageiro que não pertence à passagem', () {
      final store = signedStore();
      final result = store.addPayment(
        passageId: 'pass-1',
        extraCents: 1000,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-15'),
        paymentAllocations: const [
          PaymentAllocationSpec(
            passengerId: 'p2', // Bruno está em pass-2
            dayId: 'day-1',
            amountCents: 1000,
          ),
        ],
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('não pertence'));
      expect(
        store.passageById('pass-1')!.paidCents,
        SeedData.passages.firstWhere((p) => p.id == 'pass-1').paidCents,
      );
    });

    test('valor parcialmente não alocado permanece identificável', () {
      final store = signedStore();
      final before = store.passageById('pass-1')!.paidCents;
      final result = store.addPayment(
        passageId: 'pass-1',
        extraCents: 9000,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-15'),
        payerNameSnapshot: 'Ana Silva',
        paymentAllocations: const [
          PaymentAllocationSpec(
            passengerId: 'p1',
            dayId: 'day-3',
            amountCents: 4000,
          ),
        ],
      );
      expect(result.ok, isTrue);
      final last = store.passageById('pass-1')!.paymentRecords.last;
      expect(last.allocatedCents, 4000);
      expect(last.unallocatedCents, 5000);
      expect(store.passageById('pass-1')!.paidCents, before + 9000);
    });

    test('compatibilidade: passagem antiga sem inventar alocações', () {
      final store = signedStore();
      // pass-3 no seed tipicamente tem paidCents e pode ter records vazios ou simples
      final old = store.passageById('pass-3');
      if (old == null) return;
      final beforeRecords = old.paymentRecords.map((r) => r.toJson()).toList();
      // Não altera registros existentes ao só ler.
      expect(
        store.passageById('pass-3')!.paymentRecords.map((r) => r.toJson()),
        beforeRecords,
      );
      for (final r in old.paymentRecords) {
        if (!r.toJson().containsKey('allocations')) {
          expect(r.allocations, isNull);
        }
      }
    });
  });

  group('persistência Etapa B', () {
    test('round-trip LocalAppStore com novos campos', () async {
      SharedPreferences.setMockInitialValues({});
      final store = signedStore();
      final result = store.createPassage(
        eventId: SeedData.eventId,
        buyerName: 'Persist B',
        paidCents: 6300,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-15'),
        paymentDate: CivilDate.parse('2026-11-16'),
        payerNameSnapshot: 'Nestor Gabriel',
        paymentAllocations: const [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: 'day-1',
            amountCents: 3150,
          ),
          PaymentAllocationSpec(
            passengerDraftIndex: 1,
            dayId: 'day-1',
            amountCents: 3150,
          ),
        ],
        passengers: const [
          PassengerDraft(
            name: 'Nestor Gabriel',
            category: PassengerCategory.adult,
            dayIds: ['day-1'],
          ),
          PassengerDraft(
            name: 'Creusa Reis',
            category: PassengerCategory.adult,
            dayIds: ['day-1'],
          ),
        ],
      );
      expect(result.ok, isTrue);
      await store.flushPersist();

      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('sct_local_state_v3');
      expect(raw, isNotNull);

      final store2 = LocalAppStore();
      await store2.hydrate();
      store2.signIn(name: 'Carlos', role: UserRole.coordinator);
      final p = store2
          .passagesForEvent(SeedData.eventId)
          .firstWhere((e) => e.buyerName == 'Persist B');
      expect(p.registrationDate!.value, '2026-11-15');
      expect(p.paidCents, 6300);
      final r = p.paymentRecords.single;
      expect(r.paymentDate!.value, '2026-11-16');
      expect(r.payerNameSnapshot, 'Nestor Gabriel');
      expect(r.allocations, hasLength(2));
      expect(r.allocations!.map((a) => a.amountCents).toList(), [3150, 3150]);
    });
  });
}
