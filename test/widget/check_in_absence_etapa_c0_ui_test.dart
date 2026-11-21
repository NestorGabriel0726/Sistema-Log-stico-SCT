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

  LocalAppStore signedStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    return store;
  }

  testWidgets('temas claro e escuro renderizam controles de trecho', (
    tester,
  ) async {
    for (final theme in [AppTheme.light, AppTheme.dark]) {
      final store = signedStore();
      await pumpTab(
        tester,
        store: store,
        theme: theme,
        size: const Size(430, 900),
      );
      expect(find.text('Ida'), findsWidgets);
      expect(find.text('Volta'), findsWidgets);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('responsivo 360/430/768/1440 sem overflow fatal', (tester) async {
    for (final size in const [
      Size(360, 800),
      Size(430, 900),
      Size(768, 1024),
      Size(1440, 900),
    ]) {
      final store = signedStore();
      await pumpTab(tester, store: store, size: size);
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Ana'), findsWidgets);
    }
  });

  testWidgets('fluxo: ausência na ida via sheet com confirmação', (
    tester,
  ) async {
    final store = signedStore();
    await pumpTab(tester, store: store, size: const Size(430, 900));

    // Abre ações da Ida do primeiro passageiro ativo (Ana em bus-1).
    final idaButton = find.byKey(const ValueKey('segment-out-a1'));
    expect(idaButton, findsOneWidget);
    await tester.ensureVisible(idaButton);
    await tester.tap(idaButton);
    await tester.pumpAndSettle();
    expect(find.text('Não embarcou'), findsOneWidget);

    await tester.tap(find.text('Não embarcou'));
    await tester.pumpAndSettle();
    // Diálogo de confirmação
    expect(find.textContaining('Não embarcou'), findsWidgets);
    await tester.tap(find.text('Confirmar'));
    await tester.pumpAndSettle();

    expect(
      store.checkInSegmentStatus('a1', 'OUTBOUND'),
      CheckInSegmentStatus.absent,
    );
    expect(
      store.checkInSegmentStatus('a1', 'RETURN'),
      CheckInSegmentStatus.pending,
    );
  });
}
