import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/formatters.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/financial_receipts_query.dart';
import 'package:transport_logistics/features/event/widgets/receipts_by_date_section.dart';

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

  String createEvent(LocalAppStore store, {int days = 2, int fare = 3150}) {
    final start = DateTime(2026, 10, 16);
    final end = start.add(Duration(days: days - 1));
    final res = store.createEvent(
      theme: 'UX-D2 receipts',
      kind: EventKind.circuitAssembly,
      start: start,
      end: end,
      dailyFareCents: fare,
    );
    expect(res.ok, isTrue);
    return res.message;
  }

  Future<void> pumpSection(
    WidgetTester tester, {
    required LocalAppStore store,
    required String eventId,
    Size size = const Size(768, 1200),
    ThemeData? theme,
    double textScale = 1.0,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final t = theme ?? AppTheme.light;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWith((ref) => store),
          backendModeProvider.overrideWith((ref) => BackendMode.local),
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
            supportedLocales: const [Locale('pt', 'BR')],
            home: Scaffold(
              body: SingleChildScrollView(
                // UniqueKey evita reutilizar State expandido entre iterações.
                child: ReceiptsByDateSection(
                  key: UniqueKey(),
                  eventId: eventId,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> expandSection(WidgetTester tester) async {
    final toggle = find.byKey(const ValueKey('receipts-section-toggle'));
    expect(toggle, findsOneWidget);
    if (find.text('Ocultar recebimentos').evaluate().isEmpty) {
      await tester.tap(toggle);
      await tester.pumpAndSettle();
    }
  }

  Future<void> collapseSection(WidgetTester tester) async {
    final toggle = find.byKey(const ValueKey('receipts-section-toggle'));
    if (find.text('Ver recebimentos').evaluate().isEmpty) {
      await tester.tap(toggle);
      await tester.pumpAndSettle();
    }
  }

  ({LocalAppStore store, String eventId, FinancialReceiptsQueryResult query})
  fixtureWithPayments() {
    final store = signedStore();
    final eventId = createEvent(store);
    final days = store.daysForEvent(eventId);
    final day1 = days[0].id;
    expect(
      store
          .createPassage(
            eventId: eventId,
            buyerName: 'Responsável D2',
            paidCents: 6300,
            method: PaymentMethod.pix,
            passengers: [
              PassengerDraft(
                name: 'Ana D2',
                category: PassengerCategory.adult,
                dayIds: [day1],
              ),
              PassengerDraft(
                name: 'Bruno D2',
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
            payerNameSnapshot: 'Pagador D2',
            confirmBypass: true,
          )
          .ok,
      isTrue,
    );
    // Record sem data de pagamento (histórico fora da lista por dia).
    expect(
      store
          .createPassage(
            eventId: eventId,
            buyerName: 'Legado D2',
            paidCents: 1000,
            method: PaymentMethod.cash,
            confirmBypass: true,
            paymentDate: null,
            payerNameSnapshot: 'Sem data D2',
            passengers: [
              PassengerDraft(
                name: 'Carlos Legado',
                category: PassengerCategory.adult,
                dayIds: [day1],
              ),
            ],
          )
          .ok,
      isTrue,
    );

    final passages = store.passagesForEvent(eventId);
    final dayLabels = {
      for (final d in store.daysForEvent(eventId)) d.id: d.label,
    };
    final query = FinancialReceiptsQuery.query(
      passages: passages,
      dayLabelsById: dayLabels,
    );
    return (store: store, eventId: eventId, query: query);
  }

  group('UX-D2 — compactação de Recebimentos por data', () {
    testWidgets('inicia compacta e permite expandir/recolher', (tester) async {
      final f = fixtureWithPayments();
      await pumpSection(tester, store: f.store, eventId: f.eventId);

      expect(find.text('Recebimentos por data de pagamento'), findsOneWidget);
      expect(find.text('Ver recebimentos'), findsOneWidget);
      expect(find.text('Data inicial'), findsNothing);
      expect(
        find.byKey(const ValueKey('receipts-compact-status')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('receipts-compact-days')),
        findsOneWidget,
      );

      await expandSection(tester);
      expect(find.text('Ocultar recebimentos'), findsOneWidget);
      expect(find.text('Data inicial'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('receipts-day-header-2026-11-10')),
        findsOneWidget,
      );

      await collapseSection(tester);
      expect(find.text('Ver recebimentos'), findsOneWidget);
      expect(find.text('Data inicial'), findsNothing);
      // Resumo compacto permanece após recolher.
      expect(
        find.byKey(const ValueKey('receipts-compact-days')),
        findsOneWidget,
      );
    });

    testWidgets('totais por data e detalhes preservados após expansão', (
      tester,
    ) async {
      final f = fixtureWithPayments();
      await pumpSection(tester, store: f.store, eventId: f.eventId);
      await expandSection(tester);

      final day = f.query.days.single;
      expect(
        find.byKey(ValueKey('receipts-day-header-${day.date.value}')),
        findsOneWidget,
      );
      expect(
        find.text('Total do dia: ${AppFormatters.cents(day.totalCents)}'),
        findsOneWidget,
      );
      expect(find.textContaining('Pagador D2 —'), findsOneWidget);
      expect(find.textContaining('Ana D2'), findsWidgets);
      expect(find.text('Pix'), findsWidgets);

      await tester.tap(find.text('Ver detalhes').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('Responsável da passagem:'), findsOneWidget);
    });

    testWidgets('histórico sem data permanece separado e acessível', (
      tester,
    ) async {
      final f = fixtureWithPayments();
      expect(f.query.undated.hasValues, isTrue);

      await pumpSection(tester, store: f.store, eventId: f.eventId);
      expect(
        find.byKey(const ValueKey('receipts-compact-undated-hint')),
        findsOneWidget,
      );
      expect(find.text('Histórico sem data registrada'), findsNothing);

      await expandSection(tester);
      expect(find.text('Histórico sem data registrada'), findsOneWidget);
      expect(find.textContaining('fora da lista por dia'), findsOneWidget);
    });

    testWidgets('consulta FinancialReceiptsQuery permanece a mesma', (
      tester,
    ) async {
      final f = fixtureWithPayments();
      final again = FinancialReceiptsQuery.query(
        passages: f.store.passagesForEvent(f.eventId),
        dayLabelsById: {
          for (final d in f.store.daysForEvent(f.eventId)) d.id: d.label,
        },
      );
      expect(again.periodTotalCents, f.query.periodTotalCents);
      expect(again.days.length, f.query.days.length);
      expect(again.undated.totalCents, f.query.undated.totalCents);
      expect(again.periodTransactionCount, f.query.periodTransactionCount);

      await pumpSection(tester, store: f.store, eventId: f.eventId);
      await expandSection(tester);
      for (final day in f.query.days) {
        expect(
          find.text('Total do dia: ${AppFormatters.cents(day.totalCents)}'),
          findsOneWidget,
        );
      }
    });

    testWidgets('360–1440, temas e textScale sem overflow', (tester) async {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        for (final size in const [
          Size(360, 800),
          Size(430, 900),
          Size(768, 1024),
          Size(1440, 900),
        ]) {
          for (final scale in [1.0, 1.5]) {
            final f = fixtureWithPayments();
            await pumpSection(
              tester,
              store: f.store,
              eventId: f.eventId,
              theme: theme,
              size: size,
              textScale: scale,
            );
            expect(tester.takeException(), isNull);
            expect(find.text('Ver recebimentos'), findsOneWidget);
            await expandSection(tester);
            expect(tester.takeException(), isNull);
            expect(find.text('Ocultar recebimentos'), findsOneWidget);
          }
        }
      }
    });
  });
}
