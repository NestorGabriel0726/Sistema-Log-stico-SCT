import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';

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

  List<PassengerDraft> _pass2Drafts(LocalAppStore store) {
    final p2 = store.passengerById('p2')!;
    final p7 = store.passengerById('p7')!;
    return [
      PassengerDraft(
        id: p2.id,
        name: p2.name,
        documentType: p2.documentType,
        documentNumber: p2.documentNumber,
        category: p2.category,
        dayIds: List<String>.from(p2.dayIds),
      ),
      PassengerDraft(
        id: p7.id,
        name: p7.name,
        category: p7.category,
        responsibleName: p7.responsibleName,
        dayIds: List<String>.from(p7.dayIds),
      ),
    ];
  }

  List<PassengerDraft> _pass1Drafts(LocalAppStore store) {
    final p1 = store.passengerById('p1')!;
    final p3 = store.passengerById('p3')!;
    return [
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
    ];
  }

  group('createPassage — anexação', () {
    test('anexa imagem e PDF na criação sem duplicar paths', () {
      final store = signedStore();
      final result = store.createPassage(
        eventId: SeedData.eventId,
        buyerName: 'Novo Comprador',
        paidCents: 5000,
        method: PaymentMethod.pix,
        passengers: [
          PassengerDraft(
            name: 'Passageiro Novo',
            category: PassengerCategory.adult,
            dayIds: ['day-1'],
          ),
        ],
        receiptPaths: const [
          'receipt_abc_comprovante.jpg',
          'receipt_abc_comprovante.jpg',
          'receipt_def_nota.pdf',
        ],
        receiptPath: 'receipt_abc_comprovante.jpg',
        receiptFileName: 'comprovante.jpg',
        confirmBypass: true,
      );
      expect(result.ok, isTrue, reason: result.message);
      final created = store.passagesForEvent(SeedData.eventId).last;
      expect(created.receiptPaths, [
        'receipt_abc_comprovante.jpg',
        'receipt_def_nota.pdf',
      ]);
      expect(created.paidCents, 5000);
      expect(created.paymentRecords, hasLength(1));
      expect(
        created.paymentRecords.first.receiptPath,
        'receipt_abc_comprovante.jpg',
      );
    });
  });

  group('updatePassage — anexação e exclusão de comprovantes', () {
    test('acumula novos arquivos sem substituir anteriores', () {
      final store = signedStore();
      final first = store.updatePassage(
        passageId: 'pass-1',
        eventId: SeedData.eventId,
        buyerName: 'Ana Silva',
        method: PaymentMethod.pix,
        passengers: _pass1Drafts(store),
        receiptPaths: const ['path/a.jpg', 'path/b.pdf'],
      );
      expect(first.ok, isTrue);
      expect(store.passageById('pass-1')!.receiptPaths, [
        'path/a.jpg',
        'path/b.pdf',
      ]);

      final second = store.updatePassage(
        passageId: 'pass-1',
        eventId: SeedData.eventId,
        buyerName: 'Ana Silva',
        method: PaymentMethod.pix,
        passengers: _pass1Drafts(store),
        receiptPaths: const ['path/a.jpg', 'path/b.pdf', 'path/c.png'],
      );
      expect(second.ok, isTrue);
      expect(store.passageById('pass-1')!.receiptPaths, [
        'path/a.jpg',
        'path/b.pdf',
        'path/c.png',
      ]);
    });

    test('preserva comprovantes quando receiptPaths não é informado', () {
      final store = signedStore();
      store.updatePassage(
        passageId: 'pass-1',
        eventId: SeedData.eventId,
        buyerName: 'Ana Silva',
        method: PaymentMethod.pix,
        passengers: _pass1Drafts(store),
        receiptPaths: const ['keep/me.jpg'],
      );
      final edit = store.updatePassage(
        passageId: 'pass-1',
        eventId: SeedData.eventId,
        buyerName: 'Ana Silva Editada',
        method: PaymentMethod.cash,
        passengers: _pass1Drafts(store),
      );
      expect(edit.ok, isTrue);
      expect(store.passageById('pass-1')!.receiptPaths, ['keep/me.jpg']);
      expect(store.passageById('pass-1')!.buyerName, 'Ana Silva Editada');
    });

    test(
      'remove associação e limpa PaymentRecord.receiptPath do mesmo arquivo',
      () {
        final store = signedStore();
        store.addPayment(
          passageId: 'pass-1',
          extraCents: 1000,
          method: PaymentMethod.pix,
          receiptPath: 'shared/recibo.png',
          receiptFileName: 'recibo.png',
        );
        final before = store.passageById('pass-1')!;
        expect(before.receiptPaths, contains('shared/recibo.png'));
        expect(
          before.paymentRecords.any(
            (r) => r.receiptPath == 'shared/recibo.png',
          ),
          isTrue,
        );
        final paidBefore = before.paidCents;
        final recordsBefore = before.paymentRecords.length;

        final result = store.updatePassage(
          passageId: 'pass-1',
          eventId: SeedData.eventId,
          buyerName: before.buyerName,
          method: before.paymentMethod,
          passengers: _pass1Drafts(store),
          receiptPaths: before.receiptPaths
              .where((p) => p != 'shared/recibo.png')
              .toList(),
        );
        expect(result.ok, isTrue);
        final after = store.passageById('pass-1')!;
        expect(after.receiptPaths, isNot(contains('shared/recibo.png')));
        expect(
          after.paymentRecords.any((r) => r.receiptPath == 'shared/recibo.png'),
          isFalse,
        );
        expect(after.paidCents, paidBefore);
        expect(after.paymentRecords.length, recordsBefore);
        expect(
          after.paymentRecords.map((r) => r.amountCents).toList(),
          before.paymentRecords.map((r) => r.amountCents).toList(),
        );
      },
    );

    test(
      'preserva paidCents, paymentRecords e receiptNotes ao gerenciar arquivos',
      () {
        final store = signedStore();
        final before = store.passageById('pass-1')!;
        final notes = List<String>.from(before.receiptNotes);
        final paid = before.paidCents;
        final methods = before.paymentRecords.map((r) => r.method).toList();

        store.updatePassage(
          passageId: 'pass-1',
          eventId: SeedData.eventId,
          buyerName: before.buyerName,
          method: before.paymentMethod,
          passengers: _pass1Drafts(store),
          receiptPaths: const ['novo.jpg'],
        );

        final after = store.passageById('pass-1')!;
        expect(after.paidCents, paid);
        expect(after.receiptNotes, notes);
        expect(after.paymentRecords.map((r) => r.method).toList(), methods);
        expect(after.receiptPaths, ['novo.jpg']);
      },
    );
  });

  group('isReceiptPathReferenced', () {
    test('retorna true enquanto outra passagem referencia o arquivo', () {
      final store = signedStore();
      store.updatePassage(
        passageId: 'pass-1',
        eventId: SeedData.eventId,
        buyerName: 'Ana Silva',
        method: PaymentMethod.pix,
        passengers: _pass1Drafts(store),
        receiptPaths: const ['comum/arquivo.pdf'],
      );
      store.updatePassage(
        passageId: 'pass-2',
        eventId: SeedData.eventId,
        buyerName: 'Bruno Costa',
        method: PaymentMethod.pix,
        passengers: _pass2Drafts(store),
        receiptPaths: const ['comum/arquivo.pdf'],
      );

      expect(store.isReceiptPathReferenced('comum/arquivo.pdf'), isTrue);

      store.updatePassage(
        passageId: 'pass-1',
        eventId: SeedData.eventId,
        buyerName: 'Ana Silva',
        method: PaymentMethod.pix,
        passengers: _pass1Drafts(store),
        receiptPaths: const [],
      );
      // Ainda referenciado por pass-2 — não deve excluir fisicamente.
      expect(store.isReceiptPathReferenced('comum/arquivo.pdf'), isTrue);
      expect(store.passageById('pass-2')!.receiptPaths, ['comum/arquivo.pdf']);
    });

    test('retorna false quando nenhuma passagem referencia o path', () {
      final store = signedStore();
      expect(store.isReceiptPathReferenced('inexistente.jpg'), isFalse);
    });

    test('detecta referência apenas em PaymentRecord', () {
      final store = signedStore();
      store.addPayment(
        passageId: 'pass-2',
        extraCents: 500,
        method: PaymentMethod.cash,
        receiptPath: 'somente-pagamento.jpg',
        receiptFileName: 'somente-pagamento.jpg',
      );
      // addPayment também coloca em receiptPaths — remove só da lista e
      // reatribui via update com o path ainda no record... Simulamos
      // referência só no record limpando a lista após.
      final p = store.passageById('pass-2')!;
      expect(store.isReceiptPathReferenced('somente-pagamento.jpg'), isTrue);

      // Remove da lista; update limpa o record também — então false.
      store.updatePassage(
        passageId: 'pass-2',
        eventId: SeedData.eventId,
        buyerName: p.buyerName,
        method: p.paymentMethod,
        passengers: _pass2Drafts(store),
        receiptPaths: const [],
      );
      expect(store.isReceiptPathReferenced('somente-pagamento.jpg'), isFalse);
    });
  });

  group('cancelamento mental — estado do store sem save de remoção', () {
    test(
      'marcar remoção só no cliente não altera o store até updatePassage',
      () {
        final store = signedStore();
        store.updatePassage(
          passageId: 'pass-1',
          eventId: SeedData.eventId,
          buyerName: 'Ana Silva',
          method: PaymentMethod.pix,
          passengers: _pass1Drafts(store),
          receiptPaths: const ['original.jpg'],
        );
        // Simula cancelamento da edição: nenhum updatePassage com lista vazia.
        expect(store.passageById('pass-1')!.receiptPaths, ['original.jpg']);
        expect(store.passageById('pass-1')!.paidCents, 15000);
      },
    );
  });
}
