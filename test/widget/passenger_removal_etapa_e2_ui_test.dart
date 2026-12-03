import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/passage_form_page.dart';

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

  ({String passageId, String aId, String bId}) createPassage(
    LocalAppStore store, {
    bool withExclusivePayment = false,
  }) {
    final before = store
        .passagesForEvent(SeedData.eventId)
        .map((p) => p.id)
        .toSet();
    expect(
      store
          .createPassage(
            eventId: SeedData.eventId,
            buyerName: 'Comprador UI',
            paidCents: 0,
            method: PaymentMethod.pix,
            passengers: [
              const PassengerDraft(
                name: 'Nestor UI',
                category: PassengerCategory.adult,
                dayIds: ['day-1'],
              ),
              const PassengerDraft(
                name: 'Creusa UI',
                category: PassengerCategory.adult,
                dayIds: ['day-1'],
              ),
            ],
            confirmBypass: true,
          )
          .ok,
      isTrue,
    );
    final passage = store
        .passagesForEvent(SeedData.eventId)
        .firstWhere((p) => !before.contains(p.id));
    if (withExclusivePayment) {
      expect(
        store
            .addPayment(
              passageId: passage.id,
              extraCents: 5000,
              method: PaymentMethod.pix,
              payerNameSnapshot: 'Creusa UI',
              paymentDate: CivilDate.parse('2026-10-10'),
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerId: passage.passengerIds[1],
                  dayId: 'day-1',
                  amountCents: 5000,
                ),
              ],
            )
            .ok,
        isTrue,
      );
    }
    return (
      passageId: passage.id,
      aId: passage.passengerIds[0],
      bId: passage.passengerIds[1],
    );
  }

  Future<void> pumpForm(
    WidgetTester tester,
    LocalAppStore store,
    String passageId, {
    BackendMode mode = BackendMode.local,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWith((ref) => store),
          backendModeProvider.overrideWith((ref) => mode),
        ],
        child: MaterialApp(
          home: PassageFormPage(
            eventId: SeedData.eventId,
            passageId: passageId,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tapRemoveFor(WidgetTester tester, String passengerName) async {
    final nameFinder = find.text(passengerName);
    expect(nameFinder, findsWidgets);
    // O botão de remoção fica no trailing do card do passageiro.
    final deleteIcons = find.byIcon(Icons.delete_outline);
    expect(deleteIcons, findsWidgets);
    // Preferir o ícone no mesmo card: busca pelo ancestral comum.
    await tester.ensureVisible(deleteIcons.last);
    await tester.tap(deleteIcons.last);
    await tester.pumpAndSettle();
  }

  testWidgets('confirmação obrigatória e cancelamento não altera dados', (
    tester,
  ) async {
    final store = signedStore();
    final created = createPassage(store, withExclusivePayment: true);
    final beforePaid = store.passageById(created.passageId)!.paidCents;
    final beforeIds = List<String>.from(
      store.passageById(created.passageId)!.passengerIds,
    );

    await pumpForm(tester, store, created.passageId);
    await tapRemoveFor(tester, 'Creusa UI');

    expect(find.text('Confirmar remoção do passageiro'), findsOneWidget);
    expect(find.text('Confirmar remoção'), findsOneWidget);
    expect(find.text('Cancelar'), findsWidgets);

    await tester.tap(find.widgetWithText(TextButton, 'Cancelar').last);
    await tester.pumpAndSettle();

    expect(store.passengerById(created.bId), isNotNull);
    expect(store.passageById(created.passageId)!.paidCents, beforePaid);
    expect(store.passageById(created.passageId)!.passengerIds, beforeIds);
  });

  testWidgets('confirma remoção exclusiva e ajusta financeiro', (tester) async {
    final store = signedStore();
    final created = createPassage(store, withExclusivePayment: true);
    expect(store.passageById(created.passageId)!.paidCents, 5000);

    await pumpForm(tester, store, created.passageId);
    await tapRemoveFor(tester, 'Creusa UI');

    expect(find.text('Confirmar remoção do passageiro'), findsOneWidget);
    await tester.tap(find.text('Confirmar remoção'));
    await tester.pumpAndSettle();

    expect(store.passengerById(created.bId), isNull);
    expect(store.passengerById(created.aId), isNotNull);
    expect(store.passageById(created.passageId)!.paidCents, 0);
    expect(store.passageById(created.passageId)!.passengerIds, [created.aId]);
  });

  testWidgets('bloqueio por alocação ativa sem botão de confirmação', (
    tester,
  ) async {
    final store = signedStore();
    await pumpForm(tester, store, 'pass-1');

    // Ana Silva (p1) tem alocação ativa.
    final deleteIcons = find.byIcon(Icons.delete_outline);
    await tester.ensureVisible(deleteIcons.first);
    await tester.tap(deleteIcons.first);
    await tester.pumpAndSettle();

    expect(find.text('Remoção bloqueada'), findsOneWidget);
    expect(find.text('Confirmar remoção'), findsNothing);
    expect(find.text('Entendi'), findsOneWidget);
    expect(store.passengerById('p1'), isNotNull);
  });

  testWidgets('bloqueio por pagamento compartilhado', (tester) async {
    final store = signedStore();
    final created = createPassage(store);
    expect(
      store
          .addPayment(
            passageId: created.passageId,
            extraCents: 6300,
            method: PaymentMethod.pix,
            paymentAllocations: [
              PaymentAllocationSpec(
                passengerId: created.aId,
                dayId: 'day-1',
                amountCents: 3150,
              ),
              PaymentAllocationSpec(
                passengerId: created.bId,
                dayId: 'day-1',
                amountCents: 3150,
              ),
            ],
          )
          .ok,
      isTrue,
    );

    await pumpForm(tester, store, created.passageId);
    await tapRemoveFor(tester, 'Creusa UI');

    expect(find.text('Remoção bloqueada'), findsOneWidget);
    expect(find.textContaining('compartilhado'), findsOneWidget);
    expect(find.text('Confirmar remoção'), findsNothing);
    expect(store.passengerById(created.bId), isNotNull);
    expect(store.passageById(created.passageId)!.paidCents, 6300);
  });

  testWidgets(
    'modo Supabase sem autenticação remota bloqueia fail-closed sem fallback local',
    (tester) async {
      final store = signedStore();
      final created = createPassage(store);
      await pumpForm(
        tester,
        store,
        created.passageId,
        mode: BackendMode.supabase,
      );

      expect(find.text('Permissões indisponíveis'), findsOneWidget);
      expect(find.text('Creusa UI'), findsNothing);
      expect(find.byIcon(Icons.delete_outline), findsNothing);
      expect(store.passengerById(created.bId), isNotNull);
    },
  );
}
