import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/utils/domain_calculations.dart';
import 'package:transport_logistics/core/utils/passenger_removal_impact.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';

const _vinP1Ref = 'vin-payer1-draft';

/// Correção financeira: desistência/realocação operacional não reduz esperado.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  const fare = 3150;
  const expectedThreePayers = 9450; // 3 × R$ 31,50

  LocalAppStore signedStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    return store;
  }

  /// Evento isolado: 1 dia, tarifa R$ 31,50, idade mínima 6.
  ({LocalAppStore store, String eventId, String dayId, String vehicleId})
  fixtureOneDayEvent() {
    final store = signedStore();
    final created = store.createEvent(
      theme: 'Auditoria Esperado',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 11, 15),
      end: DateTime(2026, 11, 15),
      dailyFareCents: fare,
    );
    expect(created.ok, isTrue);
    final eventId = created.message;
    final dayId = store.daysForEvent(eventId).single.id;
    expect(
      store
          .addVehicle(
            eventId: eventId,
            name: 'Van Auditoria',
            type: VehicleType.car,
            physicalCapacity: 10,
            localCapacity: 10,
          )
          .ok,
      isTrue,
    );
    final vehicleId = store.vehiclesForEvent(eventId).single.id;
    return (store: store, eventId: eventId, dayId: dayId, vehicleId: vehicleId);
  }

  /// 3 pagantes + 1 COLO (não paga).
  ({
    String passageId,
    String payer1,
    String payer2,
    String payer3,
    String coloId,
  })
  createViniciusStylePassage(
    LocalAppStore store, {
    required String eventId,
    required String dayId,
    int paidCents = 0,
    PaymentMethod method = PaymentMethod.pix,
    List<PaymentAllocationSpec>? paymentAllocations,
    CivilDate? paymentDate,
  }) {
    final before = store.passagesForEvent(eventId).map((p) => p.id).toSet();
    final result = store.createPassage(
      eventId: eventId,
      buyerName: 'Vinicius',
      paidCents: paidCents,
      method: method,
      confirmBypass: true,
      paymentDate: paymentDate,
      passengers: [
        PassengerDraft(
          id: _vinP1Ref,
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
          documentNumber: 'VIN-COLO',
          responsiblePassengerId: _vinP1Ref,
          dayIds: [dayId],
        ),
      ],
      paymentAllocations: paymentAllocations,
    );
    expect(result.ok, isTrue);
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

  int formPreviewCents({
    required TransportEvent event,
    required List<PassengerDraft> drafts,
  }) {
    return drafts.fold<int>(0, (sum, d) {
      return sum +
          DomainCalculations.calculatePassengerDueCents(
            selectedDaysCount: d.dayIds.length,
            dailyFareCents: event.dailyFareCents,
            isPayingPassenger: d.isPayingForEvent(event),
          );
    });
  }

  group('esperado contratual — desistência operacional não reduz', () {
    test('1) três pagantes e um COLO: esperado R\$ 94,50', () {
      final fx = fixtureOneDayEvent();
      final created = createViniciusStylePassage(
        fx.store,
        eventId: fx.eventId,
        dayId: fx.dayId,
      );
      final passage = fx.store.passageById(created.passageId)!;
      expect(fx.store.expectedCentsForPassage(passage), expectedThreePayers);
      expect(
        fx.store.expectedCentsForPassenger(
          fx.store.passengerById(created.coloId)!,
          fx.store.eventById(fx.eventId)!,
        ),
        0,
      );
    });

    test('2) desistente no veículo: esperado permanece R\$ 94,50', () {
      final fx = fixtureOneDayEvent();
      final created = createViniciusStylePassage(
        fx.store,
        eventId: fx.eventId,
        dayId: fx.dayId,
        paidCents: expectedThreePayers,
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: fx.dayId,
            amountCents: fare,
          ),
          PaymentAllocationSpec(
            passengerDraftIndex: 1,
            dayId: fx.dayId,
            amountCents: fare,
          ),
          PaymentAllocationSpec(
            passengerDraftIndex: 2,
            dayId: fx.dayId,
            amountCents: fare,
          ),
        ],
      );
      expect(
        fx.store
            .allocate(
              passengerId: created.payer1,
              vehicleId: fx.vehicleId,
              dayId: fx.dayId,
            )
            .ok,
        isTrue,
      );
      final allocId = fx.store
          .allocationsForVehicleDay(fx.vehicleId, fx.dayId)
          .firstWhere((a) => a.passengerId == created.payer1)
          .id;

      final before = fx.store.expectedCentsForPassage(
        fx.store.passageById(created.passageId)!,
      );
      expect(before, expectedThreePayers);

      expect(fx.store.markDesisted(allocationId: allocId).ok, isTrue);

      final afterPassage = fx.store.passageById(created.passageId)!;
      expect(
        fx.store.expectedCentsForPassage(afterPassage),
        expectedThreePayers,
      );
      expect(afterPassage.paidCents, expectedThreePayers);
      expect(fx.store.financialStatus(afterPassage), FinancialStatus.paid);
      final summary = fx.store.financeSummary(fx.eventId);
      expect(summary.expectedCents, expectedThreePayers);
      expect(summary.paidCents, expectedThreePayers);
      expect(summary.pendingCents, 0);
      // Não cria excedente artificial de uma diária.
      expect(summary.paidCents - summary.expectedCents, 0);
    });

    test('3) realocar passageiro: esperado inalterado', () {
      final fx = fixtureOneDayEvent();
      expect(
        fx.store
            .addVehicle(
              eventId: fx.eventId,
              name: 'Van 2',
              type: VehicleType.car,
              physicalCapacity: 10,
              localCapacity: 10,
            )
            .ok,
        isTrue,
      );
      final vehicle2 = fx.store
          .vehiclesForEvent(fx.eventId)
          .firstWhere((v) => v.id != fx.vehicleId)
          .id;

      final created = createViniciusStylePassage(
        fx.store,
        eventId: fx.eventId,
        dayId: fx.dayId,
        paidCents: expectedThreePayers,
        paymentAllocations: [
          for (var i = 0; i < 3; i++)
            PaymentAllocationSpec(
              passengerDraftIndex: i,
              dayId: fx.dayId,
              amountCents: fare,
            ),
        ],
      );
      expect(
        fx.store
            .allocate(
              passengerId: created.payer2,
              vehicleId: fx.vehicleId,
              dayId: fx.dayId,
            )
            .ok,
        isTrue,
      );
      final allocId = fx.store
          .allocationsForVehicleDay(fx.vehicleId, fx.dayId)
          .firstWhere((a) => a.passengerId == created.payer2)
          .id;
      final before = fx.store.expectedCentsForPassage(
        fx.store.passageById(created.passageId)!,
      );

      expect(
        fx.store
            .relocate(
              allocationId: allocId,
              targetVehicleId: vehicle2,
              confirmed: true,
            )
            .ok,
        isTrue,
      );

      expect(
        fx.store.expectedCentsForPassage(
          fx.store.passageById(created.passageId)!,
        ),
        before,
      );
      expect(before, expectedThreePayers);
    });

    test(
      '4) substituição operacional não cancela obrigação financeira original',
      () {
        final fx = fixtureOneDayEvent();
        final created = createViniciusStylePassage(
          fx.store,
          eventId: fx.eventId,
          dayId: fx.dayId,
          paidCents: expectedThreePayers,
          paymentAllocations: [
            for (var i = 0; i < 3; i++)
              PaymentAllocationSpec(
                passengerDraftIndex: i,
                dayId: fx.dayId,
                amountCents: fare,
              ),
          ],
        );
        expect(
          fx.store
              .allocate(
                passengerId: created.payer1,
                vehicleId: fx.vehicleId,
                dayId: fx.dayId,
              )
              .ok,
          isTrue,
        );
        final allocId = fx.store
            .allocationsForVehicleDay(fx.vehicleId, fx.dayId)
            .firstWhere((a) => a.passengerId == created.payer1)
            .id;

        // Reserva já na passagem assume a vaga.
        expect(
          fx.store
              .markDesisted(
                allocationId: allocId,
                substitute: PassengerDraft(
                  name: 'Pagante 2',
                  category: PassengerCategory.adult,
                  dayIds: [fx.dayId],
                ),
              )
              .ok,
          isTrue,
        );

        final passage = fx.store.passageById(created.passageId)!;
        expect(passage.passengerIds, contains(created.payer1));
        expect(fx.store.expectedCentsForPassage(passage), expectedThreePayers);
        expect(fx.store.passengerById(created.payer1), isNotNull);
      },
    );

    test('5) Pix e espécie em datas diferentes: esperado R\$ 94,50', () {
      final fx = fixtureOneDayEvent();
      final created = createViniciusStylePassage(
        fx.store,
        eventId: fx.eventId,
        dayId: fx.dayId,
        paidCents: fare * 2,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-01'),
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: fx.dayId,
            amountCents: fare,
          ),
          PaymentAllocationSpec(
            passengerDraftIndex: 1,
            dayId: fx.dayId,
            amountCents: fare,
          ),
        ],
      );
      expect(
        fx.store
            .addPayment(
              passageId: created.passageId,
              extraCents: fare,
              method: PaymentMethod.cash,
              paymentDate: CivilDate.parse('2026-11-10'),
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
      final passage = fx.store.passageById(created.passageId)!;
      expect(fx.store.expectedCentsForPassage(passage), expectedThreePayers);
      expect(passage.paidCents, expectedThreePayers);
      expect(passage.paymentRecords, hasLength(2));
      expect(passage.paymentRecords.first.method, PaymentMethod.pix);
      expect(passage.paymentRecords.last.method, PaymentMethod.cash);
      expect(
        passage.paymentRecords.first.paymentDate,
        CivilDate.parse('2026-11-01'),
      );
      expect(
        passage.paymentRecords.last.paymentDate,
        CivilDate.parse('2026-11-10'),
      );
    });

    test('6) pagamento parcial R\$ 63,00: pendente R\$ 31,50', () {
      final fx = fixtureOneDayEvent();
      final created = createViniciusStylePassage(
        fx.store,
        eventId: fx.eventId,
        dayId: fx.dayId,
        paidCents: 6300,
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: fx.dayId,
            amountCents: fare,
          ),
          PaymentAllocationSpec(
            passengerDraftIndex: 1,
            dayId: fx.dayId,
            amountCents: fare,
          ),
        ],
      );
      final passage = fx.store.passageById(created.passageId)!;
      expect(fx.store.expectedCentsForPassage(passage), expectedThreePayers);
      expect(passage.paidCents, 6300);
      expect(expectedThreePayers - passage.paidCents, fare);
      expect(fx.store.financialStatus(passage), FinancialStatus.partial);
    });

    test('7) pagamento integral R\$ 94,50: pendente zero', () {
      final fx = fixtureOneDayEvent();
      final created = createViniciusStylePassage(
        fx.store,
        eventId: fx.eventId,
        dayId: fx.dayId,
        paidCents: expectedThreePayers,
        paymentAllocations: [
          for (var i = 0; i < 3; i++)
            PaymentAllocationSpec(
              passengerDraftIndex: i,
              dayId: fx.dayId,
              amountCents: fare,
            ),
        ],
      );
      final passage = fx.store.passageById(created.passageId)!;
      expect(fx.store.expectedCentsForPassage(passage), expectedThreePayers);
      expect(passage.paidCents, expectedThreePayers);
      expect(fx.store.financialStatus(passage), FinancialStatus.paid);
      expect(fx.store.financeSummary(fx.eventId).pendingCents, 0);
    });

    test('8) pagamento excedente R\$ 100,00: excedente R\$ 5,50', () {
      final fx = fixtureOneDayEvent();
      final created = createViniciusStylePassage(
        fx.store,
        eventId: fx.eventId,
        dayId: fx.dayId,
        paidCents: 10000,
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: fx.dayId,
            amountCents: fare,
          ),
          PaymentAllocationSpec(
            passengerDraftIndex: 1,
            dayId: fx.dayId,
            amountCents: fare,
          ),
          PaymentAllocationSpec(
            passengerDraftIndex: 2,
            dayId: fx.dayId,
            amountCents: 3700,
          ),
        ],
      );
      final passage = fx.store.passageById(created.passageId)!;
      expect(fx.store.expectedCentsForPassage(passage), expectedThreePayers);
      expect(passage.paidCents, 10000);
      expect(passage.paidCents - expectedThreePayers, 550);
      expect(fx.store.financialStatus(passage), FinancialStatus.overpaid);
    });

    test('9) remoção válida de passageiro: esperado recalculado', () {
      final fx = fixtureOneDayEvent();
      final created = createViniciusStylePassage(
        fx.store,
        eventId: fx.eventId,
        dayId: fx.dayId,
      );
      final before = fx.store.expectedCentsForPassage(
        fx.store.passageById(created.passageId)!,
      );
      expect(before, expectedThreePayers);

      final impact = fx.store.describePassengerRemovalImpact(
        passageId: created.passageId,
        passengerId: created.payer3,
      );
      expect(impact!.canRemove, isTrue);

      final outcome = fx.store.removePassengerFromPassage(
        passageId: created.passageId,
        passengerId: created.payer3,
      );
      expect(outcome.result.ok, isTrue);
      expect(fx.store.passengerById(created.payer3), isNull);

      final after = fx.store.expectedCentsForPassage(
        fx.store.passageById(created.passageId)!,
      );
      expect(after, fare * 2); // dois pagantes pagantes
      expect(after, before - fare);
    });

    test(
      '10) remoção bloqueada por pagamento compartilhado: esperado preservado',
      () {
        final fx = fixtureOneDayEvent();
        final created = createViniciusStylePassage(
          fx.store,
          eventId: fx.eventId,
          dayId: fx.dayId,
        );
        expect(
          fx.store
              .addPayment(
                passageId: created.passageId,
                extraCents: fare * 2,
                method: PaymentMethod.pix,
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
        final expectedBefore = fx.store.expectedCentsForPassage(
          fx.store.passageById(created.passageId)!,
        );
        final paidBefore = fx.store.passageById(created.passageId)!.paidCents;

        final impact = fx.store.describePassengerRemovalImpact(
          passageId: created.passageId,
          passengerId: created.payer1,
        );
        expect(impact!.canRemove, isFalse);
        expect(
          impact.blocks,
          contains(PassengerRemovalBlockReason.sharedPayment),
        );

        final outcome = fx.store.removePassengerFromPassage(
          passageId: created.passageId,
          passengerId: created.payer1,
        );
        expect(outcome.result.ok, isFalse);
        expect(fx.store.passengerById(created.payer1), isNotNull);
        expect(
          fx.store.expectedCentsForPassage(
            fx.store.passageById(created.passageId)!,
          ),
          expectedBefore,
        );
        expect(fx.store.passageById(created.passageId)!.paidCents, paidBefore);
      },
    );

    test('11) exclusão válida de passagem: indicadores atualizados', () {
      final fx = fixtureOneDayEvent();
      final created = createViniciusStylePassage(
        fx.store,
        eventId: fx.eventId,
        dayId: fx.dayId,
        paidCents: expectedThreePayers,
        paymentAllocations: [
          for (var i = 0; i < 3; i++)
            PaymentAllocationSpec(
              passengerDraftIndex: i,
              dayId: fx.dayId,
              amountCents: fare,
            ),
        ],
      );
      final financeBefore = fx.store.financeSummary(fx.eventId);
      expect(financeBefore.expectedCents, expectedThreePayers);
      expect(financeBefore.paidCents, expectedThreePayers);

      final impact = fx.store.describePassageDeletionImpact(
        passageId: created.passageId,
      );
      expect(impact!.canDelete, isTrue);

      final outcome = fx.store.deletePassage(passageId: created.passageId);
      expect(outcome.result.ok, isTrue);
      expect(fx.store.passageById(created.passageId), isNull);

      final financeAfter = fx.store.financeSummary(fx.eventId);
      expect(financeAfter.expectedCents, 0);
      expect(financeAfter.paidCents, 0);
      expect(financeAfter.pendingCents, 0);
    });

    test('12) vários dias e passageiros com dias diferentes', () {
      final store = signedStore();
      final created = store.createEvent(
        theme: 'Multi-dia',
        kind: EventKind.circuitAssembly,
        start: DateTime(2026, 11, 15),
        end: DateTime(2026, 11, 16),
        dailyFareCents: fare,
      );
      expect(created.ok, isTrue);
      final eventId = created.message;
      final days = store.daysForEvent(eventId);
      expect(days, hasLength(2));
      final d1 = days[0].id;
      final d2 = days[1].id;

      final before = store.passagesForEvent(eventId).map((p) => p.id).toSet();
      expect(
        store
            .createPassage(
              eventId: eventId,
              buyerName: 'Multi',
              paidCents: 0,
              method: PaymentMethod.pix,
              confirmBypass: true,
              passengers: [
                PassengerDraft(
                  name: 'Só dia 1',
                  category: PassengerCategory.adult,
                  dayIds: [d1],
                ),
                PassengerDraft(
                  name: 'Dois dias',
                  category: PassengerCategory.adult,
                  dayIds: [d1, d2],
                ),
              ],
            )
            .ok,
        isTrue,
      );
      final passage = store
          .passagesForEvent(eventId)
          .firstWhere((p) => !before.contains(p.id));

      // 1 + 2 = 3 diárias
      expect(store.expectedCentsForPassage(passage), fare * 3);
      expect(store.financeSummary(eventId).expectedCents, fare * 3);
    });

    test('13) COLO esperado zero; pagante com diária integral', () {
      final fx = fixtureOneDayEvent();
      final created = createViniciusStylePassage(
        fx.store,
        eventId: fx.eventId,
        dayId: fx.dayId,
      );
      final event = fx.store.eventById(fx.eventId)!;
      final colo = fx.store.passengerById(created.coloId)!;
      final payer = fx.store.passengerById(created.payer1)!;

      expect(colo.isPayingForEvent(event), isFalse);
      expect(fx.store.expectedCentsForPassenger(colo, event), 0);
      expect(payer.isPayingForEvent(event), isTrue);
      expect(fx.store.expectedCentsForPassenger(payer, event), fare);
    });

    test(
      '14) paridade cartão da passagem × financeSummary × prévia do formulário',
      () {
        final fx = fixtureOneDayEvent();
        final drafts = [
          PassengerDraft(
            id: _vinP1Ref,
            name: 'Pagante 1',
            category: PassengerCategory.adult,
            dayIds: [fx.dayId],
          ),
          PassengerDraft(
            name: 'Pagante 2',
            category: PassengerCategory.adult,
            dayIds: [fx.dayId],
          ),
          PassengerDraft(
            name: 'Pagante 3',
            category: PassengerCategory.adult,
            dayIds: [fx.dayId],
          ),
          PassengerDraft(
            name: 'Bebê COLO',
            category: PassengerCategory.colo,
            birthDate: DateTime(2024, 1, 1),
            documentType: 'Certidão',
            documentNumber: 'VIN-COLO',
            responsiblePassengerId: _vinP1Ref,
            dayIds: [fx.dayId],
          ),
        ];
        final event = fx.store.eventById(fx.eventId)!;
        final preview = formPreviewCents(event: event, drafts: drafts);
        expect(preview, expectedThreePayers);

        final created = createViniciusStylePassage(
          fx.store,
          eventId: fx.eventId,
          dayId: fx.dayId,
        );
        final passage = fx.store.passageById(created.passageId)!;
        final card = fx.store.expectedCentsForPassage(passage);
        final dashboard = fx.store.financeSummary(fx.eventId).expectedCents;

        expect(card, preview);
        expect(dashboard, preview);
        expect(card, expectedThreePayers);

        // Adicionar pagamento não altera esperado.
        expect(
          fx.store
              .addPayment(
                passageId: created.passageId,
                extraCents: fare,
                method: PaymentMethod.pix,
                paymentAllocations: [
                  PaymentAllocationSpec(
                    passengerId: created.payer1,
                    dayId: fx.dayId,
                    amountCents: fare,
                  ),
                ],
              )
              .ok,
          isTrue,
        );
        expect(
          fx.store.expectedCentsForPassage(
            fx.store.passageById(created.passageId)!,
          ),
          expectedThreePayers,
        );
      },
    );
  });
}
