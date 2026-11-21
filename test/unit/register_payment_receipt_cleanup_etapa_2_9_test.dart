import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/services/receipt_storage_service.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/domain/models.dart';

/// Limpeza física de comprovantes (usa `test`, não `testWidgets`, porque
/// `await File.exists/delete` pode travar no binding de widget no Windows).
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

  Future<File> tempReceipt(String name) async {
    final dir = await Directory.systemTemp.createTemp('sct_2_9_unit_');
    addTearDown(() async {
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {}
    });
    final file = File('${dir.path}${Platform.pathSeparator}$name');
    await file.writeAsBytes(const [1, 2, 3, 4], flush: true);
    return file;
  }

  test('7/9) remove/discard órfão apaga arquivo não referenciado', () async {
    final store = signedStore();
    final file = await tempReceipt('orphan.png');
    expect(store.isReceiptPathReferenced(file.path), isFalse);

    await ReceiptStorageService.deleteReceipt(file.path);
    expect(await file.exists(), isFalse);
  });

  test('12) falha: arquivo novo não referenciado pode ser limpo', () async {
    final store = signedStore();
    final file = await tempReceipt('fail.png');
    expect(store.isReceiptPathReferenced(file.path), isFalse);
    await ReceiptStorageService.deleteReceipt(file.path);
    expect(await file.exists(), isFalse);
  });

  test(
    '13-14) arquivo compartilhado permanece se ainda referenciado',
    () async {
      final store = signedStore();
      final shared = await tempReceipt('shared.png');

      final created = store.createEvent(
        theme: '2.9 unit',
        kind: EventKind.circuitAssembly,
        start: DateTime(2026, 12, 15),
        end: DateTime(2026, 12, 15),
        dailyFareCents: 3150,
      );
      expect(created.ok, isTrue);
      final eventId = created.message;
      final dayId = store.daysForEvent(eventId).single.id;
      final result = store.createPassage(
        eventId: eventId,
        buyerName: 'Shared',
        paidCents: 3150,
        method: PaymentMethod.pix,
        confirmBypass: true,
        registrationDate: CivilDate.parse('2026-11-20'),
        paymentDate: CivilDate.parse('2026-11-20'),
        receiptPath: shared.path,
        receiptFileName: 'shared.png',
        receiptPaths: [shared.path],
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
      expect(store.isReceiptPathReferenced(shared.path), isTrue);

      // Política da tela: só apaga se não referenciado.
      if (!store.isReceiptPathReferenced(shared.path)) {
        await ReceiptStorageService.deleteReceipt(shared.path);
      }
      expect(await shared.exists(), isTrue);
    },
  );
}
