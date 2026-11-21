import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/passengers_query.dart';
import 'package:transport_logistics/features/event/tabs/passengers_tab.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<LocalAppStore> pumpTab(
    WidgetTester tester, {
    Size size = const Size(1280, 1600),
    ThemeData? theme,
    double textScale = 1.0,
    LocalAppStore? existing,
    String? eventId,
  }) async {
    final store = existing ?? LocalAppStore();
    if (store.user == null) {
      store.signIn(name: 'Carlos', role: UserRole.coordinator);
    }
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final t = theme ?? AppTheme.light;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(textScale),
          ),
          child: MaterialApp(
            theme: AppTheme.light,
            darkTheme: AppTheme.dark,
            themeMode: t.brightness == Brightness.dark
                ? ThemeMode.dark
                : ThemeMode.light,
            home: Scaffold(
              body: PassengersTab(eventId: eventId ?? SeedData.eventId),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return store;
  }

  testWidgets('exibe contadores em todos os filtros', (tester) async {
    final store = await pumpTab(tester);
    final event = store.eventById(SeedData.eventId)!;
    final counts = PassengersQuery.countByFilter(
      passengers: store.passengersForEvent(SeedData.eventId),
      event: event,
      financialStatusOfPassage: (id) {
        final g = store.passageById(id);
        return g == null ? null : store.financialStatus(g);
      },
    );

    expect(find.text('Todos (${counts.all})'), findsOneWidget);
    expect(find.text('A–Z (${counts.alpha})'), findsOneWidget);
    expect(find.text('Pend. pagamento (${counts.unpaid})'), findsOneWidget);
    expect(find.text('Pend. documento (${counts.missingDoc})'), findsOneWidget);
    expect(find.text('Menor (${counts.minor})'), findsOneWidget);
    expect(find.text('Estudante (${counts.student})'), findsOneWidget);
    expect(find.text('COLO (${counts.colo})'), findsOneWidget);
  });

  testWidgets('lista Menor coerente com contador', (tester) async {
    final store = await pumpTab(tester);
    final event = store.eventById(SeedData.eventId)!;
    final counts = PassengersQuery.countByFilter(
      passengers: store.passengersForEvent(SeedData.eventId),
      event: event,
      financialStatusOfPassage: (id) {
        final g = store.passageById(id);
        return g == null ? null : store.financialStatus(g);
      },
    );

    await tester.tap(find.text('Menor (${counts.minor})'));
    await tester.pumpAndSettle();

    final minors = store
        .passengersForEvent(SeedData.eventId)
        .where((p) => p.category == PassengerCategory.minor);
    for (final p in minors) {
      expect(find.text(p.name), findsWidgets);
    }
    // Contadores dos demais filtros permanecem na barra.
    expect(find.text('Todos (${counts.all})'), findsOneWidget);
  });

  testWidgets('pesquisa atualiza contador Todos', (tester) async {
    final store = await pumpTab(tester);
    final target = store.passengersForEvent(SeedData.eventId).first;
    final query = target.name.split(' ').first;

    await tester.enterText(find.byType(TextField), query);
    await tester.pumpAndSettle();

    final matching = store
        .passengersForEvent(SeedData.eventId)
        .where((p) => p.name.toLowerCase().contains(query.toLowerCase()))
        .length;
    expect(find.text('Todos ($matching)'), findsOneWidget);
  });

  testWidgets('temas claro e escuro em 360 e 430', (tester) async {
    for (final size in const [Size(360, 800), Size(430, 900)]) {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        await pumpTab(tester, size: size, theme: theme);
        expect(tester.takeException(), isNull);
        expect(find.textContaining('Todos ('), findsOneWidget);
        expect(find.textContaining('Menor ('), findsOneWidget);
      }
    }
  });

  testWidgets('escalas 1.3 e 1.5 mantêm chips legíveis', (tester) async {
    for (final scale in [1.3, 1.5]) {
      await pumpTab(
        tester,
        size: const Size(430, 900),
        textScale: scale,
        theme: AppTheme.dark,
      );
      expect(find.textContaining('Pend. documento ('), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('mudança de evento altera contadores', (tester) async {
    final store = LocalAppStore()
      ..signIn(name: 'Carlos', role: UserRole.coordinator);
    final created = store.createEvent(
      theme: 'Evento Widget D',
      kind: EventKind.other,
      start: DateTime(2027, 3, 1),
      end: DateTime(2027, 3, 1),
      dailyFareCents: 3000,
    );
    final otherId = created.message;
    final dayId = store.daysForEvent(otherId).single.id;
    store.createPassage(
      eventId: otherId,
      buyerName: 'Único',
      paidCents: 0,
      method: PaymentMethod.pix,
      confirmBypass: true,
      registrationDate: CivilDate.parse('2026-11-15'),
      passengers: [
        PassengerDraft(
          name: 'Só Este',
          category: PassengerCategory.adult,
          dayIds: [dayId],
        ),
      ],
    );

    await pumpTab(tester, existing: store, eventId: otherId);
    expect(find.text('Todos (1)'), findsOneWidget);
    expect(find.text('Só Este'), findsOneWidget);
  });
}
