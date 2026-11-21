import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/widgets/receipt_view_modal.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/passage_form_page.dart';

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

  Future<LocalAppStore> pumpEditWithReceipts(
    WidgetTester tester, {
    Brightness brightness = Brightness.light,
    Size size = const Size(1280, 1600),
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    final p1 = store.passengerById('p1')!;
    final p3 = store.passengerById('p3')!;
    store.updatePassage(
      passageId: 'pass-1',
      eventId: SeedData.eventId,
      buyerName: 'Ana Silva',
      method: PaymentMethod.pix,
      passengers: [
        PassengerDraft(
          id: p1.id,
          name: p1.name,
          documentType: p1.documentType,
          documentNumber: p1.documentNumber,
          category: p1.category,
          dayIds: List<String>.from(p1.dayIds),
        ),
        PassengerDraft(
          id: p3.id,
          name: p3.name,
          documentType: p3.documentType,
          documentNumber: p3.documentNumber,
          birthDate: p3.birthDate,
          category: p3.category,
          responsiblePassengerId: p3.responsiblePassengerId,
          dayIds: List<String>.from(p3.dayIds),
        ),
      ],
      receiptPaths: const [
        'C:/tmp/comprovante_ana.jpg',
        'C:/tmp/nota_fiscal.pdf',
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MaterialApp(
          theme: ThemeData(brightness: brightness, useMaterial3: true),
          home: const PassageFormPage(
            eventId: SeedData.eventId,
            passageId: 'pass-1',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return store;
  }

  testWidgets('edição lista comprovantes existentes com ações', (tester) async {
    await pumpEditWithReceipts(tester);

    expect(find.text('Comprovantes'), findsOneWidget);
    expect(find.text('comprovante_ana.jpg'), findsOneWidget);
    expect(find.text('nota_fiscal.pdf'), findsOneWidget);
    expect(find.text('Tirar foto'), findsOneWidget);
    expect(find.text('Anexar arquivo'), findsOneWidget);
    expect(find.byTooltip('Excluir comprovante'), findsNWidgets(2));
    expect(find.byTooltip('Visualizar'), findsNWidgets(2));
  });

  testWidgets(
    'cancelar exclusão preserva associação no formulário e no store',
    (tester) async {
      final store = await pumpEditWithReceipts(tester);
      final paidBefore = store.passageById('pass-1')!.paidCents;

      await tester.tap(find.byTooltip('Excluir comprovante').first);
      await tester.pumpAndSettle();

      expect(find.text('Excluir comprovante'), findsWidgets);
      expect(
        find.textContaining('histórico financeiro serão preservados'),
        findsOneWidget,
      );

      await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
      await tester.pumpAndSettle();

      expect(find.text('comprovante_ana.jpg'), findsOneWidget);
      expect(store.passageById('pass-1')!.receiptPaths, [
        'C:/tmp/comprovante_ana.jpg',
        'C:/tmp/nota_fiscal.pdf',
      ]);
      expect(store.passageById('pass-1')!.paidCents, paidBefore);
    },
  );

  testWidgets('confirmar exclusão remove da UI; store só após salvar', (
    tester,
  ) async {
    final store = await pumpEditWithReceipts(tester);

    await tester.tap(find.byTooltip('Excluir comprovante').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Excluir comprovante'));
    await tester.pumpAndSettle();

    expect(find.text('comprovante_ana.jpg'), findsNothing);
    expect(find.text('nota_fiscal.pdf'), findsOneWidget);
    // Ainda no store — remoção pendente até salvar.
    expect(
      store.passageById('pass-1')!.receiptPaths,
      contains('C:/tmp/comprovante_ana.jpg'),
    );

    final cancel = find.widgetWithText(OutlinedButton, 'Cancelar');
    await tester.scrollUntilVisible(
      cancel,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(cancel);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      store.passageById('pass-1')!.receiptPaths,
      contains('C:/tmp/comprovante_ana.jpg'),
    );
    expect(store.passageById('pass-1')!.paidCents, 15000);
  });

  testWidgets('salvar após exclusão remove associação e preserva financeiro', (
    tester,
  ) async {
    final store = await pumpEditWithReceipts(tester);
    final paidBefore = store.passageById('pass-1')!.paidCents;
    final recordsBefore = store.passageById('pass-1')!.paymentRecords.length;

    await tester.tap(find.byTooltip('Excluir comprovante').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Excluir comprovante'));
    await tester.pumpAndSettle();

    final save = find.text('Salvar alterações');
    await tester.scrollUntilVisible(
      save,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(save);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));

    final after = store.passageById('pass-1')!;
    expect(after.receiptPaths, ['C:/tmp/nota_fiscal.pdf']);
    expect(after.paidCents, paidBefore);
    expect(after.paymentRecords.length, recordsBefore);
  });

  testWidgets('criação exibe seção de comprovantes', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: const MaterialApp(
          home: PassageFormPage(eventId: SeedData.eventId),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Comprovantes'), findsOneWidget);
    expect(find.text('Tirar foto'), findsOneWidget);
    expect(find.text('Anexar arquivo'), findsOneWidget);
  });

  testWidgets('visualização em tela cheia abre e fecha sem perder formulário', (
    tester,
  ) async {
    await pumpEditWithReceipts(tester);

    await tester.tap(find.byTooltip('Visualizar').first);
    await tester.pump(); // abre diálogo
    await tester.pump(const Duration(milliseconds: 300)); // carga assíncrona

    expect(find.byType(ReceiptViewModal), findsOneWidget);
    expect(find.byTooltip('Fechar'), findsOneWidget);

    await tester.tap(find.byTooltip('Fechar'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(ReceiptViewModal), findsNothing);
    expect(find.text('Editar passagem'), findsOneWidget);
    expect(find.text('comprovante_ana.jpg'), findsOneWidget);
  });

  testWidgets('imagem inexistente mostra mensagem de erro na visualização', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () {
                ReceiptViewModal.show(
                  context: context,
                  path: 'missing.jpg',
                  fileName: 'missing.jpg',
                  bytes: Uint8List(0),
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

    expect(find.text('Comprovante não disponível localmente.'), findsOneWidget);
  });

  testWidgets('PDF mostra placeholder sem renderizador de páginas', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () {
                ReceiptViewModal.show(
                  context: context,
                  path: 'receipt_doc.pdf',
                  fileName: 'doc.pdf',
                  bytes: Uint8List.fromList([1, 2, 3, 4]),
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

    expect(find.textContaining('PDF'), findsWidgets);
    expect(
      find.textContaining('Visualização de páginas de PDF não está disponível'),
      findsOneWidget,
    );
  });

  testWidgets('imagem com bytes abre InteractiveViewer', (tester) async {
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

    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('tema escuro e largura compacta mantêm seção legível', (
    tester,
  ) async {
    await pumpEditWithReceipts(
      tester,
      brightness: Brightness.dark,
      size: const Size(360, 800),
    );

    expect(find.text('Comprovantes'), findsOneWidget);
    expect(find.text('Tirar foto'), findsOneWidget);
    expect(find.text('Anexar arquivo'), findsOneWidget);

    await tester.binding.setSurfaceSize(const Size(430, 900));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWith((ref) {
            final s = LocalAppStore()
              ..signIn(name: 'Carlos', role: UserRole.coordinator);
            return s;
          }),
        ],
        child: MediaQuery(
          data: const MediaQueryData(
            size: Size(430, 900),
            textScaler: TextScaler.linear(1.3),
          ),
          child: MaterialApp(
            theme: ThemeData(brightness: Brightness.dark, useMaterial3: true),
            home: const PassageFormPage(
              eventId: SeedData.eventId,
              passageId: 'pass-1',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Comprovantes'), findsOneWidget);
  });
}
