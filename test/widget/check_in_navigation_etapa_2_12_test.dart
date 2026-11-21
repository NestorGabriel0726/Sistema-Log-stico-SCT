import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/domain/models.dart';

import '../support/check_in_c5_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Etapa 2.12 — navegação Check-in', () {
    testWidgets('1-2 entrada mostra dias sem auto-seleção', (tester) async {
      final h = CheckInC5Harness(CheckInC5Harness.signedCoordinator());
      await h.pumpTab(tester);
      expect(
        find.byKey(const ValueKey('checkin-day-selection')),
        findsOneWidget,
      );
      expect(find.text('Selecione o dia'), findsOneWidget);
      expect(find.byKey(const ValueKey('checkin-search-field')), findsNothing);
      expect(
        find.byKey(const ValueKey('checkin-workspace-vehicle')),
        findsNothing,
      );
    });

    testWidgets('3-4 dia → veículos → workspace', (tester) async {
      final h = CheckInC5Harness(CheckInC5Harness.signedCoordinator());
      h.createPaid(
        name: 'Nav Pax Bus1',
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
      );
      await h.pumpTab(tester, size: const Size(768, 1024));
      await h.selectDay(tester, 'Sexta-feira');
      expect(
        find.byKey(const ValueKey('checkin-vehicle-selection')),
        findsOneWidget,
      );
      expect(find.text('Selecione o veículo'), findsOneWidget);
      expect(find.textContaining('Ônibus 01'), findsWidgets);
      await h.selectVehicleContaining(tester, 'Ônibus 01');
      expect(find.byKey(const ValueKey('checkin-search-field')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('checkin-workspace-vehicle')),
        findsOneWidget,
      );
      await h.search(tester, 'Nav Pax Bus1');
      expect(find.textContaining('Nav Pax Bus1'), findsWidgets);
    });

    testWidgets('5-8 voltar limpa contexto e troca de dia reinicia', (
      tester,
    ) async {
      final h = CheckInC5Harness(CheckInC5Harness.signedCoordinator());
      h.createPaid(
        name: 'Nav Dia1 Only',
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
      );
      h.createPaid(
        name: 'Nav Dia2 Only',
        vehicleId: CheckInC5Harness.bus2,
        dayId: CheckInC5Harness.day2,
      );
      await h.pumpTab(
        tester,
        size: const Size(768, 1024),
        initialDayId: CheckInC5Harness.day1,
        initialVehicleId: CheckInC5Harness.bus1,
      );
      await h.search(tester, 'Nav Dia1 Only');
      expect(find.textContaining('Nav Dia1 Only'), findsWidgets);

      await h.backToVehicles(tester);
      expect(
        find.byKey(const ValueKey('checkin-vehicle-selection')),
        findsOneWidget,
      );
      expect(find.textContaining('Nav Dia1 Only'), findsNothing);

      await h.backToDays(tester);
      expect(
        find.byKey(const ValueKey('checkin-day-selection')),
        findsOneWidget,
      );

      await h.selectDay(tester, 'Sábado');
      expect(find.textContaining('Ônibus 02'), findsWidgets);
      await h.selectVehicleContaining(tester, 'Ônibus 02');
      await h.search(tester, 'Nav Dia2 Only');
      expect(find.textContaining('Nav Dia2 Only'), findsWidgets);
      expect(find.textContaining('Nav Dia1 Only'), findsNothing);
    });

    testWidgets('9-10 ocupação e passageiros do dia/veículo', (tester) async {
      final h = CheckInC5Harness(CheckInC5Harness.signedCoordinator());
      h.createPaid(
        name: 'Occ Bus1',
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
      );
      await h.pumpTab(tester, size: const Size(768, 1024));
      await h.selectDay(tester, 'Sexta-feira');
      expect(find.textContaining('Pessoas'), findsWidgets);
      expect(find.textContaining('Vagas'), findsWidgets);
      await h.selectVehicleContaining(tester, 'Ônibus 01');
      await h.search(tester, 'Occ Bus1');
      expect(find.textContaining('Occ Bus1'), findsWidgets);
      expect(find.textContaining('Occ Bus2'), findsNothing);
    });

    testWidgets('11 coordenador vê veículos do evento', (tester) async {
      final coord = CheckInC5Harness(CheckInC5Harness.signedCoordinator());
      await coord.pumpTab(
        tester,
        size: const Size(768, 1024),
        initialDayId: CheckInC5Harness.day1,
      );
      expect(find.textContaining('Ônibus 01'), findsWidgets);
      expect(find.textContaining('Ônibus 02'), findsWidgets);
      expect(find.textContaining('Carro equipe'), findsWidgets);
    });

    testWidgets('12 capitão só vê veículo atribuído', (tester) async {
      final cap = CheckInC5Harness(
        CheckInC5Harness.signedCaptain(vehicleId: CheckInC5Harness.bus2),
      );
      await cap.pumpTab(
        tester,
        size: const Size(768, 1024),
        initialDayId: CheckInC5Harness.day1,
      );
      expect(find.textContaining('Ônibus 01'), findsNothing);
      expect(find.textContaining('Ônibus 02'), findsWidgets);
    });

    testWidgets('13 ajudante só vê veículo atribuído', (tester) async {
      // Libera check-in do ajudante como coordenador; depois entra como ajudante.
      final helperStore = CheckInC5Harness.signedCoordinator();
      expect(
        helperStore
            .updateEventCheckInSettings(
              eventId: CheckInC5Harness.eventId,
              captainCheckinEnabled: true,
              helperCheckinEnabled: true,
            )
            .ok,
        isTrue,
      );
      helperStore.signIn(
        name: 'Ajudante C5',
        role: UserRole.captainHelper,
        assignedVehicleId: CheckInC5Harness.car1,
      );
      final helper = CheckInC5Harness(helperStore);
      await helper.pumpTab(
        tester,
        size: const Size(768, 1024),
        initialDayId: CheckInC5Harness.day1,
      );
      expect(find.textContaining('Ônibus 01'), findsNothing);
      expect(find.textContaining('Carro equipe'), findsWidgets);
    });

    testWidgets('14 deep-link de veículo não autorizado é bloqueado', (
      tester,
    ) async {
      final blocked = CheckInC5Harness(
        CheckInC5Harness.signedCaptain(vehicleId: CheckInC5Harness.bus2),
      );
      await blocked.pumpTab(
        tester,
        size: const Size(768, 1024),
        initialDayId: CheckInC5Harness.day1,
        initialVehicleId: CheckInC5Harness.bus1,
      );
      expect(find.byKey(const ValueKey('checkin-search-field')), findsNothing);
      expect(
        find.byKey(const ValueKey('checkin-vehicle-selection')),
        findsOneWidget,
      );
      expect(find.textContaining('Ônibus 01'), findsNothing);
    });

    testWidgets('28 capitão sem veículo atribuído', (tester) async {
      final cap = CheckInC5Harness.signedCaptain(vehicleId: 'missing-vehicle');
      final h = CheckInC5Harness(cap);
      await h.pumpTab(tester);
      expect(find.text('Nenhum veículo atribuído'), findsOneWidget);
    });

    testWidgets('29 workspace abre para veículo sem novos passageiros', (
      tester,
    ) async {
      final empty = CheckInC5Harness(CheckInC5Harness.signedCoordinator());
      await empty.pumpTab(
        tester,
        size: const Size(768, 1024),
        initialDayId: CheckInC5Harness.day1,
        initialVehicleId: CheckInC5Harness.bus1,
      );
      expect(find.byKey(const ValueKey('checkin-search-field')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('checkin-workspace-vehicle')),
        findsOneWidget,
      );
    });

    testWidgets('30-36 workspace responsivo, temas, escala e sheet', (
      tester,
    ) async {
      final h = CheckInC5Harness(CheckInC5Harness.signedCoordinator());
      final p = h.createPaid(
        name: 'Sheet Overflow Guard',
        vehicleId: CheckInC5Harness.bus1,
        dayId: CheckInC5Harness.day1,
      );

      for (final theme in [AppTheme.light, AppTheme.dark]) {
        for (final size in const [
          Size(360, 800),
          Size(430, 900),
          Size(768, 1024),
          Size(1440, 900),
        ]) {
          await h.pumpTab(
            tester,
            size: size,
            theme: theme,
            initialDayId: CheckInC5Harness.day1,
            initialVehicleId: CheckInC5Harness.bus1,
          );
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const ValueKey('checkin-search-field')),
            findsOneWidget,
          );
        }
      }

      for (final scale in [1.3, 1.5]) {
        await h.pumpTab(
          tester,
          size: const Size(360, 800),
          textScale: scale,
          initialDayId: CheckInC5Harness.day1,
          initialVehicleId: CheckInC5Harness.bus1,
        );
        await h.search(tester, 'Sheet Overflow Guard');
        await h.openSegment(
          tester,
          allocationId: p.allocationId,
          direction: 'OUTBOUND',
        );
        expect(tester.takeException(), isNull);
        expect(find.text('Compareceu'), findsWidgets);
        expect(find.text('Não embarcou'), findsWidgets);
        final cancel = find.text('Cancelar');
        await tester.ensureVisible(cancel);
        await tester.tap(cancel);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    });
  });
}
