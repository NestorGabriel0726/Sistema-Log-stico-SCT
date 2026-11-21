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
    );
  }

  String createOneDayEvent(LocalAppStore store, {int fare = 3150}) {
    final res = store.createEvent(
      theme: 'Evento 2.4',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 11, 20),
      end: DateTime(2026, 11, 20),
      dailyFareCents: fare,
    );
    expect(res.ok, isTrue);
    return res.message;
  }

  Future<void> pumpCreate(
    WidgetTester tester, {
    required LocalAppStore store,
    required String eventId,
    Size size = const Size(900, 2200),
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

  group('Etapa 2.4 — unificação data e responsável', () {
    testWidgets('1–3) criação com pagamento: data e nome unificados', (
      tester,
    ) async {
      final store = signedStore();
      final eventId = createOneDayEvent(store);
      await pumpCreate(tester, store: store, eventId: eventId);

      expect(
        find.byKey(const ValueKey('passage-create-business-date')),
        findsOneWidget,
      );
      expect(find.text('Data do pagamento'), findsNothing);
      expect(find.text('Quem pagou?'), findsOneWidget);
      expect(fieldByLabel('Quem pagou'), findsNothing);
      expect(fieldByLabel('Comprador / responsável da passagem'), findsNothing);

      await tester.enterText(fieldByLabel('Quem pagou?'), 'Maria Pagadora');
      await tester.enterText(fieldByLabel('Nome completo'), 'Passageiro A');
      await tester.enterText(
        fieldByLabel('Valor recebido agora'),
        '3150',
      );

      await tester.ensureVisible(find.text('Registrar passagem'));
      await tester.tap(find.widgetWithText(FilledButton, 'Registrar passagem'));
      await tester.pumpAndSettle();

      final created = store
          .passagesForEvent(eventId)
          .where((p) => p.buyerName == 'Maria Pagadora')
          .single;
      expect(created.registrationDate, isNotNull);
      expect(created.paymentRecords, hasLength(1));
      final record = created.paymentRecords.single;
      expect(record.paymentDate, created.registrationDate);
      expect(record.payerNameSnapshot, 'Maria Pagadora');
      expect(record.payerId, isNull);
      expect(created.buyerName, record.payerNameSnapshot);
    });

    testWidgets('4–5) criação sem pagamento: sem PaymentRecord', (
      tester,
    ) async {
      final store = signedStore();
      final eventId = createOneDayEvent(store);
      await pumpCreate(tester, store: store, eventId: eventId);

      await tester.enterText(fieldByLabel('Quem pagou?'), 'Só Responsável');
      await tester.enterText(fieldByLabel('Nome completo'), 'Passageiro B');
      await tester.enterText(fieldByLabel('Valor recebido agora'), '0');

      await tester.ensureVisible(find.text('Registrar passagem'));
      await tester.tap(find.widgetWithText(FilledButton, 'Registrar passagem'));
      await tester.pumpAndSettle();

      final created = store
          .passagesForEvent(eventId)
          .where((p) => p.buyerName == 'Só Responsável')
          .single;
      expect(created.registrationDate, isNotNull);
      expect(created.paidCents, 0);
      expect(created.paymentRecords, isEmpty);
    });

    testWidgets('6–7) addPayment independente da data/pagador originais', (
      tester,
    ) async {
      final store = signedStore();
      final eventId = createOneDayEvent(store, fare: 6300);
      final dayId = store.daysForEvent(eventId).single.id;
      final reg = CivilDate.parse('2026-11-01');
      final created = store.createPassage(
        eventId: eventId,
        buyerName: 'Responsável Original',
        paidCents: 3150,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: reg,
        paymentDate: reg,
        payerNameSnapshot: 'Responsável Original',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: dayId,
            amountCents: 3150,
          ),
        ],
        passengers: [
          PassengerDraft(
            name: 'Pax Extra',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
        ],
      );
      expect(created.ok, isTrue);
      final passage = store
          .passagesForEvent(eventId)
          .where((p) => p.buyerName == 'Responsável Original')
          .single;
      final paxId = passage.passengerIds.single;
      final extraDate = CivilDate.parse('2026-11-20');

      final add = store.addPayment(
        passageId: passage.id,
        extraCents: 3150,
        method: PaymentMethod.cash,
        paymentDate: extraDate,
        payerNameSnapshot: 'Outro Pagador',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: paxId,
            dayId: dayId,
            amountCents: 3150,
          ),
        ],
      );
      expect(add.ok, isTrue);

      final updated = store.passageById(passage.id)!;
      expect(updated.registrationDate, reg);
      expect(updated.buyerName, 'Responsável Original');
      expect(updated.paymentRecords, hasLength(2));
      expect(updated.paymentRecords.first.paymentDate, reg);
      expect(
        updated.paymentRecords.first.payerNameSnapshot,
        'Responsável Original',
      );
      expect(updated.paymentRecords.last.paymentDate, extraDate);
      expect(updated.paymentRecords.last.payerNameSnapshot, 'Outro Pagador');

      await tester.binding.setSurfaceSize(const Size(900, 1600));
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
      expect(find.text('Data do pagamento'), findsOneWidget);
      expect(find.text('Quem pagou'), findsOneWidget);
    });

    testWidgets('8–11) edição preserva datas e nomes históricos distintos', (
      tester,
    ) async {
      final store = signedStore();
      final eventId = createOneDayEvent(store, fare: 3150);
      final dayId = store.daysForEvent(eventId).single.id;
      final reg = CivilDate.parse('2026-10-01');
      final pay = CivilDate.parse('2026-10-15');
      final result = store.createPassage(
        eventId: eventId,
        buyerName: 'Comprador Antigo',
        paidCents: 3150,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: reg,
        paymentDate: pay,
        payerNameSnapshot: 'Pagador Diferente',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: dayId,
            amountCents: 3150,
          ),
        ],
        passengers: [
          PassengerDraft(
            name: 'Pax Legado',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
        ],
      );
      expect(result.ok, isTrue);
      final passage = store
          .passagesForEvent(eventId)
          .where((p) => p.buyerName == 'Comprador Antigo')
          .single;
      final beforeRecords = List<PaymentRecord>.from(passage.paymentRecords);

      await tester.binding.setSurfaceSize(const Size(900, 2200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [localStoreProvider.overrideWith((ref) => store)],
          child: MaterialApp(
            theme: AppTheme.light,
            home: PassageFormPage(eventId: eventId, passageId: passage.id),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Editar passagem'), findsOneWidget);
      expect(find.text('Comprador / responsável da passagem'), findsOneWidget);
      expect(find.text('Quem pagou?'), findsNothing);
      expect(
        find.byKey(const ValueKey('passage-create-business-date')),
        findsNothing,
      );
      expect(find.textContaining('01/10/2026'), findsOneWidget);
      expect(find.text('Histórico financeiro'), findsOneWidget);

      await tester.enterText(
        fieldByLabel('Comprador / responsável da passagem'),
        'Comprador Antigo Editado',
      );
      await tester.ensureVisible(find.text('Salvar alterações'));
      await tester.tap(find.widgetWithText(FilledButton, 'Salvar alterações'));
      await tester.pumpAndSettle();

      final after = store.passageById(passage.id)!;
      expect(after.buyerName, 'Comprador Antigo Editado');
      expect(after.registrationDate, reg);
      expect(after.paymentRecords.length, beforeRecords.length);
      expect(after.paymentRecords.single.paymentDate, pay);
      expect(
        after.paymentRecords.single.payerNameSnapshot,
        'Pagador Diferente',
      );
      expect(after.paidCents, 3150);
    });

    testWidgets('12–13) temas e larguras', (tester) async {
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
          expect(find.text('Nova passagem'), findsOneWidget);
          expect(find.text('Quem pagou?'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('passage-create-business-date')),
            findsOneWidget,
          );
          expect(find.text('Data do pagamento'), findsNothing);
          expect(
            find.byKey(
              const ValueKey('passage-section-payment'),
              skipOffstage: false,
            ),
            findsOneWidget,
          );
        }
      }
    });
  });
}
