import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/core/services/receipt_storage_service.dart';
import 'package:transport_logistics/core/utils/passage_deletion_impact.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/repositories/supabase_passages_repository.dart';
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

  ({String passageId, String aId, String bId}) createDeletablePassage(
    LocalAppStore store, {
    int paidCents = 0,
    List<PaymentAllocationSpec>? allocations,
    String? receiptPath,
  }) {
    final before = store
        .passagesForEvent(SeedData.eventId)
        .map((p) => p.id)
        .toSet();
    final result = store.createPassage(
      eventId: SeedData.eventId,
      buyerName: 'Comprador E3',
      paidCents: paidCents,
      method: PaymentMethod.pix,
      passengers: const [
        PassengerDraft(
          name: 'Nestor E3',
          category: PassengerCategory.adult,
          dayIds: ['day-1'],
        ),
        PassengerDraft(
          name: 'Creusa E3',
          category: PassengerCategory.adult,
          dayIds: ['day-1'],
        ),
      ],
      paymentAllocations: allocations,
      receiptPath: receiptPath,
      receiptPaths: receiptPath == null ? const [] : [receiptPath],
      payerNameSnapshot: 'Comprador E3',
      paymentDate: CivilDate.parse('2026-10-08'),
      confirmBypass: true,
    );
    expect(result.ok, isTrue);
    final passage = store
        .passagesForEvent(SeedData.eventId)
        .firstWhere((p) => !before.contains(p.id));
    return (
      passageId: passage.id,
      aId: passage.passengerIds[0],
      bId: passage.passengerIds[1],
    );
  }

  group('análise pura', () {
    test('bloqueia alocação ativa, capitão e ajudante', () {
      final passenger = Passenger(
        id: 'px',
        eventId: SeedData.eventId,
        passageId: 'pg',
        name: 'X',
        category: PassengerCategory.adult,
        dayIds: const ['day-1'],
      );
      final passage = PassageGroup(
        id: 'pg',
        eventId: SeedData.eventId,
        buyerName: 'X',
        passengerIds: const ['px'],
        paidCents: 0,
        createdAt: DateTime(2026, 1, 1),
      );
      final event = SeedData.demoEvent;
      final vehicle = SeedData.vehicles.first.copyWith(
        captainPassengerId: 'px',
        helperPassengerId: null,
      );

      final withAlloc = describePassageDeletionImpact(
        passage: passage,
        event: event,
        expectedCents: 5000,
        passengers: [passenger],
        allocations: [
          const Allocation(
            id: 'ax',
            passengerId: 'px',
            vehicleId: 'bus-1',
            dayId: 'day-1',
            position: 1,
          ),
        ],
        vehicles: [vehicle],
        dayLabelsById: const {'day-1': 'Sexta'},
        checkIns: const [],
      );
      expect(withAlloc.canDelete, isFalse);
      expect(
        withAlloc.blocks,
        containsAll([
          PassageDeletionBlockReason.activeVehicleAllocation,
          PassageDeletionBlockReason.captainRole,
        ]),
      );
    });

    test('bloqueia divergência paidCents vs soma de records', () {
      final passenger = Passenger(
        id: 'px',
        eventId: SeedData.eventId,
        passageId: 'pg',
        name: 'X',
        category: PassengerCategory.adult,
        dayIds: const ['day-1'],
      );
      final passage = PassageGroup(
        id: 'pg',
        eventId: SeedData.eventId,
        buyerName: 'X',
        passengerIds: const ['px'],
        paidCents: 10000,
        createdAt: DateTime(2026, 1, 1),
        paymentRecords: [
          PaymentRecord(amountCents: 5000, method: PaymentMethod.pix),
        ],
      );
      final impact = describePassageDeletionImpact(
        passage: passage,
        event: SeedData.demoEvent,
        expectedCents: 5000,
        passengers: [passenger],
        allocations: const [],
        vehicles: const [],
        dayLabelsById: const {},
        checkIns: const [],
      );
      expect(impact.canDelete, isFalse);
      expect(
        impact.blocks,
        contains(PassageDeletionBlockReason.unresolvedFinancialReference),
      );
    });
  });

  group('bloqueios no store', () {
    test('bloqueia por alocação ativa', () {
      final store = signedStore();
      final impact = store.describePassageDeletionImpact(passageId: 'pass-1');
      expect(impact!.canDelete, isFalse);
      expect(
        impact.blocks,
        contains(PassageDeletionBlockReason.activeVehicleAllocation),
      );
      expect(store.deletePassage(passageId: 'pass-1').result.ok, isFalse);
      expect(store.passageById('pass-1'), isNotNull);
    });

    test('bloqueia por capitão', () {
      final store = signedStore();
      final created = createDeletablePassage(store);
      expect(
        store
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: 'bus-2',
              captainPassengerId: created.aId,
            )
            .ok,
        isTrue,
      );
      final impact = store.describePassageDeletionImpact(
        passageId: created.passageId,
      );
      expect(impact!.canDelete, isFalse);
      expect(impact.blocks, contains(PassageDeletionBlockReason.captainRole));
    });

    test('bloqueia por ajudante', () {
      final store = signedStore();
      final created = createDeletablePassage(store);
      expect(
        store
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: 'bus-2',
              helperPassengerId: created.bId,
            )
            .ok,
        isTrue,
      );
      final impact = store.describePassageDeletionImpact(
        passageId: created.passageId,
      );
      expect(impact!.canDelete, isFalse);
      expect(impact.blocks, contains(PassageDeletionBlockReason.helperRole));
    });
  });

  group('exclusão válida', () {
    test('remove passagem sem vínculos e preserva evento e demais', () {
      final store = signedStore();
      final created = createDeletablePassage(store);
      final eventBefore = store.eventById(SeedData.eventId)!;
      final otherIds = store
          .passagesForEvent(SeedData.eventId)
          .where((p) => p.id != created.passageId)
          .map((p) => p.id)
          .toSet();
      final financeBefore = store.financeSummary(SeedData.eventId);

      final impact = store.describePassageDeletionImpact(
        passageId: created.passageId,
      );
      expect(impact!.canDelete, isTrue);

      final outcome = store.deletePassage(passageId: created.passageId);
      expect(outcome.result.ok, isTrue);
      expect(store.passageById(created.passageId), isNull);
      expect(store.passengerById(created.aId), isNull);
      expect(store.passengerById(created.bId), isNull);
      expect(store.eventById(SeedData.eventId)!.id, eventBefore.id);
      expect(
        store.passagesForEvent(SeedData.eventId).map((p) => p.id).toSet(),
        otherIds,
      );

      final financeAfter = store.financeSummary(SeedData.eventId);
      expect(financeAfter.paidCents, financeBefore.paidCents);
      expect(financeAfter.expectedCents, lessThan(financeBefore.expectedCents));
    });

    test('remove pagamentos dos totais e preserva outras passagens', () {
      final store = signedStore();
      final created = createDeletablePassage(
        store,
        paidCents: 10000,
        allocations: const [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: 'day-1',
            amountCents: 5000,
          ),
          PaymentAllocationSpec(
            passengerDraftIndex: 1,
            dayId: 'day-1',
            amountCents: 5000,
          ),
        ],
      );
      final otherPaidBefore = {
        for (final p in store.passagesForEvent(SeedData.eventId))
          if (p.id != created.passageId) p.id: p.paidCents,
      };
      final financeBefore = store.financeSummary(SeedData.eventId);
      final deletedPaid = store.passageById(created.passageId)!.paidCents;
      expect(deletedPaid, 10000);

      final outcome = store.deletePassage(passageId: created.passageId);
      expect(outcome.result.ok, isTrue);

      final financeAfter = store.financeSummary(SeedData.eventId);
      expect(financeAfter.paidCents, financeBefore.paidCents - deletedPaid);

      for (final entry in otherPaidBefore.entries) {
        expect(store.passageById(entry.key)!.paidCents, entry.value);
      }
      // Sem dupla subtração: paid do evento == soma das passagens restantes.
      final sumPaid = store
          .passagesForEvent(SeedData.eventId)
          .fold<int>(0, (s, p) => s + p.paidCents);
      expect(financeAfter.paidCents, sumPaid);
    });

    test('limpa alocações inativas e check-ins; não deixa órfãos', () {
      final store = signedStore();
      final created = createDeletablePassage(store);
      final fare = store.eventById(SeedData.eventId)!.dailyFareCents;
      expect(
        store
            .addPayment(
              passageId: created.passageId,
              extraCents: fare,
              method: PaymentMethod.pix,
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerId: created.aId,
                  dayId: 'day-1',
                  amountCents: fare,
                ),
              ],
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .allocate(
              passengerId: created.aId,
              vehicleId: 'car-1',
              dayId: 'day-1',
            )
            .ok,
        isTrue,
      );
      final allocationId = store
          .allocationsForEvent(SeedData.eventId, activeOnly: false)
          .firstWhere((a) => a.passengerId == created.aId)
          .id;
      expect(store.performCheckIn(allocationId, 'OUTBOUND').ok, isTrue);
      expect(store.markDesisted(allocationId: allocationId).ok, isTrue);

      final impact = store.describePassageDeletionImpact(
        passageId: created.passageId,
      );
      expect(impact!.canDelete, isTrue);
      expect(impact.relatedCheckInCount, 1);

      expect(
        store.deletePassage(passageId: created.passageId).result.ok,
        isTrue,
      );
      expect(
        store
            .allocationsForEvent(SeedData.eventId, activeOnly: false)
            .where(
              (a) =>
                  a.passengerId == created.aId || a.passengerId == created.bId,
            ),
        isEmpty,
      );
      expect(store.hasCheckIn(allocationId, 'OUTBOUND'), isFalse);
    });

    test('protege comprovante compartilhado', () {
      final store = signedStore();
      const shared = 'comum/e3_shared.pdf';
      store.updatePassage(
        passageId: 'pass-3',
        eventId: SeedData.eventId,
        buyerName: 'Daniel Oliveira',
        method: PaymentMethod.pix,
        passengers: [
          PassengerDraft(
            id: 'p4',
            name: 'Daniel Oliveira',
            category: PassengerCategory.adult,
            dayIds: const ['day-1'],
          ),
        ],
        receiptPaths: const [shared],
      );
      // Desiste alocação ativa de p4 para permitir exclusão da passagem criada.
      final created = createDeletablePassage(
        store,
        paidCents: 5000,
        allocations: const [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: 'day-1',
            amountCents: 5000,
          ),
        ],
        receiptPath: shared,
      );

      final outcome = store.deletePassage(passageId: created.passageId);
      expect(outcome.result.ok, isTrue);
      expect(outcome.orphanReceiptCandidates, contains(shared));
      expect(store.isReceiptPathReferenced(shared), isTrue);
    });

    test(
      'falha física após exclusão lógica mantém dados e lista pendência',
      () async {
        final store = signedStore();
        final dir = await Directory.systemTemp.createTemp('sct_e3_');
        final file = File('${dir.path}${Platform.pathSeparator}locked_e3.jpg');
        await file.writeAsBytes(const [1, 2, 3]);
        addTearDown(() async {
          try {
            if (Platform.isWindows) {
              await Process.run('attrib', ['-R', file.path]);
            }
            if (await dir.exists()) await dir.delete(recursive: true);
          } catch (_) {}
        });
        if (Platform.isWindows) {
          expect((await Process.run('attrib', ['+R', file.path])).exitCode, 0);
        } else {
          expect((await Process.run('chmod', ['444', file.path])).exitCode, 0);
        }

        final created = createDeletablePassage(
          store,
          paidCents: 5000,
          allocations: const [
            PaymentAllocationSpec(
              passengerDraftIndex: 0,
              dayId: 'day-1',
              amountCents: 5000,
            ),
          ],
          receiptPath: file.path,
        );

        final outcome = store.deletePassage(passageId: created.passageId);
        expect(outcome.result.ok, isTrue);
        expect(store.passageById(created.passageId), isNull);
        expect(store.isReceiptPathReferenced(file.path), isFalse);

        final failed = <String>[];
        for (final path in outcome.orphanReceiptCandidates) {
          if (store.isReceiptPathReferenced(path)) continue;
          try {
            await ReceiptStorageService.deleteReceipt(path);
          } catch (_) {
            failed.add(path.split(RegExp(r'[\\/]')).last);
          }
        }
        expect(failed, isNotEmpty);
        expect(await file.exists(), isTrue);
      },
    );

    test(
      'falha de persistência restaura passagem, passageiros e alocações',
      () async {
        final store = signedStore();
        await store.flushPersist();
        final created = createDeletablePassage(store);
        final fare = store.eventById(SeedData.eventId)!.dailyFareCents;
        expect(
          store
              .addPayment(
                passageId: created.passageId,
                extraCents: fare,
                method: PaymentMethod.pix,
                paymentAllocations: [
                  PaymentAllocationSpec(
                    passengerId: created.bId,
                    dayId: 'day-1',
                    amountCents: fare,
                  ),
                ],
              )
              .ok,
          isTrue,
        );
        expect(
          store
              .allocate(
                passengerId: created.bId,
                vehicleId: 'car-1',
                dayId: 'day-1',
              )
              .ok,
          isTrue,
        );
        final allocation = store
            .allocationsForEvent(SeedData.eventId, activeOnly: false)
            .firstWhere((a) => a.passengerId == created.bId);
        expect(store.markDesisted(allocationId: allocation.id).ok, isTrue);
        await store.flushPersist();

        final passageBefore = store.passageById(created.passageId)!;
        final passengersBefore = passageBefore.passengerIds
            .map(store.passengerById)
            .whereType<Passenger>()
            .toList();
        final allocationsBefore = [
          store
              .allocationsForEvent(SeedData.eventId, activeOnly: false)
              .firstWhere((a) => a.id == allocation.id),
        ];

        store.failNextPersist = true;
        final outcome = store.deletePassage(passageId: created.passageId);
        expect(outcome.result.ok, isTrue);
        expect(store.passageById(created.passageId), isNull);

        await store.flushPersist();
        expect(store.lastPersistError, isNotNull);

        store.restoreDeletedPassageInMemory(
          passage: passageBefore,
          passengersSnapshot: passengersBefore,
          allocationsToRestore: allocationsBefore,
        );

        expect(store.passageById(created.passageId), isNotNull);
        expect(store.passengerById(created.aId), isNotNull);
        expect(store.passengerById(created.bId), isNotNull);
        expect(
          store
              .allocationsForEvent(SeedData.eventId, activeOnly: false)
              .any((a) => a.id == allocation.id),
          isTrue,
        );
      },
    );
  });

  group('Supabase', () {
    test('bloqueia exclusão remota sem simular sucesso', () async {
      final repo = SupabasePassagesRepository(
        SupabaseClient('https://example.supabase.co', 'public-anon-key'),
      );
      final outcome = await repo.deletePassage(passageId: 'x');
      expect(outcome.result.ok, isFalse);
      expect(outcome.result.message, contains('modo remoto'));
      expect(outcome.orphanReceiptCandidates, isEmpty);
    });
  });
}
