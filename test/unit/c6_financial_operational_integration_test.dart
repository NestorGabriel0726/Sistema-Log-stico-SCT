import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/utils/allocation_financial_gate.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/financial_receipts_query.dart';

/// C6-Test-Gap — integração financeira + operacional (auditoria 2.14).
///
/// Usa [LocalAppStore] e queries reais. Não altera produção.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  const fare = 3150;
  const expectedCents = 9450; // 3 × R$ 31,50
  const pixFirst = 6300;
  const cashSecond = 3150;
  final pixDate = CivilDate.parse('2026-11-01');
  final cashDate = CivilDate.parse('2026-11-10');

  LocalAppStore signedStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Coord C6', role: UserRole.coordinator);
    return store;
  }

  ({
    LocalAppStore store,
    String eventId,
    String dayId,
    String vehicleId,
    TransportEvent event,
  })
  fixtureOneDayEvent() {
    final store = signedStore();
    final created = store.createEvent(
      theme: 'C6 Integração Financeiro-Operacional',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 11, 15),
      end: DateTime(2026, 11, 15),
      dailyFareCents: fare,
    );
    expect(created.ok, isTrue, reason: created.message);
    final eventId = created.message;
    final dayId = store.daysForEvent(eventId).single.id;
    expect(
      store
          .addVehicle(
            eventId: eventId,
            name: 'Van C6',
            type: VehicleType.car,
            physicalCapacity: 12,
            localCapacity: 12,
          )
          .ok,
      isTrue,
    );
    final vehicleId = store.vehiclesForEvent(eventId).single.id;
    final event = store.eventById(eventId)!;
    return (
      store: store,
      eventId: eventId,
      dayId: dayId,
      vehicleId: vehicleId,
      event: event,
    );
  }

  ({
    String passageId,
    String payer1,
    String payer2,
    String payer3,
    String coloId,
  })
  createFourPassengerPassage(
    LocalAppStore store, {
    required String eventId,
    required String dayId,
  }) {
    const p1Ref = 'c6-payer1-draft';
    final before = store.passagesForEvent(eventId).map((p) => p.id).toSet();
    final result = store.createPassage(
      eventId: eventId,
      buyerName: 'Vinicius C6',
      paidCents: 0,
      method: PaymentMethod.pix,
      confirmBypass: true,
      registrationDate: pixDate,
      passengers: [
        PassengerDraft(
          id: p1Ref,
          name: 'Pagante 1',
          category: PassengerCategory.adult,
          dayIds: [dayId],
        ),
        PassengerDraft(
          name: 'Pagante 2',
          category: PassengerCategory.adult,
          dayIds: [dayId],
        ),
        PassengerDraft(
          name: 'Pagante 3',
          category: PassengerCategory.adult,
          dayIds: [dayId],
        ),
        PassengerDraft(
          name: 'Bebê COLO',
          category: PassengerCategory.colo,
          birthDate: DateTime(2024, 1, 1),
          documentType: 'Certidão',
          documentNumber: 'C6-COLO',
          responsiblePassengerId: p1Ref,
          dayIds: [dayId],
        ),
      ],
    );
    expect(result.ok, isTrue, reason: result.message);
    final passage = store
        .passagesForEvent(eventId)
        .firstWhere((p) => !before.contains(p.id));
    return (
      passageId: passage.id,
      payer1: passage.passengerIds[0],
      payer2: passage.passengerIds[1],
      payer3: passage.passengerIds[2],
      coloId: passage.passengerIds[3],
    );
  }

  group('C6 — cenário integrado financeiro e operacional', () {
    test(
      'quitação Pix+espécie → gate G → check-in/ausência → desistência sem impacto financeiro',
      () {
        final fx = fixtureOneDayEvent();
        final store = fx.store;
        final created = createFourPassengerPassage(
          store,
          eventId: fx.eventId,
          dayId: fx.dayId,
        );

        // —— Esperado inicial (sem pagamento) ——
        var passage = store.passageById(created.passageId)!;
        expect(store.expectedCentsForPassage(passage), expectedCents);
        expect(store.financialStatus(passage), FinancialStatus.unpaid);
        expect(
          store.expectedCentsForPassenger(
            store.passengerById(created.coloId)!,
            fx.event,
          ),
          0,
        );

        // Gate G bloqueia pagantes sem quitação do dia; COLO liberado.
        final unpaidGateP1 = AllocationFinancialGate.evaluate(
          passenger: store.passengerById(created.payer1)!,
          dayId: fx.dayId,
          dayLabel: store.daysForEvent(fx.eventId).single.label,
          event: fx.event,
          passage: passage,
        );
        expect(unpaidGateP1.canAllocate, isFalse);
        expect(unpaidGateP1.isPayingPassenger, isTrue);

        final unpaidGateColo = AllocationFinancialGate.evaluate(
          passenger: store.passengerById(created.coloId)!,
          dayId: fx.dayId,
          dayLabel: store.daysForEvent(fx.eventId).single.label,
          event: fx.event,
          passage: passage,
        );
        expect(unpaidGateColo.canAllocate, isTrue);
        expect(unpaidGateColo.isPayingPassenger, isFalse);

        // —— 1º pagamento: R$ 63,00 Pix → Pagante 1 e 2 ——
        expect(
          store
              .addPayment(
                passageId: created.passageId,
                extraCents: pixFirst,
                method: PaymentMethod.pix,
                paymentDate: pixDate,
                receiptPath: 'c6/receipt-pix.png',
                receiptFileName: 'receipt-pix.png',
                paymentAllocations: [
                  PaymentAllocationSpec(
                    passengerId: created.payer1,
                    dayId: fx.dayId,
                    amountCents: fare,
                  ),
                  PaymentAllocationSpec(
                    passengerId: created.payer2,
                    dayId: fx.dayId,
                    amountCents: fare,
                  ),
                ],
              )
              .ok,
          isTrue,
        );

        passage = store.passageById(created.passageId)!;
        expect(passage.paidCents, pixFirst);
        expect(passage.paymentRecords, hasLength(1));
        expect(passage.paymentRecords.single.method, PaymentMethod.pix);
        expect(passage.paymentRecords.single.paymentDate, pixDate);
        expect(passage.paymentRecords.single.allocations, hasLength(2));
        expect(passage.receiptPaths, contains('c6/receipt-pix.png'));
        expect(store.financialStatus(passage), FinancialStatus.partial);
        expect(
          store.expectedCentsForPassage(passage) - passage.paidCents,
          cashSecond,
        );

        // —— 2º pagamento: R$ 31,50 espécie, data distinta → Pagante 3 ——
        expect(
          store
              .addPayment(
                passageId: created.passageId,
                extraCents: cashSecond,
                method: PaymentMethod.cash,
                paymentDate: cashDate,
                receiptPath: 'c6/receipt-cash.png',
                receiptFileName: 'receipt-cash.png',
                paymentAllocations: [
                  PaymentAllocationSpec(
                    passengerId: created.payer3,
                    dayId: fx.dayId,
                    amountCents: fare,
                  ),
                ],
              )
              .ok,
          isTrue,
        );

        passage = store.passageById(created.passageId)!;
        final recordsBeforeOps = List<PaymentRecord>.from(
          passage.paymentRecords,
        );
        final receiptPathsBeforeOps = List<String>.from(passage.receiptPaths);
        final paidBeforeOps = passage.paidCents;

        expect(paidBeforeOps, expectedCents);
        expect(store.expectedCentsForPassage(passage), expectedCents);
        expect(store.financialStatus(passage), FinancialStatus.paid);
        expect(recordsBeforeOps, hasLength(2));
        expect(recordsBeforeOps[0].method, PaymentMethod.pix);
        expect(recordsBeforeOps[0].amountCents, pixFirst);
        expect(recordsBeforeOps[0].paymentDate, pixDate);
        expect(recordsBeforeOps[1].method, PaymentMethod.cash);
        expect(recordsBeforeOps[1].amountCents, cashSecond);
        expect(recordsBeforeOps[1].paymentDate, cashDate);
        // Pagamento anterior intacto (destinações do Pix).
        expect(recordsBeforeOps[0].allocations, hasLength(2));
        expect(
          recordsBeforeOps[0].allocations!.map((a) => a.passengerId).toSet(),
          {created.payer1, created.payer2},
        );
        expect(
          recordsBeforeOps[1].allocations!.single.passengerId,
          created.payer3,
        );

        var summary = store.financeSummary(fx.eventId);
        expect(summary.expectedCents, expectedCents);
        expect(summary.paidCents, expectedCents);
        expect(summary.pendingCents, 0);

        final byMethod = store.financeSummaryByMethod(fx.eventId);
        expect(byMethod.pixCents, pixFirst);
        expect(byMethod.cashCents, cashSecond);

        final dayLabels = {
          for (final d in store.daysForEvent(fx.eventId)) d.id: d.label,
        };
        var receipts = FinancialReceiptsQuery.query(
          passages: store.passagesForEvent(fx.eventId),
          dayLabelsById: dayLabels,
        );
        expect(receipts.periodTransactionCount, 2);
        expect(receipts.periodPixCents, pixFirst);
        expect(receipts.periodCashCents, cashSecond);
        expect(receipts.periodTotalCents, expectedCents);
        expect(receipts.days, hasLength(2));
        expect(receipts.days[0].date, pixDate);
        expect(receipts.days[0].pixCents, pixFirst);
        expect(receipts.days[0].cashCents, 0);
        expect(receipts.days[0].totalCents, pixFirst);
        expect(receipts.days[1].date, cashDate);
        expect(receipts.days[1].cashCents, cashSecond);
        expect(receipts.days[1].pixCents, 0);
        expect(receipts.uniqueBeneficiaryCount, 3);
        // Totais = soma de amountCents; alocações não entram como receita extra.
        final allocSum = recordsBeforeOps.fold<int>(
          0,
          (s, r) =>
              s +
              (r.allocations ?? const <PaymentAllocation>[]).fold<int>(
                0,
                (a, al) => a + al.amountCents,
              ),
        );
        expect(allocSum, expectedCents);
        expect(receipts.periodTotalCents, paidBeforeOps);
        expect(
          receipts.days.expand((d) => d.transactions).length,
          2,
          reason: 'cada transação aparece uma única vez',
        );
        final beneficiaryNames = receipts.days
            .expand((d) => d.transactions)
            .expand((t) => t.beneficiaryNames)
            .toSet();
        expect(
          beneficiaryNames,
          containsAll(['Pagante 1', 'Pagante 2', 'Pagante 3']),
        );

        // —— Integridade: falha de pagamento não muta estado ——
        final fail = store.addPayment(
          passageId: created.passageId,
          extraCents: 0,
          method: PaymentMethod.pix,
        );
        expect(fail.ok, isFalse);
        expect(store.passageById(created.passageId)!.paidCents, paidBeforeOps);
        expect(store.passageById(created.passageId)!.paymentRecords.length, 2);

        // —— Alocações com gate G ativo (após quitação) ——
        for (final passengerId in [
          created.payer1,
          created.payer2,
          created.payer3,
          created.coloId,
        ]) {
          final eval = AllocationFinancialGate.evaluate(
            passenger: store.passengerById(passengerId)!,
            dayId: fx.dayId,
            dayLabel: store.daysForEvent(fx.eventId).single.label,
            event: fx.event,
            passage: store.passageById(created.passageId),
          );
          expect(
            eval.canAllocate,
            isTrue,
            reason: 'gate deve liberar $passengerId após quitação ou COLO',
          );
          expect(
            store
                .allocate(
                  passengerId: passengerId,
                  vehicleId: fx.vehicleId,
                  dayId: fx.dayId,
                )
                .ok,
            isTrue,
          );
        }

        String allocOf(String passengerId) => store
            .allocationsForVehicleDay(fx.vehicleId, fx.dayId)
            .firstWhere((a) => a.passengerId == passengerId && a.isActive)
            .id;

        final a1 = allocOf(created.payer1);
        final a2 = allocOf(created.payer2);
        final a3 = allocOf(created.payer3);
        final aColo = allocOf(created.coloId);

        // —— Check-in: ida de um, volta de outro, ausência de terceiro ——
        expect(store.performCheckIn(a1, 'OUTBOUND').ok, isTrue);
        expect(store.performCheckIn(a2, 'RETURN').ok, isTrue);
        expect(
          store
              .setCheckInOutcome(
                allocationId: a3,
                direction: 'OUTBOUND',
                outcome: CheckInOutcome.absent,
              )
              .ok,
          isTrue,
        );

        expect(
          store.checkInSegmentStatus(a1, 'OUTBOUND'),
          CheckInSegmentStatus.attended,
        );
        expect(
          store.checkInSegmentStatus(a1, 'RETURN'),
          CheckInSegmentStatus.pending,
        );
        expect(
          store.checkInSegmentStatus(a2, 'OUTBOUND'),
          CheckInSegmentStatus.pending,
        );
        expect(
          store.checkInSegmentStatus(a2, 'RETURN'),
          CheckInSegmentStatus.attended,
        );
        expect(
          store.checkInSegmentStatus(a3, 'OUTBOUND'),
          CheckInSegmentStatus.absent,
        );
        expect(
          store.checkInSegmentStatus(a3, 'RETURN'),
          CheckInSegmentStatus.pending,
        );
        expect(
          store.checkInSegmentStatus(aColo, 'OUTBOUND'),
          CheckInSegmentStatus.pending,
        );

        // Snapshot financeiro imediatamente antes da desistência.
        final expectedBeforeDesist = store.expectedCentsForPassage(
          store.passageById(created.passageId)!,
        );
        final summaryBeforeDesist = store.financeSummary(fx.eventId);
        expect(expectedBeforeDesist, expectedCents);
        expect(summaryBeforeDesist.expectedCents, expectedCents);
        expect(summaryBeforeDesist.paidCents, expectedCents);
        expect(summaryBeforeDesist.pendingCents, 0);

        // —— Desistência operacional (Pagante 1 + COLO dependente, atômica) ——
        final travelGroup = store.travelGroupForAllocation(a1)!;
        expect(
          store
              .markDesistedGroup(
                allocationIds: travelGroup.allocationIds,
                confirmed: true,
              )
              .ok,
          isTrue,
        );
        expect(
          store
              .allocationsForVehicleDay(fx.vehicleId, fx.dayId)
              .firstWhere((a) => a.id == a1)
              .status,
          AllocationStatus.desisted,
        );
        expect(
          store
              .allocationsForVehicleDay(fx.vehicleId, fx.dayId)
              .firstWhere((a) => a.id == aColo)
              .status,
          AllocationStatus.desisted,
        );

        // Financeiro após desistência: idêntico.
        passage = store.passageById(created.passageId)!;
        final expectedAfterDesist = store.expectedCentsForPassage(passage);
        final summaryAfterDesist = store.financeSummary(fx.eventId);
        expect(expectedAfterDesist, expectedCents);
        expect(expectedAfterDesist, expectedBeforeDesist);
        expect(summaryAfterDesist.expectedCents, expectedCents);
        expect(summaryAfterDesist.paidCents, expectedCents);
        expect(summaryAfterDesist.pendingCents, 0);
        expect(passage.paidCents, paidBeforeOps);
        expect(store.financialStatus(passage), FinancialStatus.paid);

        // Pagamentos, destinações e comprovantes intactos.
        expect(passage.paymentRecords.length, recordsBeforeOps.length);
        expect(passage.paymentRecords[0].id, recordsBeforeOps[0].id);
        expect(passage.paymentRecords[0].amountCents, pixFirst);
        expect(passage.paymentRecords[0].method, PaymentMethod.pix);
        expect(passage.paymentRecords[0].paymentDate, pixDate);
        expect(
          passage.paymentRecords[0].allocations!.map((a) => a.amountCents),
          [fare, fare],
        );
        expect(passage.paymentRecords[1].id, recordsBeforeOps[1].id);
        expect(passage.paymentRecords[1].amountCents, cashSecond);
        expect(passage.paymentRecords[1].method, PaymentMethod.cash);
        expect(passage.paymentRecords[1].paymentDate, cashDate);
        expect(passage.receiptPaths, receiptPathsBeforeOps);
        expect(
          passage.receiptPaths,
          containsAll(['c6/receipt-pix.png', 'c6/receipt-cash.png']),
        );

        // Check-ins dos demais trechos permanecem; ida≠volta.
        expect(
          store.checkInSegmentStatus(a2, 'RETURN'),
          CheckInSegmentStatus.attended,
        );
        expect(
          store.checkInSegmentStatus(a3, 'OUTBOUND'),
          CheckInSegmentStatus.absent,
        );
        expect(
          store.checkInSegmentStatus(a2, 'OUTBOUND'),
          CheckInSegmentStatus.pending,
        );

        // Recebimentos por data após operações operacionais.
        receipts = FinancialReceiptsQuery.query(
          passages: store.passagesForEvent(fx.eventId),
          dayLabelsById: dayLabels,
        );
        expect(receipts.periodTransactionCount, 2);
        expect(receipts.periodPixCents, pixFirst);
        expect(receipts.periodCashCents, cashSecond);
        expect(receipts.periodTotalCents, expectedCents);
        expect(receipts.days, hasLength(2));
        expect(receipts.days[0].date, pixDate);
        expect(receipts.days[1].date, cashDate);
        expect(
          byMethod.pixCents + byMethod.cashCents,
          receipts.periodTotalCents,
        );
      },
    );
  });

  group('C6 — permissões efetivas do domínio (somente leitura)', () {
    test('AppUser aplica papel; EventStaffMember não altera sessão', () {
      final coord = AppUser(
        id: 'u1',
        name: 'C',
        email: 'c@x',
        role: UserRole.coordinator,
      );
      final helper = AppUser(
        id: 'u2',
        name: 'H',
        email: 'h@x',
        role: UserRole.coordinatorHelper,
      );
      final captain = AppUser(
        id: 'u3',
        name: 'Cap',
        email: 'cap@x',
        role: UserRole.captain,
        assignedVehicleId: 'bus-1',
      );
      final captainHelper = AppUser(
        id: 'u4',
        name: 'Aj',
        email: 'aj@x',
        role: UserRole.captainHelper,
        assignedVehicleId: 'bus-1',
      );

      expect(coord.canViewFinance, isTrue);
      expect(coord.canManageEvent, isTrue);
      expect(coord.canEditOperations, isTrue);

      expect(helper.canViewFinance, isTrue);
      expect(helper.canManageEvent, isFalse);
      expect(helper.canEditOperations, isTrue);

      expect(captain.canViewFinance, isFalse);
      expect(captain.canManageEvent, isFalse);
      expect(captain.canEditOperations, isFalse);

      expect(captainHelper.canViewFinance, isFalse);
      expect(captainHelper.canEditOperations, isFalse);

      final eventOn = TransportEvent(
        id: 'e',
        theme: 'T',
        kind: EventKind.other,
        lifecycle: EventLifecycle.open,
        startDate: DateTime(2026, 11, 15),
        endDate: DateTime(2026, 11, 15),
        dailyFareCents: fare,
        captainCheckinEnabled: true,
        helperCheckinEnabled: false,
      );
      expect(captain.canCheckIn(eventOn), isTrue);
      expect(captainHelper.canCheckIn(eventOn), isFalse);

      // Flags de equipe existem no modelo, mas não entram em AppUser.
      final staff = EventStaffMember(
        fullName: 'Cap Staff',
        role: UserRole.captain,
        canManageAllocations: true,
        canViewFinancial: true,
      );
      expect(staff.canViewFinancial, isTrue);
      expect(captain.canViewFinance, isFalse);
    });
  });
}
