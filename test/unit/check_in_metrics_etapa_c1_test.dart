import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/check_in_metrics.dart';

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

  ({String passengerId, String allocationId}) createPaidAllocated(
    LocalAppStore store, {
    required String name,
    PassengerCategory category = PassengerCategory.adult,
    DateTime? birthDate,
    String? responsibleName,
    String vehicleId = 'car-1',
    String dayId = 'day-1',
  }) {
    final fare = store.eventById(SeedData.eventId)!.dailyFareCents;
    final before = store
        .passagesForEvent(SeedData.eventId)
        .map((p) => p.id)
        .toSet();
    expect(
      store
          .createPassage(
            eventId: SeedData.eventId,
            buyerName: name,
            paidCents: fare,
            method: PaymentMethod.pix,
            confirmBypass: true,
            passengers: [
              PassengerDraft(
                name: name,
                category: category,
                birthDate: birthDate,
                responsibleName: responsibleName,
                dayIds: [dayId],
              ),
            ],
            paymentAllocations: [
              PaymentAllocationSpec(
                passengerDraftIndex: 0,
                dayId: dayId,
                amountCents: fare,
              ),
            ],
          )
          .ok,
      isTrue,
    );
    final passage = store
        .passagesForEvent(SeedData.eventId)
        .firstWhere((p) => !before.contains(p.id));
    final passengerId = passage.passengerIds.first;
    expect(
      store
          .allocate(
            passengerId: passengerId,
            vehicleId: vehicleId,
            dayId: dayId,
          )
          .ok,
      isTrue,
    );
    final allocationId = store
        .allocationsForVehicleDay(vehicleId, dayId)
        .firstWhere((a) => a.passengerId == passengerId && a.isActive)
        .id;
    return (passengerId: passengerId, allocationId: allocationId);
  }

  List<Allocation> activesOn(
    LocalAppStore store,
    String vehicleId,
    String dayId,
  ) => store
      .allocationsForVehicleDay(vehicleId, dayId)
      .where((a) => a.isActive)
      .toList();

  test('todos pendentes', () {
    final store = signedStore();
    createPaidAllocated(store, name: 'A1');
    createPaidAllocated(store, name: 'A2');
    final list = activesOn(store, 'car-1', 'day-1');
    final m = CheckInListMetrics.fromDisplayList(
      displayList: list,
      store: store,
    );
    expect(m.totalActive, 2);
    expect(m.outbound.pending, 2);
    expect(m.outbound.attended, 0);
    expect(m.outbound.absent, 0);
    expect(m.inbound.pending, 2);
    expect(m.outbound.total, m.totalActive);
    expect(m.inbound.total, m.totalActive);
  });

  test('todos com ida e volta confirmadas', () {
    final store = signedStore();
    final a = createPaidAllocated(store, name: 'B1');
    final b = createPaidAllocated(store, name: 'B2');
    for (final id in [a.allocationId, b.allocationId]) {
      expect(
        store
            .setCheckInOutcome(
              allocationId: id,
              direction: 'OUTBOUND',
              outcome: CheckInOutcome.attended,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .setCheckInOutcome(
              allocationId: id,
              direction: 'RETURN',
              outcome: CheckInOutcome.attended,
            )
            .ok,
        isTrue,
      );
    }
    final m = CheckInListMetrics.fromDisplayList(
      displayList: activesOn(store, 'car-1', 'day-1'),
      store: store,
    );
    expect(m.outbound.attended, 2);
    expect(m.outbound.pending, 0);
    expect(m.inbound.attended, 2);
    expect(m.inbound.pending, 0);
  });

  test('todos com ausência na ida', () {
    final store = signedStore();
    final a = createPaidAllocated(store, name: 'C1');
    expect(
      store
          .setCheckInOutcome(
            allocationId: a.allocationId,
            direction: 'OUTBOUND',
            outcome: CheckInOutcome.absent,
          )
          .ok,
      isTrue,
    );
    final m = CheckInListMetrics.fromDisplayList(
      displayList: activesOn(store, 'car-1', 'day-1'),
      store: store,
    );
    expect(m.outbound.absent, 1);
    expect(m.outbound.pending, 0);
    expect(m.inbound.pending, 1);
  });

  test('todos com ausência na volta', () {
    final store = signedStore();
    final a = createPaidAllocated(store, name: 'D1');
    expect(
      store
          .setCheckInOutcome(
            allocationId: a.allocationId,
            direction: 'RETURN',
            outcome: CheckInOutcome.absent,
          )
          .ok,
      isTrue,
    );
    final m = CheckInListMetrics.fromDisplayList(
      displayList: activesOn(store, 'car-1', 'day-1'),
      store: store,
    );
    expect(m.inbound.absent, 1);
    expect(m.outbound.pending, 1);
  });

  test('combinação dos três estados e soma correta', () {
    final store = signedStore();
    final p = createPaidAllocated(store, name: 'Pend');
    final a = createPaidAllocated(store, name: 'Att');
    final x = createPaidAllocated(store, name: 'Abs');
    expect(
      store
          .setCheckInOutcome(
            allocationId: a.allocationId,
            direction: 'OUTBOUND',
            outcome: CheckInOutcome.attended,
          )
          .ok,
      isTrue,
    );
    expect(
      store
          .setCheckInOutcome(
            allocationId: x.allocationId,
            direction: 'OUTBOUND',
            outcome: CheckInOutcome.absent,
          )
          .ok,
      isTrue,
    );
    // Volta: misturar de forma independente
    expect(
      store
          .setCheckInOutcome(
            allocationId: p.allocationId,
            direction: 'RETURN',
            outcome: CheckInOutcome.absent,
          )
          .ok,
      isTrue,
    );
    expect(
      store
          .setCheckInOutcome(
            allocationId: a.allocationId,
            direction: 'RETURN',
            outcome: CheckInOutcome.attended,
          )
          .ok,
      isTrue,
    );

    final m = CheckInListMetrics.fromDisplayList(
      displayList: activesOn(store, 'car-1', 'day-1'),
      store: store,
    );
    expect(m.totalActive, 3);
    expect(m.outbound.attended, 1);
    expect(m.outbound.absent, 1);
    expect(m.outbound.pending, 1);
    expect(m.outbound.total, 3);
    expect(m.inbound.attended, 1);
    expect(m.inbound.absent, 1);
    expect(m.inbound.pending, 1);
    expect(m.inbound.total, 3);
  });

  test('ida e volta independentes', () {
    final store = signedStore();
    final a = createPaidAllocated(store, name: 'Ind');
    expect(
      store
          .setCheckInOutcome(
            allocationId: a.allocationId,
            direction: 'OUTBOUND',
            outcome: CheckInOutcome.absent,
          )
          .ok,
      isTrue,
    );
    final m = CheckInListMetrics.fromDisplayList(
      displayList: activesOn(store, 'car-1', 'day-1'),
      store: store,
    );
    expect(m.outbound.absent, 1);
    expect(m.inbound.pending, 1);
    expect(m.inbound.absent, 0);
  });

  test('filtro de menores e estudantes atualiza base', () {
    final store = signedStore();
    createPaidAllocated(store, name: 'Adulto F');
    createPaidAllocated(
      store,
      name: 'Menor F',
      category: PassengerCategory.minor,
      birthDate: DateTime(2015, 1, 1),
      responsibleName: 'Resp',
    );
    createPaidAllocated(
      store,
      name: 'Estudante F',
      category: PassengerCategory.student,
      responsibleName: 'Resp',
    );
    final all = activesOn(store, 'car-1', 'day-1');
    final minors = all.where((a) {
      final p = store.passengerById(a.passengerId)!;
      return p.category == PassengerCategory.minor;
    }).toList();
    final students = all.where((a) {
      final p = store.passengerById(a.passengerId)!;
      return p.category == PassengerCategory.student;
    }).toList();

    expect(
      CheckInListMetrics.fromDisplayList(
        displayList: all,
        store: store,
      ).totalActive,
      3,
    );
    expect(
      CheckInListMetrics.fromDisplayList(
        displayList: minors,
        store: store,
      ).totalActive,
      1,
    );
    expect(
      CheckInListMetrics.fromDisplayList(
        displayList: students,
        store: store,
      ).totalActive,
      1,
    );
  });

  test('busca por nome reduz total; A–Z não altera contagens', () {
    final store = signedStore();
    createPaidAllocated(store, name: 'Maria C1');
    createPaidAllocated(store, name: 'João C1');
    final all = activesOn(store, 'car-1', 'day-1');
    final searched = all.where((a) {
      final n = store.passengerById(a.passengerId)!.name.toLowerCase();
      return n.contains('maria');
    }).toList();
    final sorted = List<Allocation>.from(all)
      ..sort((a, b) {
        final na = store.passengerById(a.passengerId)!.name;
        final nb = store.passengerById(b.passengerId)!.name;
        return na.compareTo(nb);
      });

    final mAll = CheckInListMetrics.fromDisplayList(
      displayList: all,
      store: store,
    );
    final mSorted = CheckInListMetrics.fromDisplayList(
      displayList: sorted,
      store: store,
    );
    final mSearch = CheckInListMetrics.fromDisplayList(
      displayList: searched,
      store: store,
    );
    expect(mAll.totalActive, mSorted.totalActive);
    expect(mAll.outbound.pending, mSorted.outbound.pending);
    expect(mSearch.totalActive, 1);
  });

  test('desistentes e realocados inativos não entram como ativos', () {
    final store = signedStore();
    final paid = createPaidAllocated(store, name: 'Ativo Hist');
    // Seed a1 = Ana ativa em bus-1; marcar desistência cria histórico
    store.markDesisted(allocationId: 'a1');
    final mixed = [
      ...activesOn(store, 'car-1', 'day-1'),
      ...store
          .allocationsForVehicleDay('bus-1', 'day-1')
          .where((a) => a.status == AllocationStatus.desisted),
    ];
    final m = CheckInListMetrics.fromDisplayList(
      displayList: mixed,
      store: store,
    );
    expect(m.totalActive, 1);
    expect(m.inactiveDisplayed, greaterThanOrEqualTo(1));
    expect(m.outbound.total, 1);
    expect(store.passengerById(paid.passengerId), isNotNull);
  });

  test('alteração de estado atualiza métricas imediatamente', () {
    final store = signedStore();
    final a = createPaidAllocated(store, name: 'Live');
    final list = activesOn(store, 'car-1', 'day-1');
    var m = CheckInListMetrics.fromDisplayList(displayList: list, store: store);
    expect(m.outbound.pending, 1);

    store.setCheckInOutcome(
      allocationId: a.allocationId,
      direction: 'OUTBOUND',
      outcome: CheckInOutcome.attended,
    );
    m = CheckInListMetrics.fromDisplayList(displayList: list, store: store);
    expect(m.outbound.attended, 1);
    expect(m.outbound.pending, 0);

    store.setCheckInOutcome(
      allocationId: a.allocationId,
      direction: 'OUTBOUND',
      outcome: CheckInOutcome.absent,
    );
    m = CheckInListMetrics.fromDisplayList(displayList: list, store: store);
    expect(m.outbound.absent, 1);
    expect(m.outbound.attended, 0);

    store.revertCheckIn(a.allocationId, 'OUTBOUND');
    m = CheckInListMetrics.fromDisplayList(displayList: list, store: store);
    expect(m.outbound.pending, 1);
  });
}
