import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/passages_repository.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:transport_logistics/features/event/passage_form_page.dart';

class _RecordingPassagesRepo implements PassagesRepository {
  _RecordingPassagesRepo(this._inner);

  final PassagesRepository _inner;
  List<String>? lastUpdateReceiptPaths;
  List<String>? lastCreateReceiptPaths;

  @override
  Future<StoreResult> updatePassage({
    required String passageId,
    required String eventId,
    required String buyerName,
    required PaymentMethod method,
    required List<PassengerDraft> passengers,
    List<String>? receiptPaths,
  }) {
    lastUpdateReceiptPaths = receiptPaths;
    // Simula remoto: ignora receiptPaths.
    return _inner.updatePassage(
      passageId: passageId,
      eventId: eventId,
      buyerName: buyerName,
      method: method,
      passengers: passengers,
    );
  }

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
  }) {
    lastCreateReceiptPaths = receiptPaths;
    return _inner.createPassage(
      eventId: eventId,
      buyerName: buyerName,
      paidCents: paidCents,
      method: method,
      passengers: passengers,
      receiptNotes: receiptNotes,
      confirmBypass: true,
      registrationDate: registrationDate,
      paymentDate: paymentDate,
      payerId: payerId,
      payerNameSnapshot: payerNameSnapshot,
      paymentAllocations: paymentAllocations,
    );
  }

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
  }) => _inner.addPayment(
    passageId: passageId,
    extraCents: extraCents,
    method: method,
    receiptNote: receiptNote,
    receiptPath: receiptPath,
    receiptFileName: receiptFileName,
    paymentDate: paymentDate,
    payerId: payerId,
    payerNameSnapshot: payerNameSnapshot,
    paymentAllocations: paymentAllocations,
  );

  @override
  Future<StoreResult> addPassenger({
    required String passageId,
    required PassengerDraft newPassenger,
  }) => _inner.addPassenger(passageId: passageId, newPassenger: newPassenger);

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
  }) => _inner.addPassengerAndPayment(
    passageId: passageId,
    newPassenger: newPassenger,
    extraCents: extraCents,
    method: method,
    receiptNote: receiptNote,
    receiptPath: receiptPath,
    receiptFileName: receiptFileName,
    paymentDate: paymentDate,
    payerId: payerId,
    payerNameSnapshot: payerNameSnapshot,
    paymentAllocations: paymentAllocations,
  );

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<LocalAppStore> seedStoreWithReceipts() async {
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
      receiptPaths: const ['C:/tmp/comprovante_ana.jpg', 'C:/tmp/nota.pdf'],
    );
    await store.flushPersist();
    return store;
  }

  testWidgets(
    'falha de persistência reverte comprovantes e mantém formulário',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = await seedStoreWithReceipts();
      store.failNextPersist = true;
      final paidBefore = store.passageById('pass-1')!.paidCents;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [localStoreProvider.overrideWith((ref) => store)],
          child: const MaterialApp(
            home: PassageFormPage(
              eventId: SeedData.eventId,
              passageId: 'pass-1',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Excluir comprovante').first);
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(FilledButton, 'Excluir comprovante'),
      );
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

      expect(find.text('Editar passagem'), findsOneWidget);
      expect(find.textContaining('salvar'), findsWidgets);

      final after = store.passageById('pass-1')!;
      expect(after.receiptPaths, [
        'C:/tmp/comprovante_ana.jpg',
        'C:/tmp/nota.pdf',
      ]);
      expect(after.paidCents, paidBefore);
      expect(after.buyerName, 'Ana Silva');
    },
  );

  testWidgets('modo local salva exclusão com sucesso completo', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final store = await seedStoreWithReceipts();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: const MaterialApp(
          home: PassageFormPage(eventId: SeedData.eventId, passageId: 'pass-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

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

    expect(store.passageById('pass-1')!.receiptPaths, ['C:/tmp/nota.pdf']);
    expect(store.passageById('pass-1')!.paidCents, 15000);
    expect(
      store.passageById('pass-1')!.paymentRecords.map((r) => r.amountCents),
      isNotEmpty,
    );
    // Sem mensagem de limpeza pendente neste cenário (arquivo inexistente = no-op).
    expect(
      find.textContaining('limpeza de arquivos ficou pendente'),
      findsNothing,
    );
  });

  testWidgets(
    'modo remoto não aplica exclusão de comprovante silenciosamente',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = await seedStoreWithReceipts();
      final recording = _RecordingPassagesRepo(_LocalPassagesFromStore(store));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            localStoreProvider.overrideWith((ref) => store),
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            passagesRepositoryProvider.overrideWithValue(recording),
          ],
          child: const MaterialApp(
            home: PassageFormPage(
              eventId: SeedData.eventId,
              passageId: 'pass-1',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Excluir comprovante').first);
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(FilledButton, 'Excluir comprovante'),
      );
      await tester.pumpAndSettle();

      final save = find.text('Salvar alterações');
      await tester.scrollUntilVisible(
        save,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(save);
      // Evita pumpAndSettle: o indicador de salvamento anima continuamente.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.text('Comprovantes indisponíveis no modo remoto'),
        findsOneWidget,
      );

      await tester.tap(find.widgetWithText(FilledButton, 'Confirmar'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(recording.lastUpdateReceiptPaths, isNull);
      expect(store.passageById('pass-1')!.receiptPaths, [
        'C:/tmp/comprovante_ana.jpg',
        'C:/tmp/nota.pdf',
      ]);
      expect(store.passageById('pass-1')!.paidCents, 15000);
      // Sem falso sucesso completo de exclusão de arquivos.
      expect(find.text('Passagem atualizada.'), findsNothing);
    },
  );
}

/// Adaptador mínimo para testes — espelha LocalPassagesRepository sem import circular.
class _LocalPassagesFromStore implements PassagesRepository {
  _LocalPassagesFromStore(this._store);
  final LocalAppStore _store;

  @override
  Future<List<PassageGroup>> listPassages(String eventId) async =>
      _store.passagesForEvent(eventId);

  @override
  Future<PassageGroup?> getPassage(String id) async => _store.passageById(id);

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
  }) async => _store.createPassage(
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
  }) async => _store.updatePassage(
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
  }) async => _store.addPayment(
    passageId: passageId,
    extraCents: extraCents,
    method: method,
    receiptNote: receiptNote,
    receiptPath: receiptPath,
    receiptFileName: receiptFileName,
    paymentDate: paymentDate,
    payerId: payerId,
    payerNameSnapshot: payerNameSnapshot,
    paymentAllocations: paymentAllocations,
  );

  @override
  Future<StoreResult> addPassenger({
    required String passageId,
    required PassengerDraft newPassenger,
  }) async =>
      _store.addPassenger(passageId: passageId, newPassenger: newPassenger);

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
  }) async => _store.addPassengerAndPayment(
    passageId: passageId,
    newPassenger: newPassenger,
    extraCents: extraCents,
    method: method,
    receiptNote: receiptNote,
    receiptPath: receiptPath,
    receiptFileName: receiptFileName,
    paymentDate: paymentDate,
    payerId: payerId,
    payerNameSnapshot: payerNameSnapshot,
    paymentAllocations: paymentAllocations,
  );

  @override
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  removePassengerFromPassage({
    required String passageId,
    required String passengerId,
  }) async => _store.removePassengerFromPassage(
    passageId: passageId,
    passengerId: passengerId,
  );

  @override
  Future<({StoreResult result, List<String> orphanReceiptCandidates})>
  deletePassage({required String passageId}) async =>
      _store.deletePassage(passageId: passageId);

  @override
  Stream<List<PassageGroup>> watchPassages(String eventId) async* {
    yield _store.passagesForEvent(eventId);
  }
}
