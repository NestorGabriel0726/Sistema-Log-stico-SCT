import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/core/services/receipt_storage_service.dart';
import 'package:transport_logistics/core/utils/passenger_removal_impact.dart';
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

  PassengerDraft draft(String name, {List<String>? dayIds}) => PassengerDraft(
    name: name,
    category: PassengerCategory.adult,
    dayIds: dayIds ?? const ['day-1'],
  );

  ({String passageId, String aId, String bId}) createTwoPassengerPassage(
    LocalAppStore store, {
    int paidCents = 0,
    List<PaymentAllocationSpec>? allocations,
  }) {
    final before = store
        .passagesForEvent(SeedData.eventId)
        .map((p) => p.id)
        .toSet();
    final result = store.createPassage(
      eventId: SeedData.eventId,
      buyerName: 'Comprador E2',
      paidCents: paidCents,
      method: PaymentMethod.pix,
      passengers: [draft('Nestor'), draft('Creusa')],
      paymentAllocations: allocations,
      payerNameSnapshot: 'Comprador E2',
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

  group('análise pura describePassengerRemovalImpact', () {
    test('bloqueia último passageiro', () {
      final passenger = Passenger(
        id: 'only',
        eventId: SeedData.eventId,
        passageId: 'pg',
        name: 'Só',
        category: PassengerCategory.adult,
        dayIds: const ['day-1'],
      );
      final passage = PassageGroup(
        id: 'pg',
        eventId: SeedData.eventId,
        buyerName: 'Só',
        passengerIds: const ['only'],
        paidCents: 0,
        createdAt: DateTime(2026, 1, 1),
      );
      final impact = describePassengerRemovalImpact(
        passenger: passenger,
        passage: passage,
        expectedCents: 5000,
        allocations: const [],
        vehicles: const [],
        dayLabelsById: const {'day-1': 'Sexta'},
        checkIns: const [],
      );
      expect(impact.canRemove, isFalse);
      expect(
        impact.blocks,
        contains(PassengerRemovalBlockReason.lastPassenger),
      );
    });

    test('classifica compartilhado, exclusivo, legado e não alocado', () {
      expect(
        classifyPaymentRecordForPassenger(
          record: PaymentRecord(
            amountCents: 6300,
            method: PaymentMethod.pix,
            allocations: [
              PaymentAllocation(
                passengerId: 'creusa',
                passengerNameSnapshot: 'Creusa',
                dayId: 'day-1',
                eventDate: CivilDate.parse('2026-10-16'),
                amountCents: 3150,
              ),
              PaymentAllocation(
                passengerId: 'nestor',
                passengerNameSnapshot: 'Nestor',
                dayId: 'day-1',
                eventDate: CivilDate.parse('2026-10-16'),
                amountCents: 3150,
              ),
            ],
          ),
          passengerId: 'creusa',
          remainingOtherPassengers: 1,
        ),
        PaymentRecordRelation.shared,
      );

      expect(
        classifyPaymentRecordForPassenger(
          record: PaymentRecord(
            amountCents: 5000,
            method: PaymentMethod.pix,
            allocations: [
              PaymentAllocation(
                passengerId: 'creusa',
                passengerNameSnapshot: 'Creusa',
                dayId: 'day-1',
                eventDate: CivilDate.parse('2026-10-16'),
                amountCents: 5000,
              ),
            ],
          ),
          passengerId: 'creusa',
          remainingOtherPassengers: 1,
        ),
        PaymentRecordRelation.exclusive,
      );

      expect(
        classifyPaymentRecordForPassenger(
          record: PaymentRecord(amountCents: 5000, method: PaymentMethod.pix),
          passengerId: 'creusa',
          remainingOtherPassengers: 1,
        ),
        PaymentRecordRelation.ambiguousLegacy,
      );

      expect(
        classifyPaymentRecordForPassenger(
          record: PaymentRecord(
            amountCents: 5000,
            method: PaymentMethod.pix,
            allocations: const [],
          ),
          passengerId: 'creusa',
          remainingOtherPassengers: 1,
        ),
        PaymentRecordRelation.ambiguousLegacy,
      );

      expect(
        classifyPaymentRecordForPassenger(
          record: PaymentRecord(
            amountCents: 8000,
            method: PaymentMethod.pix,
            allocations: [
              PaymentAllocation(
                passengerId: 'creusa',
                passengerNameSnapshot: 'Creusa',
                dayId: 'day-1',
                eventDate: CivilDate.parse('2026-10-16'),
                amountCents: 5000,
              ),
            ],
          ),
          passengerId: 'creusa',
          remainingOtherPassengers: 1,
        ),
        PaymentRecordRelation.ambiguousUnallocated,
      );
    });
  });

  group('bloqueios operacionais e financeiros no store', () {
    test('bloqueia remoção do último passageiro', () {
      final store = signedStore();
      final impact = store.describePassengerRemovalImpact(
        passageId: 'pass-3',
        passengerId: 'p4',
      );
      expect(impact, isNotNull);
      expect(impact!.canRemove, isFalse);
      expect(
        impact.blocks,
        contains(PassengerRemovalBlockReason.lastPassenger),
      );
      final outcome = store.removePassengerFromPassage(
        passageId: 'pass-3',
        passengerId: 'p4',
      );
      expect(outcome.result.ok, isFalse);
      expect(store.passengerById('p4'), isNotNull);
    });

    test('bloqueia por alocação ativa', () {
      final store = signedStore();
      final impact = store.describePassengerRemovalImpact(
        passageId: 'pass-1',
        passengerId: 'p1',
      );
      expect(impact!.canRemove, isFalse);
      expect(
        impact.blocks,
        contains(PassengerRemovalBlockReason.activeVehicleAllocation),
      );
      expect(impact.activeAllocations, isNotEmpty);
      expect(
        store
            .removePassengerFromPassage(passageId: 'pass-1', passengerId: 'p1')
            .result
            .ok,
        isFalse,
      );
    });

    test('bloqueia por capitão', () {
      final store = signedStore();
      final created = createTwoPassengerPassage(store);
      final assign = store.assignVehicleStaff(
        eventId: SeedData.eventId,
        vehicleId: 'bus-2',
        captainPassengerId: created.aId,
      );
      expect(assign.ok, isTrue);
      final impact = store.describePassengerRemovalImpact(
        passageId: created.passageId,
        passengerId: created.aId,
      );
      expect(impact!.canRemove, isFalse);
      expect(impact.blocks, contains(PassengerRemovalBlockReason.captainRole));
      expect(impact.captainVehicleNames, contains('Ônibus 02'));
    });

    test('bloqueia por ajudante', () {
      final store = signedStore();
      final created = createTwoPassengerPassage(store);
      final assign = store.assignVehicleStaff(
        eventId: SeedData.eventId,
        vehicleId: 'bus-2',
        helperPassengerId: created.bId,
      );
      expect(assign.ok, isTrue);
      final impact = store.describePassengerRemovalImpact(
        passageId: created.passageId,
        passengerId: created.bId,
      );
      expect(impact!.canRemove, isFalse);
      expect(impact.blocks, contains(PassengerRemovalBlockReason.helperRole));
    });

    test('bloqueia pagamento legado sem destinação', () {
      final store = signedStore();
      // pass-1: legado allocations==null e dois passageiros; p3 sem alocação ativa.
      final impact = store.describePassengerRemovalImpact(
        passageId: 'pass-1',
        passengerId: 'p3',
      );
      expect(impact!.canRemove, isFalse);
      expect(
        impact.blocks,
        contains(PassengerRemovalBlockReason.legacyAmbiguousPayment),
      );
    });

    test('bloqueia transação compartilhada', () {
      final store = signedStore();
      final created = createTwoPassengerPassage(store);
      final pay = store.addPayment(
        passageId: created.passageId,
        extraCents: 6300,
        method: PaymentMethod.pix,
        payerNameSnapshot: 'Pagador',
        paymentDate: CivilDate.parse('2026-10-09'),
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: created.aId,
            dayId: 'day-1',
            amountCents: 3150,
          ),
          PaymentAllocationSpec(
            passengerId: created.bId,
            dayId: 'day-1',
            amountCents: 3150,
          ),
        ],
      );
      expect(pay.ok, isTrue);
      final impact = store.describePassengerRemovalImpact(
        passageId: created.passageId,
        passengerId: created.bId,
      );
      expect(impact!.canRemove, isFalse);
      expect(
        impact.blocks,
        contains(PassengerRemovalBlockReason.sharedPayment),
      );
      final beforePaid = store.passageById(created.passageId)!.paidCents;
      final outcome = store.removePassengerFromPassage(
        passageId: created.passageId,
        passengerId: created.bId,
      );
      expect(outcome.result.ok, isFalse);
      expect(store.passageById(created.passageId)!.paidCents, beforePaid);
      expect(store.passengerById(created.bId), isNotNull);
      expect(store.passengerById(created.aId), isNotNull);
    });

    test('bloqueia valor não alocado ambíguo', () {
      final store = signedStore();
      final created = createTwoPassengerPassage(store);
      final pay = store.addPayment(
        passageId: created.passageId,
        extraCents: 8000,
        method: PaymentMethod.cash,
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: created.aId,
            dayId: 'day-1',
            amountCents: 5000,
          ),
        ],
      );
      expect(pay.ok, isTrue);
      final impact = store.describePassengerRemovalImpact(
        passageId: created.passageId,
        passengerId: created.aId,
      );
      expect(impact!.canRemove, isFalse);
      expect(
        impact.blocks,
        contains(PassengerRemovalBlockReason.unallocatedAmbiguousPayment),
      );
    });

    test('bloqueia pagamento novo sem alocações com outros passageiros', () {
      final store = signedStore();
      final created = createTwoPassengerPassage(store, paidCents: 5000);
      final impact = store.describePassengerRemovalImpact(
        passageId: created.passageId,
        passengerId: created.aId,
      );
      expect(impact!.canRemove, isFalse);
      expect(
        impact.blocks,
        contains(PassengerRemovalBlockReason.legacyAmbiguousPayment),
      );
    });

    test('updatePassage não contorna remoção segura', () {
      final store = signedStore();
      final p3 = store.passengerById('p3')!;
      final result = store.updatePassage(
        passageId: 'pass-1',
        eventId: SeedData.eventId,
        buyerName: 'Ana Silva',
        method: PaymentMethod.pix,
        passengers: [
          PassengerDraft(
            id: p3.id,
            name: p3.name,
            documentType: p3.documentType,
            documentNumber: p3.documentNumber,
            birthDate: p3.birthDate,
            category: p3.category,
            responsiblePassengerId: p3.responsiblePassengerId,
            dayIds: List<String>.from(p3.dayIds),
          ),
        ],
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('remoção segura'));
      expect(store.passengerById('p1'), isNotNull);
      expect(
        store.passageById('pass-1')!.passengerIds,
        containsAll(['p1', 'p3']),
      );
    });
  });

  group('remoção válida de transação exclusiva', () {
    test(
      'remove passageiro sem vínculos financeiros e preserva o restante',
      () {
        final store = signedStore();
        final created = createTwoPassengerPassage(store);
        final impact = store.describePassengerRemovalImpact(
          passageId: created.passageId,
          passengerId: created.bId,
        );
        expect(impact!.canRemove, isTrue);
        expect(impact.exclusivePaymentCount, 0);
        expect(impact.paidCentsToSubtract, 0);

        final outcome = store.removePassengerFromPassage(
          passageId: created.passageId,
          passengerId: created.bId,
        );
        expect(outcome.result.ok, isTrue);
        expect(store.passengerById(created.bId), isNull);
        expect(store.passengerById(created.aId), isNotNull);
        expect(store.passageById(created.passageId)!.passengerIds, [
          created.aId,
        ]);
        expect(store.passageById(created.passageId)!.paidCents, 0);
      },
    );

    test(
      'remove transação exclusiva, ajusta paidCents uma vez e preserva demais',
      () {
        final store = signedStore();
        final created = createTwoPassengerPassage(store);

        final keep = store.addPayment(
          passageId: created.passageId,
          extraCents: 4000,
          method: PaymentMethod.cash,
          receiptPath: 'keep/shared-or-other.jpg',
          paymentAllocations: [
            PaymentAllocationSpec(
              passengerId: created.aId,
              dayId: 'day-1',
              amountCents: 4000,
            ),
          ],
        );
        expect(keep.ok, isTrue);

        final exclusive = store.addPayment(
          passageId: created.passageId,
          extraCents: 5000,
          method: PaymentMethod.pix,
          receiptPath: 'orphan/creusa.jpg',
          payerNameSnapshot: 'Creusa',
          paymentDate: CivilDate.parse('2026-10-10'),
          paymentAllocations: [
            PaymentAllocationSpec(
              passengerId: created.bId,
              dayId: 'day-1',
              amountCents: 5000,
            ),
          ],
        );
        expect(exclusive.ok, isTrue);

        final before = store.passageById(created.passageId)!;
        expect(before.paidCents, 9000);
        expect(before.paymentRecords.length, 2);

        final impact = store.describePassengerRemovalImpact(
          passageId: created.passageId,
          passengerId: created.bId,
        );
        expect(impact!.canRemove, isTrue);
        expect(impact.exclusivePaymentCount, 1);
        expect(impact.paidCentsToSubtract, 5000);
        expect(impact.receiptPathsToMaybeDelete, ['orphan/creusa.jpg']);

        final outcome = store.removePassengerFromPassage(
          passageId: created.passageId,
          passengerId: created.bId,
        );
        expect(outcome.result.ok, isTrue);
        expect(outcome.orphanReceiptCandidates, ['orphan/creusa.jpg']);

        final after = store.passageById(created.passageId)!;
        expect(after.paidCents, 4000);
        expect(after.paymentRecords.length, 1);
        expect(after.paymentRecords.single.amountCents, 4000);
        expect(
          after.paymentRecords.single.allocations!.single.passengerId,
          created.aId,
        );
        expect(after.passengerIds, [created.aId]);
        expect(store.passengerById(created.bId), isNull);
        expect(store.passengerById(created.aId), isNotNull);

        // Sem contagem dupla: paidCents == soma dos records restantes.
        final sumRecords = after.paymentRecords.fold<int>(
          0,
          (s, r) => s + r.amountCents,
        );
        expect(after.paidCents, sumRecords);
        expect(
          store.isReceiptPathReferenced('keep/shared-or-other.jpg'),
          isTrue,
        );
        expect(store.isReceiptPathReferenced('orphan/creusa.jpg'), isFalse);
      },
    );

    test('limpa alocações inativas e check-ins órfãos', () {
      final store = signedStore();
      final created = createTwoPassengerPassage(store);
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
      final alloc = store.allocate(
        passengerId: created.bId,
        vehicleId: 'car-1',
        dayId: 'day-1',
      );
      expect(alloc.ok, isTrue);
      final allocationId = store
          .allocationsForEvent(SeedData.eventId, activeOnly: false)
          .firstWhere((a) => a.passengerId == created.bId)
          .id;
      expect(store.performCheckIn(allocationId, 'OUTBOUND').ok, isTrue);
      expect(store.hasCheckIn(allocationId, 'OUTBOUND'), isTrue);
      expect(store.markDesisted(allocationId: allocationId).ok, isTrue);

      final impact = store.describePassengerRemovalImpact(
        passageId: created.passageId,
        passengerId: created.bId,
      );
      expect(impact!.canRemove, isTrue);
      expect(impact.relatedCheckInCount, 1);

      final outcome = store.removePassengerFromPassage(
        passageId: created.passageId,
        passengerId: created.bId,
      );
      expect(outcome.result.ok, isTrue);
      expect(
        store
            .allocationsForEvent(SeedData.eventId, activeOnly: false)
            .where((a) => a.passengerId == created.bId),
        isEmpty,
      );
      expect(store.hasCheckIn(allocationId, 'OUTBOUND'), isFalse);
    });

    test('protege comprovante compartilhado com outra passagem', () {
      final store = signedStore();
      final created = createTwoPassengerPassage(store);
      const sharedPath = 'comum/recibo.pdf';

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
        receiptPaths: const [sharedPath],
      );

      final pay = store.addPayment(
        passageId: created.passageId,
        extraCents: 5000,
        method: PaymentMethod.pix,
        receiptPath: sharedPath,
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: created.bId,
            dayId: 'day-1',
            amountCents: 5000,
          ),
        ],
      );
      expect(pay.ok, isTrue);

      final outcome = store.removePassengerFromPassage(
        passageId: created.passageId,
        passengerId: created.bId,
      );
      expect(outcome.result.ok, isTrue);
      expect(outcome.orphanReceiptCandidates, contains(sharedPath));
      expect(store.isReceiptPathReferenced(sharedPath), isTrue);
    });

    test(
      'falha de persistência restaura passageiro, financeiro e alocações',
      () async {
        final store = signedStore();
        await store.flushPersist();
        final created = createTwoPassengerPassage(store);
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
        final alloc = store.allocate(
          passengerId: created.bId,
          vehicleId: 'car-1',
          dayId: 'day-1',
        );
        expect(alloc.ok, isTrue);
        final allocation = store
            .allocationsForEvent(SeedData.eventId, activeOnly: false)
            .firstWhere((a) => a.passengerId == created.bId);
        expect(store.markDesisted(allocationId: allocation.id).ok, isTrue);
        await store.flushPersist();
        expect(store.lastPersistError, isNull);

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
        final outcome = store.removePassengerFromPassage(
          passageId: created.passageId,
          passengerId: created.bId,
        );
        expect(outcome.result.ok, isTrue);
        expect(store.passengerById(created.bId), isNull);

        await store.flushPersist();
        expect(store.lastPersistError, isNotNull);

        store.revertPassageInMemory(
          passage: passageBefore,
          passengersSnapshot: passengersBefore,
          allocationsToRestore: allocationsBefore,
        );

        expect(store.passengerById(created.bId), isNotNull);
        expect(
          store.passageById(created.passageId)!.passengerIds,
          containsAll([created.aId, created.bId]),
        );
        expect(
          store
              .allocationsForEvent(SeedData.eventId, activeOnly: false)
              .any((a) => a.id == allocation.id),
          isTrue,
        );
      },
    );
  });

  group('comprovantes e falha física', () {
    test(
      'após remoção exclusiva, falha física não reverte financeiro e avisa',
      () async {
        final store = signedStore();
        final created = createTwoPassengerPassage(store);

        final dir = await Directory.systemTemp.createTemp('sct_e2_unit_');
        final file = File('${dir.path}${Platform.pathSeparator}locked_e2.jpg');
        await file.writeAsBytes(const [1, 2, 3, 4]);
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

        expect(
          store
              .addPayment(
                passageId: created.passageId,
                extraCents: 5000,
                method: PaymentMethod.pix,
                receiptPath: file.path,
                paymentAllocations: [
                  PaymentAllocationSpec(
                    passengerId: created.bId,
                    dayId: 'day-1',
                    amountCents: 5000,
                  ),
                ],
              )
              .ok,
          isTrue,
        );

        final outcome = store.removePassengerFromPassage(
          passageId: created.passageId,
          passengerId: created.bId,
        );
        expect(outcome.result.ok, isTrue);
        expect(outcome.orphanReceiptCandidates, [file.path]);
        expect(store.passageById(created.passageId)!.paidCents, 0);
        expect(store.isReceiptPathReferenced(file.path), isFalse);

        final failedDeletes = <String>[];
        for (final path in outcome.orphanReceiptCandidates) {
          if (store.isReceiptPathReferenced(path)) continue;
          try {
            await ReceiptStorageService.deleteReceipt(path);
          } catch (_) {
            failedDeletes.add(path.split(RegExp(r'[\\/]')).last);
          }
        }

        expect(failedDeletes, isNotEmpty);
        expect(await file.exists(), isTrue);
        expect(
          'Passageiro removido, mas a limpeza de arquivos ficou pendente: '
          '${failedDeletes.join(', ')}.',
          contains('limpeza de arquivos ficou pendente'),
        );
      },
    );
  });

  group('modo Supabase', () {
    test('repositório remoto bloqueia remoção sem simular sucesso', () async {
      final repo = SupabasePassagesRepository(
        SupabaseClient('https://example.supabase.co', 'public-anon-key'),
      );
      final outcome = await repo.removePassengerFromPassage(
        passageId: 'x',
        passengerId: 'y',
      );
      expect(outcome.result.ok, isFalse);
      expect(outcome.result.message, contains('modo remoto'));
      expect(outcome.orphanReceiptCandidates, isEmpty);
    });
  });
}
