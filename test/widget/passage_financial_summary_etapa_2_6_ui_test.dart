import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/formatters.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/passage_form_page.dart';
import 'package:transport_logistics/features/event/register_payment_page.dart';
import 'package:transport_logistics/features/event/widgets/passage_financial_summary.dart';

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

  String createOneDayEvent(LocalAppStore store, {int fare = 3150}) {
    final res = store.createEvent(
      theme: 'Resumo 2.6',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 12, 10),
      end: DateTime(2026, 12, 10),
      dailyFareCents: fare,
    );
    expect(res.ok, isTrue);
    return res.message;
  }

  Finder fieldByLabel(String label) {
    return find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == label,
    );
  }

  Finder expectedAmount(int cents) {
    final label = AppFormatters.cents(cents);
    return find.byWidgetPredicate(
      (w) =>
          w is Text &&
          w.key == const ValueKey('passage-summary-expected') &&
          w.data == label,
      skipOffstage: false,
    );
  }

  Future<void> pumpCreate(
    WidgetTester tester, {
    required LocalAppStore store,
    required String eventId,
    Size size = const Size(900, 2800),
    ThemeData? theme,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MaterialApp(
          theme: theme ?? AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: (theme ?? AppTheme.light).brightness == Brightness.dark
              ? ThemeMode.dark
              : ThemeMode.light,
          home: PassageFormPage(eventId: eventId),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('Etapa 2.6 — painel na criação', () {
    testWidgets('1) sem pagamento mostra esperado e pendente', (tester) async {
      final store = signedStore();
      final eventId = createOneDayEvent(store, fare: 3150);
      await pumpCreate(tester, store: store, eventId: eventId);

      expect(
        find.byKey(const ValueKey('passage-section-expected-summary')),
        findsOneWidget,
      );
      expect(expectedAmount(3150), findsOneWidget);
      expect(find.text('Total já recebido'), findsOneWidget);
      expect(find.text('Pagamento completo'), findsNothing);
      expect(
        find.textContaining(
          'Ainda falta receber: ${AppFormatters.cents(3150)}',
        ),
        findsOneWidget,
      );
    });

    testWidgets('2–3) integral e parcial atualizam o painel', (tester) async {
      final store = signedStore();
      final eventId = createOneDayEvent(store, fare: 3150);
      await pumpCreate(tester, store: store, eventId: eventId);

      await tester.enterText(fieldByLabel('Valor recebido agora'), '3150');
      await tester.pumpAndSettle();
      expect(find.text('Pagamento completo'), findsWidgets);
      expect(find.textContaining('Nada a receber'), findsOneWidget);

      await tester.enterText(fieldByLabel('Valor recebido agora'), '1000');
      await tester.pumpAndSettle();
      expect(find.text('Pagamento parcial'), findsWidgets);
      expect(
        find.textContaining(
          'Ainda falta receber: ${AppFormatters.cents(2150)}',
        ),
        findsOneWidget,
      );
    });

    testWidgets('6–7) excedente e atualização ao adicionar passageiro', (
      tester,
    ) async {
      final store = signedStore();
      final eventId = createOneDayEvent(store, fare: 5000);
      await pumpCreate(tester, store: store, eventId: eventId);

      await tester.enterText(fieldByLabel('Valor recebido agora'), '6000');
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'Valor recebido a mais: ${AppFormatters.cents(1000)}',
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('Passageiro'));
      await tester.pumpAndSettle();
      expect(expectedAmount(10000), findsOneWidget);
      expect(
        find.textContaining(
          'Ainda falta receber: ${AppFormatters.cents(4000)}',
        ),
        findsOneWidget,
      );
    });

    testWidgets('8) atualiza ao remover passageiro do rascunho', (
      tester,
    ) async {
      final store = signedStore();
      final eventId = createOneDayEvent(store, fare: 5000);
      await pumpCreate(tester, store: store, eventId: eventId);
      await tester.tap(find.text('Passageiro'));
      await tester.pumpAndSettle();
      expect(expectedAmount(10000), findsOneWidget);
      await tester.tap(find.byIcon(Icons.delete_outline).last);
      await tester.pumpAndSettle();
      expect(expectedAmount(5000), findsOneWidget);
    });

    testWidgets('13–14) temas e larguras', (tester) async {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        for (final width in const [360.0, 430.0, 768.0, 1440.0]) {
          final store = signedStore();
          await pumpCreate(
            tester,
            store: store,
            eventId: SeedData.eventId,
            theme: theme,
            size: Size(width, 3200),
          );
          expect(
            find.byKey(
              const ValueKey('passage-section-expected-summary'),
              skipOffstage: false,
            ),
            findsOneWidget,
          );
          expect(
            find.text('Resumo financeiro', skipOffstage: false),
            findsOneWidget,
          );
          expect(
            find.text('Valor esperado', skipOffstage: false),
            findsOneWidget,
          );
        }
      }
    });
  });

  group('Etapa 2.6 — painel no pagamento adicional', () {
    testWidgets('4–5+11) preserva anterior e separa recebido agora', (
      tester,
    ) async {
      final store = signedStore();
      // 3 passageiros × R$ 31,50 = R$ 94,50 esperado.
      final eventId = createOneDayEvent(store, fare: 3150);
      final dayId = store.daysForEvent(eventId).single.id;
      final created = store.createPassage(
        eventId: eventId,
        buyerName: 'Resumo Extra',
        paidCents: 3150,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-01'),
        paymentDate: CivilDate.parse('2026-11-01'),
        payerNameSnapshot: 'Resumo Extra',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: dayId,
            amountCents: 3150,
          ),
        ],
        passengers: [
          PassengerDraft(
            name: 'A',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
          PassengerDraft(
            name: 'B',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
          PassengerDraft(
            name: 'C',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
        ],
      );
      expect(created.ok, isTrue);
      final passage = store
          .passagesForEvent(eventId)
          .singleWhere((p) => p.buyerName == 'Resumo Extra');
      expect(store.expectedCentsForPassage(passage), 9450);

      await tester.binding.setSurfaceSize(const Size(900, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [localStoreProvider.overrideWith((ref) => store)],
          child: MaterialApp(
            theme: AppTheme.light,
            home: RegisterPaymentPage(eventId: eventId, passageId: passage.id),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('register-payment-financial-summary')),
        findsOneWidget,
      );
      expect(expectedAmount(9450), findsOneWidget);
      expect(find.text(AppFormatters.cents(3150)), findsWidgets);

      await tester.enterText(fieldByLabel('Valor recebido agora'), '6300');
      await tester.pumpAndSettle();
      expect(find.text('Pagamento completo'), findsWidgets);
      expect(find.textContaining('Nada a receber'), findsOneWidget);

      await tester.enterText(fieldByLabel('Valor recebido agora'), '1000');
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'Ainda falta receber: ${AppFormatters.cents(5300)}',
        ),
        findsOneWidget,
      );
      // Recebimento anterior permanece 3150 no painel.
      expect(passage.paidCents, 3150);
    });
  });

  testWidgets('painel isolado: layout claro/escuro', (tester) async {
    for (final theme in [AppTheme.light, AppTheme.dark]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: PassageFinancialSummaryPanel(
              data: PassageFinancialSummaryData.forCreate(
                expectedCents: 5000,
                receivedNowCents: 2000,
                payingPassengerCount: 2,
                coloPassengerCount: 1,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Resumo financeiro'), findsOneWidget);
      expect(find.text('Pagamento parcial'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}
