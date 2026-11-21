import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/formatters.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/core/widgets/receipt_view_modal.dart';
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
      theme: '2.11 receipts',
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
            supportedLocales: const [Locale('en', 'US'), Locale('pt', 'BR')],
            home: Scaffold(
              body: SingleChildScrollView(
                child: ReceiptsByDateSection(eventId: eventId),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // UX-D2: seção inicia recolhida — expandir para validar conteúdo detalhado.
    final toggle = find.byKey(const ValueKey('receipts-section-toggle'));
    if (toggle.evaluate().isNotEmpty &&
        find.text('Ocultar recebimentos').evaluate().isEmpty) {
      await tester.tap(toggle);
      await tester.pumpAndSettle();
    }
  }

  Future<void> pickCivilDate(
    WidgetTester tester, {
    required Key fieldKey,
    required String mmDdYyyy,
  }) async {
    final field = find.byKey(fieldKey);
    await tester.ensureVisible(field);
    await tester.tap(field);
    await tester.pumpAndSettle();
    // CivilDateField força locale pt_BR no DatePicker.
    final switchInput = find.byTooltip('Mudar para modo de entrada');
    expect(switchInput, findsOneWidget);
    await tester.tap(switchInput);
    await tester.pumpAndSettle();
    final dateField = find.byType(TextField).last;
    // DatePicker pt_BR espera DD/MM/AAAA.
    await tester.enterText(dateField, mmDdYyyy);
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
  }

  // mmDdYyyy param mantido por compatibilidade de chamadas — valores em DD/MM/AAAA.

  group('Etapa 2.11 — apresentação de recebimentos por data', () {
    test('helpers de texto: data longa, método e passageiros', () {
      expect(
        receiptsDayHeaderLabel(CivilDate.parse('2026-11-16')),
        '16 de novembro de 2026',
      );
      expect(receiptsMethodLabel(PaymentMethod.pix), 'Pix');
      expect(receiptsMethodLabel(PaymentMethod.cash), 'Espécie');

      final single = ReceiptTransactionDetail(
        record: PaymentRecord(
          amountCents: 3150,
          method: PaymentMethod.pix,
          paymentDate: CivilDate.parse('2026-11-16'),
        ),
        passageId: 'p',
        buyerName: 'Comprador',
        beneficiaryNames: const ['Ana Santos'],
        eventDayLabels: const ['Sexta'],
      );
      expect(receiptsPassengersLine(single), 'Passageiro: Ana Santos');

      final multi = ReceiptTransactionDetail(
        record: single.record,
        passageId: 'p',
        buyerName: 'Comprador',
        beneficiaryNames: const ['Maria Silva', 'Pedro Silva'],
        eventDayLabels: const ['Sexta', 'Sábado'],
      );
      expect(
        receiptsPassengersLine(multi),
        'Passageiros: Maria Silva e Pedro Silva',
      );
    });

    testWidgets('1-6 agrupamento, pagador/valor, passageiros e vários dias', (
      tester,
    ) async {
      final store = signedStore();
      final eventId = createEvent(store, days: 2, fare: 3150);
      final days = store.daysForEvent(eventId);
      final day1 = days[0].id;
      final day2 = days[1].id;

      final created = store.createPassage(
        eventId: eventId,
        buyerName: 'Responsável João',
        paidCents: 6300,
        method: PaymentMethod.pix,
        confirmBypass: true,
        paymentDate: CivilDate.parse('2026-11-16'),
        payerNameSnapshot: 'João Silva',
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
        passengers: [
          PassengerDraft(
            name: 'Maria Silva',
            category: PassengerCategory.adult,
            dayIds: [day1, day2],
          ),
          PassengerDraft(
            name: 'Pedro Silva',
            category: PassengerCategory.adult,
            dayIds: [day1],
          ),
        ],
      );
      expect(created.ok, isTrue);
      final passage = store.passagesForEvent(eventId).single;

      store.addPayment(
        passageId: passage.id,
        extraCents: 3150,
        method: PaymentMethod.cash,
        paymentDate: CivilDate.parse('2026-11-16'),
        payerNameSnapshot: 'Carlos Santos',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: passage.passengerIds.first,
            dayId: day2,
            amountCents: 3150,
          ),
        ],
      );

      store.addPayment(
        passageId: passage.id,
        extraCents: 1000,
        method: PaymentMethod.pix,
        paymentDate: CivilDate.parse('2026-11-17'),
        payerNameSnapshot: 'João Silva',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: passage.passengerIds.first,
            dayId: day1,
            amountCents: 1000,
          ),
        ],
      );

      await pumpSection(tester, store: store, eventId: eventId);

      expect(find.text('16 de novembro de 2026'), findsOneWidget);
      expect(find.text('17 de novembro de 2026'), findsOneWidget);
      expect(
        find.textContaining('João Silva — ${AppFormatters.cents(6300)}'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Carlos Santos — ${AppFormatters.cents(3150)}'),
        findsOneWidget,
      );
      expect(
        find.text('Passageiros: Maria Silva e Pedro Silva'),
        findsOneWidget,
      );
      expect(find.text('Passageiro: Maria Silva'), findsWidgets);
      expect(find.text('Pix'), findsWidgets);
      expect(find.text('Espécie'), findsWidgets);
      expect(
        find.text('Total do dia: ${AppFormatters.cents(9450)}'),
        findsOneWidget,
      );
      expect(
        find.text('Total do dia: ${AppFormatters.cents(1000)}'),
        findsOneWidget,
      );
      expect(find.text('Total recebido'), findsOneWidget);
      expect(find.text(AppFormatters.cents(10450)), findsOneWidget);
    });

    testWidgets('7 expansão e recolhimento de detalhes', (tester) async {
      final store = signedStore();
      final eventId = createEvent(store, days: 1);
      final dayId = store.daysForEvent(eventId).single.id;
      expect(
        store
            .createPassage(
              eventId: eventId,
              buyerName: 'Responsável Ana',
              paidCents: 3150,
              method: PaymentMethod.pix,
              confirmBypass: true,
              paymentDate: CivilDate.parse('2026-11-16'),
              payerNameSnapshot: 'Pagador X',
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerDraftIndex: 0,
                  dayId: dayId,
                  amountCents: 3150,
                ),
              ],
              passengers: [
                PassengerDraft(
                  name: 'Ana Santos',
                  category: PassengerCategory.adult,
                  dayIds: [dayId],
                ),
              ],
            )
            .ok,
        isTrue,
      );

      await pumpSection(tester, store: store, eventId: eventId);
      expect(find.text('Ver detalhes'), findsOneWidget);
      expect(find.textContaining('Responsável da passagem:'), findsNothing);

      await tester.tap(find.text('Ver detalhes'));
      await tester.pumpAndSettle();
      expect(find.text('Ocultar detalhes'), findsOneWidget);
      expect(
        find.textContaining('Responsável da passagem: Responsável Ana'),
        findsOneWidget,
      );
      expect(find.textContaining('Dias do evento:'), findsOneWidget);

      await tester.tap(find.text('Ocultar detalhes'));
      await tester.pumpAndSettle();
      expect(find.text('Ver detalhes'), findsOneWidget);
      expect(find.textContaining('Responsável da passagem:'), findsNothing);
    });

    testWidgets('8 acesso ao comprovante sem expandir detalhes', (
      tester,
    ) async {
      final store = signedStore();
      final eventId = createEvent(store, days: 1);
      final dayId = store.daysForEvent(eventId).single.id;
      expect(
        store
            .createPassage(
              eventId: eventId,
              buyerName: 'Com comprante',
              paidCents: 3150,
              method: PaymentMethod.pix,
              confirmBypass: true,
              paymentDate: CivilDate.parse('2026-11-16'),
              payerNameSnapshot: 'Pagador Recibo',
              receiptPath: 'receipt_2_11_preview.jpg',
              receiptFileName: 'comprovante.jpg',
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerDraftIndex: 0,
                  dayId: dayId,
                  amountCents: 3150,
                ),
              ],
              passengers: [
                PassengerDraft(
                  name: 'Beneficiário',
                  category: PassengerCategory.adult,
                  dayIds: [dayId],
                ),
              ],
            )
            .ok,
        isTrue,
      );

      await pumpSection(tester, store: store, eventId: eventId);
      expect(find.textContaining('Responsável da passagem:'), findsNothing);
      final open = find.byTooltip('Ver comprovante');
      expect(open, findsOneWidget);
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(find.byType(ReceiptViewModal), findsOneWidget);
    });

    testWidgets('9-12 pix/espécie, totais e beneficiários identificados', (
      tester,
    ) async {
      final store = signedStore();
      final eventId = createEvent(store, days: 1);
      final dayId = store.daysForEvent(eventId).single.id;

      expect(
        store
            .createPassage(
              eventId: eventId,
              buyerName: 'Com alocação',
              paidCents: 4000,
              method: PaymentMethod.pix,
              confirmBypass: true,
              paymentDate: CivilDate.parse('2026-11-16'),
              payerNameSnapshot: 'Com alocação',
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerDraftIndex: 0,
                  dayId: dayId,
                  amountCents: 4000,
                ),
              ],
              passengers: [
                PassengerDraft(
                  name: 'Identificado',
                  category: PassengerCategory.adult,
                  dayIds: [dayId],
                ),
              ],
            )
            .ok,
        isTrue,
      );

      expect(
        store
            .createPassage(
              eventId: eventId,
              buyerName: 'Sem alocação',
              paidCents: 2000,
              method: PaymentMethod.cash,
              confirmBypass: true,
              paymentDate: CivilDate.parse('2026-11-16'),
              payerNameSnapshot: 'Sem alocação',
              passengers: [
                PassengerDraft(
                  name: 'Não listado como id',
                  category: PassengerCategory.adult,
                  dayIds: [dayId],
                ),
              ],
            )
            .ok,
        isTrue,
      );

      final query = FinancialReceiptsQuery.query(
        passages: store.passagesForEvent(eventId),
      );
      expect(query.periodTotalCents, 6000);
      expect(query.periodPixCents, 4000);
      expect(query.periodCashCents, 2000);
      expect(query.periodTransactionCount, 2);
      expect(query.uniquePassageCount, 2);
      // Somente alocações explícitas entram no contador.
      expect(query.uniqueBeneficiaryCount, 1);
      expect(query.days.single.totalCents, 6000);

      await pumpSection(tester, store: store, eventId: eventId);
      expect(find.text('Pix'), findsWidgets);
      expect(find.text('Espécie'), findsWidgets);
      expect(find.text('Passageiros identificados'), findsOneWidget);
      expect(find.text('1'), findsWidgets);
      expect(find.text('Passageiros: sem indicação'), findsOneWidget);
      expect(find.text('passagemns'), findsNothing);
    });

    testWidgets('13 histórico sem data registrada', (tester) async {
      final store = signedStore();
      final eventId = createEvent(store, days: 1);
      final dayId = store.daysForEvent(eventId).single.id;

      expect(
        store
            .createPassage(
              eventId: eventId,
              buyerName: 'Datado',
              paidCents: 3150,
              method: PaymentMethod.pix,
              confirmBypass: true,
              paymentDate: CivilDate.parse('2026-11-16'),
              payerNameSnapshot: 'Datado',
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerDraftIndex: 0,
                  dayId: dayId,
                  amountCents: 3150,
                ),
              ],
              passengers: [
                PassengerDraft(
                  name: 'Pax',
                  category: PassengerCategory.adult,
                  dayIds: [dayId],
                ),
              ],
            )
            .ok,
        isTrue,
      );

      final undatedPassage = store.createPassage(
        eventId: eventId,
        buyerName: 'Sem data',
        paidCents: 1000,
        method: PaymentMethod.cash,
        confirmBypass: true,
        paymentDate: null,
        payerNameSnapshot: 'Sem data',
        passengers: [
          PassengerDraft(
            name: 'Legado',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
        ],
      );
      expect(undatedPassage.ok, isTrue);

      final query = FinancialReceiptsQuery.query(
        passages: store.passagesForEvent(eventId),
      );
      expect(query.undated.hasValues, isTrue);
      expect(query.undated.recordsWithoutDateCents, 1000);
      expect(query.days.single.totalCents, 3150);

      await pumpSection(tester, store: store, eventId: eventId);
      expect(find.text('Histórico sem data registrada'), findsOneWidget);
      expect(find.textContaining('fora da lista por dia'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('receipts-day-header-2026-11-16')),
        findsOneWidget,
      );
      expect(find.textContaining('Sem data —'), findsNothing);
    });

    testWidgets('14-16 filtro de um dia, intervalo e limpeza', (tester) async {
      final store = signedStore();
      final eventId = createEvent(store, days: 1);
      final dayId = store.daysForEvent(eventId).single.id;
      final passage = store.createPassage(
        eventId: eventId,
        buyerName: 'Filtro',
        paidCents: 1000,
        method: PaymentMethod.pix,
        confirmBypass: true,
        paymentDate: CivilDate.parse('2026-11-15'),
        payerNameSnapshot: 'Dia 15',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: dayId,
            amountCents: 1000,
          ),
        ],
        passengers: [
          PassengerDraft(
            name: 'Pax Filtro',
            category: PassengerCategory.adult,
            dayIds: [dayId],
          ),
        ],
      );
      expect(passage.ok, isTrue);
      final passageId = store.passagesForEvent(eventId).single.id;
      store.addPayment(
        passageId: passageId,
        extraCents: 2000,
        method: PaymentMethod.cash,
        paymentDate: CivilDate.parse('2026-11-17'),
        payerNameSnapshot: 'Dia 17',
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerId: store
                .passagesForEvent(eventId)
                .single
                .passengerIds
                .first,
            dayId: dayId,
            amountCents: 2000,
          ),
        ],
      );

      await pumpSection(tester, store: store, eventId: eventId);
      expect(
        find.byKey(const ValueKey('receipts-day-header-2026-11-15')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('receipts-day-header-2026-11-17')),
        findsOneWidget,
      );
      expect(find.text('Todas as datas'), findsOneWidget);

      await pickCivilDate(
        tester,
        fieldKey: const ValueKey('receipts-filter-start'),
        mmDdYyyy: '15/11/2026',
      );
      await pickCivilDate(
        tester,
        fieldKey: const ValueKey('receipts-filter-end'),
        mmDdYyyy: '15/11/2026',
      );
      expect(find.text('Limpar filtros'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('receipts-day-header-2026-11-15')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('receipts-day-header-2026-11-17')),
        findsNothing,
      );
      expect(find.textContaining('Dia 15 —'), findsOneWidget);

      await pickCivilDate(
        tester,
        fieldKey: const ValueKey('receipts-filter-end'),
        mmDdYyyy: '17/11/2026',
      );
      expect(
        find.byKey(const ValueKey('receipts-day-header-2026-11-15')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('receipts-day-header-2026-11-17')),
        findsOneWidget,
      );

      await tester.tap(find.text('Limpar filtros'));
      await tester.pumpAndSettle();
      expect(find.text('Todas as datas'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('receipts-day-header-2026-11-15')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('receipts-day-header-2026-11-17')),
        findsOneWidget,
      );
    });

    test('17 ausência de dupla contagem (record vs alocações)', () {
      final result = FinancialReceiptsQuery.query(
        passages: [
          PassageGroup(
            id: 'g1',
            eventId: 'e',
            buyerName: 'B',
            passengerIds: const ['p1', 'p2'],
            paidCents: 6300,
            createdAt: DateTime(2026, 11, 1),
            paymentRecords: [
              PaymentRecord(
                amountCents: 6300,
                method: PaymentMethod.pix,
                paymentDate: CivilDate.parse('2026-11-16'),
                payerNameSnapshot: 'João',
                allocations: [
                  PaymentAllocation(
                    passengerId: 'p1',
                    passengerNameSnapshot: 'Maria',
                    dayId: 'd1',
                    eventDate: CivilDate.parse('2026-10-16'),
                    amountCents: 3150,
                  ),
                  PaymentAllocation(
                    passengerId: 'p2',
                    passengerNameSnapshot: 'Pedro',
                    dayId: 'd1',
                    eventDate: CivilDate.parse('2026-10-16'),
                    amountCents: 3150,
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      expect(result.periodTotalCents, 6300);
      expect(result.days.single.totalCents, 6300);
      expect(result.periodTransactionCount, 1);
    });

    testWidgets('18 correção textual passagemns ausente', (tester) async {
      final store = signedStore();
      final eventId = createEvent(store, days: 1);
      await pumpSection(tester, store: store, eventId: eventId);
      expect(find.textContaining('passagemns'), findsNothing);
      expect(find.textContaining('passagem(ns)'), findsNothing);
    });

    testWidgets('19-22 tema, responsividade, escala e overflow', (
      tester,
    ) async {
      final store = signedStore();
      final eventId = createEvent(store, days: 1);
      final dayId = store.daysForEvent(eventId).single.id;
      expect(
        store
            .createPassage(
              eventId: eventId,
              buyerName: 'UI',
              paidCents: 3150,
              method: PaymentMethod.pix,
              confirmBypass: true,
              paymentDate: CivilDate.parse('2026-11-16'),
              payerNameSnapshot: 'UI',
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerDraftIndex: 0,
                  dayId: dayId,
                  amountCents: 3150,
                ),
              ],
              passengers: [
                PassengerDraft(
                  name: 'Pax',
                  category: PassengerCategory.adult,
                  dayIds: [dayId],
                ),
              ],
            )
            .ok,
        isTrue,
      );

      for (final theme in [AppTheme.light, AppTheme.dark]) {
        for (final size in const [
          Size(360, 800),
          Size(430, 900),
          Size(768, 1024),
          Size(1440, 900),
        ]) {
          for (final scale in [1.0, 1.3, 1.5]) {
            await pumpSection(
              tester,
              store: store,
              eventId: eventId,
              theme: theme,
              size: size,
              textScale: scale,
            );
            expect(tester.takeException(), isNull);
            expect(find.textContaining('Recebimentos por data'), findsWidgets);
            final overflows = find.byWidgetPredicate(
              (w) =>
                  w is ErrorWidget ||
                  (w is Text && (w.data?.contains('OVERFLOW') ?? false)),
            );
            expect(overflows, findsNothing);
          }
        }
      }
    });
  });
}
