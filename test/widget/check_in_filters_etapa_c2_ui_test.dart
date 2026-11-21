import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/tabs/check_in_tab.dart';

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

  Future<void> pumpTab(
    WidgetTester tester, {
    required LocalAppStore store,
    Size size = const Size(430, 900),
    ThemeData? theme,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final t = theme ?? AppTheme.light;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MaterialApp(
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: t.brightness == Brightness.dark
              ? ThemeMode.dark
              : ThemeMode.light,
          home: Scaffold(
            body: CheckInTab(
              eventId: SeedData.eventId,
              initialDayId: 'day-1',
              initialVehicleId: 'bus-1',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> expandFilters(WidgetTester tester) async {
    final hide = find.text('Ocultar filtros');
    if (hide.evaluate().isEmpty) {
      await tester.tap(find.byKey(const ValueKey('checkin-filters-toggle')));
      await tester.pumpAndSettle();
    }
  }

  testWidgets('Todos é seleção inicial', (tester) async {
    final store = signedStore();
    await pumpTab(tester, store: store);
    await expandFilters(tester);
    final allChip = tester.widget<FilterChip>(
      find.byKey(const ValueKey('checkin-filter-all')),
    );
    expect(allChip.selected, isTrue);
  });

  testWidgets('rótulos Ordenar A–Z / Ordenação original', (tester) async {
    final store = signedStore();
    await pumpTab(tester, store: store, size: const Size(768, 1024));
    await expandFilters(tester);
    expect(find.text('Ordenar A–Z'), findsOneWidget);
    final sort = find.byKey(const ValueKey('checkin-sort-alpha'));
    await tester.ensureVisible(sort);
    await tester.tap(sort);
    await tester.pumpAndSettle();
    expect(find.text('Ordenação original'), findsOneWidget);
  });

  testWidgets('temas claro e escuro', (tester) async {
    for (final theme in [AppTheme.light, AppTheme.dark]) {
      final store = signedStore();
      await pumpTab(tester, store: store, theme: theme);
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('checkin-filters-toggle')),
        findsOneWidget,
      );
      await expandFilters(tester);
      expect(find.byKey(const ValueKey('checkin-filter-all')), findsOneWidget);
    }
  });

  testWidgets('layout 360/430/768/1440', (tester) async {
    for (final size in const [
      Size(360, 800),
      Size(430, 900),
      Size(768, 1024),
      Size(1440, 900),
    ]) {
      final store = signedStore();
      await pumpTab(tester, store: store, size: size);
      expect(tester.takeException(), isNull);
      await expandFilters(tester);
      expect(find.text('Todos'), findsWidgets);
    }
  });

  testWidgets('Desistências e Realocações selecionáveis e limpam para Todos', (
    tester,
  ) async {
    final store = signedStore();
    store.markDesisted(allocationId: 'a1');
    await pumpTab(tester, store: store, size: const Size(430, 900));
    await expandFilters(tester);

    final desist = find.byKey(const ValueKey('checkin-filter-desisted'));
    await tester.ensureVisible(desist);
    await tester.tap(desist);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilterChip>(
            find.byKey(const ValueKey('checkin-filter-desisted')),
          )
          .selected,
      isTrue,
    );
    expect(find.textContaining('Lista filtrada'), findsOneWidget);
    // Registro inativo: sem botões de trecho.
    expect(find.byKey(const ValueKey('segment-out-a1')), findsNothing);
    expect(find.text('Desistente'), findsWidgets);

    await tester.ensureVisible(
      find.byKey(const ValueKey('checkin-filter-all')),
    );
    await tester.tap(find.byKey(const ValueKey('checkin-filter-all')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilterChip>(find.byKey(const ValueKey('checkin-filter-all')))
          .selected,
      isTrue,
    );

    await tester.ensureVisible(
      find.byKey(const ValueKey('checkin-filter-relocations')),
    );
    await tester.tap(find.byKey(const ValueKey('checkin-filter-relocations')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilterChip>(
            find.byKey(const ValueKey('checkin-filter-relocations')),
          )
          .selected,
      isTrue,
    );

    final clearBar = find.widgetWithText(ActionChip, 'Limpar filtros');
    final clearEmpty = find.byKey(
      const ValueKey('checkin-empty-clear-filters'),
    );
    final clear = clearBar.evaluate().isNotEmpty ? clearBar : clearEmpty;
    await tester.ensureVisible(clear);
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilterChip>(find.byKey(const ValueKey('checkin-filter-all')))
          .selected,
      isTrue,
    );
  });
}
