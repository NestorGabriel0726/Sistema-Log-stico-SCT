import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/permission_resolver.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/tabs/overview_tab.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore prepareStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    final before = store
        .passagesForEvent(SeedData.eventId)
        .map((p) => p.id)
        .toSet();
    expect(
      store
          .createPassage(
            eventId: SeedData.eventId,
            buyerName: 'Dashboard F',
            paidCents: 18150,
            method: PaymentMethod.pix,
            passengers: const [
              PassengerDraft(
                name: 'Nestor F',
                category: PassengerCategory.adult,
                dayIds: ['day-1'],
              ),
            ],
            paymentAllocations: const [
              PaymentAllocationSpec(
                passengerDraftIndex: 0,
                dayId: 'day-1',
                amountCents: 18150,
              ),
            ],
            paymentDate: CivilDate.parse('2026-11-15'),
            payerNameSnapshot: 'Nestor F',
            confirmBypass: true,
          )
          .ok,
      isTrue,
    );
    final passage = store
        .passagesForEvent(SeedData.eventId)
        .firstWhere((p) => !before.contains(p.id));
    store.addPayment(
      passageId: passage.id,
      extraCents: 5000,
      method: PaymentMethod.cash,
      paymentDate: CivilDate.parse('2026-11-15'),
      payerNameSnapshot: 'Nestor F',
      paymentAllocations: [
        PaymentAllocationSpec(
          passengerId: passage.passengerIds.first,
          dayId: 'day-1',
          amountCents: 5000,
        ),
      ],
    );
    store.addPayment(
      passageId: passage.id,
      extraCents: 10000,
      method: PaymentMethod.pix,
      paymentDate: CivilDate.parse('2026-11-16'),
      payerNameSnapshot: 'Nestor F',
      paymentAllocations: [
        PaymentAllocationSpec(
          passengerId: passage.passengerIds.first,
          dayId: 'day-1',
          amountCents: 10000,
        ),
      ],
    );
    return store;
  }

  Future<void> pumpOverview(
    WidgetTester tester, {
    required LocalAppStore store,
    Size size = const Size(1280, 1600),
    ThemeData? theme,
    double textScale = 1.0,
    BackendMode mode = BackendMode.local,
    bool showFinance = true,
    bool remoteAuthorized = false,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final t = theme ?? AppTheme.light;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWith((ref) {
            if (remoteAuthorized) throw StateError('Remote dashboard must not consult local store');
            return store;
          }),
          backendModeProvider.overrideWith((ref) => mode),
          if (remoteAuthorized) ...[
            eventEffectiveAccessProvider(SeedData.eventId).overrideWith((ref) =>
              EventEffectiveAccess(eventId:SeedData.eventId,loadState:AuthorizationLoadState.ready,
                isRemote:true,resolver:const PermissionResolver(),
                context:const AuthorizationContext(userId:'remote-admin',congregationId:'remote-env',
                  isEnvironmentAdmin:true,isCongregationMember:true,membershipActive:true,
                  eventCongregationIds:{SeedData.eventId:'remote-env'}))),
            eventDetailProvider(SeedData.eventId).overrideWith((ref) async => store.eventById(SeedData.eventId)),
            eventDaysProvider(SeedData.eventId).overrideWith((ref) async => store.daysForEvent(SeedData.eventId)),
            eventPassengersProvider(SeedData.eventId).overrideWith((ref) => Stream.value(store.passengersForEvent(SeedData.eventId))),
            eventVehiclesProvider(SeedData.eventId).overrideWith((ref) => Stream.value(store.vehiclesForEvent(SeedData.eventId))),
            eventAllocationsProvider(SeedData.eventId).overrideWith((ref) => Stream.value(store.allocationsForEvent(SeedData.eventId,activeOnly:false))),
            eventPassagesProvider(SeedData.eventId).overrideWith((ref) => Stream.value(store.passagesForEvent(SeedData.eventId))),
          ],
        ],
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
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [Locale('en', 'US'), Locale('pt', 'BR')],
            home: Scaffold(
              body: OverviewTab(
                eventId: SeedData.eventId,
                showFinance: showFinance,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> expandReceiptsSection(WidgetTester tester) async {
    final section = find.textContaining('Recebimentos por data');
    await tester.scrollUntilVisible(
      section.first,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    if (find.text('Ocultar recebimentos').evaluate().isNotEmpty) return;
    final toggle = find.byKey(const ValueKey('receipts-section-toggle'));
    if (toggle.evaluate().isEmpty) return;
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
  }

  testWidgets('preserva indicadores consolidados e mostra seção por data', (
    tester,
  ) async {
    final store = prepareStore();
    await pumpOverview(tester, store: store);

    expect(find.text('Esperado'), findsOneWidget);
    expect(find.text('Recebido'), findsOneWidget);
    expect(find.text('Pendente'), findsOneWidget);
    expect(find.textContaining('Recebimentos por data'), findsOneWidget);
    await expandReceiptsSection(tester);
    expect(find.text('Data inicial'), findsOneWidget);
    expect(find.text('Data final'), findsOneWidget);
    expect(find.text('15 de novembro de 2026'), findsOneWidget);
    expect(find.text('16 de novembro de 2026'), findsOneWidget);
  });

  testWidgets('limpeza do filtro restaura visão geral', (tester) async {
    final store = prepareStore();
    await pumpOverview(tester, store: store);
    await expandReceiptsSection(tester);

    expect(find.text('Todas as datas'), findsOneWidget);

    final startField = find.byKey(const ValueKey('receipts-filter-start'));
    await tester.ensureVisible(startField);
    await tester.tap(startField);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Mudar para modo de entrada'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '15/11/2026');
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    expect(find.text('Limpar filtros'), findsOneWidget);
    await tester.tap(find.text('Limpar filtros'));
    await tester.pumpAndSettle();

    expect(find.text('Todas as datas'), findsOneWidget);
    expect(find.text('15 de novembro de 2026'), findsOneWidget);
    expect(find.text('16 de novembro de 2026'), findsOneWidget);
  });

  testWidgets('modo Supabase sem autorização não exibe valores locais', (tester) async {
    final store = prepareStore();
    await pumpOverview(tester, store: store, mode: BackendMode.supabase);
    expect(find.text('Visão geral indisponível'), findsOneWidget);
    expect(find.text('Esperado'), findsNothing);
    expect(find.textContaining('Recebimentos por data'), findsNothing);
  });

  testWidgets('modo Supabase autorizado exibe recebimentos por data sem ler o store', (tester) async {
    final store = prepareStore();
    await pumpOverview(tester, store:store,mode:BackendMode.supabase,remoteAuthorized:true);
    expect(tester.takeException(),isNull);
    expect(find.text('Esperado'),findsOneWidget);
    await expandReceiptsSection(tester);
    expect(find.text('15 de novembro de 2026'),findsOneWidget);
    expect(find.text('16 de novembro de 2026'),findsOneWidget);
  });

  testWidgets('sem showFinance não exibe seção financeira', (tester) async {
    final store = prepareStore();
    await pumpOverview(tester, store: store, showFinance: false);
    expect(find.textContaining('Recebimentos por data'), findsNothing);
    expect(find.textContaining('restrito à coordenação'), findsOneWidget);
  });

  testWidgets('temas claro e escuro sem overflow fatal', (tester) async {
    final store = prepareStore();
    for (final theme in [AppTheme.light, AppTheme.dark]) {
      await pumpOverview(
        tester,
        store: store,
        theme: theme,
        size: const Size(430, 900),
      );
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Recebimentos por data'), findsOneWidget);
    }
  });

  testWidgets('responsividade 360/430/768/1440', (tester) async {
    final store = prepareStore();
    for (final size in const [
      Size(360, 800),
      Size(430, 900),
      Size(768, 1024),
      Size(1440, 900),
    ]) {
      await pumpOverview(tester, store: store, size: size);
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Recebimentos por data'), findsOneWidget);
      expect(find.text('Esperado'), findsOneWidget);
    }
  });

  testWidgets('escalas de texto 1.3 e 1.5', (tester) async {
    final store = prepareStore();
    for (final scale in [1.3, 1.5]) {
      await pumpOverview(
        tester,
        store: store,
        size: const Size(430, 900),
        textScale: scale,
      );
      expect(tester.takeException(), isNull);
      final section = find.textContaining('Recebimentos por data');
      await tester.scrollUntilVisible(
        section.first,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(section, findsWidgets);
    }
  });

  testWidgets('pagador, valor e método ficam visíveis sem expandir o dia', (
    tester,
  ) async {
    final store = prepareStore();
    await pumpOverview(tester, store: store);
    await expandReceiptsSection(tester);

    expect(find.text('15 de novembro de 2026'), findsOneWidget);
    expect(find.textContaining('Nestor F —'), findsWidgets);
    expect(find.text('Pix'), findsWidgets);
    expect(find.text('Espécie'), findsWidgets);
    expect(find.text('Ver detalhes'), findsWidgets);
  });
}
