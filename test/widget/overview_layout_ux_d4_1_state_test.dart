import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/tabs/overview_tab.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  ({LocalAppStore store, String eventId}) fixtureStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    final start = DateTime(2026, 10, 16);
    final created = store.createEvent(
      theme: 'UX-D4.1 state',
      kind: EventKind.circuitAssembly,
      start: start,
      end: start.add(const Duration(days: 2)),
      dailyFareCents: 3150,
    );
    expect(created.ok, isTrue);
    final eventId = created.message;
    final days = store.daysForEvent(eventId);
    final day1 = days[0].id;

    expect(
      store
          .createPassage(
            eventId: eventId,
            buyerName: 'Responsável A',
            paidCents: 6300,
            method: PaymentMethod.pix,
            passengers: [
              PassengerDraft(
                name: 'Ana A',
                category: PassengerCategory.adult,
                dayIds: [day1],
              ),
              PassengerDraft(
                name: 'Bruno A',
                category: PassengerCategory.adult,
                dayIds: [day1],
              ),
            ],
            paymentAllocations: [
              PaymentAllocationSpec(
                passengerDraftIndex: 0,
                dayId: day1,
                amountCents: 3150,
              ),
              PaymentAllocationSpec(
                passengerDraftIndex: 1,
                dayId: day1,
                amountCents: 3150,
              ),
            ],
            paymentDate: CivilDate.parse('2026-11-10'),
            payerNameSnapshot: 'Pagador A',
            confirmBypass: true,
          )
          .ok,
      isTrue,
    );
    expect(
      store
          .createPassage(
            eventId: eventId,
            buyerName: 'Responsável B',
            paidCents: 3150,
            method: PaymentMethod.cash,
            passengers: [
              PassengerDraft(
                name: 'Carla B',
                category: PassengerCategory.adult,
                dayIds: [day1],
              ),
            ],
            paymentAllocations: [
              PaymentAllocationSpec(
                passengerDraftIndex: 0,
                dayId: day1,
                amountCents: 3150,
              ),
            ],
            paymentDate: CivilDate.parse('2026-11-12'),
            payerNameSnapshot: 'Pagador B',
            confirmBypass: true,
          )
          .ok,
      isTrue,
    );

    // Dois veículos para o cenário B.
    expect(
      store
          .addVehicle(
            eventId: eventId,
            name: 'Ônibus Alpha',
            type: VehicleType.bus,
            physicalCapacity: 40,
            localCapacity: 20,
          )
          .ok,
      isTrue,
    );
    expect(
      store
          .addVehicle(
            eventId: eventId,
            name: 'Ônibus Beta',
            type: VehicleType.bus,
            physicalCapacity: 40,
            localCapacity: 18,
          )
          .ok,
      isTrue,
    );
    return (store: store, eventId: eventId);
  }

  Future<void> pumpOverview(
    WidgetTester tester, {
    required LocalAppStore store,
    required String eventId,
    required Size size,
  }) async {
    final view = tester.view;
    view.physicalSize = size;
    view.devicePixelRatio = 1.0;
    addTearDown(view.resetPhysicalSize);
    addTearDown(view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MaterialApp(
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('pt', 'BR')],
          home: Scaffold(
            body: OverviewTab(eventId: eventId, showFinance: true),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Redimensiona sem remontar a árvore (preserva State do OverviewTab).
  Future<void> resizeTo(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    await tester.pumpAndSettle();
  }

  Future<void> reveal(WidgetTester tester, Finder target) async {
    final scrollable = find.byType(Scrollable);
    if (scrollable.evaluate().isNotEmpty) {
      await tester.scrollUntilVisible(
        target,
        240,
        scrollable: scrollable.first,
      );
      await tester.pumpAndSettle();
    }
  }

  Future<void> pickCivilDate(
    WidgetTester tester, {
    required Key fieldKey,
    required String ddMmYyyy,
  }) async {
    final field = find.byKey(fieldKey);
    await reveal(tester, field);
    await tester.tap(field);
    await tester.pumpAndSettle();
    final switchInput = find.byTooltip('Mudar para modo de entrada');
    expect(switchInput, findsOneWidget);
    await tester.tap(switchInput);
    await tester.pumpAndSettle();
    final dateField = find.byType(TextField).last;
    await tester.enterText(dateField, ddMmYyyy);
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
  }

  const narrow = Size(768, 1200);
  const wide = Size(1440, 900);

  group('UX-D4.1 — preservação de estado ao alternar layout', () {
    testWidgets('A — recebimentos: expansão, filtro e detalhes sobrevivem', (
      tester,
    ) async {
      final f = fixtureStore();
      await pumpOverview(
        tester,
        store: f.store,
        eventId: f.eventId,
        size: narrow,
      );
      expect(
        find.byKey(const ValueKey('overview-main-single-column')),
        findsOneWidget,
      );

      final sectionToggle = find.byKey(
        const ValueKey('receipts-section-toggle'),
      );
      await reveal(tester, sectionToggle);
      await tester.tap(sectionToggle);
      await tester.pumpAndSettle();
      expect(find.text('Ocultar recebimentos'), findsOneWidget);

      await pickCivilDate(
        tester,
        fieldKey: const ValueKey('receipts-filter-start'),
        ddMmYyyy: '10/11/2026',
      );
      await pickCivilDate(
        tester,
        fieldKey: const ValueKey('receipts-filter-end'),
        ddMmYyyy: '10/11/2026',
      );
      expect(find.text('Limpar filtros'), findsOneWidget);
      expect(find.text('10 de novembro de 2026'), findsWidgets);
      expect(find.text('12 de novembro de 2026'), findsNothing);

      final details = find.text('Ver detalhes').first;
      await reveal(tester, details);
      await tester.tap(details);
      await tester.pumpAndSettle();
      expect(find.text('Ocultar detalhes'), findsOneWidget);
      expect(find.textContaining('Responsável da passagem:'), findsOneWidget);

      // Ampliar → duas colunas.
      await resizeTo(tester, wide);
      expect(
        find.byKey(const ValueKey('overview-main-two-column')),
        findsOneWidget,
      );
      expect(find.text('Ocultar recebimentos'), findsOneWidget);
      expect(find.text('Limpar filtros'), findsOneWidget);
      expect(find.text('12 de novembro de 2026'), findsNothing);
      expect(find.text('Ocultar detalhes'), findsOneWidget);
      expect(find.textContaining('Responsável da passagem:'), findsOneWidget);

      // Reduzir novamente.
      await resizeTo(tester, narrow);
      expect(
        find.byKey(const ValueKey('overview-main-single-column')),
        findsOneWidget,
      );
      expect(find.text('Ocultar recebimentos'), findsOneWidget);
      expect(find.text('Limpar filtros'), findsOneWidget);
      expect(find.text('Ocultar detalhes'), findsOneWidget);
      expect(find.textContaining('Responsável da passagem:'), findsOneWidget);
    });

    testWidgets('B — veículos: expansões individuais sobrevivem', (
      tester,
    ) async {
      final f = fixtureStore();
      final vehicles = f.store.vehiclesForEvent(f.eventId);
      expect(vehicles.length, greaterThanOrEqualTo(2));
      final id1 = vehicles[0].id;
      final id2 = vehicles[1].id;

      await pumpOverview(
        tester,
        store: f.store,
        eventId: f.eventId,
        size: narrow,
      );

      final t1 = find.byKey(ValueKey('overview-capacity-toggle-$id1'));
      final t2 = find.byKey(ValueKey('overview-capacity-toggle-$id2'));
      await reveal(tester, t1);
      await tester.tap(t1);
      await tester.pumpAndSettle();
      await reveal(tester, t2);
      await tester.tap(t2);
      await tester.pumpAndSettle();

      final day1 = f.store.daysForEvent(f.eventId).first.id;
      expect(
        find.byKey(ValueKey('overview-capacity-day-$id1-$day1')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('overview-capacity-day-$id2-$day1')),
        findsOneWidget,
      );

      await resizeTo(tester, wide);
      expect(
        find.byKey(const ValueKey('overview-main-two-column')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('overview-capacity-day-$id1-$day1')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('overview-capacity-day-$id2-$day1')),
        findsOneWidget,
      );

      // Recolher só o segundo.
      await reveal(tester, t2);
      await tester.tap(t2);
      await tester.pumpAndSettle();
      expect(
        find.byKey(ValueKey('overview-capacity-day-$id1-$day1')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('overview-capacity-day-$id2-$day1')),
        findsNothing,
      );

      await resizeTo(tester, narrow);
      expect(
        find.byKey(ValueKey('overview-capacity-day-$id1-$day1')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('overview-capacity-day-$id2-$day1')),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(ValueKey('overview-capacity-toggle-$id2')),
          matching: find.text('Ver dias'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('C — alternância repetida sem perda nem duplicação', (
      tester,
    ) async {
      final f = fixtureStore();
      final vehicles = f.store.vehiclesForEvent(f.eventId);
      final id1 = vehicles[0].id;
      final day1 = f.store.daysForEvent(f.eventId).first.id;

      await pumpOverview(
        tester,
        store: f.store,
        eventId: f.eventId,
        size: narrow,
      );

      await reveal(
        tester,
        find.byKey(const ValueKey('receipts-section-toggle')),
      );
      await tester.tap(find.byKey(const ValueKey('receipts-section-toggle')));
      await tester.pumpAndSettle();

      final vToggle = find.byKey(ValueKey('overview-capacity-toggle-$id1'));
      await reveal(tester, vToggle);
      await tester.tap(vToggle);
      await tester.pumpAndSettle();

      for (var i = 0; i < 4; i++) {
        await resizeTo(tester, i.isEven ? wide : narrow);
        expect(find.text('Ocultar recebimentos'), findsOneWidget);
        expect(
          find.byKey(ValueKey('overview-capacity-day-$id1-$day1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('overview-capacity-section')),
          findsOneWidget,
        );
        expect(
          find.textContaining('Recebimentos por data de pagamento'),
          findsOneWidget,
        );
      }
    });
  });
}
