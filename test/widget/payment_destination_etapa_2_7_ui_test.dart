import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/passage_form_page.dart';
import 'package:transport_logistics/features/event/register_payment_page.dart';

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

  Finder fieldByLabel(String label) {
    return find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == label,
      skipOffstage: false,
    );
  }

  String createOneDayEvent(LocalAppStore store, {int fare = 3150}) {
    final res = store.createEvent(
      theme: '2.7 UI',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 12, 10),
      end: DateTime(2026, 12, 10),
      dailyFareCents: fare,
    );
    expect(res.ok, isTrue);
    return res.message;
  }

  Future<void> pumpCreate(
    WidgetTester tester, {
    required LocalAppStore store,
    required String eventId,
    ThemeData? theme,
    Size size = const Size(900, 2200),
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

  group('Etapa 2.7 — UI criação', () {
    testWidgets('1) integral esconde editor e confirma inclusão', (
      tester,
    ) async {
      final store = signedStore();
      final eventId = createOneDayEvent(store);
      await pumpCreate(tester, store: store, eventId: eventId);
      await tester.enterText(
        fieldByLabel('Valor recebido agora'),
        '3150',
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Todos os passageiros estão incluídos neste pagamento.'),
        findsOneWidget,
      );
      expect(find.text('Para quem é este valor?'), findsNothing);
      expect(find.textContaining('Resumo financeiro'), findsOneWidget);
    });

    testWidgets('2) parcial exige seleção', (tester) async {
      final store = signedStore();
      final eventId = createOneDayEvent(store);
      await pumpCreate(tester, store: store, eventId: eventId);
      await tester.enterText(
        fieldByLabel('Valor recebido agora'),
        '1000',
      );
      await tester.pumpAndSettle();
      expect(find.text('Para quem é este valor?'), findsOneWidget);
      expect(
        find.textContaining('Escolha para quais passageiros'),
        findsWidgets,
      );
    });

    testWidgets('3) excedente auto + mensagem sem indicação', (tester) async {
      final store = signedStore();
      final eventId = createOneDayEvent(store);
      await pumpCreate(tester, store: store, eventId: eventId);
      await tester.enterText(
        fieldByLabel('Valor recebido agora'),
        '5000',
      );
      await tester.pumpAndSettle();
      expect(find.text('Para quem é este valor?'), findsNothing);
      expect(
        find.text('Todos os passageiros estão incluídos neste pagamento.'),
        findsOneWidget,
      );
      expect(find.textContaining('sem indicação de passageiro'), findsWidgets);
    });

    testWidgets('19–21) painel + temas + larguras', (tester) async {
      // Banner em tamanho estável.
      final storeBanner = signedStore();
      final eventBanner = createOneDayEvent(storeBanner);
      await pumpCreate(
        tester,
        store: storeBanner,
        eventId: eventBanner,
        size: const Size(900, 3200),
      );
      final amount = fieldByLabel('Valor recebido agora');
      await tester.ensureVisible(amount);
      await tester.enterText(amount, '3150');
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          const ValueKey('payment-destination-banner'),
          skipOffstage: false,
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(
          const ValueKey('passage-section-expected-summary'),
          skipOffstage: false,
        ),
        findsOneWidget,
      );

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
            find.byKey(
              const ValueKey('passage-section-payment'),
              skipOffstage: false,
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        }
      }
    });
  });

  group('Etapa 2.7 — UI pagamento adicional', () {
    Future<({String eventId, String passageId})> seededExplicit(
      LocalAppStore store,
    ) async {
      final eventId = createOneDayEvent(store, fare: 3150);
      final dayId = store.daysForEvent(eventId).single.id;
      final created = store.createPassage(
        eventId: eventId,
        buyerName: 'Add 2.7',
        paidCents: 3150,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-20'),
        paymentDate: CivilDate.parse('2026-11-20'),
        payerNameSnapshot: 'Add 2.7',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: dayId,
            amountCents: 3150,
          ),
        ],
        passengers: [
          PassengerDraft(
            name: 'Ana',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
          PassengerDraft(
            name: 'João',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
        ],
      );
      expect(created.ok, isTrue);
      final passage = store
          .passagesForEvent(eventId)
          .firstWhere((p) => p.buyerName == 'Add 2.7');
      return (eventId: eventId, passageId: passage.id);
    }

    Future<void> pumpRegister(
      WidgetTester tester, {
      required LocalAppStore store,
      required String eventId,
      required String passageId,
      ThemeData? theme,
      Size size = const Size(900, 2200),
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
            home: RegisterPaymentPage(eventId: eventId, passageId: passageId),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('4) quita pendências → auto, sem editor', (tester) async {
      final store = signedStore();
      final ids = await seededExplicit(store);
      await pumpRegister(
        tester,
        store: store,
        eventId: ids.eventId,
        passageId: ids.passageId,
      );
      await tester.enterText(
        fieldByLabel('Valor recebido agora'),
        '3150',
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Todos os passageiros estão incluídos neste pagamento.'),
        findsOneWidget,
      );
      expect(find.text('Para quem é este valor?'), findsNothing);
      expect(
        find.byKey(const ValueKey('register-payment-financial-summary')),
        findsOneWidget,
      );
    });

    testWidgets('5) parcial → editor obrigatório', (tester) async {
      final store = signedStore();
      final ids = await seededExplicit(store);
      await pumpRegister(
        tester,
        store: store,
        eventId: ids.eventId,
        passageId: ids.passageId,
      );
      await tester.enterText(
        fieldByLabel('Valor recebido agora'),
        '1000',
      );
      await tester.pumpAndSettle();
      expect(find.text('Para quem é este valor?'), findsOneWidget);
    });

    testWidgets('6) excedente → auto + sem indicação', (tester) async {
      final store = signedStore();
      final ids = await seededExplicit(store);
      await pumpRegister(
        tester,
        store: store,
        eventId: ids.eventId,
        passageId: ids.passageId,
      );
      await tester.enterText(
        fieldByLabel('Valor recebido agora'),
        '5000',
      );
      await tester.pumpAndSettle();
      expect(find.text('Para quem é este valor?'), findsNothing);
      expect(find.textContaining('sem indicação de passageiro'), findsWidgets);
    });

    testWidgets('8) legado ambíguo → mensagem + editor', (tester) async {
      final store = signedStore();
      // Seed pass-1 tem record sem allocations.
      await pumpRegister(
        tester,
        store: store,
        eventId: SeedData.eventId,
        passageId: 'pass-1',
      );
      await tester.enterText(
        fieldByLabel('Valor recebido agora'),
        '1000',
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Existem pagamentos anteriores sem passageiros identificados.',
        ),
        findsOneWidget,
      );
      expect(find.text('Para quem é este valor?'), findsOneWidget);
    });
  });
}
