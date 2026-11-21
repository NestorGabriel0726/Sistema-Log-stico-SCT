import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/services/receipt_storage_service.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/core/widgets/receipt_view_modal.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/repositories/local_passages_repository.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/passages_repository.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:transport_logistics/features/event/register_payment_page.dart';

class _FailingPassagesRepository implements PassagesRepository {
  _FailingPassagesRepository(this._inner);
  final PassagesRepository _inner;

  @override
  Future<StoreResult> createPassage({
    required String eventId,
    required String buyerName,
    required int paidCents,
    required PaymentMethod method,
    required List<PassengerDraft> passengers,
    List<String> receiptNotes = const [],
    List<String> receiptPaths = const [],
    String? receiptPath,
    String? receiptFileName,
    bool confirmBypass = false,
    CivilDate? registrationDate,
    CivilDate? paymentDate,
    String? payerId,
    String? payerNameSnapshot,
    List<PaymentAllocationSpec>? paymentAllocations,
  }) => _inner.createPassage(
    eventId: eventId,
    buyerName: buyerName,
    paidCents: paidCents,
    method: method,
    passengers: passengers,
    receiptNotes: receiptNotes,
    receiptPaths: receiptPaths,
    receiptPath: receiptPath,
    receiptFileName: receiptFileName,
    confirmBypass: confirmBypass,
    registrationDate: registrationDate,
    paymentDate: paymentDate,
    payerId: payerId,
    payerNameSnapshot: payerNameSnapshot,
    paymentAllocations: paymentAllocations,
  );

  @override
  Future<StoreResult> updatePassage({
    required String passageId,
    required String eventId,
    required String buyerName,
    required PaymentMethod method,
    required List<PassengerDraft> passengers,
    List<String>? receiptPaths,
  }) => _inner.updatePassage(
    passageId: passageId,
    eventId: eventId,
    buyerName: buyerName,
    method: method,
    passengers: passengers,
    receiptPaths: receiptPaths,
  );

  @override
  Future<StoreResult> addPayment({
    required String passageId,
    required int extraCents,
    required PaymentMethod method,
    String? receiptNote,
    String? receiptPath,
    String? receiptFileName,
    CivilDate? paymentDate,
    String? payerId,
    String? payerNameSnapshot,
    List<PaymentAllocationSpec>? paymentAllocations,
  }) async => const StoreResult.error('Falha simulada de persistência.');

  @override
  Future<StoreResult> addPassenger({
    required String passageId,
    required PassengerDraft newPassenger,
  }) async => const StoreResult.error('Falha simulada de persistência.');

  @override
  Future<StoreResult> addPassengerAndPayment({
    required String passageId,
    required PassengerDraft newPassenger,
    required int extraCents,
    required PaymentMethod method,
    String? receiptNote,
    String? receiptPath,
    String? receiptFileName,
    CivilDate? paymentDate,
    String? payerId,
    String? payerNameSnapshot,
    List<PaymentAllocationSpec>? paymentAllocations,
  }) async => const StoreResult.error('Falha simulada de persistência.');

  @override
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  removePassengerFromPassage({
    required String passageId,
    required String passengerId,
  }) => _inner.removePassengerFromPassage(
    passageId: passageId,
    passengerId: passengerId,
  );

  @override
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  deletePassage({required String passageId}) =>
      _inner.deletePassage(passageId: passageId);

  @override
  Future<PassageGroup?> getPassage(String id) => _inner.getPassage(id);

  @override
  Future<List<PassageGroup>> listPassages(String eventId) =>
      _inner.listPassages(eventId);

  @override
  Stream<List<PassageGroup>> watchPassages(String eventId) =>
      _inner.watchPassages(eventId);
}

/// PNG 1×1 mínimo para testes de visualização.
final Uint8List _tinyPng = Uint8List.fromList([
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x02,
  0x00,
  0x00,
  0x00,
  0x90,
  0x77,
  0x53,
  0xDE,
  0x00,
  0x00,
  0x00,
  0x0C,
  0x49,
  0x44,
  0x41,
  0x54,
  0x08,
  0xD7,
  0x63,
  0xF8,
  0xCF,
  0xC0,
  0x00,
  0x00,
  0x00,
  0x03,
  0x00,
  0x01,
  0x00,
  0x05,
  0xFE,
  0xD4,
  0xEF,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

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

  ({String eventId, String passageId, String dayId}) seedOneDay(
    LocalAppStore store, {
    int fare = 3150,
    String? priorReceiptPath,
    String? priorReceiptFileName,
  }) {
    final created = store.createEvent(
      theme: '2.9 preview',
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
      buyerName: 'UI 2.9',
      paidCents: fare,
      method: PaymentMethod.pix,
      confirmBypass: true,
      registrationDate: CivilDate.parse('2026-11-20'),
      paymentDate: CivilDate.parse('2026-11-20'),
      payerNameSnapshot: 'UI 2.9',
      receiptPath: priorReceiptPath,
      receiptFileName: priorReceiptFileName,
      receiptPaths: priorReceiptPath == null ? const [] : [priorReceiptPath],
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
        .firstWhere((p) => p.buyerName == 'UI 2.9');
    return (eventId: eventId, passageId: passage.id, dayId: dayId);
  }

  Future<RegisterPaymentPageState> pumpRegister(
    WidgetTester tester, {
    required LocalAppStore store,
    required String eventId,
    required String passageId,
    ThemeData? theme,
    Size size = const Size(900, 2800),
    GlobalKey<RegisterPaymentPageState>? pageKey,
    List<Override> overrides = const [],
  }) async {
    final key = pageKey ?? GlobalKey<RegisterPaymentPageState>();
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWith((ref) => store),
          ...overrides,
        ],
        child: MaterialApp(
          theme: theme ?? AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: (theme ?? AppTheme.light).brightness == Brightness.dark
              ? ThemeMode.dark
              : ThemeMode.light,
          home: RegisterPaymentPage(
            key: key,
            eventId: eventId,
            passageId: passageId,
          ),
        ),
      ),
    );
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (find
          .byKey(const ValueKey('add-passenger-question'), skipOffstage: false)
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    return key.currentState!;
  }

  ReceiptFileInfo imageInfo(String path) => ReceiptFileInfo(
    path: path,
    fileName: 'comprovante.png',
    extension: 'png',
    byteLength: _tinyPng.length,
    bytes: _tinyPng,
  );

  ReceiptFileInfo pdfInfo(String path, {int size = 2048}) => ReceiptFileInfo(
    path: path,
    fileName: 'comprovante.pdf',
    extension: 'pdf',
    byteLength: size,
    bytes: Uint8List.fromList(List<int>.filled(size, 1)),
  );

  Finder fieldByLabel(String label) {
    return find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == label,
      skipOffstage: false,
    );
  }

  Future<void> tapVisible(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await tester.pump();
  }

  Future<void> tapRegistrarAndConfirm(WidgetTester tester) async {
    await tapVisible(tester, find.text('Registrar'));
    await tester.pump(const Duration(milliseconds: 100));
    // Pode haver mais de um diálogo (ex.: overpay + valor sem destinação).
    for (var round = 0; round < 5; round++) {
      final confirm = find.text('Confirmar');
      if (confirm.evaluate().isEmpty) break;
      await tester.tap(confirm.last);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
    }
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  group('Etapa 2.9 — visualização antecipada de comprovante', () {
    testWidgets('1-3 anexar imagem, visualizar, fechar preserva anexo', (
      tester,
    ) async {
      final store = signedStore();
      final s = seedOneDay(store);
      final state = await pumpRegister(
        tester,
        store: store,
        eventId: s.eventId,
        passageId: s.passageId,
      );

      expect(find.text('Anexar comprovante'), findsOneWidget);
      const pendingPath = 'local://pending-preview.png';
      state.debugAttachReceipt(imageInfo(pendingPath));
      await tester.pump();

      expect(
        find.byKey(const ValueKey('pending-receipt-tile')),
        findsOneWidget,
      );
      expect(find.text('comprovante.png'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const ValueKey('view-pending-receipt')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('view-pending-receipt')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(ReceiptViewModal), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsOneWidget);

      await tester.tap(find.byTooltip('Fechar'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(ReceiptViewModal), findsNothing);
      expect(
        find.byKey(const ValueKey('pending-receipt-tile')),
        findsOneWidget,
      );
      expect(state.debugAttachedReceipt?.path, pendingPath);
    });

    testWidgets('4) imagem com zoom via InteractiveViewer', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () {
                  ReceiptViewModal.show(
                    context: context,
                    path: 'img.png',
                    fileName: 'img.png',
                    bytes: _tinyPng,
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final viewer = tester.widget<InteractiveViewer>(
        find.byType(InteractiveViewer),
      );
      expect(viewer.minScale, 0.5);
      expect(viewer.maxScale, 5.0);
      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets('5-6 PDF mostra metadados, nao paginas', (tester) async {
      final store = signedStore();
      final s = seedOneDay(store);
      final state = await pumpRegister(
        tester,
        store: store,
        eventId: s.eventId,
        passageId: s.passageId,
      );
      state.debugAttachReceipt(pdfInfo('local://doc.pdf', size: 1500));
      await tester.pump();

      expect(
        find.byKey(const ValueKey('pending-receipt-meta')),
        findsOneWidget,
      );
      expect(find.textContaining('PDF'), findsWidgets);

      await tester.ensureVisible(
        find.byKey(const ValueKey('view-pending-receipt')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('view-pending-receipt')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(ReceiptViewModal), findsOneWidget);
      expect(find.text('comprovante.pdf'), findsWidgets);
      expect(
        find.textContaining(
          'Visualização de páginas de PDF não está disponível',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('não uma visualização do conteúdo'),
        findsOneWidget,
      );
      expect(find.byType(InteractiveViewer), findsNothing);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('7) remover anexo pendente desassocia e expoe acao Remover', (
      tester,
    ) async {
      final store = signedStore();
      final s = seedOneDay(store);
      final state = await pumpRegister(
        tester,
        store: store,
        eventId: s.eventId,
        passageId: s.passageId,
      );
      // Prefixo receipt_ evita File.exists async no binding de widgets (Windows).
      state.debugAttachReceipt(imageInfo('receipt_pending_2_9.png'));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('remove-pending-receipt')),
        findsOneWidget,
      );
      expect(find.byTooltip('Remover comprovante'), findsOneWidget);

      await state.debugRemovePendingReceipt();
      await tester.pump();

      expect(find.byKey(const ValueKey('pending-receipt-tile')), findsNothing);
      expect(state.debugAttachedReceipt, isNull);
    });

    testWidgets('8) cancelar visualizacao nao remove anexo', (tester) async {
      final store = signedStore();
      final s = seedOneDay(store);
      final state = await pumpRegister(
        tester,
        store: store,
        eventId: s.eventId,
        passageId: s.passageId,
      );
      state.debugAttachReceipt(imageInfo('local://keep.png'));
      await tester.pump();

      await tester.ensureVisible(
        find.byKey(const ValueKey('view-pending-receipt')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('view-pending-receipt')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byTooltip('Fechar'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(state.debugAttachedReceipt?.fileName, 'comprovante.png');
      expect(
        find.byKey(const ValueKey('pending-receipt-tile')),
        findsOneWidget,
      );
    });

    testWidgets('9) abandonar formulario limpa anexo pendente da operacao', (
      tester,
    ) async {
      final store = signedStore();
      final s = seedOneDay(store);
      final state = await pumpRegister(
        tester,
        store: store,
        eventId: s.eventId,
        passageId: s.passageId,
      );
      state.debugAttachReceipt(imageInfo('receipt_orphan_2_9.png'));
      await tester.pump();

      await state.debugDiscardOrphanReceipt();
      // Cancelar/pop descarta o State; aqui validamos a limpeza do pendente.
      expect(state.debugAttachedReceipt, isNull);
    });

    testWidgets('10) pagamento normal associa comprovante ao PaymentRecord', (
      tester,
    ) async {
      final store = signedStore();
      final s = seedOneDay(store);
      const path = 'local://pay.png';
      final state = await pumpRegister(
        tester,
        store: store,
        eventId: s.eventId,
        passageId: s.passageId,
        size: const Size(900, 3200),
      );
      state.debugAttachReceipt(imageInfo(path));
      await tester.pump();

      await tester.enterText(fieldByLabel('Valor recebido agora'), '1000');
      await tester.pump();
      await tapRegistrarAndConfirm(tester);

      final passage = store.passageById(s.passageId)!;
      expect(passage.paymentRecords.last.receiptPath, path);
      expect(passage.paymentRecords.last.receiptFileName, 'comprovante.png');
      expect(passage.receiptPaths, contains(path));
    });

    testWidgets('11) pagamento com novo passageiro e comprovante', (
      tester,
    ) async {
      final store = signedStore();
      final s = seedOneDay(store);
      const path = 'local://novo.png';
      final state = await pumpRegister(
        tester,
        store: store,
        eventId: s.eventId,
        passageId: s.passageId,
        size: const Size(900, 3600),
      );

      await tester.tap(find.byKey(const ValueKey('add-passenger-option-yes')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      await tester.enterText(fieldByLabel('Nome completo'), 'Bruno');
      state.debugAttachReceipt(imageInfo(path));
      await tester.enterText(fieldByLabel('Valor recebido agora'), '3150');
      await tester.pump();

      await tapRegistrarAndConfirm(tester);

      expect(
        store.passengersForEvent(s.eventId).any((p) => p.name == 'Bruno'),
        isTrue,
      );
      final passage = store.passageById(s.passageId)!;
      expect(passage.paymentRecords.last.receiptPath, path);
    });

    testWidgets(
      '12) falha de persistencia limpa anexo pendente nao referenciado',
      (tester) async {
        final store = signedStore();
        final s = seedOneDay(store);
        const path = 'receipt_fail_2_9.png';
        final failing = _FailingPassagesRepository(
          LocalPassagesRepository(store),
        );
        final state = await pumpRegister(
          tester,
          store: store,
          eventId: s.eventId,
          passageId: s.passageId,
          overrides: [passagesRepositoryProvider.overrideWithValue(failing)],
        );
        state.debugAttachReceipt(imageInfo(path));
        await tester.pump();

        await tester.enterText(fieldByLabel('Valor recebido agora'), '1000');
        await tester.pump();
        await tapRegistrarAndConfirm(tester);

        expect(store.isReceiptPathReferenced(path), isFalse);
        expect(state.debugAttachedReceipt, isNull);
      },
    );

    testWidgets('13-14 preserva comprovantes anteriores e compartilhados', (
      tester,
    ) async {
      const sharedPath = 'local://shared-prior.png';
      final store = signedStore();
      final s = seedOneDay(
        store,
        priorReceiptPath: sharedPath,
        priorReceiptFileName: 'shared.png',
      );
      expect(store.isReceiptPathReferenced(sharedPath), isTrue);

      final state = await pumpRegister(
        tester,
        store: store,
        eventId: s.eventId,
        passageId: s.passageId,
      );

      // Pendente com path já referenciado: remoção não apaga (proteção).
      state.debugAttachReceipt(imageInfo(sharedPath));
      await tester.pump();
      await state.debugRemovePendingReceipt();
      await tester.pump();

      expect(store.isReceiptPathReferenced(sharedPath), isTrue);
      expect(
        store.passageById(s.passageId)!.receiptPaths,
        contains(sharedPath),
      );
      expect(state.debugAttachedReceipt, isNull);
    });

    testWidgets('13b) abre comprovante já salvo dos pagamentos anteriores', (
      tester,
    ) async {
      final store = signedStore();
      final s = seedOneDay(
        store,
        priorReceiptPath: 'local://prior.jpg',
        priorReceiptFileName: 'prior.jpg',
      );
      await pumpRegister(
        tester,
        store: store,
        eventId: s.eventId,
        passageId: s.passageId,
      );

      expect(find.text('Pagamentos anteriores'), findsOneWidget);
      expect(find.byTooltip('Visualizar comprovante'), findsOneWidget);

      await tapVisible(tester, find.byTooltip('Visualizar comprovante'));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(ReceiptViewModal), findsOneWidget);
      await tester.tap(find.byTooltip('Fechar'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Pagamentos anteriores'), findsOneWidget);
    });

    testWidgets('15-16 tema claro/escuro e larguras 360-1440', (tester) async {
      final store = signedStore();
      final s = seedOneDay(store);

      for (final brightness in [Brightness.light, Brightness.dark]) {
        for (final width in [360.0, 430.0, 768.0, 1440.0]) {
          final state = await pumpRegister(
            tester,
            store: store,
            eventId: s.eventId,
            passageId: s.passageId,
            theme: brightness == Brightness.dark
                ? AppTheme.dark
                : AppTheme.light,
            size: Size(width, 2400),
          );
          state.debugAttachReceipt(imageInfo('local://theme.png'));
          await tester.pump();

          expect(find.text('Anexar comprovante'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('pending-receipt-tile')),
            findsOneWidget,
          );
          expect(find.byTooltip('Visualizar comprovante'), findsOneWidget);
          expect(find.byTooltip('Remover comprovante'), findsOneWidget);
        }
      }
    });
  });
}
