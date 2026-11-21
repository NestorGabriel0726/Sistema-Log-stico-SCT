import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/formatters.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/domain/models.dart';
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

  ({String eventId, String passageId, String dayId}) seedOneDay(
    LocalAppStore store, {
    int fare = 3150,
  }) {
    final created = store.createEvent(
      theme: '2.8 UI um dia',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 12, 15),
      end: DateTime(2026, 12, 15),
      dailyFareCents: fare,
    );
    expect(created.ok, isTrue);
    final eventId = created.message;
    final dayId = store.daysForEvent(eventId).single.id;
    final result = store.createPassage(
      eventId: eventId,
      buyerName: 'UI 2.8',
      paidCents: fare,
      method: PaymentMethod.pix,
      confirmBypass: true,
      registrationDate: CivilDate.parse('2026-11-20'),
      paymentDate: CivilDate.parse('2026-11-20'),
      payerNameSnapshot: 'UI 2.8',
      paymentAllocations: [
        PaymentAllocationSpec(
          passengerDraftIndex: 0,
          dayId: dayId,
          amountCents: fare,
        ),
      ],
      passengers: [
        PassengerDraft(
          name: 'Ana',
          category: PassengerCategory.adult,
          dayIds: [dayId],
        ),
      ],
    );
    expect(result.ok, isTrue);
    final passage = store
        .passagesForEvent(eventId)
        .firstWhere((p) => p.buyerName == 'UI 2.8');
    return (eventId: eventId, passageId: passage.id, dayId: dayId);
  }

  Future<void> pumpRegister(
    WidgetTester tester, {
    required LocalAppStore store,
    required String eventId,
    required String passageId,
    ThemeData? theme,
    Size size = const Size(900, 2800),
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
    // pumpAndSettle pode travar em animações do Material; aguarda a chave.
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (find
          .byKey(const ValueKey('add-passenger-question'), skipOffstage: false)
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
  }

  group('Etapa 2.8 — UI', () {
    testWidgets('1) opção Não mantém fluxo sem editor', (tester) async {
      final store = signedStore();
      final s = seedOneDay(store);
      await pumpRegister(
        tester,
        store: store,
        eventId: s.eventId,
        passageId: s.passageId,
      );
      expect(
        find.text('Há um novo passageiro nesta passagem?'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('add-passenger-option-no')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('new-passenger-draft-editor')),
        findsNothing,
      );
    });

    testWidgets('2–4) Sim mostra cadastro; um dia associa automaticamente', (
      tester,
    ) async {
      final store = signedStore();
      final s = seedOneDay(store);
      await pumpRegister(
        tester,
        store: store,
        eventId: s.eventId,
        passageId: s.passageId,
      );
      await tester.tap(find.byKey(const ValueKey('add-passenger-option-yes')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('new-passenger-draft-editor')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('new-passenger-single-day-chip')),
        findsOneWidget,
      );
    });

    testWidgets('5) vários dias exige escolha (FilterChip)', (tester) async {
      final store = signedStore();
      final created = store.createEvent(
        theme: '2.8 UI multi',
        kind: EventKind.regionalConvention,
        start: DateTime(2026, 12, 1),
        end: DateTime(2026, 12, 2),
        dailyFareCents: 3150,
      );
      expect(created.ok, isTrue);
      final eventId = created.message;
      final days = store.daysForEvent(eventId);
      final result = store.createPassage(
        eventId: eventId,
        buyerName: 'Multi UI',
        paidCents: 3150,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-20'),
        paymentDate: CivilDate.parse('2026-11-20'),
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: days.first.id,
            amountCents: 3150,
          ),
        ],
        passengers: [
          PassengerDraft(
            name: 'Ana',
            category: PassengerCategory.adult,
            dayIds: [days.first.id],
          ),
        ],
      );
      expect(result.ok, isTrue);
      final passage = store
          .passagesForEvent(eventId)
          .firstWhere((p) => p.buyerName == 'Multi UI');

      await pumpRegister(
        tester,
        store: store,
        eventId: eventId,
        passageId: passage.id,
      );
      await tester.tap(find.byKey(const ValueKey('add-passenger-option-yes')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('new-passenger-single-day-chip')),
        findsNothing,
      );
      expect(find.text('Dias de viagem'), findsOneWidget);
      expect(find.byType(FilterChip), findsWidgets);
    });

    testWidgets('6) resumo financeiro atualiza ao adicionar', (tester) async {
      final store = signedStore();
      final s = seedOneDay(store, fare: 3150);
      await pumpRegister(
        tester,
        store: store,
        eventId: s.eventId,
        passageId: s.passageId,
      );
      final before = AppFormatters.cents(3150);
      expect(find.textContaining(before), findsWidgets);

      await tester.tap(find.byKey(const ValueKey('add-passenger-option-yes')));
      await tester.pumpAndSettle();
      await tester.enterText(fieldByLabel('Nome completo'), 'João');
      await tester.pumpAndSettle();

      final after = AppFormatters.cents(6300);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Text &&
              w.key == const ValueKey('passage-summary-expected') &&
              w.data == after,
          skipOffstage: false,
        ),
        findsOneWidget,
      );
    });

    testWidgets('8–9) integral + cancelar não persiste', (tester) async {
      final store = signedStore();
      final s = seedOneDay(store);
      final beforeCount = store.passageById(s.passageId)!.passengerIds.length;

      await pumpRegister(
        tester,
        store: store,
        eventId: s.eventId,
        passageId: s.passageId,
      );
      await tester.tap(find.byKey(const ValueKey('add-passenger-option-yes')));
      await tester.pumpAndSettle();
      await tester.enterText(fieldByLabel('Nome completo'), 'João Temp');
      await tester.enterText(
        fieldByLabel('Valor recebido agora'),
        '3150',
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Todos os passageiros estão incluídos neste pagamento.'),
        findsOneWidget,
      );

      final cancel = find.text('Cancelar', skipOffstage: false);
      await tester.ensureVisible(cancel);
      await tester.tap(cancel);
      await tester.pumpAndSettle();

      expect(store.passageById(s.passageId)!.passengerIds.length, beforeCount);
      expect(
        store.passengersForEvent(s.eventId).where((p) => p.name == 'João Temp'),
        isEmpty,
      );
    });

    testWidgets('7) parcial inclui novo na seleção', (tester) async {
      final store = signedStore();
      final s = seedOneDay(store);
      await pumpRegister(
        tester,
        store: store,
        eventId: s.eventId,
        passageId: s.passageId,
      );
      await tester.tap(find.byKey(const ValueKey('add-passenger-option-yes')));
      await tester.pumpAndSettle();
      await tester.enterText(fieldByLabel('Nome completo'), 'João');
      await tester.enterText(
        fieldByLabel('Valor recebido agora'),
        '1000',
      );
      await tester.pumpAndSettle();
      expect(find.text('Para quem é este valor?'), findsOneWidget);
      expect(find.text('João'), findsWidgets);
    });

    testWidgets('10–11) temas e larguras', (tester) async {
      final store = signedStore();
      final s = seedOneDay(store);
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        for (final width in const [360.0, 430.0, 768.0, 1440.0]) {
          await tester.binding.setSurfaceSize(Size(width, 4000));
          await tester.pumpWidget(
            ProviderScope(
              overrides: [localStoreProvider.overrideWith((ref) => store)],
              child: MaterialApp(
                theme: theme,
                darkTheme: AppTheme.dark,
                themeMode: theme.brightness == Brightness.dark
                    ? ThemeMode.dark
                    : ThemeMode.light,
                home: RegisterPaymentPage(
                  eventId: s.eventId,
                  passageId: s.passageId,
                ),
              ),
            ),
          );
          for (var i = 0; i < 50; i++) {
            await tester.pump(const Duration(milliseconds: 20));
            if (find
                .byKey(
                  const ValueKey('add-passenger-question'),
                  skipOffstage: false,
                )
                .evaluate()
                .isNotEmpty) {
              break;
            }
          }
          expect(
            find.byKey(
              const ValueKey('add-passenger-question'),
              skipOffstage: false,
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(
              const ValueKey('register-payment-financial-summary'),
              skipOffstage: false,
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        }
      }
      await tester.binding.setSurfaceSize(null);
    });
  });
}
