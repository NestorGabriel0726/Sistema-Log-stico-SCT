import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/tabs/check_in_tab.dart';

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

  Future<void> pumpTab(
    WidgetTester tester, {
    required LocalAppStore store,
    Size size = const Size(430, 900),
    ThemeData? theme,
    double textScale = 1.0,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final t = theme ?? AppTheme.light;
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: ProviderScope(
          overrides: [localStoreProvider.overrideWith((ref) => store)],
          child: MaterialApp(
            theme: AppTheme.light,
            darkTheme: AppTheme.dark,
            themeMode: t.brightness == Brightness.dark
                ? ThemeMode.dark
                : ThemeMode.light,
            home: Scaffold(
              body: CheckInTab(
                eventId: SeedData.eventId,
                initialDayId: 'day-1',
                initialVehicleId: 'bus-1',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  ({String passengerId, String allocationId}) createPaidOn(
    LocalAppStore store, {
    required String name,
    String vehicleId = 'car-1',
  }) {
    final fare = store.eventById(SeedData.eventId)!.dailyFareCents;
    final before = store
        .passagesForEvent(SeedData.eventId)
        .map((p) => p.id)
        .toSet();
    expect(
      store
          .createPassage(
            eventId: SeedData.eventId,
            buyerName: name,
            paidCents: fare,
            method: PaymentMethod.pix,
            confirmBypass: true,
            passengers: [
              PassengerDraft(
                name: name,
                category: PassengerCategory.adult,
                dayIds: const ['day-1'],
              ),
            ],
            paymentAllocations: [
              PaymentAllocationSpec(
                passengerDraftIndex: 0,
                dayId: 'day-1',
                amountCents: fare,
              ),
            ],
          )
          .ok,
      isTrue,
    );
    final passage = store
        .passagesForEvent(SeedData.eventId)
        .firstWhere((p) => !before.contains(p.id));
    final passengerId = passage.passengerIds.first;
    expect(
      store
          .allocate(
            passengerId: passengerId,
            vehicleId: vehicleId,
            dayId: 'day-1',
          )
          .ok,
      isTrue,
    );
    final allocationId = store
        .allocationsForVehicleDay(vehicleId, 'day-1')
        .firstWhere((a) => a.passengerId == passengerId && a.isActive)
        .id;
    return (passengerId: passengerId, allocationId: allocationId);
  }

  testWidgets('layouts 360/430/768/1440 sem overflow', (tester) async {
    for (final size in const [
      Size(360, 800),
      Size(430, 900),
      Size(768, 1024),
      Size(1440, 900),
    ]) {
      final store = signedStore();
      await pumpTab(tester, store: store, size: size);
      expect(tester.takeException(), isNull);
      expect(find.text('Ida'), findsWidgets);
      expect(find.text('Volta'), findsWidgets);
      expect(find.text('Pendente'), findsWidgets);
      expect(find.textContaining('Toque para'), findsWidgets);
    }
  });

  testWidgets('nome longo não provoca overflow em 360', (tester) async {
    final store = signedStore();
    const longName =
        'Maria Fernanda Albuquerque da Silva Santos Oliveira Pereira Costa';
    createPaidOn(store, name: longName, vehicleId: 'bus-1');
    await pumpTab(tester, store: store, size: const Size(360, 800));
    await tester.enterText(
      find.byType(TextField).first,
      'Maria Fernanda',
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Maria Fernanda'), findsWidgets);
    expect(find.text('Ida'), findsWidgets);
    expect(find.text('Volta'), findsWidgets);
  });

  testWidgets('estados pendente, compareceu e ausência + dica alterar', (
    tester,
  ) async {
    final store = signedStore();
    // a1/a2 do seed ficam no topo de bus-1 (visíveis no ListView).
    expect(
      store
          .setCheckInOutcome(
            allocationId: 'a1',
            direction: 'OUTBOUND',
            outcome: CheckInOutcome.attended,
          )
          .ok,
      isTrue,
    );
    expect(
      store
          .setCheckInOutcome(
            allocationId: 'a2',
            direction: 'OUTBOUND',
            outcome: CheckInOutcome.absent,
          )
          .ok,
      isTrue,
    );

    await pumpTab(tester, store: store, size: const Size(430, 900));

    expect(find.text('Compareceu'), findsWidgets);
    expect(find.text('Não embarcou'), findsWidgets);
    expect(find.text('Pendente'), findsWidgets);
    expect(find.text('Toque para alterar'), findsWidgets);
    expect(find.text('Toque para registrar'), findsWidgets);
  });

  testWidgets('correção/desfazer acessível no sheet', (tester) async {
    final store = signedStore();
    await pumpTab(tester, store: store, size: const Size(430, 900));

    final ida = find.byKey(const ValueKey('segment-out-a1'));
    await tester.ensureVisible(ida);
    await tester.tap(ida);
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Escolha uma ação para registrar'),
      findsOneWidget,
    );
    expect(find.text('Não embarcou'), findsOneWidget);
    await tester.tap(find.text('Não embarcou'));
    await tester.pumpAndSettle();
    expect(find.text('Confirmar'), findsOneWidget);
    await tester.tap(find.text('Confirmar'));
    await tester.pumpAndSettle();

    expect(
      store.checkInSegmentStatus('a1', 'OUTBOUND'),
      CheckInSegmentStatus.absent,
    );

    await tester.ensureVisible(ida);
    await tester.tap(ida);
    await tester.pumpAndSettle();
    expect(find.textContaining('corrigir ou desfazer'), findsOneWidget);
    expect(find.text('Voltar a Pendente'), findsOneWidget);
    expect(find.text('Desfazer registro deste trecho'), findsOneWidget);
    expect(find.text('Compareceu'), findsOneWidget);
  });

  testWidgets('ida e volta independentes', (tester) async {
    final store = signedStore();
    await pumpTab(tester, store: store, size: const Size(430, 900));

    await tester.ensureVisible(find.byKey(const ValueKey('segment-out-a1')));
    await tester.tap(find.byKey(const ValueKey('segment-out-a1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Não embarcou'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirmar'));
    await tester.pumpAndSettle();

    expect(
      store.checkInSegmentStatus('a1', 'OUTBOUND'),
      CheckInSegmentStatus.absent,
    );
    expect(
      store.checkInSegmentStatus('a1', 'RETURN'),
      CheckInSegmentStatus.pending,
    );
  });

  testWidgets('temas claro e escuro', (tester) async {
    for (final theme in [AppTheme.light, AppTheme.dark]) {
      final store = signedStore();
      await pumpTab(tester, store: store, theme: theme);
      expect(tester.takeException(), isNull);
      expect(find.text('Ida'), findsWidgets);
      expect(find.text('Toque para registrar'), findsWidgets);
    }
  });

  testWidgets('escalas de texto 1.3 e 1.5 sem overflow', (tester) async {
    for (final scale in [1.3, 1.5]) {
      for (final size in const [Size(360, 800), Size(430, 900)]) {
        final store = signedStore();
        await pumpTab(tester, store: store, size: size, textScale: scale);
        expect(tester.takeException(), isNull);
        expect(find.text('Ida'), findsWidgets);
        expect(find.text('Volta'), findsWidgets);
      }
    }
  });
}
