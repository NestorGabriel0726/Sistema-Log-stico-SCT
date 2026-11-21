import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/check_in_list_query.dart';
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

  ({String passengerId, String allocationId}) createPaidOn(
    LocalAppStore store, {
    required String name,
    required String vehicleId,
    String dayId = 'day-1',
    PassengerCategory category = PassengerCategory.adult,
    DateTime? birthDate,
    String? responsibleName,
    String? stopId,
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
            stopId: stopId,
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

  test(
    'Todos: ativos com 3 estados; exclui desistência e origem realocada',
    () {
      final store = signedStore();
      final pending = createPaidOn(store, name: 'Pend C2', vehicleId: 'car-1');
      final attended = createPaidOn(store, name: 'Att C2', vehicleId: 'car-1');
      final absent = createPaidOn(store, name: 'Abs C2', vehicleId: 'car-1');
      expect(
        store
            .setCheckInOutcome(
              allocationId: attended.allocationId,
              direction: 'OUTBOUND',
              outcome: CheckInOutcome.attended,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .setCheckInOutcome(
              allocationId: absent.allocationId,
              direction: 'OUTBOUND',
              outcome: CheckInOutcome.absent,
            )
            .ok,
        isTrue,
      );
      expect(store.markDesisted(allocationId: pending.allocationId).ok, isTrue);

      final vehicleDay = store.allocationsForVehicleDay('car-1', 'day-1');
      final todos = CheckInListQuery.baseForFilter(
        vehicleDayAllocs: vehicleDay,
        filter: CheckInListFilter.all,
      );
      expect(todos.every((x) => x.isActive), isTrue);
      expect(todos.any((x) => x.status == AllocationStatus.desisted), isFalse);
      expect(
        todos.map((x) => x.id),
        containsAll([attended.allocationId, absent.allocationId]),
      );
      expect(todos.map((x) => x.id), isNot(contains(pending.allocationId)));

      final metrics = CheckInListMetrics.fromDisplayList(
        displayList: todos,
        store: store,
      );
      expect(metrics.totalActive, 2);
      expect(metrics.outbound.attended, 1);
      expect(metrics.outbound.absent, 1);
      expect(metrics.outbound.pending, 0);
    },
  );

  test('Desistências: só status desisted; substituto ativo não entra', () {
    final store = signedStore();
    final fare = store.eventById(SeedData.eventId)!.dailyFareCents;
    final before = store
        .passagesForEvent(SeedData.eventId)
        .map((p) => p.id)
        .toSet();
    // Fluxo real pós-gate G: titular + reserva quitados; reserva assume a vaga.
    expect(
      store
          .createPassage(
            eventId: SeedData.eventId,
            buyerName: 'Fam C2',
            paidCents: fare * 2,
            method: PaymentMethod.pix,
            confirmBypass: true,
            passengers: const [
              PassengerDraft(
                name: 'Original C2',
                category: PassengerCategory.adult,
                dayIds: ['day-1'],
              ),
              PassengerDraft(
                name: 'Reserva C2',
                category: PassengerCategory.adult,
                dayIds: ['day-1'],
              ),
            ],
            paymentAllocations: [
              PaymentAllocationSpec(
                passengerDraftIndex: 0,
                dayId: 'day-1',
                amountCents: fare,
              ),
              PaymentAllocationSpec(
                passengerDraftIndex: 1,
                dayId: 'day-1',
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
    final originId = passage.passengerIds[0];
    final reservaId = passage.passengerIds[1];
    expect(
      store
          .allocate(passengerId: originId, vehicleId: 'car-1', dayId: 'day-1')
          .ok,
      isTrue,
    );
    final originAllocId = store
        .allocationsForVehicleDay('car-1', 'day-1')
        .firstWhere((a) => a.passengerId == originId && a.isActive)
        .id;
    expect(
      store
          .markDesisted(
            allocationId: originAllocId,
            substitute: const PassengerDraft(
              name: 'Reserva C2',
              category: PassengerCategory.adult,
              dayIds: ['day-1'],
            ),
          )
          .ok,
      isTrue,
    );

    final vehicleDay = store.allocationsForVehicleDay('car-1', 'day-1');
    final desisted = CheckInListQuery.baseForFilter(
      vehicleDayAllocs: vehicleDay,
      filter: CheckInListFilter.desisted,
    );
    expect(desisted, hasLength(1));
    expect(desisted.single.status, AllocationStatus.desisted);
    expect(desisted.single.id, originAllocId);
    expect(desisted.single.substitutePassengerId, reservaId);

    final todos = CheckInListQuery.baseForFilter(
      vehicleDayAllocs: vehicleDay,
      filter: CheckInListFilter.all,
    );
    final sub = todos.singleWhere((a) => a.passengerId == reservaId);
    // Reserva existente: vínculo via substitutePassengerId (não replacedPassengerId).
    expect(sub.replacedPassengerId, isNull);
    expect(
      CheckInListQuery.isActiveSubstitute(sub, sameDayAllocs: vehicleDay),
      isTrue,
    );
    expect(
      CheckInListQuery.replacedPassengerIdOf(
        allocation: sub,
        sameDayAllocs: vehicleDay,
      ),
      originId,
    );
    expect(
      CheckInListQuery.baseForFilter(
        vehicleDayAllocs: vehicleDay,
        filter: CheckInListFilter.relocations,
      ).any((a) => a.id == sub.id),
      isFalse,
    );
    expect(
      CheckInListQuery.isRelocationDestination(
        allocation: sub,
        sameDayAllocs: vehicleDay,
      ),
      isFalse,
    );

    final metricsDesisted = CheckInListMetrics.fromDisplayList(
      displayList: desisted,
      store: store,
    );
    expect(metricsDesisted.totalActive, 0);

    final metricsTodos = CheckInListMetrics.fromDisplayList(
      displayList: todos,
      store: store,
    );
    expect(metricsTodos.totalActive, 1);
  });

  test('Realocações: origem relocated; destino ativo fica em Todos', () {
    final store = signedStore();
    final created = createPaidOn(store, name: 'Move C2', vehicleId: 'car-1');
    expect(
      store
          .relocate(
            allocationId: created.allocationId,
            targetVehicleId: 'bus-2',
            confirmed: true,
          )
          .ok,
      isTrue,
    );

    final originVehicle = store.allocationsForVehicleDay('car-1', 'day-1');
    final destVehicle = store.allocationsForVehicleDay('bus-2', 'day-1');

    final origins = CheckInListQuery.baseForFilter(
      vehicleDayAllocs: originVehicle,
      filter: CheckInListFilter.relocations,
    );
    expect(origins, hasLength(1));
    expect(origins.single.status, AllocationStatus.relocated);
    expect(origins.single.id, created.allocationId);
    expect(origins.single.relocatedToVehicleId, 'bus-2');

    expect(
      CheckInListQuery.baseForFilter(
        vehicleDayAllocs: originVehicle,
        filter: CheckInListFilter.all,
      ).any((a) => a.id == created.allocationId),
      isFalse,
    );

    final todosDest = CheckInListQuery.baseForFilter(
      vehicleDayAllocs: destVehicle,
      filter: CheckInListFilter.all,
    );
    final dest = todosDest.firstWhere(
      (a) => a.passengerId == created.passengerId && a.isActive,
    );
    expect(dest.replacedPassengerId, isNull);
    expect(
      CheckInListQuery.isRelocationDestination(
        allocation: dest,
        sameDayAllocs: store.allocationsForEvent(
          SeedData.eventId,
          activeOnly: false,
        ),
      ),
      isTrue,
    );
    expect(
      CheckInListQuery.baseForFilter(
        vehicleDayAllocs: destVehicle,
        filter: CheckInListFilter.relocations,
      ).any((a) => a.id == dest.id),
      isFalse,
    );

    expect(
      store
          .setCheckInOutcome(
            allocationId: created.allocationId,
            direction: 'OUTBOUND',
            outcome: CheckInOutcome.attended,
          )
          .ok,
      isFalse,
    );
    expect(
      store
          .setCheckInOutcome(
            allocationId: dest.id,
            direction: 'OUTBOUND',
            outcome: CheckInOutcome.attended,
          )
          .ok,
      isTrue,
    );
  });

  test('A–Z altera só ordenação; métricas C1 iguais; off restaura posição', () {
    final store = signedStore();
    createPaidOn(store, name: 'Zeta', vehicleId: 'car-1');
    createPaidOn(store, name: 'Alpha', vehicleId: 'car-1');
    final base = CheckInListQuery.baseForFilter(
      vehicleDayAllocs: store.allocationsForVehicleDay('car-1', 'day-1'),
      filter: CheckInListFilter.all,
    );
    final byPosition = List<Allocation>.from(base);
    final alpha = CheckInListQuery.applySort(
      list: base,
      sortAlpha: true,
      passengerById: store.passengerById,
    );
    final original = CheckInListQuery.applySort(
      list: byPosition,
      sortAlpha: false,
      passengerById: store.passengerById,
    );
    expect(store.passengerById(alpha.first.passengerId)!.name, 'Alpha');
    expect(original.map((a) => a.id), byPosition.map((a) => a.id));
    expect(alpha.map((a) => a.id).toSet(), original.map((a) => a.id).toSet());

    final m1 = CheckInListMetrics.fromDisplayList(
      displayList: alpha,
      store: store,
    );
    final m2 = CheckInListMetrics.fromDisplayList(
      displayList: original,
      store: store,
    );
    expect(m1.totalActive, m2.totalActive);
    expect(m1.outbound.pending, m2.outbound.pending);
  });

  test('busca, menores, estudantes e parada sobre base Todos', () {
    final store = signedStore();
    final veh = store.vehicleById('bus-1')!;
    const stopA = VehicleStop(id: 'c2-st-a', name: 'Parada A C2', sequence: 1);
    const stopB = VehicleStop(id: 'c2-st-b', name: 'Parada B C2', sequence: 2);
    expect(
      store.updateVehicle(veh.copyWith(stops: const [stopA, stopB])).ok,
      isTrue,
    );

    createPaidOn(
      store,
      name: 'Adulto Busca',
      vehicleId: 'bus-1',
      stopId: stopA.id,
    );
    createPaidOn(
      store,
      name: 'Menor Busca',
      vehicleId: 'bus-1',
      category: PassengerCategory.minor,
      birthDate: DateTime(2015, 5, 1),
      responsibleName: 'Resp',
      stopId: stopB.id,
    );
    createPaidOn(
      store,
      name: 'Estudante Busca',
      vehicleId: 'bus-1',
      category: PassengerCategory.student,
      responsibleName: 'Resp',
      stopId: stopA.id,
    );

    final base = CheckInListQuery.baseForFilter(
      vehicleDayAllocs: store.allocationsForVehicleDay('bus-1', 'day-1'),
      filter: CheckInListFilter.all,
    );
    // Seed já tem alocações ativas em bus-1; filtros restringem o conjunto.
    final minors = CheckInListQuery.applyContentFilters(
      base: base,
      filterMinor: true,
      filterStudent: false,
      filterColo: false,
      filterStopId: null,
      searchQuery: '',
      passengerById: store.passengerById,
    );
    expect(
      minors.every(
        (a) =>
            store.passengerById(a.passengerId)!.category ==
            PassengerCategory.minor,
      ),
      isTrue,
    );
    expect(
      minors.any(
        (a) => store.passengerById(a.passengerId)!.name == 'Menor Busca',
      ),
      isTrue,
    );

    final students = CheckInListQuery.applyContentFilters(
      base: base,
      filterMinor: false,
      filterStudent: true,
      filterColo: false,
      filterStopId: null,
      searchQuery: '',
      passengerById: store.passengerById,
    );
    expect(
      students.every(
        (a) =>
            store.passengerById(a.passengerId)!.category ==
            PassengerCategory.student,
      ),
      isTrue,
    );

    final byStop = CheckInListQuery.applyContentFilters(
      base: base,
      filterMinor: false,
      filterStudent: false,
      filterColo: false,
      filterStopId: stopB.id,
      searchQuery: '',
      passengerById: store.passengerById,
    );
    expect(byStop, hasLength(1));
    expect(store.passengerById(byStop.single.passengerId)!.name, 'Menor Busca');

    final searched = CheckInListQuery.applyContentFilters(
      base: base,
      filterMinor: false,
      filterStudent: false,
      filterColo: false,
      filterStopId: null,
      searchQuery: 'Adulto',
      passengerById: store.passengerById,
    );
    expect(searched, hasLength(1));
    expect(
      store.passengerById(searched.single.passengerId)!.name,
      'Adulto Busca',
    );
  });
}
