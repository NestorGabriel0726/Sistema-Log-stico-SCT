import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/services/receipt_storage_service.dart';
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

  List<PassengerDraft> pass2Drafts(LocalAppStore store) {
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

  List<PassengerDraft> pass1Drafts(LocalAppStore store) {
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

  group('P1 — falha de flushPersist com rollback', () {
    test(
      'preserva comprovantes, financeiro e não deixa memória divergente',
      () async {
        final store = signedStore();
        await store.flushPersist();

        store.updatePassage(
          passageId: 'pass-1',
          eventId: SeedData.eventId,
          buyerName: 'Ana Silva',
          method: PaymentMethod.pix,
          passengers: pass1Drafts(store),
          receiptPaths: const ['keep/a.jpg', 'keep/b.pdf'],
        );
        await store.flushPersist();
        expect(store.lastPersistError, isNull);

        final before = store.passageById('pass-1')!;
        final passengersBefore = before.passengerIds
            .map(store.passengerById)
            .whereType<Passenger>()
            .toList();
        final paidBefore = before.paidCents;
        final notesBefore = List<String>.from(before.receiptNotes);
        final amountsBefore = before.paymentRecords
            .map((r) => r.amountCents)
            .toList();

        store.failNextPersist = true;
        final updated = store.updatePassage(
          passageId: 'pass-1',
          eventId: SeedData.eventId,
          buyerName: 'Ana Divergente',
          method: PaymentMethod.cash,
          passengers: pass1Drafts(store),
          receiptPaths: const [],
        );
        expect(updated.ok, isTrue);
        expect(store.passageById('pass-1')!.receiptPaths, isEmpty);

        await store.flushPersist();
        expect(store.lastPersistError, isNotNull);

        store.revertPassageInMemory(
          passage: before,
          passengersSnapshot: passengersBefore,
        );

        final after = store.passageById('pass-1')!;
        expect(after.buyerName, 'Ana Silva');
        expect(after.receiptPaths, ['keep/a.jpg', 'keep/b.pdf']);
        expect(after.paidCents, paidBefore);
        expect(after.receiptNotes, notesBefore);
        expect(
          after.paymentRecords.map((r) => r.amountCents).toList(),
          amountsBefore,
        );
        expect(after.paymentMethod, PaymentMethod.pix);
      },
    );

    test(
      'createPassage não confirmado é descartado da memória após falha',
      () async {
        final store = signedStore();
        await store.flushPersist();
        final idsBefore = store
            .passagesForEvent(SeedData.eventId)
            .map((p) => p.id)
            .toSet();

        store.failNextPersist = true;
        final created = store.createPassage(
          eventId: SeedData.eventId,
          buyerName: 'Temporário',
          paidCents: 1000,
          method: PaymentMethod.pix,
          passengers: [
            PassengerDraft(
              name: 'Temp Pax',
              category: PassengerCategory.adult,
              dayIds: ['day-1'],
            ),
          ],
          receiptPaths: const ['temp/novo.jpg'],
          confirmBypass: true,
        );
        expect(created.ok, isTrue);
        await store.flushPersist();
        expect(store.lastPersistError, isNotNull);

        final dangling = store
            .passagesForEvent(SeedData.eventId)
            .where((p) => !idsBefore.contains(p.id))
            .toList();
        expect(dangling, isNotEmpty);
        for (final p in dangling) {
          store.discardUnpersistedPassageInMemory(p.id);
        }
        expect(
          store.passagesForEvent(SeedData.eventId).map((p) => p.id).toSet(),
          idsBefore,
        );
      },
    );
  });

  group('P2 — deleteReceipt', () {
    test('arquivo inexistente é no-op seguro', () async {
      await expectLater(
        ReceiptStorageService.deleteReceipt(
          '${Directory.systemTemp.path}${Platform.pathSeparator}sct_missing_receipt_xyz.jpg',
        ),
        completes,
      );
    });

    test('falha real de exclusão nativa é propagada', () async {
      final dir = await Directory.systemTemp.createTemp('sct_receipt_del_');
      addTearDown(() async {
        try {
          if (await dir.exists()) await dir.delete(recursive: true);
        } catch (_) {}
      });

      final file = File(
        '${dir.path}${Platform.pathSeparator}locked_receipt.jpg',
      );
      await file.writeAsBytes(const [1, 2, 3, 4]);

      if (Platform.isWindows) {
        final attrib = await Process.run('attrib', ['+R', file.path]);
        expect(attrib.exitCode, 0);
        addTearDown(() async {
          await Process.run('attrib', ['-R', file.path]);
        });
      } else {
        final chmod = await Process.run('chmod', ['444', file.path]);
        expect(chmod.exitCode, 0);
        addTearDown(() async {
          await Process.run('chmod', ['644', file.path]);
        });
      }

      await expectLater(
        ReceiptStorageService.deleteReceipt(file.path),
        throwsA(isA<FileSystemException>()),
      );
      expect(await file.exists(), isTrue);
    });
  });

  group('arquivos compartilhados', () {
    test('não indica exclusão segura enquanto outra passagem referencia', () {
      final store = signedStore();
      store.updatePassage(
        passageId: 'pass-1',
        eventId: SeedData.eventId,
        buyerName: 'Ana Silva',
        method: PaymentMethod.pix,
        passengers: pass1Drafts(store),
        receiptPaths: const ['shared/x.pdf'],
      );
      store.updatePassage(
        passageId: 'pass-2',
        eventId: SeedData.eventId,
        buyerName: 'Bruno Costa',
        method: PaymentMethod.cash,
        passengers: pass2Drafts(store),
        receiptPaths: const ['shared/x.pdf'],
      );

      store.updatePassage(
        passageId: 'pass-1',
        eventId: SeedData.eventId,
        buyerName: 'Ana Silva',
        method: PaymentMethod.pix,
        passengers: pass1Drafts(store),
        receiptPaths: const [],
      );

      expect(store.isReceiptPathReferenced('shared/x.pdf'), isTrue);
      expect(store.passageById('pass-2')!.receiptPaths, ['shared/x.pdf']);
      expect(store.passageById('pass-1')!.paidCents, 15000);
    });
  });
}
