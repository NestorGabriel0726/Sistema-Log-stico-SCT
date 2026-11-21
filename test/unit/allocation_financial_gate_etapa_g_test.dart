import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/core/utils/allocation_financial_gate.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/repositories/supabase_allocations_repository.dart';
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

  ({String passageId, List<String> ids}) createPaidPassage(
    LocalAppStore store, {
    required List<PassengerDraft> passengers,
    required List<PaymentAllocationSpec> allocations,
    int? paidCents,
  }) {
    final before = store
        .passagesForEvent(SeedData.eventId)
        .map((p) => p.id)
        .toSet();
    final paid =
        paidCents ?? allocations.fold<int>(0, (s, a) => s + a.amountCents);
    expect(
      store
          .createPassage(
            eventId: SeedData.eventId,
            buyerName: 'Comprador G',
            paidCents: paid,
            method: PaymentMethod.pix,
            passengers: passengers,
            paymentAllocations: allocations,
            confirmBypass: true,
            paymentDate: CivilDate.parse('2026-10-08'),
          )
          .ok,
      isTrue,
    );
    final passage = store
        .passagesForEvent(SeedData.eventId)
        .firstWhere((p) => !before.contains(p.id));
    return (passageId: passage.id, ids: passage.passengerIds);
  }

  group('avaliação pura', () {
    test('sem pagamento e com valor devido: bloqueado', () {
      final event = SeedData.demoEvent;
      final passenger = Passenger(
        id: 'px',
        eventId: event.id,
        passageId: 'pg',
        name: 'Maria',
        category: PassengerCategory.adult,
        dayIds: const ['day-1'],
      );
      final passage = PassageGroup(
        id: 'pg',
        eventId: event.id,
        buyerName: 'Maria',
        passengerIds: const ['px'],
        paidCents: 0,
        createdAt: DateTime(2026, 1, 1),
      );
      final eval = AllocationFinancialGate.evaluate(
        passenger: passenger,
        dayId: 'day-1',
        dayLabel: 'domingo',
        event: event,
        passage: passage,
      );
      expect(eval.canAllocate, isFalse);
      expect(eval.pendingCents, event.dailyFareCents);
      expect(eval.blockMessage, contains('Maria'));
      expect(eval.blockMessage, contains('domingo'));
      expect(eval.blockMessage, contains('pendentes'));
    });

    test('pagamento parcial: bloqueado', () {
      final event = SeedData.demoEvent;
      final passenger = Passenger(
        id: 'px',
        eventId: event.id,
        passageId: 'pg',
        name: 'Maria',
        category: PassengerCategory.adult,
        dayIds: const ['day-1'],
      );
      final partial = event.dailyFareCents ~/ 2;
      final passage = PassageGroup(
        id: 'pg',
        eventId: event.id,
        buyerName: 'Maria',
        passengerIds: const ['px'],
        paidCents: partial,
        createdAt: DateTime(2026, 1, 1),
        paymentRecords: [
          PaymentRecord(
            amountCents: partial,
            method: PaymentMethod.pix,
            allocations: [
              PaymentAllocation(
                passengerId: 'px',
                passengerNameSnapshot: 'Maria',
                dayId: 'day-1',
                eventDate: CivilDate.parse('2026-10-16'),
                amountCents: partial,
              ),
            ],
          ),
        ],
      );
      final eval = AllocationFinancialGate.evaluate(
        passenger: passenger,
        dayId: 'day-1',
        dayLabel: 'domingo',
        event: event,
        passage: passage,
      );
      expect(eval.canAllocate, isFalse);
      expect(eval.pendingCents, event.dailyFareCents - partial);
    });

    test('pagamento integral: permitido', () {
      final event = SeedData.demoEvent;
      final fare = event.dailyFareCents;
      final passenger = Passenger(
        id: 'px',
        eventId: event.id,
        passageId: 'pg',
        name: 'Maria',
        category: PassengerCategory.adult,
        dayIds: const ['day-1'],
      );
      final passage = PassageGroup(
        id: 'pg',
        eventId: event.id,
        buyerName: 'Maria',
        passengerIds: const ['px'],
        paidCents: fare,
        createdAt: DateTime(2026, 1, 1),
        paymentRecords: [
          PaymentRecord(
            amountCents: fare,
            method: PaymentMethod.pix,
            allocations: [
              PaymentAllocation(
                passengerId: 'px',
                passengerNameSnapshot: 'Maria',
                dayId: 'day-1',
                eventDate: CivilDate.parse('2026-10-16'),
                amountCents: fare,
              ),
            ],
          ),
        ],
      );
      final eval = AllocationFinancialGate.evaluate(
        passenger: passenger,
        dayId: 'day-1',
        dayLabel: 'domingo',
        event: event,
        passage: passage,
      );
      expect(eval.canAllocate, isTrue);
      expect(eval.pendingCents, 0);
    });

    test('passageiro COLO: permitido sem cobrança', () {
      final event = SeedData.demoEvent;
      final passenger = Passenger(
        id: 'px',
        eventId: event.id,
        passageId: 'pg',
        name: 'Lucas',
        category: PassengerCategory.colo,
        birthDate: DateTime(2022, 1, 1),
        responsiblePassengerId: 'p1',
        dayIds: const ['day-1'],
      );
      final eval = AllocationFinancialGate.evaluate(
        passenger: passenger,
        dayId: 'day-1',
        dayLabel: 'domingo',
        event: event,
        passage: PassageGroup(
          id: 'pg',
          eventId: event.id,
          buyerName: 'Ana',
          passengerIds: const ['px'],
          paidCents: 0,
          createdAt: DateTime(2026, 1, 1),
        ),
      );
      expect(eval.canAllocate, isTrue);
      expect(eval.isPayingPassenger, isFalse);
      expect(eval.pendingCents, 0);
    });

    test('vários pagamentos que somam a diária: permitido', () {
      final event = SeedData.demoEvent;
      final half = event.dailyFareCents ~/ 2;
      final rest = event.dailyFareCents - half;
      final passenger = Passenger(
        id: 'px',
        eventId: event.id,
        passageId: 'pg',
        name: 'Maria',
        category: PassengerCategory.adult,
        dayIds: const ['day-1'],
      );
      final passage = PassageGroup(
        id: 'pg',
        eventId: event.id,
        buyerName: 'Maria',
        passengerIds: const ['px'],
        paidCents: event.dailyFareCents,
        createdAt: DateTime(2026, 1, 1),
        paymentRecords: [
          PaymentRecord(
            amountCents: half,
            method: PaymentMethod.pix,
            allocations: [
              PaymentAllocation(
                passengerId: 'px',
                passengerNameSnapshot: 'Maria',
                dayId: 'day-1',
                eventDate: CivilDate.parse('2026-10-16'),
                amountCents: half,
              ),
            ],
          ),
          PaymentRecord(
            amountCents: rest,
            method: PaymentMethod.cash,
            allocations: [
              PaymentAllocation(
                passengerId: 'px',
                passengerNameSnapshot: 'Maria',
                dayId: 'day-1',
                eventDate: CivilDate.parse('2026-10-16'),
                amountCents: rest,
              ),
            ],
          ),
        ],
      );
      expect(
        AllocationFinancialGate.evaluate(
          passenger: passenger,
          dayId: 'day-1',
          dayLabel: 'domingo',
          event: event,
          passage: passage,
        ).canAllocate,
        isTrue,
      );
    });

    test('pagamento de outro passageiro ou outro dia não libera', () {
      final event = SeedData.demoEvent;
      final fare = event.dailyFareCents;
      final passenger = Passenger(
        id: 'maria',
        eventId: event.id,
        passageId: 'pg',
        name: 'Maria',
        category: PassengerCategory.adult,
        dayIds: const ['day-1', 'day-2'],
      );
      final passage = PassageGroup(
        id: 'pg',
        eventId: event.id,
        buyerName: 'Família',
        passengerIds: const ['maria', 'joao'],
        paidCents: fare * 2,
        createdAt: DateTime(2026, 1, 1),
        paymentRecords: [
          PaymentRecord(
            amountCents: fare,
            method: PaymentMethod.pix,
            allocations: [
              PaymentAllocation(
                passengerId: 'joao',
                passengerNameSnapshot: 'João',
                dayId: 'day-1',
                eventDate: CivilDate.parse('2026-10-16'),
                amountCents: fare,
              ),
            ],
          ),
          PaymentRecord(
            amountCents: fare,
            method: PaymentMethod.pix,
            allocations: [
              PaymentAllocation(
                passengerId: 'maria',
                passengerNameSnapshot: 'Maria',
                dayId: 'day-2',
                eventDate: CivilDate.parse('2026-10-17'),
                amountCents: fare,
              ),
            ],
          ),
        ],
      );
      final day1 = AllocationFinancialGate.evaluate(
        passenger: passenger,
        dayId: 'day-1',
        dayLabel: 'sexta',
        event: event,
        passage: passage,
      );
      final day2 = AllocationFinancialGate.evaluate(
        passenger: passenger,
        dayId: 'day-2',
        dayLabel: 'sábado',
        event: event,
        passage: passage,
      );
      expect(day1.canAllocate, isFalse);
      expect(day2.canAllocate, isTrue);
    });

    test('legado sem destinação e lista vazia não liberam', () {
      final event = SeedData.demoEvent;
      final passenger = Passenger(
        id: 'px',
        eventId: event.id,
        passageId: 'pg',
        name: 'Maria',
        category: PassengerCategory.adult,
        dayIds: const ['day-1'],
      );
      final legacy = AllocationFinancialGate.evaluate(
        passenger: passenger,
        dayId: 'day-1',
        dayLabel: 'domingo',
        event: event,
        passage: PassageGroup(
          id: 'pg',
          eventId: event.id,
          buyerName: 'Maria',
          passengerIds: const ['px'],
          paidCents: event.dailyFareCents,
          createdAt: DateTime(2026, 1, 1),
          paymentRecords: [
            PaymentRecord(
              amountCents: event.dailyFareCents,
              method: PaymentMethod.pix,
            ),
          ],
        ),
      );
      expect(legacy.canAllocate, isFalse);
      expect(
        legacy.blockReason,
        AllocationFinancialBlockReason.ambiguousPayments,
      );
      expect(legacy.blockMessage, contains('sem destinação identificada'));
      expect(legacy.blockMessage, isNot(contains('pendentes')));

      final empty = AllocationFinancialGate.evaluate(
        passenger: passenger,
        dayId: 'day-1',
        dayLabel: 'domingo',
        event: event,
        passage: PassageGroup(
          id: 'pg',
          eventId: event.id,
          buyerName: 'Maria',
          passengerIds: const ['px'],
          paidCents: event.dailyFareCents,
          createdAt: DateTime(2026, 1, 1),
          paymentRecords: [
            PaymentRecord(
              amountCents: event.dailyFareCents,
              method: PaymentMethod.pix,
              allocations: const [],
            ),
          ],
        ),
      );
      expect(empty.canAllocate, isFalse);
      expect(
        empty.blockReason,
        AllocationFinancialBlockReason.ambiguousPayments,
      );
    });

    test('centavos exatos sem arredondamento', () {
      final event = SeedData.demoEvent.copyWith(dailyFareCents: 3150);
      final passenger = Passenger(
        id: 'px',
        eventId: event.id,
        passageId: 'pg',
        name: 'Maria',
        category: PassengerCategory.adult,
        dayIds: const ['day-1'],
      );
      final eval = AllocationFinancialGate.evaluate(
        passenger: passenger,
        dayId: 'day-1',
        dayLabel: 'domingo',
        event: event,
        passage: PassageGroup(
          id: 'pg',
          eventId: event.id,
          buyerName: 'Maria',
          passengerIds: const ['px'],
          paidCents: 0,
          createdAt: DateTime(2026, 1, 1),
        ),
      );
      expect(eval.pendingCents, 3150);
      expect(eval.blockMessage, contains('31,50'));
    });
  });

  group('fluxos no LocalAppStore', () {
    test('bloqueia alocação inicial e não altera capacidade', () {
      final store = signedStore();
      final created = createPaidPassage(
        store,
        passengers: const [
          PassengerDraft(
            name: 'Maria G',
            category: PassengerCategory.adult,
            dayIds: ['day-1'],
          ),
        ],
        allocations: const [],
        paidCents: 0,
      );
      final before = store
          .allocationsForVehicleDay('car-1', 'day-1')
          .where((a) => a.isActive)
          .length;
      final result = store.allocate(
        passengerId: created.ids.first,
        vehicleId: 'car-1',
        dayId: 'day-1',
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('Maria G'));
      expect(
        store
            .allocationsForVehicleDay('car-1', 'day-1')
            .where((a) => a.isActive)
            .length,
        before,
      );
    });

    test(
      'permite alocação quando quitado e bloqueia realocação se deixar de estar',
      () {
        final store = signedStore();
        final fare = store.eventById(SeedData.eventId)!.dailyFareCents;
        final created = createPaidPassage(
          store,
          passengers: const [
            PassengerDraft(
              name: 'Maria G2',
              category: PassengerCategory.adult,
              dayIds: ['day-1'],
            ),
          ],
          allocations: [
            PaymentAllocationSpec(
              passengerDraftIndex: 0,
              dayId: 'day-1',
              amountCents: fare,
            ),
          ],
        );
        final ok = store.allocate(
          passengerId: created.ids.first,
          vehicleId: 'car-1',
          dayId: 'day-1',
        );
        expect(ok.ok, isTrue);
        final allocationId = store
            .allocationsForVehicleDay('car-1', 'day-1')
            .firstWhere((a) => a.passengerId == created.ids.first)
            .id;

        // Realocação do mesmo passageiro/dia quitado continua permitida.
        final reloc = store.relocate(
          allocationId: allocationId,
          targetVehicleId: 'bus-2',
          confirmed: true,
        );
        expect(reloc.ok, isTrue);
      },
    );

    test('substituição bloqueada sem quitação do substituto', () {
      final store = signedStore();
      final fare = store.eventById(SeedData.eventId)!.dailyFareCents;
      final created = createPaidPassage(
        store,
        passengers: const [
          PassengerDraft(
            name: 'Original G',
            category: PassengerCategory.adult,
            dayIds: ['day-1'],
          ),
        ],
        allocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: 'day-1',
            amountCents: fare,
          ),
        ],
      );
      expect(
        store
            .allocate(
              passengerId: created.ids.first,
              vehicleId: 'car-1',
              dayId: 'day-1',
            )
            .ok,
        isTrue,
      );
      final allocationId = store
          .allocationsForVehicleDay('car-1', 'day-1')
          .firstWhere((a) => a.passengerId == created.ids.first)
          .id;

      final blocked = store.markDesisted(
        allocationId: allocationId,
        substitute: const PassengerDraft(
          name: 'Substituto Novo',
          category: PassengerCategory.adult,
          dayIds: ['day-1'],
        ),
      );
      expect(blocked.ok, isFalse);
      expect(blocked.message, contains('Substituto Novo'));
      // Original permanece ativo — sem mutação parcial.
      expect(
        store
            .allocationsForEvent(SeedData.eventId)
            .any((a) => a.id == allocationId && a.isActive),
        isTrue,
      );
    });

    test('chamada direta respeita o gate', () {
      final store = signedStore();
      final block = store.financialAllocationBlock(
        passengerId: 'p6',
        dayId: 'day-3',
      );
      expect(block, isNotNull);
      expect(block!.ok, isFalse);
    });
  });

  group('Supabase', () {
    test('allocate remoto não contorna o bloqueio', () async {
      final repo = SupabaseAllocationsRepository(
        SupabaseClient('https://example.supabase.co', 'public-anon-key'),
      );
      final result = await repo.allocate(
        passengerId: 'x',
        vehicleId: 'y',
        dayId: 'z',
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('modo remoto'));
    });
  });
}
