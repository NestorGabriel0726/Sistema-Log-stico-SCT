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

  testWidgets('exibe total, painéis Ida/Volta e três estados', (tester) async {
    final store = signedStore();
    await pumpTab(tester, store: store);
    expect(find.text('Pessoas na lista'), findsOneWidget);
    expect(find.text('Ida'), findsWidgets);
    expect(find.text('Volta'), findsWidgets);
    expect(find.text('Compareceram'), findsOneWidget);
    expect(find.text('Não embarcaram'), findsOneWidget);
    expect(find.text('Retornaram'), findsOneWidget);
    expect(find.text('Não retornaram'), findsOneWidget);
    expect(find.text('Pendentes'), findsWidgets);
  });

  testWidgets('filtro Menores atualiza rótulo de lista filtrada', (
    tester,
  ) async {
    final store = signedStore();
    await pumpTab(tester, store: store, size: const Size(768, 1024));
    await tester.tap(find.byKey(const ValueKey('checkin-filters-toggle')));
    await tester.pumpAndSettle();
    final menores = find.widgetWithText(FilterChip, 'Menores');
    await tester.ensureVisible(menores);
    await tester.tap(menores);
    await tester.pumpAndSettle();
    expect(find.textContaining('Lista filtrada'), findsOneWidget);
  });

  testWidgets('temas claro e escuro', (tester) async {
    for (final theme in [AppTheme.light, AppTheme.dark]) {
      final store = signedStore();
      await pumpTab(
        tester,
        store: store,
        theme: theme,
        size: const Size(430, 900),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Pessoas na lista'), findsOneWidget);
    }
  });

  testWidgets('layout 360/430/768/1440 sem overflow fatal', (tester) async {
    for (final size in const [
      Size(360, 800),
      Size(430, 900),
      Size(768, 1024),
      Size(1440, 900),
    ]) {
      final store = signedStore();
      await pumpTab(tester, store: store, size: size);
      expect(tester.takeException(), isNull);
      expect(find.text('Compareceram'), findsOneWidget);
      expect(find.text('Retornaram'), findsOneWidget);
    }
  });

  testWidgets('desistências mostram aviso histórico sem contar como ativos', (
    tester,
  ) async {
    final store = signedStore();
    store.markDesisted(allocationId: 'a1');
    await pumpTab(tester, store: store, size: const Size(430, 900));
    await tester.tap(find.byKey(const ValueKey('checkin-filters-toggle')));
    await tester.pumpAndSettle();
    final desistChip = find.byKey(const ValueKey('checkin-filter-desisted'));
    await tester.ensureVisible(desistChip);
    await tester.tap(desistChip);
    await tester.pumpAndSettle();
    expect(find.textContaining('histórico'), findsOneWidget);
    expect(find.textContaining('Lista filtrada'), findsOneWidget);
  });
}
