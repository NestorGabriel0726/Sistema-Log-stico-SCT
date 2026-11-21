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
import 'package:transport_logistics/features/event/widgets/civil_date_field.dart';
import 'package:transport_logistics/features/event/widgets/payment_beneficiaries_editor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<LocalAppStore> pumpPassageCreate(
    WidgetTester tester, {
    ThemeData? theme,
    Size size = const Size(1280, 1600),
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MaterialApp(
          theme: theme ?? AppTheme.light,
          darkTheme: AppTheme.dark,
          home: const PassageFormPage(eventId: SeedData.eventId),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return store;
  }

  testWidgets('cadastro unificado: uma data e Quem pagou?', (tester) async {
    await pumpPassageCreate(tester);
    expect(find.text('Data'), findsWidgets);
    expect(
      find.byKey(const ValueKey('passage-create-business-date')),
      findsOneWidget,
    );
    expect(find.text('Data do pagamento'), findsNothing);
    expect(find.text('Quem pagou?'), findsOneWidget);
    expect(find.text('Quem pagou'), findsNothing);
    expect(find.text('Nova passagem'), findsOneWidget);
  });

  testWidgets('temas claro e escuro renderizam formulário sem overflow', (
    tester,
  ) async {
    for (final theme in [AppTheme.light, AppTheme.dark]) {
      await pumpPassageCreate(tester, theme: theme, size: const Size(360, 800));
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('passage-create-business-date')),
        findsOneWidget,
      );
    }
  });

  testWidgets('tela compacta 360x800 sem overflow no editor de valores', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: SingleChildScrollView(
            child: PaymentBeneficiariesEditor(
              candidates: const [
                PaymentBeneficiaryCandidate(
                  ref: 'p1',
                  name: 'Nestor Gabriel',
                  selectableDayIds: ['day-1', 'day-2', 'day-3'],
                ),
                PaymentBeneficiaryCandidate(
                  ref: 'p2',
                  name: 'Creusa Reis',
                  selectableDayIds: ['day-1', 'day-2', 'day-3'],
                ),
              ],
              eventDays: SeedData.days,
              paymentAmountCents: 6300,
              alreadyAllocatedByKey: const {},
              suggestedDueByKey: const {'p1|day-1': 3150, 'p2|day-1': 3150},
              onChanged: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Para quem é este valor?'), findsOneWidget);
    expect(find.text('Nestor Gabriel'), findsOneWidget);
  });

  testWidgets('CivilDateField exibe DD/MM/AAAA', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CivilDateField(
            label: 'Data do cadastro',
            value: CivilDate.parse('2026-11-15'),
            onChanged: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('15/11/2026'), findsOneWidget);
  });

  testWidgets('RegisterPaymentPage preserva histórico e cancela sem alterar', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    final before = store.passageById('pass-1')!;
    final beforePaid = before.paidCents;
    final beforeRecords = before.paymentRecords.length;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MaterialApp(
          theme: AppTheme.light,
          home: const RegisterPaymentPage(
            eventId: SeedData.eventId,
            passageId: 'pass-1',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Total já recebido'), findsOneWidget);
    expect(find.text('Pagamentos anteriores'), findsOneWidget);
    expect(find.text('Data do pagamento'), findsOneWidget);
    expect(find.text('Valor recebido agora'), findsWidgets);
    expect(find.text('Quem pagou'), findsOneWidget);

    // Histórico ambíguo (legado): com valor parcial, exige indicação explícita.
    final amountField = find.byWidgetPredicate(
      (w) =>
          w is TextField &&
          w.decoration is InputDecoration &&
          (w.decoration as InputDecoration).labelText ==
              'Valor recebido agora',
      skipOffstage: false,
    );
    await tester.enterText(amountField, '1000');
    await tester.pumpAndSettle();
    expect(
      find.text('Existem pagamentos anteriores sem passageiros identificados.'),
      findsOneWidget,
    );
    expect(find.text('Para quem é este valor?'), findsOneWidget);

    // Com o editor de destinação aberto, os botões ficam no fim da lista.
    final cancel = find.text('Cancelar', skipOffstage: false);
    await tester.scrollUntilVisible(
      cancel,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(cancel, findsOneWidget);
    await tester.tap(cancel);
    await tester.pumpAndSettle();

    final after = store.passageById('pass-1')!;
    expect(after.paidCents, beforePaid);
    expect(after.paymentRecords.length, beforeRecords);
  });

  testWidgets('edição não altera registrationDate legado nulo', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    expect(store.passageById('pass-1')!.registrationDate, isNull);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MaterialApp(
          theme: AppTheme.light,
          home: const PassageFormPage(
            eventId: SeedData.eventId,
            passageId: 'pass-1',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Cadastro legado'), findsOneWidget);
    expect(find.text('Data do pagamento'), findsNothing);
  });

  testWidgets('textScale 1.5 em 430x900 sem overflow fatal', (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MediaQuery(
          data: const MediaQueryData(
            size: Size(430, 900),
            textScaler: TextScaler.linear(1.5),
          ),
          child: MaterialApp(
            theme: AppTheme.light,
            home: const PassageFormPage(eventId: SeedData.eventId),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('passage-create-business-date')),
      findsOneWidget,
    );
  });
}
