import 'dart:convert';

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

  group('CivilDate', () {
    test('round-trip YYYY-MM-DD sem deslocamento de fuso', () {
      final d = CivilDate.parse('2026-11-15');
      expect(d.value, '2026-11-15');
      expect(d.year, 2026);
      expect(d.month, 11);
      expect(d.day, 15);
      expect(CivilDate.tryParse(d.value), d);
      expect(d.asLocalDateTime.year, 2026);
      expect(d.asLocalDateTime.month, 11);
      expect(d.asLocalDateTime.day, 15);
    });

    test('rejeita data inválida', () {
      expect(() => CivilDate.parse('15/11/2026'), throwsFormatException);
      expect(CivilDate.tryParse(null), isNull);
      expect(CivilDate.tryParse(''), isNull);
    });
  });

  group('PaymentAllocation / PaymentRecord', () {
    test('cria PaymentRecord com data e pagador', () {
      final record = PaymentRecord(
        id: 'pay-1',
        amountCents: 6300,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-15'),
        payerId: 'member-1',
        payerNameSnapshot: 'Nestor Gabriel',
        allocations: const [],
      );
      expect(record.paymentDate!.value, '2026-11-15');
      expect(record.payerId, 'member-1');
      expect(record.payerNameSnapshot, 'Nestor Gabriel');
      expect(record.hasExplicitEmptyAllocations, isTrue);
      expect(record.hasUnknownAllocations, isFalse);
    });

    test('cria múltiplas alocações e preserva snapshots', () {
      final a1 = PaymentAllocation(
        passengerId: 'p-nestor',
        passengerNameSnapshot: 'Nestor Gabriel',
        dayId: 'day-1',
        eventDate: CivilDate.parse('2026-12-12'),
        amountCents: 3150,
      );
      final a2 = PaymentAllocation(
        passengerId: 'p-creusa',
        passengerNameSnapshot: 'Creusa Reis',
        dayId: 'day-2',
        eventDate: CivilDate.parse('2026-12-13'),
        amountCents: 3150,
      );
      final record = PaymentRecord(
        id: 'pay-2',
        amountCents: 6300,
        method: PaymentMethod.cash,
        paymentDate: CivilDate.parse('2026-11-10'),
        payerNameSnapshot: 'Nestor Gabriel',
        allocations: [a1, a2],
      );
      expect(record.hasAllocations, isTrue);
      expect(record.allocatedCents, 6300);
      expect(record.unallocatedCents, 0);
      expect(record.allocations![0].passengerNameSnapshot, 'Nestor Gabriel');
      expect(record.allocations![1].eventDate.value, '2026-12-13');
      expect(record.amountCents, 6300);
    });

    test('diferença entre total e alocado permanece identificável', () {
      final record = PaymentRecord(
        id: 'pay-partial',
        amountCents: 10000,
        method: PaymentMethod.pix,
        payerNameSnapshot: 'Ana',
        allocations: [
          PaymentAllocation(
            passengerId: 'p1',
            passengerNameSnapshot: 'Ana Silva',
            dayId: 'day-1',
            eventDate: CivilDate.parse('2026-10-16'),
            amountCents: 4000,
          ),
        ],
      );
      expect(record.allocatedCents, 4000);
      expect(record.unallocatedCents, 6000);
    });

    test('rejeita alocações acima do valor da transação', () {
      expect(
        () => PaymentRecord(
          amountCents: 1000,
          method: PaymentMethod.pix,
          allocations: [
            PaymentAllocation(
              passengerId: 'p1',
              passengerNameSnapshot: 'A',
              dayId: 'day-1',
              eventDate: CivilDate.parse('2026-10-16'),
              amountCents: 600,
            ),
            PaymentAllocation(
              passengerId: 'p2',
              passengerNameSnapshot: 'B',
              dayId: 'day-1',
              eventDate: CivilDate.parse('2026-10-16'),
              amountCents: 500,
            ),
          ],
        ),
        throwsArgumentError,
      );
    });

    test('rejeita combinação passageiro/dia duplicada', () {
      expect(
        () => PaymentRecord(
          amountCents: 1000,
          method: PaymentMethod.pix,
          allocations: [
            PaymentAllocation(
              passengerId: 'p1',
              passengerNameSnapshot: 'A',
              dayId: 'day-1',
              eventDate: CivilDate.parse('2026-10-16'),
              amountCents: 400,
            ),
            PaymentAllocation(
              passengerId: 'p1',
              passengerNameSnapshot: 'A',
              dayId: 'day-1',
              eventDate: CivilDate.parse('2026-10-16'),
              amountCents: 400,
            ),
          ],
        ),
        throwsArgumentError,
      );
    });

    test('preserva valores em centavos inteiros', () {
      final record = PaymentRecord(
        amountCents: 3150,
        method: PaymentMethod.pix,
        allocations: [
          PaymentAllocation(
            passengerId: 'p1',
            passengerNameSnapshot: 'Nestor',
            dayId: 'd1',
            eventDate: CivilDate.parse('2026-12-12'),
            amountCents: 3150,
          ),
        ],
      );
      expect(record.amountCents, 3150);
      expect(record.allocations!.first.amountCents, 3150);
    });
  });

  group('Serialização round-trip', () {
    test('PaymentRecord completo', () {
      final original = PaymentRecord(
        id: 'tx-99',
        amountCents: 6300,
        method: PaymentMethod.pix,
        receiptPath: 'receipt_abc.jpg',
        receiptFileName: 'abc.jpg',
        notes: 'PIX 15/11',
        paymentDate: CivilDate.parse('2026-11-15'),
        payerId: 'mem-1',
        payerNameSnapshot: 'Nestor Gabriel',
        allocations: [
          PaymentAllocation(
            passengerId: 'p1',
            passengerNameSnapshot: 'Nestor Gabriel',
            dayId: 'day-1',
            eventDate: CivilDate.parse('2026-12-12'),
            amountCents: 3150,
          ),
          PaymentAllocation(
            passengerId: 'p2',
            passengerNameSnapshot: 'Creusa Reis',
            dayId: 'day-2',
            eventDate: CivilDate.parse('2026-12-13'),
            amountCents: 3150,
          ),
        ],
      );
      final json = original.toJson();
      final restored = PaymentRecord.fromJson(json);
      expect(restored.id, original.id);
      expect(restored.amountCents, 6300);
      expect(restored.method, PaymentMethod.pix);
      expect(restored.receiptPath, 'receipt_abc.jpg');
      expect(restored.receiptFileName, 'abc.jpg');
      expect(restored.notes, 'PIX 15/11');
      expect(restored.paymentDate!.value, '2026-11-15');
      expect(restored.payerId, 'mem-1');
      expect(restored.payerNameSnapshot, 'Nestor Gabriel');
      expect(restored.allocations, hasLength(2));
      expect(restored.allocations![1].passengerNameSnapshot, 'Creusa Reis');
      expect(restored.allocations![1].eventDate.value, '2026-12-13');
    });

    test('PaymentAllocation round-trip', () {
      final a = PaymentAllocation(
        passengerId: 'p9',
        passengerNameSnapshot: 'Maria',
        dayId: 'day-3',
        eventDate: CivilDate.parse('2026-10-18'),
        amountCents: 5000,
      );
      final restored = PaymentAllocation.fromJson(a.toJson());
      expect(restored.passengerId, 'p9');
      expect(restored.passengerNameSnapshot, 'Maria');
      expect(restored.dayId, 'day-3');
      expect(restored.eventDate.value, '2026-10-18');
      expect(restored.amountCents, 5000);
    });

    test('PassageGroup com registrationDate e comprovantes', () {
      final original = PassageGroup(
        id: 'pass-x',
        eventId: SeedData.eventId,
        buyerName: 'Ana Silva',
        passengerIds: const ['p1'],
        paidCents: 5000,
        paymentMethod: PaymentMethod.pix,
        receiptNotes: const ['nota'],
        createdAt: DateTime(2026, 10, 8, 10, 30),
        registrationDate: CivilDate.parse('2026-10-07'),
        paymentRecords: [
          PaymentRecord(
            id: 'pay-x',
            amountCents: 5000,
            method: PaymentMethod.pix,
            receiptPath: 'path/a.pdf',
            allocations: const [],
          ),
        ],
        receiptPaths: const ['path/a.pdf'],
      );
      final restored = PassageGroup.fromJson(
        jsonDecode(jsonEncode(original.toJson())) as Map<String, dynamic>,
      );
      expect(restored.registrationDate!.value, '2026-10-07');
      expect(restored.createdAt, original.createdAt);
      expect(restored.paidCents, 5000);
      expect(restored.paymentMethod, PaymentMethod.pix);
      expect(restored.receiptPaths, ['path/a.pdf']);
      expect(restored.paymentRecords.first.receiptPath, 'path/a.pdf');
      expect(restored.paymentRecords.first.hasExplicitEmptyAllocations, isTrue);
    });
  });

  group('Compatibilidade legada', () {
    test('passagem antiga sem registrationDate', () {
      final json = {
        'id': 'old-1',
        'eventId': SeedData.eventId,
        'buyerName': 'Legado',
        'passengerIds': ['p1'],
        'paidCents': 8000,
        'paymentMethod': 'pix',
        'receiptNotes': <String>[],
        'createdAt': '2026-09-01T12:00:00.000',
        'deadlineBypass': false,
        'paymentRecords': <Map<String, dynamic>>[],
      };
      final g = PassageGroup.fromJson(json);
      expect(g.registrationDate, isNull);
      expect(g.paidCents, 8000);
      expect(g.paymentRecords, isEmpty);
    });

    test('PaymentRecord sem paymentDate, pagador e alocações', () {
      final json = {
        'amountCents': 15000,
        'method': 'pix',
        'notes': 'PIX antigo',
      };
      final r = PaymentRecord.fromJson(json);
      expect(r.paymentDate, isNull);
      expect(r.payerId, isNull);
      expect(r.payerNameSnapshot, isNull);
      expect(r.id, isNull);
      expect(r.hasUnknownAllocations, isTrue);
      expect(r.allocations, isNull);
      expect(r.unallocatedCents, 15000);
      expect(r.toJson().containsKey('allocations'), isFalse);
      expect(r.toJson().containsKey('paymentDate'), isFalse);
    });

    test('lista vazia de alocações ≠ legado desconhecido', () {
      final novo = PaymentRecord(
        amountCents: 1000,
        method: PaymentMethod.cash,
        allocations: const [],
      );
      final json = novo.toJson();
      expect(json.containsKey('allocations'), isTrue);
      expect(json['allocations'], isEmpty);
      final restored = PaymentRecord.fromJson(json);
      expect(restored.hasExplicitEmptyAllocations, isTrue);
      expect(restored.hasUnknownAllocations, isFalse);
    });

    test(
      'paidCents e unknownCents preservados no store após hydrate',
      () async {
        SharedPreferences.setMockInitialValues({});
        final store = LocalAppStore();
        store.signIn(name: 'Carlos', role: UserRole.coordinator);
        final beforeMethod = store.financeSummaryByMethod(SeedData.eventId);
        final beforePaid = store.financeSummary(SeedData.eventId).paidCents;
        await store.flushPersist();

        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString('sct_local_state_v3')!;
        expect(raw, isNotEmpty);

        final reloaded = LocalAppStore();
        await reloaded.hydrate();
        final afterMethod = reloaded.financeSummaryByMethod(SeedData.eventId);
        expect(reloaded.financeSummary(SeedData.eventId).paidCents, beforePaid);
        expect(afterMethod.pixCents, beforeMethod.pixCents);
        expect(afterMethod.cashCents, beforeMethod.cashCents);
        expect(afterMethod.unknownCents, beforeMethod.unknownCents);

        final pass1 = reloaded.passageById('pass-1')!;
        expect(pass1.registrationDate, isNull);
        expect(pass1.paymentRecords, isNotEmpty);
        expect(pass1.paymentRecords.first.paymentDate, isNull);
        expect(pass1.paymentRecords.first.hasUnknownAllocations, isTrue);
        expect(pass1.paidCents, 15000);
      },
    );

    test(
      'JSON pré-existente sem novos campos não inventa datas/alocações',
      () async {
        final legacyPayload = {
          'user': {
            'id': 'local-user',
            'name': 'Carlos',
            'email': 'carlos@demo.local',
            'role': 'coordinator',
          },
          'events': [SeedData.demoEvent.toJson()],
          'days': SeedData.days.map((d) => d.toJson()).toList(),
          'vehicles': SeedData.vehicles.map((v) => v.toJson()).toList(),
          'passengers': SeedData.passengers.map((p) => p.toJson()).toList(),
          'allocations': SeedData.allocations.map((a) => a.toJson()).toList(),
          'passages': [
            {
              'id': 'legacy-pass',
              'eventId': SeedData.eventId,
              'buyerName': 'Comprador Antigo',
              'passengerIds': ['p1'],
              'paidCents': 9900,
              'paymentMethod': 'cash',
              'receiptNotes': ['dinheiro'],
              'createdAt': '2026-08-01T09:00:00.000',
              'deadlineBypass': false,
              'paymentRecords': [
                {'amountCents': 9900, 'method': 'cash'},
              ],
            },
          ],
          'checkIns': <Map<String, dynamic>>[],
          'people': <Map<String, dynamic>>[],
          'activity': <Map<String, dynamic>>[],
          'eventStaff': <String, dynamic>{},
        };
        SharedPreferences.setMockInitialValues({
          'sct_local_state_v3': jsonEncode(legacyPayload),
        });
        final store = LocalAppStore();
        await store.hydrate();
        final p = store.passageById('legacy-pass')!;
        expect(p.paidCents, 9900);
        expect(p.registrationDate, isNull);
        expect(p.paymentRecords, hasLength(1));
        expect(p.paymentRecords.first.paymentDate, isNull);
        expect(p.paymentRecords.first.payerNameSnapshot, isNull);
        expect(p.paymentRecords.first.hasUnknownAllocations, isTrue);
        expect(p.paymentRecords.first.allocations, isNull);
      },
    );
  });

  group('Persistência LocalAppStore com modelo novo', () {
    test('salva e recupera registrationDate e alocações', () async {
      SharedPreferences.setMockInitialValues({});
      final store = LocalAppStore();
      store.signIn(name: 'Carlos', role: UserRole.coordinator);

      final created = store.createPassage(
        eventId: SeedData.eventId,
        buyerName: 'Novo Pagador',
        paidCents: 6300,
        method: PaymentMethod.pix,
        passengers: [
          PassengerDraft(
            name: 'Nestor Gabriel',
            category: PassengerCategory.adult,
            dayIds: ['day-1'],
          ),
          PassengerDraft(
            name: 'Creusa Reis',
            category: PassengerCategory.adult,
            dayIds: ['day-2'],
          ),
        ],
        confirmBypass: true,
      );
      expect(created.ok, isTrue);

      final passage = store
          .passagesForEvent(SeedData.eventId)
          .firstWhere((p) => p.buyerName == 'Novo Pagador');
      expect(passage.registrationDate, isNull); // Etapa B informa a data
      expect(passage.paymentRecords, hasLength(1));
      expect(passage.paymentRecords.first.id, isNotNull);
      expect(passage.paymentRecords.first.payerNameSnapshot, 'Novo Pagador');
      expect(passage.paymentRecords.first.hasExplicitEmptyAllocations, isTrue);

      final withAlloc = passage.copyWith(
        registrationDate: CivilDate.parse('2026-11-14'),
        paymentRecords: [
          PaymentRecord(
            id: passage.paymentRecords.first.id,
            amountCents: 6300,
            method: PaymentMethod.pix,
            paymentDate: CivilDate.parse('2026-11-14'),
            payerNameSnapshot: 'Novo Pagador',
            allocations: [
              PaymentAllocation(
                passengerId: passage.passengerIds[0],
                passengerNameSnapshot: 'Nestor Gabriel',
                dayId: 'day-1',
                eventDate: CivilDate.parse('2026-10-16'),
                amountCents: 3150,
              ),
              PaymentAllocation(
                passengerId: passage.passengerIds[1],
                passengerNameSnapshot: 'Creusa Reis',
                dayId: 'day-2',
                eventDate: CivilDate.parse('2026-10-17'),
                amountCents: 3150,
              ),
            ],
          ),
        ],
      );
      await store.flushPersist();
      final prefs = await SharedPreferences.getInstance();
      final map =
          jsonDecode(prefs.getString('sct_local_state_v3')!)
              as Map<String, dynamic>;
      final passages = (map['passages'] as List).cast<Map<String, dynamic>>();
      final pi = passages.indexWhere((p) => p['id'] == passage.id);
      passages[pi] = withAlloc.toJson();
      map['passages'] = passages;
      await prefs.setString('sct_local_state_v3', jsonEncode(map));

      final reloaded = LocalAppStore();
      await reloaded.hydrate();
      final got = reloaded.passageById(passage.id)!;
      expect(got.paidCents, 6300);
      expect(got.registrationDate!.value, '2026-11-14');
      expect(got.paymentRecords.first.paymentDate!.value, '2026-11-14');
      expect(got.paymentRecords.first.allocations, hasLength(2));
      expect(got.paymentRecords.first.allocatedCents, 6300);
      expect(got.paymentRecords.first.unallocatedCents, 0);
      expect(
        reloaded.financeSummary(SeedData.eventId).paidCents,
        store.financeSummary(SeedData.eventId).paidCents,
      );
    });

    test('createPassage gera id e allocations explícitas vazias', () {
      final store = LocalAppStore();
      store.signIn(name: 'Carlos', role: UserRole.coordinator);
      store.createPassage(
        eventId: SeedData.eventId,
        buyerName: 'Teste ID',
        paidCents: 1000,
        method: PaymentMethod.cash,
        passengers: [
          PassengerDraft(
            name: 'Pax',
            category: PassengerCategory.adult,
            dayIds: ['day-1'],
          ),
        ],
        confirmBypass: true,
      );
      final p = store
          .passagesForEvent(SeedData.eventId)
          .firstWhere((e) => e.buyerName == 'Teste ID');
      expect(p.paymentRecords.first.id, isNotEmpty);
      expect(p.paymentRecords.first.hasExplicitEmptyAllocations, isTrue);
      expect(p.paymentRecords.first.paymentDate, isNull);
    });
  });
}
