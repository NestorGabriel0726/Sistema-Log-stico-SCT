import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/financial_receipts_query.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final date1 = CivilDate.parse('2027-07-01');
  final date2 = CivilDate.parse('2027-07-02');

  ({LocalAppStore store, String event, String passage, String passenger,
    String first, String second}) fixture() {
    final store = LocalAppStore(applyOperationalSeed: false);
    store.signIn(name: 'Synthetic operator', role: UserRole.coordinator);
    final event = store.createEvent(
      theme: 'Synthetic receipts',
      kind: EventKind.regionalConvention,
      start: DateTime(2027, 7, 10),
      end: DateTime(2027, 7, 11),
      dailyFareCents: 12345,
    );
    expect(event.ok, isTrue, reason: event.message);
    final days = store.daysForEvent(event.message);
    expect(days, hasLength(2));
    final first = days.first.id;
    final second = days.last.id;
    final created = store.createPassage(
      eventId: event.message,
      buyerName: 'Synthetic buyer',
      paidCents: 12345,
      method: PaymentMethod.pix,
      registrationDate: date1,
      paymentDate: date1,
      payerNameSnapshot: 'Synthetic payer A',
      passengers: [
        PassengerDraft(name: 'Synthetic beneficiary', dayIds: [first, second]),
      ],
      paymentAllocations: [
        PaymentAllocationSpec(
          passengerDraftIndex: 0, dayId: first, amountCents: 6000,
        ),
        PaymentAllocationSpec(
          passengerDraftIndex: 0, dayId: second, amountCents: 6345,
        ),
      ],
    );
    expect(created.ok, isTrue, reason: created.message);
    final passage = store.passagesForEvent(event.message).single;
    return (
      store: store, event: event.message, passage: passage.id,
      passenger: passage.passengerIds.single, first: first, second: second,
    );
  }

  Future<LocalAppStore> reopen(LocalAppStore current) async {
    await current.flushPersist();
    expect(current.lastPersistError, isNull);
    final restored = LocalAppStore(applyOperationalSeed: false);
    await restored.hydrate();
    expect(restored.loadErrors, isEmpty);
    restored.signIn(name: 'Synthetic operator', role: UserRole.coordinator);
    return restored;
  }

  test('R612 dated mixed receipts match persisted cents and distinct counts',
      () async {
    final f = fixture();
    final original = f.store.passageById(f.passage)!.paymentRecords.single.toJson();
    final added = f.store.addPayment(
      passageId: f.passage,
      extraCents: 12345,
      method: PaymentMethod.cash,
      paymentDate: date2,
      payerNameSnapshot: 'Synthetic payer B',
      paymentAllocations: [
        PaymentAllocationSpec(
          passengerId: f.passenger, dayId: f.first, amountCents: 6345,
        ),
        PaymentAllocationSpec(
          passengerId: f.passenger, dayId: f.second, amountCents: 6000,
        ),
      ],
    );
    expect(added.ok, isTrue, reason: added.message);
    final records = f.store.passageById(f.passage)!.paymentRecords
        .map((r) => r.toJson()).toList();

    void verify(LocalAppStore current) {
      final passage = current.passageById(f.passage)!;
      expect(passage.paymentRecords.map((r) => r.toJson()).toList(), records);
      expect(passage.paymentRecords.first.toJson(), original);
      expect(passage.passengerIds, [f.passenger]);
      expect(passage.paidCents, 24690);
      expect(current.financialStatus(passage), FinancialStatus.paid);
      expect(passage.paymentRecords.map((r) => r.allocatedCents), [12345, 12345]);
      expect(passage.paymentRecords.map((r) => r.unallocatedCents), [0, 0]);
      for (final day in [f.first, f.second]) {
        final allocations = passage.paymentRecords
            .expand((r) => r.allocations!).where((a) => a.dayId == day).toList();
        expect(allocations, hasLength(2));
        expect(allocations.map((a) => a.passengerId), everyElement(f.passenger));
        expect(allocations.fold<int>(0, (sum, a) => sum + a.amountCents), 12345);
      }
      final finance = current.financeSummary(f.event);
      expect([finance.expectedCents, finance.paidCents, finance.pendingCents],
          [24690, 24690, 0]);
      final receipts = FinancialReceiptsQuery.query(
        passages: current.passagesForEvent(f.event),
        rangeStart: date2, rangeEnd: date1,
        dayLabelsById: {f.first: 'Day 1', f.second: 'Day 2'},
      );
      expect(receipts.days.map((d) => d.date.value), [date1.value, date2.value]);
      expect([receipts.periodPixCents, receipts.periodCashCents,
        receipts.periodTotalCents, receipts.periodTransactionCount,
        receipts.uniquePassageCount, receipts.uniqueBeneficiaryCount,
        receipts.undated.totalCents], [12345, 12345, 24690, 2, 1, 1, 0]);
      for (var i = 0; i < 2; i++) {
        final detail = receipts.days[i].transactions.single;
        expect(detail.passageId, f.passage);
        expect(detail.buyerName, 'Synthetic buyer');
        expect(detail.payerName, i == 0 ? 'Synthetic payer A' : 'Synthetic payer B');
        expect(detail.beneficiaryNames, ['Synthetic beneficiary']);
        expect(detail.eventDayLabels, ['Day 1', 'Day 2']);
      }
      final filtered = FinancialReceiptsQuery.query(
        passages: current.passagesForEvent(f.event), rangeStart: date2,
      );
      expect(filtered.days.single.date.value, date2.value);
      expect([filtered.periodPixCents, filtered.periodCashCents,
        filtered.periodTotalCents, filtered.periodTransactionCount], [0, 12345, 12345, 1]);
      expect(current.passageById(f.passage)!.paymentRecords
          .map((r) => r.toJson()).toList(), records);
    }

    verify(f.store);
    verify(await reopen(f.store));
  });

  test('R612 rejected excessive destination leaves receipt and balance intact',
      () async {
    final f = fixture();
    final original = f.store.passageById(f.passage)!.paymentRecords.single.toJson();

    void verify(LocalAppStore current) {
      final passage = current.passageById(f.passage)!;
      expect(passage.passengerIds, [f.passenger]);
      expect(passage.paidCents, 12345);
      expect(passage.paymentRecords.single.toJson(), original);
      final finance = current.financeSummary(f.event);
      expect([finance.expectedCents, finance.paidCents, finance.pendingCents],
          [24690, 12345, 12345]);
      final receipts = FinancialReceiptsQuery.query(
        passages: current.passagesForEvent(f.event),
      );
      expect(receipts.days.single.date.value, date1.value);
      expect([receipts.periodTotalCents, receipts.periodPixCents,
        receipts.periodCashCents, receipts.periodTransactionCount],
          [12345, 12345, 0, 1]);
      expect(FinancialReceiptsQuery.query(
        passages: current.passagesForEvent(f.event), rangeStart: date2,
      ).days, isEmpty);
    }

    verify(f.store);
    final rejected = f.store.addPayment(
      passageId: f.passage,
      extraCents: 12345,
      method: PaymentMethod.cash,
      paymentDate: date2,
      paymentAllocations: [
        PaymentAllocationSpec(
          passengerId: f.passenger, dayId: f.first, amountCents: 6345,
        ),
        PaymentAllocationSpec(
          passengerId: f.passenger, dayId: f.second, amountCents: 6001,
        ),
      ],
    );
    expect(rejected.ok, isFalse);
    expect(rejected.message, contains('ultrapassa'));
    verify(f.store);
    verify(await reopen(f.store));
  });
}
