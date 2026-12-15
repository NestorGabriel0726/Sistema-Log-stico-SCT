import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/passages_query.dart';
import 'package:transport_logistics/features/event/passengers_query.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  const fare = 12345;
  final registered = CivilDate.parse('2027-07-01');
  final paidLater = CivilDate.parse('2027-07-02');

  ({LocalAppStore store, String event, String day, String a, String b})
      fixture() {
    final store = LocalAppStore(applyOperationalSeed: false);
    store.signIn(name: 'Synthetic operator', role: UserRole.coordinator);
    final event = store.createEvent(
      theme: 'Synthetic passage queries',
      kind: EventKind.regionalConvention,
      start: DateTime(2027, 7, 10),
      end: DateTime(2027, 7, 10),
      dailyFareCents: fare,
    );
    expect(event.ok, isTrue, reason: event.message);
    final day = store.daysForEvent(event.message).single.id;
    for (final paid in [true, false]) {
      final result = store.createPassage(
        eventId: event.message,
        buyerName: paid ? 'Synthetic buyer A' : 'Synthetic buyer B',
        paidCents: paid ? fare : 0,
        method: PaymentMethod.pix,
        registrationDate: registered,
        paymentDate: paid ? registered : null,
        passengers: [
          PassengerDraft(
            name: 'Synthetic namesake',
            category: PassengerCategory.adult,
            documentType: 'CPF',
            documentNumber: paid ? 'R612-A' : 'R612-B',
            dayIds: [day],
          ),
        ],
        paymentAllocations: [
          if (paid)
            PaymentAllocationSpec(
              passengerDraftIndex: 0, dayId: day, amountCents: fare,
            ),
        ],
      );
      expect(result.ok, isTrue, reason: result.message);
    }
    final passages = store.passagesForEvent(event.message);
    expect(passages, hasLength(2));
    return (
      store: store, event: event.message, day: day,
      a: passages.singleWhere((p) => p.buyerName == 'Synthetic buyer A').id,
      b: passages.singleWhere((p) => p.buyerName == 'Synthetic buyer B').id,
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

  test('R612 passage and passenger payment filters agree after two hydrations',
      () async {
    final f = fixture();
    final a = f.store.passageById(f.a)!;
    final b = f.store.passageById(f.b)!;
    final idA = a.passengerIds.single;
    final idB = b.passengerIds.single;
    final recordA = a.paymentRecords.single.toJson();
    expect(idA, isNot(idB));

    void verify(LocalAppStore current, bool settled) {
      final passages = current.passagesForEvent(f.event);
      final passengers = current.passengersForEvent(f.event);
      expect(passages.map((p) => p.id).toSet(), {f.a, f.b});
      expect(passengers.map((p) => p.id).toSet(), {idA, idB});
      expect(passengers.map((p) => p.name), everyElement('Synthetic namesake'));
      expect(current.passageById(f.a)!.paymentRecords.single.toJson(), recordA);
      final passCounts = PassagesQuery.countByStatus(
        passages: passages,
        financialStatusOf: current.financialStatus,
        passengersOf: (g) =>
            g.passengerIds.map(current.passengerById).whereType<Passenger>(),
      );
      FinancialStatus? status(String id) {
        final passage = current.passageById(id);
        return passage == null ? null : current.financialStatus(passage);
      }
      final event = current.eventById(f.event)!;
      final paxCounts = PassengersQuery.countByFilter(
        passengers: passengers, event: event,
        financialStatusOfPassage: status,
      );
      expect([passCounts.all, passCounts.finance, paxCounts.all, paxCounts.unpaid],
          [2, settled ? 0 : 1, 2, settled ? 0 : 1]);
      final pending = PassengersQuery.applyFilter(
        passengers: passengers, filter: PassengersStatusFilter.unpaid,
        event: event, financialStatusOfPassage: status,
      );
      expect(pending.map((p) => p.id).toList(),
          settled ? <String>[] : [idB]);
      final finance = current.financeSummary(f.event);
      expect([finance.expectedCents, finance.paidCents, finance.pendingCents],
          [fare * 2, settled ? fare * 2 : fare, settled ? 0 : fare]);
    }

    verify(f.store, false);
    final restored = await reopen(f.store);
    verify(restored, false);
    final added = restored.addPayment(
      passageId: f.b, extraCents: fare, method: PaymentMethod.cash,
      paymentDate: paidLater,
      paymentAllocations: [
        PaymentAllocationSpec(passengerId: idB, dayId: f.day, amountCents: fare),
      ],
    );
    expect(added.ok, isTrue, reason: added.message);
    verify(restored, true);
    verify(await reopen(restored), true);
  });

  test('R612 registration and same-date receipts keep unique passages on hydrate',
      () async {
    final f = fixture();
    final b = f.store.passageById(f.b)!;
    final original = f.store.passageById(f.a)!.paymentRecords.single.toJson();
    for (final cents in [6000, 6345]) {
      final added = f.store.addPayment(
        passageId: b.id, extraCents: cents, method: PaymentMethod.cash,
        paymentDate: registered,
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: b.passengerIds.single, dayId: f.day, amountCents: cents,
          ),
        ],
      );
      expect(added.ok, isTrue, reason: added.message);
    }
    final records = f.store.passageById(f.b)!.paymentRecords
        .map((r) => r.toJson()).toList();

    void verify(LocalAppStore current) {
      final passages = current.passagesForEvent(f.event);
      final result = PassagesQuery.queryByDate(
        passages: passages, date: registered,
      );
      expect([result.uniquePassageCount, result.registeredCount,
        result.withPaymentsCount, result.transactionCount, result.receivedCents],
          [2, 2, 2, 3, 24690]);
      final rowA = result.items.singleWhere((r) => r.passage.id == f.a);
      final rowB = result.items.singleWhere((r) => r.passage.id == f.b);
      expect(rowA.registeredOnDate, isTrue);
      expect(rowB.registeredOnDate, isTrue);
      expect(rowA.paymentsOnDate.single.toJson(), original);
      expect(rowB.paymentsOnDate.map((r) => r.toJson()).toList(), records);
      expect([rowA.receivedOnDateCents, rowB.receivedOnDateCents], [fare, fare]);
      final empty = PassagesQuery.queryByDate(
        passages: passages, date: paidLater,
      );
      expect([empty.uniquePassageCount, empty.transactionCount, empty.receivedCents],
          [0, 0, 0]);
      final finance = current.financeSummary(f.event);
      expect([finance.expectedCents, finance.paidCents, finance.pendingCents],
          [24690, 24690, 0]);
    }

    verify(f.store);
    verify(await reopen(f.store));
  });
}
