import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';

import '../support/check_in_c5_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<CheckInC5Harness> pumpWorkspace(
    WidgetTester tester, {
    Size size = const Size(430, 900),
    ThemeData? theme,
    double textScale = 1.0,
  }) async {
    final h = CheckInC5Harness(CheckInC5Harness.signedCoordinator());
    h.createPaid(
      name: 'UX C1 Passageiro',
      vehicleId: CheckInC5Harness.bus1,
      dayId: CheckInC5Harness.day1,
    );
    await h.pumpTab(
      tester,
      size: size,
      theme: theme,
      textScale: textScale,
      initialDayId: CheckInC5Harness.day1,
      initialVehicleId: CheckInC5Harness.bus1,
    );
    return h;
  }

  group('UX-C1 — workspace compacto', () {
    testWidgets('bloco superior menor que a lista em 360/430', (tester) async {
      for (final size in const [Size(360, 800), Size(430, 900)]) {
        await pumpWorkspace(tester, size: size);
        expect(tester.takeException(), isNull);

        final top =
            tester.renderObject(
                  find.byKey(const ValueKey('checkin-workspace-top')),
                )
                as RenderBox;
        final listArea = tester.getSize(
          find.byKey(
            ValueKey(
              'checkin-workspace-${CheckInC5Harness.day1}-${CheckInC5Harness.bus1}',
            ),
          ),
        );
        // Antes: ConstrainedBox reservava até 48% só para o topo rolável.
        // Agora o topo é intrínseco e a lista deve ser o maior bloco.
        final listHeight = listArea.height - top.size.height;
        expect(
          listHeight,
          greaterThan(top.size.height),
          reason:
              'lista não predominante em ${size.width}px '
              '(topo=${top.size.height}, lista=$listHeight)',
        );
        // A equipe fica sempre visível (capitão e ajudante em linhas próprias),
        // então o teto histórico de 48% do workspace recolhido não cabe mais.
        // A lista continua sendo o maior bloco.
        expect(
          top.size.height,
          lessThan(listArea.height * 0.50),
          reason: 'topo ainda domina a tela em ${size.width}px',
        );
        expect(
          find.byKey(const ValueKey('checkin-workspace-header')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('checkin-search-field')),
          findsOneWidget,
        );
        // Confirma que a lista operacional está montada (pode exigir scroll).
        expect(find.byType(ListView), findsWidgets);
      }
    });

    testWidgets('equipe do veículo permanece visível sem expansão', (
      tester,
    ) async {
      await pumpWorkspace(tester);
      final panel = find.byKey(const ValueKey('checkin-vehicle-team-panel'));
      expect(find.text('Equipe do veículo'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('checkin-team-captain')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('checkin-team-helper')), findsOneWidget);
      expect(find.byKey(const ValueKey('checkin-team-expand')), findsNothing);
      expect(find.byKey(const ValueKey('checkin-team-summary')), findsNothing);
      expect(
        find.descendant(
          of: panel,
          matching: find.byIcon(Icons.expand_more_rounded),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: panel,
          matching: find.byIcon(Icons.expand_less_rounded),
        ),
        findsNothing,
      );
      expect(find.textContaining('Cap:'), findsNothing);
    });

    testWidgets('filtros recolhidos com badge ao ativar', (tester) async {
      final h = await pumpWorkspace(tester);
      expect(find.text('Filtros e ordenação'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('checkin-filters-active-badge')),
        findsNothing,
      );

      await h.tapFilterChip(tester, 'Menores');
      expect(find.textContaining('Lista filtrada'), findsOneWidget);

      // Recolhe filtros: badge de ativos permanece.
      await tester.tap(find.byKey(const ValueKey('checkin-filters-toggle')));
      await tester.pumpAndSettle();
      expect(find.text('Filtros e ordenação'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('checkin-filters-active-badge')),
        findsOneWidget,
      );
    });

    testWidgets('busca permanece acessível sem abrir filtros', (tester) async {
      final h = await pumpWorkspace(tester);
      expect(
        find.byKey(const ValueKey('checkin-search-field')),
        findsOneWidget,
      );
      await h.search(tester, 'UX C1 Passageiro');
      expect(find.textContaining('UX C1 Passageiro'), findsWidgets);
    });

    testWidgets('indicadores C1 e escopo filtrado preservados', (tester) async {
      final h = await pumpWorkspace(tester, size: const Size(768, 1024));
      expect(find.text('Pessoas na lista'), findsOneWidget);
      expect(find.text('Compareceram'), findsOneWidget);
      expect(find.text('Retornaram'), findsOneWidget);
      await h.tapFilterChip(tester, 'Menores');
      expect(find.textContaining('Lista filtrada'), findsOneWidget);
    });

    testWidgets('360–1440, temas e textScale sem overflow', (tester) async {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        for (final size in const [
          Size(360, 800),
          Size(430, 900),
          Size(768, 1024),
          Size(1440, 900),
        ]) {
          for (final scale in [1.0, 1.3]) {
            await pumpWorkspace(
              tester,
              size: size,
              theme: theme,
              textScale: scale,
            );
            expect(tester.takeException(), isNull);
            expect(
              find.byKey(const ValueKey('checkin-back-vehicles')),
              findsOneWidget,
            );
            expect(
              find.byKey(const ValueKey('checkin-workspace-vehicle')),
              findsOneWidget,
            );
            expect(
              find.byKey(const ValueKey('checkin-search-field')),
              findsOneWidget,
            );
            expect(
              find.byKey(const ValueKey('checkin-filters-toggle')),
              findsOneWidget,
            );
          }
        }
      }
    });

    testWidgets('navegação 2.12 intacta após densificar', (tester) async {
      final h = await pumpWorkspace(tester);
      await h.backToVehicles(tester);
      expect(
        find.byKey(const ValueKey('checkin-vehicle-selection')),
        findsOneWidget,
      );
      await h.backToDays(tester);
      expect(
        find.byKey(const ValueKey('checkin-day-selection')),
        findsOneWidget,
      );
    });

    testWidgets('ações de check-in continuam acessíveis', (tester) async {
      final h = await pumpWorkspace(tester, size: const Size(768, 1024));
      final created = h.store
          .allocationsForVehicleDay(
            CheckInC5Harness.bus1,
            CheckInC5Harness.day1,
          )
          .where((a) => a.isActive)
          .firstWhere(
            (a) =>
                h.store.passengerById(a.passengerId)?.name ==
                'UX C1 Passageiro',
          );
      await h.openSegment(
        tester,
        allocationId: created.id,
        direction: 'OUTBOUND',
      );
      expect(find.text('Compareceu'), findsWidgets);
      expect(find.text('Não embarcou'), findsWidgets);
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
