import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/tabs/passages_tab.dart';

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
    CivilDate? dateFilter,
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
              body: PassagesTab(
                eventId: SeedData.eventId,
                initialDateFilter: dateFilter,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return store;
  }

  testWidgets('contadores aparecem nos filtros de status', (tester) async {
    final store = await pumpTab(tester);
    final total = store.passagesForEvent(SeedData.eventId).length;
    expect(find.textContaining('Todas ($total)'), findsOneWidget);
    expect(find.textContaining('Pend. financeira ('), findsOneWidget);
    expect(find.textContaining('Pend. de dados ('), findsOneWidget);
    expect(find.textContaining('Tudo OK ('), findsOneWidget);
  });

  testWidgets('visão consolidada sem filtro de data', (tester) async {
    await pumpTab(tester);
    expect(find.text('Filtrar por data'), findsOneWidget);
    expect(find.textContaining('Visão consolidada'), findsOneWidget);
    expect(find.textContaining('Recebido nesta data'), findsNothing);
  });

  testWidgets('filtro por data e limpeza restauram consolidado', (
    tester,
  ) async {
    final store = LocalAppStore()
      ..signIn(name: 'Carlos', role: UserRole.coordinator);
    final date = CivilDate.parse('2026-11-15');
    store.createPassage(
      eventId: SeedData.eventId,
      buyerName: 'Cronos',
      paidCents: 5000,
      method: PaymentMethod.pix,
      confirmBypass: true,
      registrationDate: date,
      paymentDate: date,
      payerNameSnapshot: 'Cronos',
      paymentAllocations: const [
        PaymentAllocationSpec(
          passengerDraftIndex: 0,
          dayId: 'day-1',
          amountCents: 5000,
        ),
      ],
      passengers: const [
        PassengerDraft(
          name: 'Viajante',
          category: PassengerCategory.adult,
          dayIds: ['day-1'],
        ),
      ],
    );

    await pumpTab(tester, existing: store, dateFilter: date);
    expect(find.textContaining('Recebido nesta data'), findsOneWidget);
    expect(find.byTooltip('Limpar filtro de data'), findsOneWidget);

    await tester.tap(find.byTooltip('Limpar filtro de data'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Visão consolidada'), findsOneWidget);
    expect(find.byTooltip('Limpar filtro de data'), findsNothing);
    expect(find.textContaining('Recebido nesta data'), findsNothing);
  });

  testWidgets('temas claro/escuro e 360/430 sem overflow fatal', (
    tester,
  ) async {
    for (final size in const [Size(360, 800), Size(430, 900)]) {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        await pumpTab(tester, size: size, theme: theme);
        expect(tester.takeException(), isNull);
        expect(find.textContaining('Todas ('), findsOneWidget);
        expect(find.text('Filtrar por data'), findsOneWidget);
      }
    }
  });

  testWidgets('escalas 1.3 e 1.5 mantêm filtros legíveis', (tester) async {
    for (final scale in [1.3, 1.5]) {
      await pumpTab(
        tester,
        size: const Size(430, 900),
        textScale: scale,
        theme: AppTheme.dark,
      );
      expect(find.textContaining('Pend. de dados ('), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('exibe detalhes de pagamento na visão por data', (tester) async {
    final store = LocalAppStore()
      ..signIn(name: 'Carlos', role: UserRole.coordinator);
    final date = CivilDate.parse('2026-11-15');
    store.createPassage(
      eventId: SeedData.eventId,
      buyerName: 'Nestor Gabriel',
      paidCents: 3150,
      method: PaymentMethod.pix,
      confirmBypass: true,
      registrationDate: date,
      paymentDate: date,
      payerNameSnapshot: 'Nestor Gabriel',
      paymentAllocations: const [
        PaymentAllocationSpec(
          passengerDraftIndex: 0,
          dayId: 'day-1',
          amountCents: 3150,
        ),
      ],
      passengers: const [
        PassengerDraft(
          name: 'Nestor Gabriel',
          category: PassengerCategory.adult,
          dayIds: ['day-1'],
        ),
        PassengerDraft(
          name: 'Creusa Reis',
          category: PassengerCategory.adult,
          dayIds: ['day-1'],
        ),
      ],
    );

    await pumpTab(tester, existing: store, dateFilter: date);

    expect(find.text('Nestor Gabriel'), findsWidgets);
    expect(find.textContaining('Esperado (passagem)'), findsOneWidget);
    expect(find.textContaining('Recebido nesta data'), findsOneWidget);
    expect(find.textContaining('Pagador: Nestor Gabriel'), findsOneWidget);
    expect(find.textContaining('Beneficiários:'), findsOneWidget);
    expect(find.textContaining('Cadastro nesta data'), findsOneWidget);
    expect(find.textContaining('1 passagem'), findsOneWidget);
    expect(find.textContaining('1 transação'), findsOneWidget);
    expect(find.textContaining('Dias do evento:'), findsOneWidget);
  });
}
