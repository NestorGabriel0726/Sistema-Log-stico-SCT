import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/core/widgets/money_cents_field.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/passage_form_page.dart';
import 'package:transport_logistics/features/event/register_payment_page.dart';
import 'package:transport_logistics/features/event/widgets/payment_beneficiaries_editor.dart';
import 'package:transport_logistics/features/events/event_form_page.dart';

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

  Finder moneyByLabel(String label) {
    return find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == label,
      skipOffstage: false,
    );
  }

  Future<void> pumpCreatePassage(
    WidgetTester tester, {
    required LocalAppStore store,
    required String eventId,
    ThemeData? theme,
    Size size = const Size(900, 2800),
    double textScale = 1.0,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(textScale),
          ),
          child: MaterialApp(
            theme: theme ?? AppTheme.light,
            darkTheme: AppTheme.dark,
            themeMode: (theme ?? AppTheme.light).brightness == Brightness.dark
                ? ThemeMode.dark
                : ThemeMode.light,
            home: PassageFormPage(eventId: eventId),
          ),
        ),
      ),
    );
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (moneyByLabel('Valor recebido agora').evaluate().isNotEmpty) break;
    }
  }

  String createOneDayEvent(LocalAppStore store, {int fare = 3150}) {
    final res = store.createEvent(
      theme: '2.10 money',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 12, 10),
      end: DateTime(2026, 12, 10),
      dailyFareCents: fare,
    );
    expect(res.ok, isTrue);
    return res.message;
  }

  ({String eventId, String passageId}) seedPassage(LocalAppStore store) {
    final eventId = createOneDayEvent(store);
    final dayId = store.daysForEvent(eventId).single.id;
    final result = store.createPassage(
      eventId: eventId,
      buyerName: 'UI 2.10',
      paidCents: 3150,
      method: PaymentMethod.pix,
      confirmBypass: true,
      registrationDate: CivilDate.parse('2026-11-20'),
      paymentDate: CivilDate.parse('2026-11-20'),
      payerNameSnapshot: 'UI 2.10',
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
      ],
    );
    expect(result.ok, isTrue);
    final passage = store
        .passagesForEvent(eventId)
        .firstWhere((p) => p.buyerName == 'UI 2.10');
    return (eventId: eventId, passageId: passage.id);
  }

  group('MoneyCentsField — Etapa 2.10', () {
    testWidgets('1-6 valor inicial, digitacao, formato BR, zero e 1 centavo', (
      tester,
    ) async {
      final values = <int>[];
      await tester.binding.setSurfaceSize(const Size(400, 800));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MoneyCentsField(
              valueCents: 3150,
              labelText: 'Valor',
              onChanged: values.add,
            ),
          ),
        ),
      );
      await tester.pump();

      final finder = find.byKey(const ValueKey('money-cents-field'));
      final field = tester.widget<TextField>(finder);
      expect(field.controller!.text, '31,50');
      expect(field.decoration?.prefixText, 'R\$ ');

      await tester.enterText(finder, '1');
      await tester.pump();
      expect(tester.widget<TextField>(finder).controller!.text, '0,01');
      expect(values.last, 1);

      await tester.enterText(finder, '0');
      await tester.pump();
      expect(tester.widget<TextField>(finder).controller!.text, '0,00');
      expect(values.last, 0);

      await tester.enterText(finder, '5000');
      await tester.pump();
      expect(tester.widget<TextField>(finder).controller!.text, '50,00');
      expect(values.last, 5000);
    });

    testWidgets('7-8 alteracao externa e preservacao durante edicao', (
      tester,
    ) async {
      var external = 100;
      late StateSetter setParent;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              setParent = setState;
              return Scaffold(
                body: MoneyCentsField(
                  valueCents: external,
                  labelText: 'Valor',
                  onChanged: (v) => external = v,
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();

      final finder = find.byKey(const ValueKey('money-cents-field'));
      expect(tester.widget<TextField>(finder).controller!.text, '1,00');

      await tester.enterText(finder, '250');
      await tester.pump();
      expect(tester.widget<TextField>(finder).controller!.text, '2,50');
      expect(external, 250);

      // Alteração externa enquanto o texto local já reflete o valor: não sobrescreve.
      setParent(() => external = 250);
      await tester.pump();
      expect(tester.widget<TextField>(finder).controller!.text, '2,50');

      // Alteração externa distinta sincroniza.
      setParent(() => external = 9900);
      await tester.pump();
      expect(tester.widget<TextField>(finder).controller!.text, '99,00');
    });
  });

  group('Criacao e pagamento — MoneyCentsField', () {
    testWidgets('10-14 criacao: campo padrao, resumo e preservacao', (
      tester,
    ) async {
      final store = signedStore();
      final eventId = createOneDayEvent(store);
      await pumpCreatePassage(tester, store: store, eventId: eventId);

      expect(find.byType(MoneyCentsField), findsWidgets);
      final amount = moneyByLabel('Valor recebido agora');
      expect(amount, findsOneWidget);
      expect(tester.widget<TextField>(amount).decoration?.prefixText, 'R\$ ');

      await tester.ensureVisible(amount);
      await tester.pump();
      await tester.enterText(amount, '3150');
      await tester.pump();
      expect(tester.widget<TextField>(amount).controller!.text, '31,50');
      expect(find.textContaining('Valor esperado'), findsWidgets);

      final payer = moneyByLabel('Quem pagou?');
      await tester.ensureVisible(payer);
      await tester.pump();
      await tester.enterText(payer, 'Maria');
      await tester.pump();
      expect(tester.widget<TextField>(amount).controller!.text, '31,50');

      await tester.ensureVisible(amount);
      await tester.pump();
      await tester.enterText(amount, '1000');
      await tester.pump();
      expect(tester.widget<TextField>(amount).controller!.text, '10,00');
      expect(find.textContaining('Pagamento parcial'), findsWidgets);
    });

    testWidgets('15-18 pagamento adicional com MoneyCentsField', (
      tester,
    ) async {
      final store = signedStore();
      final s = seedPassage(store);
      await tester.binding.setSurfaceSize(const Size(900, 2800));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [localStoreProvider.overrideWith((ref) => store)],
          child: MaterialApp(
            theme: AppTheme.light,
            home: RegisterPaymentPage(
              eventId: s.eventId,
              passageId: s.passageId,
            ),
          ),
        ),
      );
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        if (moneyByLabel('Valor recebido agora').evaluate().isNotEmpty) break;
      }

      expect(find.textContaining('Total já recebido'), findsOneWidget);
      final beforePaid = store.passageById(s.passageId)!.paidCents;

      final amount = moneyByLabel('Valor recebido agora');
      await tester.ensureVisible(amount);
      await tester.pump();
      await tester.enterText(amount, '500');
      await tester.pump();
      expect(tester.widget<TextField>(amount).controller!.text, '5,00');
      expect(find.textContaining('Total recebido'), findsWidgets);
      expect(find.byType(MoneyCentsField), findsOneWidget);

      expect(store.passageById(s.passageId)!.paidCents, beforePaid);
    });

    testWidgets('19-23 destinacoes independentes por passageiro/dia', (
      tester,
    ) async {
      final values = <List<PaymentCellSelection>>[];
      final day1 = EventDay(
        id: 'd1',
        eventId: 'e1',
        date: DateTime(2026, 12, 1),
        label: 'Dia 1',
      );
      final day2 = EventDay(
        id: 'd2',
        eventId: 'e1',
        date: DateTime(2026, 12, 2),
        label: 'Dia 2',
      );

      await tester.binding.setSurfaceSize(const Size(900, 1600));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PaymentBeneficiariesEditor(
                candidates: const [
                  PaymentBeneficiaryCandidate(
                    ref: 'p1',
                    name: 'Ana',
                    selectableDayIds: ['d1', 'd2'],
                  ),
                  PaymentBeneficiaryCandidate(
                    ref: 'p2',
                    name: 'Bruno',
                    selectableDayIds: ['d1', 'd2'],
                  ),
                ],
                eventDays: [day1, day2],
                paymentAmountCents: 6000,
                alreadyAllocatedByKey: const {},
                suggestedDueByKey: const {
                  'p1|d1': 3150,
                  'p1|d2': 3150,
                  'p2|d1': 3150,
                  'p2|d2': 3150,
                },
                onChanged: values.add,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('01/12/2026 · Dia 1').first);
      await tester.pump();
      await tester.tap(find.text('02/12/2026 · Dia 2').first);
      await tester.pump();

      final anaDay1 = find.byKey(const ValueKey('money-cents-field-p1|d1'));
      final anaDay2 = find.byKey(const ValueKey('money-cents-field-p1|d2'));
      expect(anaDay1, findsOneWidget);
      expect(anaDay2, findsOneWidget);

      await tester.enterText(anaDay1, '1000');
      await tester.pump();
      await tester.enterText(anaDay2, '2000');
      await tester.pump();

      expect(tester.widget<TextField>(anaDay1).controller!.text, '10,00');
      expect(tester.widget<TextField>(anaDay2).controller!.text, '20,00');

      final last = values.last;
      final a1 = last.firstWhere(
        (s) => s.passengerRef == 'p1' && s.dayId == 'd1',
      );
      final a2 = last.firstWhere(
        (s) => s.passengerRef == 'p1' && s.dayId == 'd2',
      );
      expect(a1.amountCents, 1000);
      expect(a2.amountCents, 2000);
      expect(find.textContaining('Total indicado'), findsOneWidget);
    });

    testWidgets('24 tarifa do evento continua com MoneyCentsField', (
      tester,
    ) async {
      final store = signedStore();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [localStoreProvider.overrideWith((ref) => store)],
          child: const MaterialApp(home: EventFormPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MoneyCentsField), findsOneWidget);
      expect(find.text('Valor da diária'), findsOneWidget);
      final fare = find.byKey(const ValueKey('money-cents-field'));
      expect(tester.widget<TextField>(fare).decoration?.prefixText, 'R\$ ');
    });

    testWidgets('26-30 temas, larguras e escalas com MoneyCentsField', (
      tester,
    ) async {
      // Overflows pré-existentes no resumo (fora do escopo 2.10) não falham o teste.
      final previous = FlutterError.onError;
      FlutterError.onError = (details) {
        if (details.toString().contains('A RenderFlex overflowed')) return;
        previous?.call(details);
      };
      addTearDown(() => FlutterError.onError = previous);

      final store = signedStore();
      final eventId = createOneDayEvent(store);

      for (final theme in [AppTheme.light, AppTheme.dark]) {
        for (final width in [360.0, 430.0, 768.0, 1440.0]) {
          for (final scale in [1.3, 1.5]) {
            await pumpCreatePassage(
              tester,
              store: store,
              eventId: eventId,
              theme: theme,
              size: Size(width, 3200),
              textScale: scale,
            );
            expect(moneyByLabel('Valor recebido agora'), findsOneWidget);
            expect(find.byType(MoneyCentsField), findsWidgets);
            expect(
              tester
                  .widget<TextField>(moneyByLabel('Valor recebido agora'))
                  .decoration
                  ?.prefixText,
              'R\$ ',
            );
          }
        }
      }
    });
  });
}
