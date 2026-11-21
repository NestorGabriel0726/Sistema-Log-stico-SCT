import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/passage_form_page.dart';
import 'package:transport_logistics/features/event/register_payment_page.dart';
import 'package:transport_logistics/features/event/tabs/passages_tab.dart';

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

  String createEventWithDeadline(LocalAppStore store, DateTime deadline) {
    final res = store.createEvent(
      theme: 'UI prazo 2.5',
      kind: EventKind.circuitAssembly,
      start: DateTime(2026, 12, 10),
      end: DateTime(2026, 12, 10),
      dailyFareCents: 3150,
      passageDeadline: deadline,
    );
    expect(res.ok, isTrue);
    return res.message;
  }

  testWidgets('criação: data antes do prazo não marca “após prazo” na lista', (
    tester,
  ) async {
    final store = signedStore();
    final eventId = createEventWithDeadline(store, DateTime(2026, 11, 30));
    final dayId = store.daysForEvent(eventId).single.id;
    final ok = store.createPassage(
      eventId: eventId,
      buyerName: 'UI Dentro',
      paidCents: 0,
      method: PaymentMethod.pix,
      registrationDate: CivilDate.parse('2026-11-28'),
      passengers: [
        PassengerDraft(
          name: 'Pax',
          category: PassengerCategory.adult,
          dayIds: [dayId],
        ),
      ],
    );
    expect(ok.ok, isTrue);
    expect(store.passagesForEvent(eventId).single.deadlineBypass, isFalse);

    await tester.binding.setSurfaceSize(const Size(900, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(body: PassagesTab(eventId: eventId)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('após prazo'), findsNothing);
    expect(find.text('UI Dentro'), findsOneWidget);
  });

  testWidgets('formulário de criação: hint só quando data > prazo', (
    tester,
  ) async {
    final store = signedStore();
    // Prazo no futuro remoto → data padrão (hoje) não atrasa.
    final eventId = createEventWithDeadline(store, DateTime(2099, 12, 31));
    await tester.binding.setSurfaceSize(const Size(900, 2200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MaterialApp(
          theme: AppTheme.light,
          home: PassageFormPage(eventId: eventId),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('passage-create-business-date')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('passage-deadline-late-hint')),
      findsNothing,
    );
  });

  testWidgets('lista exibe “após prazo” só quando registrationDate atrasada', (
    tester,
  ) async {
    final store = signedStore();
    final eventId = createEventWithDeadline(store, DateTime(2026, 11, 30));
    final dayId = store.daysForEvent(eventId).single.id;
    final late = store.createPassage(
      eventId: eventId,
      buyerName: 'UI Atrasado',
      paidCents: 0,
      method: PaymentMethod.pix,
      registrationDate: CivilDate.parse('2026-12-01'),
      confirmBypass: true,
      passengers: [
        PassengerDraft(
          name: 'Pax',
          category: PassengerCategory.adult,
          dayIds: [dayId],
        ),
      ],
    );
    expect(late.ok, isTrue);

    await tester.binding.setSurfaceSize(const Size(900, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MaterialApp(
          theme: AppTheme.dark,
          home: Scaffold(body: PassagesTab(eventId: eventId)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('após prazo'), findsOneWidget);
  });

  testWidgets('RegisterPaymentPage avisa com base na paymentDate', (
    tester,
  ) async {
    final store = signedStore();
    // Prazo já vencido em relação à data padrão do formulário (hoje).
    final eventId = createEventWithDeadline(store, DateTime(2026, 11, 10));
    final dayId = store.daysForEvent(eventId).single.id;
    final created = store.createPassage(
      eventId: eventId,
      buyerName: 'Pagador UI',
      paidCents: 1000,
      method: PaymentMethod.pix,
      registrationDate: CivilDate.parse('2026-11-05'),
      paymentDate: CivilDate.parse('2026-11-05'),
      payerNameSnapshot: 'Pagador UI',
      paymentAllocations: [
        PaymentAllocationSpec(
          passengerDraftIndex: 0,
          dayId: dayId,
          amountCents: 1000,
        ),
      ],
      passengers: [
        PassengerDraft(
          name: 'Pax',
          category: PassengerCategory.adult,
          dayIds: [dayId],
        ),
      ],
    );
    expect(created.ok, isTrue);
    final passageId = store
        .passagesForEvent(eventId)
        .singleWhere((p) => p.buyerName == 'Pagador UI')
        .id;

    await tester.binding.setSurfaceSize(const Size(900, 2000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MaterialApp(
          theme: AppTheme.light,
          home: RegisterPaymentPage(eventId: eventId, passageId: passageId),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('payment-deadline-late-hint')),
      findsOneWidget,
    );
  });
}
