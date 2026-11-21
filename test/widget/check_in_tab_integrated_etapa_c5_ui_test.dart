import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/check_in_list_query.dart';
import 'package:transport_logistics/features/event/check_in_vehicle_team.dart';

import '../support/check_in_c5_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('C5 · seleção e contexto', () {
    testWidgets('estado inicial mostra dias sem auto-seleção', (tester) async {
      final h = CheckInC5Harness(CheckInC5Harness.signedCoordinator());
      await h.pumpTab(tester);
      final days = h.store.daysForEvent(CheckInC5Harness.eventId);
      expect(days, isNotEmpty);
      expect(
        find.byKey(const ValueKey('checkin-day-selection')),
        findsOneWidget,
      );
      expect(find.text('Selecione o dia'), findsOneWidget);
      expect(find.byKey(const ValueKey('checkin-search-field')), findsNothing);
      expect(
        find.byKey(const ValueKey('checkin-vehicle-selection')),
        findsNothing,
      );
      for (final d in days) {
        expect(find.byKey(ValueKey('checkin-day-${d.id}')), findsOneWidget);
      }
    });

    testWidgets('troca de dia e veículo isola alocações', (tester) async {
      final h = CheckInC5Harness(CheckInC5Harness.signedCoordinator());
      final a = h.createPaid(
        name: 'C5 Isola Dia1 Bus1',
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
      );
      final b = h.createPaid(
        name: 'C5 Isola Dia2 Bus2',
        vehicleId: CheckInC5Harness.bus2,
        dayId: CheckInC5Harness.day2,
      );
      await h.pumpTab(tester, size: const Size(768, 1024));

      await h.openWorkspace(
        tester,
        dayId: CheckInC5Harness.day1,
        vehicleId: CheckInC5Harness.bus1,
      );
      await h.search(tester, 'C5 Isola');
      expect(find.textContaining('C5 Isola Dia1 Bus1'), findsWidgets);
      expect(find.textContaining('C5 Isola Dia2 Bus2'), findsNothing);
      expect(
        find.byKey(ValueKey('segment-out-${a.allocationId}')),
        findsOneWidget,
      );

      await h.backToVehicles(tester);
      await h.backToDays(tester);
      await h.openWorkspace(
        tester,
        dayId: CheckInC5Harness.day2,
        vehicleId: CheckInC5Harness.bus2,
      );
      await h.search(tester, 'C5 Isola');
      expect(find.textContaining('C5 Isola Dia2 Bus2'), findsWidgets);
      expect(find.textContaining('C5 Isola Dia1 Bus1'), findsNothing);
      expect(
        find.byKey(ValueKey('segment-out-${b.allocationId}')),
        findsOneWidget,
      );
      h.expectNoException(tester);
    });

    testWidgets('capitão só vê veículo atribuído', (tester) async {
      // Designação exige canManageEvent; depois entra como capitão.
      final capStore = CheckInC5Harness.signedCoordinator();
      expect(
        capStore
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: CheckInC5Harness.bus2,
              captainPassengerId: 'p4',
              helperPassengerId: null,
            )
            .ok,
        isTrue,
      );
      capStore.signIn(
        name: 'Capitão C5',
        role: UserRole.captain,
        assignedVehicleId: CheckInC5Harness.bus2,
      );
      final harness = CheckInC5Harness(capStore);
      await harness.pumpTab(tester);
      await harness.selectDay(tester, 'Sexta-feira');
      expect(find.textContaining('Ônibus 01'), findsNothing);
      expect(find.textContaining('Ônibus 02'), findsWidgets);
      await harness.selectVehicleContaining(tester, 'Ônibus 02');
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('checkin-team-captain')))
            .data,
        capStore.passengerById('p4')!.name,
      );
    });
  });

  group('C5 · C0 estados ida/volta na UI', () {
    testWidgets('fluxo completo: confirmar, ausência, corrigir e reverter', (
      tester,
    ) async {
      final h = CheckInC5Harness(CheckInC5Harness.signedCoordinator());
      final p = h.createPaid(
        name: 'C5 Fluxo Trechos',
        vehicleId: CheckInC5Harness.car1,
        dayId: CheckInC5Harness.day1,
      );
      await h.pumpTab(
        tester,
        size: const Size(430, 900),
        initialDayId: CheckInC5Harness.day1,
        initialVehicleId: CheckInC5Harness.car1,
      );
      await h.search(tester, 'C5 Fluxo Trechos');

      expect(
        h.store.checkInSegmentStatus(p.allocationId, 'OUTBOUND'),
        CheckInSegmentStatus.pending,
      );
      expect(
        h.store.checkInSegmentStatus(p.allocationId, 'RETURN'),
        CheckInSegmentStatus.pending,
      );
      expect(find.text('Pendente'), findsWidgets);

      await h.registerAttendedViaUi(
        tester,
        allocationId: p.allocationId,
        direction: 'OUTBOUND',
      );
      expect(
        h.store.checkInSegmentStatus(p.allocationId, 'OUTBOUND'),
        CheckInSegmentStatus.attended,
      );
      expect(
        h.store.checkInSegmentStatus(p.allocationId, 'RETURN'),
        CheckInSegmentStatus.pending,
      );

      await h.registerAttendedViaUi(
        tester,
        allocationId: p.allocationId,
        direction: 'RETURN',
      );
      expect(
        h.store.checkInSegmentStatus(p.allocationId, 'RETURN'),
        CheckInSegmentStatus.attended,
      );

      // Corrigir volta para ausência (confirmação).
      await h.registerAbsentViaUi(
        tester,
        allocationId: p.allocationId,
        direction: 'RETURN',
      );
      expect(
        h.store.checkInSegmentStatus(p.allocationId, 'OUTBOUND'),
        CheckInSegmentStatus.attended,
      );
      expect(
        h.store.checkInSegmentStatus(p.allocationId, 'RETURN'),
        CheckInSegmentStatus.absent,
      );

      // Ida ausente / volta já ausente — corrigir ida.
      await h.registerAbsentViaUi(
        tester,
        allocationId: p.allocationId,
        direction: 'OUTBOUND',
      );
      expect(
        h.store.checkInSegmentStatus(p.allocationId, 'OUTBOUND'),
        CheckInSegmentStatus.absent,
      );
      expect(
        h.store.checkInSegmentStatus(p.allocationId, 'RETURN'),
        CheckInSegmentStatus.absent,
      );

      // Corrigir ausência da ida para comparecimento.
      await h.registerAttendedViaUi(
        tester,
        allocationId: p.allocationId,
        direction: 'OUTBOUND',
      );
      expect(
        h.store.checkInSegmentStatus(p.allocationId, 'OUTBOUND'),
        CheckInSegmentStatus.attended,
      );
      expect(
        h.store.checkInSegmentStatus(p.allocationId, 'RETURN'),
        CheckInSegmentStatus.absent,
      );

      await h.revertToPendingViaUi(
        tester,
        allocationId: p.allocationId,
        direction: 'RETURN',
      );
      expect(
        h.store.checkInSegmentStatus(p.allocationId, 'RETURN'),
        CheckInSegmentStatus.pending,
      );
      expect(
        h.store.checkInSegmentStatus(p.allocationId, 'OUTBOUND'),
        CheckInSegmentStatus.attended,
      );
      h.expectNoException(tester);
    });
  });

  group('C5 · C1 indicadores', () {
    testWidgets('métricas acompanham lista, filtros e inativos', (
      tester,
    ) async {
      final h = CheckInC5Harness(CheckInC5Harness.signedCoordinator());
      final a = h.createPaid(
        name: 'C5 Met Att',
        vehicleId: CheckInC5Harness.car1,
        dayId: CheckInC5Harness.day1,
      );
      final b = h.createPaid(
        name: 'C5 Met Abs',
        vehicleId: CheckInC5Harness.car1,
        dayId: CheckInC5Harness.day1,
      );
      final c = h.createPaid(
        name: 'C5 Met Pend',
        vehicleId: CheckInC5Harness.car1,
        dayId: CheckInC5Harness.day1,
      );
      expect(
        h.store
            .setCheckInOutcome(
              allocationId: a.allocationId,
              direction: 'OUTBOUND',
              outcome: CheckInOutcome.attended,
            )
            .ok,
        isTrue,
      );
      expect(
        h.store
            .setCheckInOutcome(
              allocationId: b.allocationId,
              direction: 'OUTBOUND',
              outcome: CheckInOutcome.absent,
            )
            .ok,
        isTrue,
      );
      expect(h.store.markDesisted(allocationId: c.allocationId).ok, isTrue);

      await h.pumpTab(
        tester,
        size: const Size(768, 1024),
        initialDayId: CheckInC5Harness.day1,
        initialVehicleId: CheckInC5Harness.car1,
      );
      await h.search(tester, 'C5 Met');

      var m = h.metricsFor(
        vehicleId: CheckInC5Harness.car1,
        dayId: CheckInC5Harness.day1,
        searchQuery: 'C5 Met',
      );
      expect(m.totalActive, 2);
      expect(m.outbound.attended, 1);
      expect(m.outbound.absent, 1);
      expect(m.outbound.pending, 0);
      expect(m.outbound.total, m.totalActive);
      expect(m.inbound.pending, 2);
      expect(find.text('${m.totalActive}'), findsWidgets);
      expect(find.text('Compareceram'), findsOneWidget);

      await h.clearSearch(tester);
      await h.tapFilterChip(tester, 'Desistências');
      expect(find.textContaining('Lista filtrada'), findsOneWidget);
      expect(find.textContaining('histórico'), findsWidgets);
      m = h.metricsFor(
        vehicleId: CheckInC5Harness.car1,
        dayId: CheckInC5Harness.day1,
        filter: CheckInListFilter.desisted,
      );
      expect(m.totalActive, 0);
      expect(m.inactiveDisplayed, greaterThanOrEqualTo(1));
      expect(find.text('0'), findsWidgets);
      h.expectNoException(tester);
    });
  });

  group('C5 · C2 filtros e ordenação', () {
    testWidgets('Todos, busca, A–Z, desistência, realocação e substituição', (
      tester,
    ) async {
      final h = CheckInC5Harness(CheckInC5Harness.signedCoordinator());
      final fare = h.store.eventById(SeedData.eventId)!.dailyFareCents;

      // Stops em bus-1 para filtro de parada.
      final bus1 = h.store.vehicleById(CheckInC5Harness.bus1)!;
      const stopA = VehicleStop(
        id: 'c5-st-a',
        name: 'Parada C5 A',
        sequence: 1,
      );
      const stopB = VehicleStop(
        id: 'c5-st-b',
        name: 'Parada C5 B',
        sequence: 2,
      );
      expect(
        h.store.updateVehicle(bus1.copyWith(stops: const [stopA, stopB])).ok,
        isTrue,
      );

      h.createPaid(
        name: 'C5 Adulto Alpha',
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
        stopId: stopA.id,
      );
      h.createPaid(
        name: 'C5 Zeta Menor',
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
        category: PassengerCategory.minor,
        birthDate: DateTime(2015, 1, 1),
        responsibleName: 'Resp C5',
        stopId: stopB.id,
      );
      h.createPaid(
        name: 'C5 Estudante',
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
        category: PassengerCategory.student,
        responsibleName: 'Resp Est',
        stopId: stopA.id,
      );

      // Desistência + reserva (substituição).
      final beforePassages = h.store
          .passagesForEvent(SeedData.eventId)
          .map((p) => p.id)
          .toSet();
      expect(
        h.store
            .createPassage(
              eventId: SeedData.eventId,
              buyerName: 'C5 Fam Sub',
              paidCents: fare * 2,
              method: PaymentMethod.pix,
              confirmBypass: true,
              passengers: const [
                PassengerDraft(
                  name: 'C5 Titular Desiste',
                  category: PassengerCategory.adult,
                  dayIds: ['day-1'],
                ),
                PassengerDraft(
                  name: 'C5 Reserva Assume',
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
      final passage = h.store
          .passagesForEvent(SeedData.eventId)
          .firstWhere((p) => !beforePassages.contains(p.id));
      final titularId = passage.passengerIds[0];
      final reservaId = passage.passengerIds[1];
      expect(
        h.store
            .allocate(
              passengerId: titularId,
              vehicleId: CheckInC5Harness.bus1,
              dayId: CheckInC5Harness.day1,
              stopId: stopA.id,
            )
            .ok,
        isTrue,
      );
      final titularAlloc = h.store
          .allocationsForVehicleDay(
            CheckInC5Harness.bus1,
            CheckInC5Harness.day1,
          )
          .firstWhere((a) => a.passengerId == titularId && a.isActive)
          .id;
      expect(
        h.store
            .markDesisted(
              allocationId: titularAlloc,
              substitute: const PassengerDraft(
                name: 'C5 Reserva Assume',
                category: PassengerCategory.adult,
                dayIds: ['day-1'],
              ),
              substituteStopId: stopA.id,
            )
            .ok,
        isTrue,
      );

      // Realocação: origem bus-1 → destino bus-2.
      final moved = h.createPaid(
        name: 'C5 Realocado Move',
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
        stopId: stopA.id,
      );
      expect(
        h.store
            .relocate(
              allocationId: moved.allocationId,
              targetVehicleId: CheckInC5Harness.bus2,
              targetStopId: null,
              confirmed: true,
            )
            .ok,
        isTrue,
      );

      await h.pumpTab(
        tester,
        size: const Size(768, 1024),
        initialDayId: CheckInC5Harness.day1,
        initialVehicleId: CheckInC5Harness.bus1,
      );

      // Todos inicial (após expandir filtros UX-C1).
      await h.expandFiltersIfNeeded(tester);
      expect(
        tester
            .widget<FilterChip>(
              find.byKey(const ValueKey('checkin-filter-all')),
            )
            .selected,
        isTrue,
      );

      await h.search(tester, 'C5 Adulto Alpha');
      expect(find.textContaining('C5 Adulto Alpha'), findsWidgets);
      final mSearch = h.metricsFor(
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
        searchQuery: 'C5 Adulto Alpha',
      );
      expect(mSearch.totalActive, 1);
      expect(find.text('1'), findsWidgets);

      await h.clearSearch(tester);
      await h.tapFilterChip(tester, 'Menores');
      expect(find.textContaining('Lista filtrada'), findsOneWidget);
      expect(find.textContaining('C5 Zeta Menor'), findsWidgets);

      await h.tapFilterChip(tester, 'Menores'); // off
      await h.tapFilterChip(tester, 'Estudantes');
      expect(find.textContaining('C5 Estudante'), findsWidgets);

      await h.tapFilterChip(tester, 'Estudantes');
      await h.tapFilterChip(tester, 'Desistências');
      expect(find.textContaining('C5 Titular Desiste'), findsWidgets);
      // Reserva pode aparecer só no subtítulo "Substituído por …", sem ação de check-in.
      expect(
        find.byKey(
          ValueKey(
            'segment-out-${h.store.allocationsForVehicleDay(CheckInC5Harness.bus1, CheckInC5Harness.day1).firstWhere((a) => a.passengerId == reservaId && a.isActive).id}',
          ),
        ),
        findsNothing,
      );
      final mDes = h.metricsFor(
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
        filter: CheckInListFilter.desisted,
      );
      expect(mDes.totalActive, 0);

      await h.tapFilterChip(tester, 'Realocações');
      expect(find.textContaining('C5 Realocado Move'), findsWidgets);
      // Destino não entra no filtro Realocações.
      final destActive = h.store
          .allocationsForVehicleDay(
            CheckInC5Harness.bus2,
            CheckInC5Harness.day1,
          )
          .where((a) => a.passengerId == moved.passengerId && a.isActive);
      expect(destActive, isNotEmpty);

      await h.tapFilterChip(tester, 'Todos');
      await h.search(tester, 'C5 Reserva Assume');
      expect(find.textContaining('C5 Reserva Assume'), findsWidgets);
      final subAlloc = h.store
          .allocationsForVehicleDay(
            CheckInC5Harness.bus1,
            CheckInC5Harness.day1,
          )
          .firstWhere((a) => a.passengerId == reservaId && a.isActive);
      expect(
        CheckInListQuery.isActiveSubstitute(
          subAlloc,
          sameDayAllocs: h.store.allocationsForVehicleDay(
            CheckInC5Harness.bus1,
            CheckInC5Harness.day1,
          ),
        ),
        isTrue,
      );
      expect(
        CheckInListQuery.isRelocationDestination(
          allocation: subAlloc,
          sameDayAllocs: h.store.allocationsForEvent(
            SeedData.eventId,
            activeOnly: false,
          ),
        ),
        isFalse,
      );

      // Destino da realocação em Todos no bus-2.
      await h.clearSearch(tester);
      await h.backToVehicles(tester);
      await h.selectVehicleContaining(tester, 'Ônibus 02');
      await h.search(tester, 'C5 Realocado Move');
      expect(find.textContaining('C5 Realocado Move'), findsWidgets);
      expect(find.textContaining('Recebido por realocação'), findsWidgets);

      // A–Z.
      await h.clearSearch(tester);
      await h.backToVehicles(tester);
      await h.selectVehicleContaining(tester, 'Ônibus 01');
      await h.expandFiltersIfNeeded(tester);
      final sort = find.byKey(const ValueKey('checkin-sort-alpha'));
      await tester.ensureVisible(sort);
      expect(find.text('Ordenar A–Z'), findsOneWidget);
      await tester.tap(sort);
      await tester.pumpAndSettle();
      expect(find.text('Ordenação original'), findsOneWidget);
      await tester.tap(sort);
      await tester.pumpAndSettle();
      expect(find.text('Ordenar A–Z'), findsOneWidget);
      h.expectNoException(tester);
    });
  });

  group('C5 · C3 equipe', () {
    testWidgets('designações e troca de veículo', (tester) async {
      final h = CheckInC5Harness(CheckInC5Harness.signedCoordinator());
      expect(
        h.store
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: CheckInC5Harness.bus1,
              captainPassengerId: 'p1',
              helperPassengerId: 'p2',
            )
            .ok,
        isTrue,
      );
      expect(
        h.store
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: CheckInC5Harness.bus2,
              captainPassengerId: 'p4',
              helperPassengerId: null,
            )
            .ok,
        isTrue,
      );
      // car-1 sem equipe (seed).
      await h.pumpTab(tester, size: const Size(768, 1024));

      await h.selectDay(tester, 'Sexta-feira');
      await h.selectVehicleContaining(tester, 'Ônibus 01');
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('checkin-team-captain')))
            .data,
        h.store.passengerById('p1')!.name,
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('checkin-team-helper')))
            .data,
        h.store.passengerById('p2')!.name,
      );

      await h.backToVehicles(tester);
      await h.selectVehicleContaining(tester, 'Ônibus 02');
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('checkin-team-captain')))
            .data,
        h.store.passengerById('p4')!.name,
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('checkin-team-helper')))
            .data,
        CheckInVehicleTeam.unsetHelper,
      );
      expect(find.text(h.store.passengerById('p1')!.name), findsNothing);

      await h.backToVehicles(tester);
      await h.selectVehicleContaining(tester, 'Carro equipe');
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('checkin-team-captain')))
            .data,
        CheckInVehicleTeam.unsetCaptain,
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('checkin-team-helper')))
            .data,
        CheckInVehicleTeam.unsetHelper,
      );
    });
  });

  group('C5 · C4 usabilidade e acessibilidade', () {
    testWidgets('layouts, temas, textScale e semantics', (tester) async {
      final h = CheckInC5Harness(CheckInC5Harness.signedCoordinator());
      final long = h.createPaid(
        name:
            'C5 Nome Extremamente Longo Para Validar Ellipsis No Layout Estreito',
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
      );
      expect(
        h.store
            .setCheckInOutcome(
              allocationId: long.allocationId,
              direction: 'OUTBOUND',
              outcome: CheckInOutcome.attended,
            )
            .ok,
        isTrue,
      );

      for (final size in const [
        Size(360, 800),
        Size(430, 900),
        Size(768, 1024),
        Size(1440, 900),
      ]) {
        await h.pumpTab(
          tester,
          size: size,
          initialDayId: CheckInC5Harness.day1,
          initialVehicleId: CheckInC5Harness.bus1,
        );
        await h.search(tester, 'C5 Nome Extremamente');
        expect(tester.takeException(), isNull);
        expect(find.text('Ida'), findsWidgets);
        expect(find.text('Volta'), findsWidgets);
        expect(find.text('Compareceu'), findsWidgets);
        expect(find.textContaining('Toque para'), findsWidgets);

        // Semantics do controle de ida.
        final sem = tester.getSemantics(
          find.byKey(ValueKey('segment-out-${long.allocationId}')),
        );
        final label = sem.label;
        expect(label, contains('Ida'));
        expect(label.toLowerCase(), contains('compareceu'));
      }

      for (final theme in [AppTheme.light, AppTheme.dark]) {
        await h.pumpTab(
          tester,
          theme: theme,
          size: const Size(430, 900),
          initialDayId: CheckInC5Harness.day1,
          initialVehicleId: CheckInC5Harness.bus1,
        );
        expect(tester.takeException(), isNull);
      }

      for (final scale in [1.3, 1.5]) {
        await h.pumpTab(
          tester,
          size: const Size(360, 800),
          textScale: scale,
          initialDayId: CheckInC5Harness.day1,
          initialVehicleId: CheckInC5Harness.bus1,
        );
        expect(tester.takeException(), isNull);
        await h.search(tester, 'C5 Nome Extremamente');
        final ida = find.byKey(ValueKey('segment-out-${long.allocationId}'));
        await tester.ensureVisible(ida);

        // Com textScale alto o cartão fica mais alto que a viewport: o centro
        // do botão pode ficar sob o cabeçalho ou fora da tela. Procura um
        // ponto do próprio botão que receba o toque.
        bool hitsButton(Offset point) {
          final box = tester.renderObject<RenderBox>(ida);
          final result = tester.hitTestOnBinding(point);
          for (final entry in result.path) {
            final target = entry.target;
            if (target is! RenderObject) continue;
            for (
              RenderObject? current = target;
              current != null;
              current = current.parent
            ) {
              if (current == box) return true;
            }
          }
          return false;
        }

        Offset? hittablePoint() {
          final rect = tester.getRect(ida);
          final headerBottom = tester
              .getRect(find.byKey(const ValueKey('checkin-workspace-top')))
              .bottom;
          for (var y = rect.top + 4; y < rect.bottom - 4; y += 8) {
            if (y <= headerBottom + 2 || y >= 790) continue;
            final point = Offset(rect.center.dx, y);
            if (hitsButton(point)) return point;
          }
          return null;
        }

        var point = hittablePoint();
        for (var attempt = 0; point == null && attempt < 6; attempt++) {
          final rect = tester.getRect(ida);
          final headerBottom = tester
              .getRect(find.byKey(const ValueKey('checkin-workspace-top')))
              .bottom;
          final delta = (headerBottom + 72) - rect.top;
          if (delta.abs() < 4) break;
          await tester.drag(find.byType(ListView).last, Offset(0, delta));
          await tester.pumpAndSettle();
          point = hittablePoint();
        }
        expect(point, isNotNull);
        await tester.tapAt(point!);
        await tester.pumpAndSettle();
        // Etapa 2.12: bottom sheet não deve overflowar em textScale ≥ 1.3 (360px).
        expect(tester.takeException(), isNull);
        expect(find.textContaining('alterar'), findsWidgets);
        final cancel = find.text('Cancelar');
        await tester.ensureVisible(cancel);
        await tester.tap(cancel);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('C5 · cenário integrado obrigatório', () {
    testWidgets('fluxo multi-dia/veículo com filtros, equipe e financeiro', (
      tester,
    ) async {
      final h = CheckInC5Harness(CheckInC5Harness.signedCoordinator());
      final fare = h.store.eventById(SeedData.eventId)!.dailyFareCents;

      // Passageiro em veículos diferentes por dia.
      final cross = h.createPaid(
        name: 'C5 Cross DiaVeic',
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
        dayIds: const ['day-1', 'day-2'],
      );
      expect(
        h.store
            .allocate(
              passengerId: cross.passengerId,
              vehicleId: CheckInC5Harness.bus2,
              dayId: CheckInC5Harness.day2,
            )
            .ok,
        isTrue,
      );
      final crossDay2 = h.store
          .allocationsForVehicleDay(
            CheckInC5Harness.bus2,
            CheckInC5Harness.day2,
          )
          .firstWhere((a) => a.passengerId == cross.passengerId && a.isActive)
          .id;

      final onlyBus1 = h.createPaid(
        name: 'C5 Só Bus1',
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
      );
      h.createPaid(
        name: 'C5 Só Bus2',
        vehicleId: CheckInC5Harness.bus2,
        dayId: CheckInC5Harness.day1,
      );
      h.createPaid(
        name: 'C5 Menor Int',
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
        category: PassengerCategory.minor,
        birthDate: DateTime(2014, 6, 1),
        responsibleName: 'Resp Int',
      );
      h.createPaid(
        name: 'C5 Estudante Int',
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
        category: PassengerCategory.student,
        responsibleName: 'Resp Est Int',
      );

      // Desistência + substituição.
      final before = h.store
          .passagesForEvent(SeedData.eventId)
          .map((p) => p.id)
          .toSet();
      expect(
        h.store
            .createPassage(
              eventId: SeedData.eventId,
              buyerName: 'C5 Int Fam',
              paidCents: fare * 2,
              method: PaymentMethod.pix,
              confirmBypass: true,
              passengers: const [
                PassengerDraft(
                  name: 'C5 Int Desiste',
                  category: PassengerCategory.adult,
                  dayIds: ['day-1'],
                ),
                PassengerDraft(
                  name: 'C5 Int Reserva',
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
      final pass = h.store
          .passagesForEvent(SeedData.eventId)
          .firstWhere((p) => !before.contains(p.id));
      expect(
        h.store
            .allocate(
              passengerId: pass.passengerIds[0],
              vehicleId: CheckInC5Harness.bus1,
              dayId: CheckInC5Harness.day1,
            )
            .ok,
        isTrue,
      );
      final desistAlloc = h.store
          .allocationsForVehicleDay(
            CheckInC5Harness.bus1,
            CheckInC5Harness.day1,
          )
          .firstWhere(
            (a) => a.passengerId == pass.passengerIds[0] && a.isActive,
          )
          .id;
      expect(
        h.store
            .markDesisted(
              allocationId: desistAlloc,
              substitute: const PassengerDraft(
                name: 'C5 Int Reserva',
                category: PassengerCategory.adult,
                dayIds: ['day-1'],
              ),
            )
            .ok,
        isTrue,
      );

      // Realocação.
      final reloc = h.createPaid(
        name: 'C5 Int Realoca',
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
      );
      expect(
        h.store
            .relocate(
              allocationId: reloc.allocationId,
              targetVehicleId: CheckInC5Harness.bus2,
              confirmed: true,
            )
            .ok,
        isTrue,
      );

      expect(
        h.store
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: CheckInC5Harness.bus1,
              captainPassengerId: 'p1',
              helperPassengerId: 'p2',
            )
            .ok,
        isTrue,
      );

      // Check-ins distintos por dia/trecho.
      expect(
        h.store
            .setCheckInOutcome(
              allocationId: cross.allocationId,
              direction: 'OUTBOUND',
              outcome: CheckInOutcome.attended,
            )
            .ok,
        isTrue,
      );
      expect(
        h.store
            .setCheckInOutcome(
              allocationId: crossDay2,
              direction: 'RETURN',
              outcome: CheckInOutcome.absent,
            )
            .ok,
        isTrue,
      );

      // Snapshot financeiro após fixture, antes das ações de UI.
      final financeBefore = h.store.financeSummary(SeedData.eventId);

      await h.pumpTab(tester, size: const Size(768, 1024));

      // 1) Passageiro correto por veículo/dia.
      await h.selectDay(tester, 'Sexta-feira');
      await h.selectVehicleContaining(tester, 'Ônibus 01');
      await h.search(tester, 'C5 Cross DiaVeic');
      expect(find.textContaining('C5 Cross DiaVeic'), findsWidgets);
      expect(
        h.store.checkInSegmentStatus(cross.allocationId, 'OUTBOUND'),
        CheckInSegmentStatus.attended,
      );
      expect(
        h.store.checkInSegmentStatus(cross.allocationId, 'RETURN'),
        CheckInSegmentStatus.pending,
      );

      await h.backToVehicles(tester);
      await h.backToDays(tester);
      await h.selectDay(tester, 'Sábado');
      await h.selectVehicleContaining(tester, 'Ônibus 02');
      await h.search(tester, 'C5 Cross DiaVeic');
      expect(find.textContaining('C5 Cross DiaVeic'), findsWidgets);
      // 2) Check-in de um dia não altera o outro.
      expect(
        h.store.checkInSegmentStatus(cross.allocationId, 'OUTBOUND'),
        CheckInSegmentStatus.attended,
      );
      expect(
        h.store.checkInSegmentStatus(crossDay2, 'RETURN'),
        CheckInSegmentStatus.absent,
      );
      expect(
        h.store.checkInSegmentStatus(crossDay2, 'OUTBOUND'),
        CheckInSegmentStatus.pending,
      );

      // 3) Ida independente da volta — ação UI no day2.
      await h.registerAttendedViaUi(
        tester,
        allocationId: crossDay2,
        direction: 'OUTBOUND',
      );
      expect(
        h.store.checkInSegmentStatus(crossDay2, 'OUTBOUND'),
        CheckInSegmentStatus.attended,
      );
      expect(
        h.store.checkInSegmentStatus(crossDay2, 'RETURN'),
        CheckInSegmentStatus.absent,
      );

      // 4/5) Filtros sem duplicidade; indicadores acompanham.
      await h.backToVehicles(tester);
      await h.backToDays(tester);
      await h.selectDay(tester, 'Sexta-feira');
      await h.selectVehicleContaining(tester, 'Ônibus 01');
      await h.clearSearch(tester);
      await h.search(tester, 'C5 Só Bus1');
      final m = h.metricsFor(
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
        searchQuery: 'C5 Só Bus1',
      );
      expect(m.totalActive, 1);
      expect(find.textContaining('C5 Só Bus1'), findsWidgets);
      expect(
        find.byKey(ValueKey('segment-out-${onlyBus1.allocationId}')),
        findsOneWidget,
      );
      expect(find.text('${m.totalActive}'), findsWidgets);

      // 6) Desistentes / origem realocada.
      await h.clearSearch(tester);
      await h.tapFilterChip(tester, 'Desistências');
      expect(find.textContaining('C5 Int Desiste'), findsWidgets);
      await h.tapFilterChip(tester, 'Realocações');
      expect(find.textContaining('C5 Int Realoca'), findsWidgets);

      // Destino em Todos no bus-2.
      await h.tapFilterChip(tester, 'Todos');
      await h.backToVehicles(tester);
      await h.selectVehicleContaining(tester, 'Ônibus 02');
      await h.search(tester, 'C5 Int Realoca');
      expect(find.textContaining('C5 Int Realoca'), findsWidgets);
      expect(find.textContaining('Recebido por realocação'), findsWidgets);

      // 7) Equipe do veículo.
      await h.clearSearch(tester);
      await h.backToVehicles(tester);
      await h.selectVehicleContaining(tester, 'Ônibus 01');
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('checkin-team-captain')))
            .data,
        h.store.passengerById('p1')!.name,
      );

      // 8) Financeiro intacto (check-in / desistência operacional não alteram
      // paid nem expected contratado).
      final financeAfter = h.store.financeSummary(SeedData.eventId);
      expect(financeAfter.paidCents, financeBefore.paidCents);
      expect(financeAfter.expectedCents, financeBefore.expectedCents);
      expect(find.textContaining('C5 Só Bus2'), findsNothing);

      // Interação UI adicional com ausência + confirmação sem overflow.
      await h.search(tester, 'C5 Só Bus1');
      await h.registerAbsentViaUi(
        tester,
        allocationId: onlyBus1.allocationId,
        direction: 'RETURN',
      );
      expect(
        h.store.checkInSegmentStatus(onlyBus1.allocationId, 'OUTBOUND'),
        CheckInSegmentStatus.pending,
      );
      expect(
        h.store.checkInSegmentStatus(onlyBus1.allocationId, 'RETURN'),
        CheckInSegmentStatus.absent,
      );
      expect(
        h.store.financeSummary(SeedData.eventId).paidCents,
        financeBefore.paidCents,
      );
      h.expectNoException(tester);
    });
  });
}
