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

  Future<void> pumpCreate(
    WidgetTester tester, {
    required LocalAppStore store,
    String? eventId,
    Size size = const Size(900, 1800),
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
          home: PassageFormPage(eventId: eventId ?? SeedData.eventId),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  String createOneDayEvent(LocalAppStore store, {int fare = 3150}) {
    final res = store.createEvent(
      theme: 'Evento 1 dia',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 11, 20),
      end: DateTime(2026, 11, 20),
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

  int yOf(Finder f, WidgetTester tester) => tester.getTopLeft(f).dy.round();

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

  group('Etapa 2.3 — criação reordenada', () {
    testWidgets('1) ordem: responsável → passageiros → esperado → pagamento', (
      tester,
    ) async {
      final store = signedStore();
      await pumpCreate(tester, store: store);

      final responsible = find.text('Registro da passagem');
      final passengers = find.byKey(
        const ValueKey('passage-section-passengers'),
      );
      final summary = find.byKey(
        const ValueKey('passage-section-expected-summary'),
      );
      final payment = find.byKey(const ValueKey('passage-section-payment'));

      expect(yOf(responsible, tester), lessThan(yOf(passengers, tester)));
      expect(yOf(passengers, tester), lessThan(yOf(summary, tester)));
      expect(yOf(summary, tester), lessThan(yOf(payment, tester)));
    });

    testWidgets('2) passageiros antes do valor recebido', (tester) async {
      final store = signedStore();
      await pumpCreate(tester, store: store);
      expect(
        yOf(find.text('Quem viaja'), tester),
        lessThan(
          yOf(find.byKey(const ValueKey('passage-paid-money-field')), tester),
        ),
      );
    });

    testWidgets('3) evento de um dia associa automaticamente', (tester) async {
      final store = signedStore();
      final eventId = createOneDayEvent(store);
      await pumpCreate(tester, store: store, eventId: eventId);

      expect(find.text('Dia da viagem'), findsOneWidget);
      expect(find.byType(FilterChip), findsNothing);
      expect(find.byType(InputChip), findsWidgets);
      expect(expectedAmount(3150), findsOneWidget);
    });

    testWidgets('4) vários dias exige seleção individual', (tester) async {
      final store = signedStore();
      await pumpCreate(tester, store: store);
      expect(find.text('Dias de viagem'), findsOneWidget);
      expect(find.byType(FilterChip), findsWidgets);
      expect(expectedAmount(0), findsOneWidget);
    });

    testWidgets('5–8) resumo atualiza com add/remoção (dia único)', (
      tester,
    ) async {
      final store = signedStore();
      final eventId = createOneDayEvent(store, fare: 5000);
      await pumpCreate(tester, store: store, eventId: eventId);

      expect(expectedAmount(5000), findsOneWidget);

      await tester.tap(find.text('Passageiro'));
      await tester.pumpAndSettle();
      expect(expectedAmount(10000), findsOneWidget);

      await tester.tap(find.byIcon(Icons.delete_outline).last);
      await tester.pumpAndSettle();
      expect(expectedAmount(5000), findsOneWidget);
    });

    testWidgets('5+8) passageiros com dias distintos atualizam o resumo', (
      tester,
    ) async {
      final store = signedStore();
      // SeedData: evento multi-dia com tarifa conhecida.
      final event = store.eventById(SeedData.eventId)!;
      final fare = event.dailyFareCents;
      final days = store.daysForEvent(SeedData.eventId);
      expect(days.length, greaterThanOrEqualTo(2));

      await pumpCreate(tester, store: store);

      expect(expectedAmount(0), findsOneWidget);

      // Passageiro 1: apenas o 1º dia.
      await tester.tap(find.byType(FilterChip).first);
      await tester.pumpAndSettle();
      expect(expectedAmount(fare), findsOneWidget);

      // Passageiro 2: apenas o 2º dia (seleções independentes).
      await tester.tap(find.text('Passageiro'));
      await tester.pumpAndSettle();
      final chips = find.byType(FilterChip);
      expect(chips, findsWidgets);
      await tester.tap(chips.at(days.length)); // 1º chip do 2º passageiro
      await tester.pumpAndSettle();
      // Ainda só 1 dia no pax2; pax1 mantém o dele → 2 × fare.
      expect(expectedAmount(fare * 2), findsOneWidget);

      // Altera dias do pax2: marca também o 2º chip → +1 fare.
      await tester.tap(chips.at(days.length + 1));
      await tester.pumpAndSettle();
      expect(expectedAmount(fare * 3), findsOneWidget);
    });

    testWidgets('9) resumo E1: menor jovem continua pagante', (
      tester,
    ) async {
      final store = signedStore();
      final eventId = createOneDayEvent(store, fare: 3150);
      await pumpCreate(tester, store: store, eventId: eventId);

      expect(find.text('Passageiros Colo'), findsOneWidget);
      expect(expectedAmount(3150), findsOneWidget);

      await tester.tap(find.text('Informar data de nascimento (opcional)'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Toque para informar'));
      await tester.pumpAndSettle();

      final switchInput = find.byTooltip('Switch to input');
      expect(switchInput, findsOneWidget);
      await tester.tap(switchInput);
      await tester.pumpAndSettle();

      final dateField = find.byType(TextField).last;
      await tester.enterText(dateField, '01/15/2024');
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      expect(find.text('Passageiros Colo'), findsOneWidget);
      expect(expectedAmount(3150), findsOneWidget);
    });

    testWidgets('10–13) parcial, integral, excedente e sem pagamento', (
      tester,
    ) async {
      final store = signedStore();
      final eventId = createOneDayEvent(store, fare: 3150);
      await pumpCreate(tester, store: store, eventId: eventId);

      expect(find.text('Para quem é este valor?'), findsNothing);

      await tester.enterText(fieldByLabel('Valor recebido agora'), '100');
      await tester.pumpAndSettle();
      expect(find.text('Para quem é este valor?'), findsOneWidget);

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

      await tester.enterText(
        fieldByLabel('Valor recebido agora'),
        '4000',
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('sem indicação de passageiro'), findsWidgets);
      expect(find.text('Para quem é este valor?'), findsNothing);

      await tester.enterText(fieldByLabel('Valor recebido agora'), '0');
      await tester.pumpAndSettle();
      expect(find.text('Para quem é este valor?'), findsNothing);
    });

    testWidgets('14) persistência createPassage com dia único e pagamento', (
      tester,
    ) async {
      final store = signedStore();
      final eventId = createOneDayEvent(store, fare: 3150);
      await pumpCreate(tester, store: store, eventId: eventId);

      await tester.enterText(fieldByLabel('Quem pagou?'), 'Comprador 2.3');
      await tester.enterText(fieldByLabel('Nome completo'), 'Passageiro Um');
      await tester.enterText(
        fieldByLabel('Valor recebido agora'),
        '3150',
      );

      await tester.ensureVisible(find.text('Registrar passagem'));
      await tester.tap(find.widgetWithText(FilledButton, 'Registrar passagem'));
      await tester.pumpAndSettle();

      final created = store
          .passagesForEvent(eventId)
          .where((p) => p.buyerName == 'Comprador 2.3')
          .toList();
      expect(created, hasLength(1));
      expect(created.single.paidCents, 3150);
      expect(created.single.passengerIds, hasLength(1));
      final p = store.passengerById(created.single.passengerIds.single)!;
      expect(p.dayIds, hasLength(1));
      expect(store.expectedCentsForPassage(created.single), 3150);
      expect(created.single.paymentRecords, hasLength(1));
      expect(created.single.paymentRecords.single.allocations, isNotNull);
      expect(created.single.paymentRecords.single.allocations, isNotEmpty);
    });

    testWidgets('15–16) edição preserva histórico e layout próprio', (
      tester,
    ) async {
      final store = signedStore();
      await tester.binding.setSurfaceSize(const Size(900, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final before = store.passageById('pass-1')!;
      final beforePaid = before.paidCents;
      final beforeRecords = List<PaymentRecord>.from(before.paymentRecords);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [localStoreProvider.overrideWith((ref) => store)],
          child: MaterialApp(
            theme: AppTheme.light,
            home: PassageFormPage(
              eventId: SeedData.eventId,
              passageId: 'pass-1',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Editar passagem'), findsOneWidget);
      expect(find.text('Histórico financeiro'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('passage-section-expected-summary')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('passage-section-payment')),
        findsNothing,
      );

      expect(store.passageById('pass-1')!.paidCents, beforePaid);
      expect(
        store.passageById('pass-1')!.paymentRecords.length,
        beforeRecords.length,
      );
    });

    testWidgets('17–18) temas e larguras', (tester) async {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        for (final width in const [360.0, 430.0, 768.0, 1440.0]) {
          final store = signedStore();
          await pumpCreate(
            tester,
            store: store,
            theme: theme,
            // Altura grande evita offstage nos finders padrão do ListView.
            size: Size(width, 3200),
          );
          expect(find.text('Nova passagem'), findsOneWidget);
          expect(find.text('Quem viaja'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('passage-section-expected-summary')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('passage-section-payment')),
            findsOneWidget,
          );
          expect(find.text('Pagamento inicial'), findsOneWidget);
          expect(find.text('Valor esperado'), findsOneWidget);
        }
      }
    });
  });
}
